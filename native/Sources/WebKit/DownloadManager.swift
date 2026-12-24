import AppKit
import Foundation
import Observation
import WebKit

/// Thin wrapper delegating download filename sanitization and collision resolution to the single
/// authoritative `PrivacyBoundary` implementation (A26 — zero duplicated/divergent rules).
public struct DownloadFilenameSanitizer: Sendable {
    public static func sanitize(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else {
            return PrivacyBoundary.fallbackDownloadFilename
        }
        return PrivacyBoundary.sanitizeDownloadFilename(raw)
    }

    public static func collisionFreeURL(
        for desiredURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        PrivacyBoundary.resolveCollisionFreeDestination(
            desiredURL: desiredURL,
            fileManager: fileManager
        )
    }
}

/// System `NSSavePanel` destination chooser.
/// In hosted test runs (`runtime.isRunningTests == true`), returns `nil` safely unless a test
/// injects its own `DownloadDestinationChoosing` double.
public struct SystemDownloadDestinationChooser: DownloadDestinationChoosing, Sendable {
    private let runtime: RuntimeEnvironment

    public init(runtime: RuntimeEnvironment = RuntimeEnvironment.detect()) {
        self.runtime = runtime
    }

    @MainActor
    public func chooseDestination(suggestedFilename: String, isPrivate: Bool) async -> URL? {
        guard !runtime.isRunningTests else {
            return nil
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = PrivacyBoundary.sanitizeDownloadFilename(suggestedFilename)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if isPrivate {
            panel.message = "Private browsing: saved files remain on disk after closing this session."
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { response in
                    continuation.resume(returning: response == .OK ? panel.url : nil)
                }
            }
        }

        let response = panel.runModal()
        return response == .OK ? panel.url : nil
    }
}

/// System `NSOpenPanel` file upload chooser.
/// In hosted test runs (`runtime.isRunningTests == true`), returns `nil` safely unless a test
/// injects its own `FileUploadChoosing` double.
public struct SystemFileUploadChooser: FileUploadChoosing, Sendable {
    private let runtime: RuntimeEnvironment

    public init(runtime: RuntimeEnvironment = RuntimeEnvironment.detect()) {
        self.runtime = runtime
    }

    @MainActor
    public func chooseFiles(allowsMultipleSelection: Bool, allowsDirectories: Bool) async -> [URL]? {
        guard !runtime.isRunningTests else {
            return nil
        }

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.canChooseDirectories = allowsDirectories
        panel.canChooseFiles = true
        panel.resolvesAliases = true

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { response in
                    continuation.resume(returning: response == .OK ? panel.urls : nil)
                }
            }
        }

        let response = panel.runModal()
        return response == .OK ? panel.urls : nil
    }
}

/// Main-actor WebKit download coordinator implementing `WKDownloadDelegate`.
///
/// Security & privacy invariants (`SECURITY.md`, `PRIVACY.md`, A10, A23–A27, A59):
/// - Every `suggestedFilename` is sanitized via `PrivacyBoundary.sanitizeDownloadFilename`.
/// - Respects exact user-authorized `NSSavePanel` URLs in production and prevents silent overwrites.
/// - Never launches, executes, or extracts downloads automatically.
/// - Normal downloads persist scoped metadata via a serialized write queue; private downloads stay
///   strictly in memory, never store bookmarks or DB rows, and are purged when the private session ends.
/// - Removing or clearing download records NEVER deletes the user's downloaded files on disk.
@MainActor
@Observable
public final class DownloadManager: NSObject, WKDownloadDelegate {
    private struct ActiveDownload {
        let id: UUID
        let identity: BrowsingIdentity
        let wkDownload: WKDownload?
        var progressObservers: [NSKeyValueObservation]
    }

    public private(set) var downloads: [DownloadRecord] = []
    public var lastActionError: DownloadActionError?

    public var hasActiveDownloads: Bool {
        downloads.contains(where: { $0.state == .inProgress })
    }

    @ObservationIgnored
    public var onPersistenceError: (@MainActor (String) -> Void)?

    @ObservationIgnored
    private let storage: BrowserStorageManaging

    @ObservationIgnored
    private let destinationChooser: DownloadDestinationChoosing

    @ObservationIgnored
    private let runtime: RuntimeEnvironment

    @ObservationIgnored
    private var activeDownloads: [UUID: ActiveDownload] = [:]

    @ObservationIgnored
    private var downloadIDByWKDownload: [ObjectIdentifier: UUID] = [:]

    @ObservationIgnored
    private var privateSessionByDownloadID: [UUID: UUID] = [:]

    @ObservationIgnored
    private var cancelledOrClearedDownloadIDs: Set<UUID> = []

    @ObservationIgnored
    private var destroyedPrivateSessionIDs: Set<UUID> = []

    @ObservationIgnored
    private var clearingGenerationBySpace: [UUID: UInt64] = [:]

    @ObservationIgnored
    private var globalClearingGeneration: UInt64 = 0

    @ObservationIgnored
    private var lastPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var pendingPersistenceCount: Int = 0

    private struct UnresolvedDownloadFailure {
        let record: DownloadRecord
        let token: GenerationToken
        let reason: String
    }

    @ObservationIgnored
    private var pendingPersistenceErrors: [String] = []

    @ObservationIgnored
    private var unresolvedFailedRecords: [UUID: UnresolvedDownloadFailure] = [:]

    public var pendingPersistenceOperationCount: Int {
        pendingPersistenceCount
    }

    public var hasUnresolvedPersistenceFailures: Bool {
        !unresolvedFailedRecords.isEmpty
    }

    public init(
        storage: BrowserStorageManaging = NoOpBrowserStorage(),
        destinationChooser: DownloadDestinationChoosing? = nil,
        runtime: RuntimeEnvironment = RuntimeEnvironment.detect()
    ) {
        self.storage = storage
        self.runtime = runtime
        self.destinationChooser = destinationChooser ?? SystemDownloadDestinationChooser(runtime: runtime)
        super.init()
    }

    public func dismissActionError() {
        lastActionError = nil
    }

    // MARK: - Scoped Queries (A23)

    public func downloads(for identity: BrowsingIdentity) -> [DownloadRecord] {
        switch identity {
        case .space(let spaceID):
            return downloads.filter { !$0.isPrivate && $0.spaceID == spaceID }
        case .privateSession(let sessionID):
            return downloads.filter { $0.isPrivate && privateSessionByDownloadID[$0.id] == sessionID }
        }
    }

    public func hasActiveDownloads(for identity: BrowsingIdentity) -> Bool {
        downloads(for: identity).contains(where: { $0.state == .inProgress })
    }

    // MARK: - Attachment & Lifecycle

    public func attachDownload(
        _ download: WKDownload,
        identity: BrowsingIdentity,
        sourceOrigin: String?
    ) {
        let id = registerDownload(
            wkDownload: download,
            identity: identity,
            sourceOrigin: sourceOrigin,
            initialFilename: "Downloading…"
        )

        let progress = download.progress
        let observers: [NSKeyValueObservation] = [
            progress.observe(\.completedUnitCount, options: [.new]) { [weak self] observed, _ in
                let completed = observed.completedUnitCount
                let total = observed.totalUnitCount
                Task { @MainActor [weak self] in
                    self?.updateProgress(for: id, receivedBytes: completed, totalBytes: total > 0 ? total : nil)
                }
            },
            progress.observe(\.totalUnitCount, options: [.new]) { [weak self] observed, _ in
                let completed = observed.completedUnitCount
                let total = observed.totalUnitCount
                Task { @MainActor [weak self] in
                    self?.updateProgress(for: id, receivedBytes: completed, totalBytes: total > 0 ? total : nil)
                }
            },
        ]
        activeDownloads[id]?.progressObservers = observers
        downloadIDByWKDownload[ObjectIdentifier(download)] = id
        download.delegate = self
    }

    @discardableResult
    internal func registerDownload(
        wkDownload: WKDownload?,
        identity: BrowsingIdentity,
        sourceOrigin: String?,
        initialFilename: String
    ) -> UUID {
        let id = UUID()
        let record = DownloadRecord(
            id: id,
            spaceID: identity.spaceID,
            isPrivate: identity.isPrivate,
            filename: initialFilename,
            sourceOrigin: sourceOrigin,
            state: .inProgress
        )
        downloads.insert(record, at: 0)
        if let privateSessionID = identity.privateSessionID {
            destroyedPrivateSessionIDs.remove(privateSessionID)
            privateSessionByDownloadID[id] = privateSessionID
        }
        activeDownloads[id] = ActiveDownload(
            id: id,
            identity: identity,
            wkDownload: wkDownload,
            progressObservers: []
        )
        return id
    }

    public func cancelDownload(id: UUID) {
        cancelledOrClearedDownloadIDs.insert(id)
        if let active = activeDownloads.removeValue(forKey: id) {
            for token in active.progressObservers {
                token.invalidate()
            }
            active.wkDownload?.cancel { _ in }
            if let wkDownload = active.wkDownload {
                downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
            }
        }

        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads[index].state = .cancelled
            let updated = downloads[index]
            persistIfNormal(updated)
        }
    }

    public func cancelAllActiveDownloads() {
        let ids = Array(activeDownloads.keys)
        for id in ids {
            cancelDownload(id: id)
        }
    }

    public func clearPrivateDownloads(for sessionID: UUID) {
        destroyedPrivateSessionIDs.insert(sessionID)
        let matchingIDs = privateSessionByDownloadID.compactMap { downloadID, sid in
            sid == sessionID ? downloadID : nil
        }
        for downloadID in matchingIDs {
            cancelledOrClearedDownloadIDs.insert(downloadID)
            if let active = activeDownloads.removeValue(forKey: downloadID) {
                for token in active.progressObservers {
                    token.invalidate()
                }
                active.wkDownload?.cancel { _ in }
                if let wkDownload = active.wkDownload {
                    downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
                }
            }
            privateSessionByDownloadID.removeValue(forKey: downloadID)
        }
        let removedSet = Set(matchingIDs)
        downloads.removeAll(where: { removedSet.contains($0.id) })
    }

    /// Cancels active normal downloads for the target Space (or all normal Spaces if `nil`),
    /// advances ONLY the affected scoped clearing generation so unrelated Spaces' writes stay intact,
    /// and clears in-memory rows without EVER deleting user files on disk (A24/A68).
    public func clearNormalDownloadRecords(for spaceID: UUID?) {
        if let spaceID {
            clearingGenerationBySpace[spaceID, default: 0] &+= 1
        } else {
            globalClearingGeneration &+= 1
        }
        // A80: Prune any unresolved failed download writes belonging to the cleared Space(s).
        unresolvedFailedRecords = unresolvedFailedRecords.filter { _, failure in
            matchesGeneration(failure.token, spaceID: failure.record.spaceID)
        }
        let matchingActiveIDs = activeDownloads.compactMap { id, active -> UUID? in
            guard case .space(let activeSpaceID) = active.identity else { return nil }
            if let spaceID, activeSpaceID != spaceID { return nil }
            return id
        }
        for downloadID in matchingActiveIDs {
            cancelledOrClearedDownloadIDs.insert(downloadID)
            if let active = activeDownloads.removeValue(forKey: downloadID) {
                for token in active.progressObservers {
                    token.invalidate()
                }
                active.wkDownload?.cancel { _ in }
                if let wkDownload = active.wkDownload {
                    downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
                }
            }
        }

        let removedIDs = downloads.compactMap { record -> UUID? in
            guard !record.isPrivate else { return nil }
            if let spaceID, record.spaceID != spaceID { return nil }
            return record.id
        }
        cancelledOrClearedDownloadIDs.formUnion(removedIDs)

        downloads.removeAll { record in
            guard !record.isPrivate else { return false }
            if let spaceID {
                return record.spaceID == spaceID
            }
            return true
        }
    }

    /// Loads persisted normal downloads for a Space and reconciles any stale `.inProgress` rows
    /// with no live `WKDownload` handle into `.failed("Interrupted when browser closed")` (A25).
    public func loadNormalDownloads(for spaceID: UUID) async {
        let persisted = (try? await storage.listDownloads(spaceID: spaceID)) ?? []
        let activeNormalForSpace = downloads.filter {
            !$0.isPrivate && $0.spaceID == spaceID && activeDownloads[$0.id] != nil
        }
        let activeIDs = Set(activeNormalForSpace.map(\.id))

        var reconciledPersisted: [DownloadRecord] = []
        reconciledPersisted.reserveCapacity(persisted.count)
        for var record in persisted where !activeIDs.contains(record.id) {
            if record.state == .inProgress {
                record.state = .failed
                record.errorMessage = "Interrupted when browser closed"
                persistIfNormal(record)
            }
            reconciledPersisted.append(record)
        }

        // Preserve other spaces and any in-memory private downloads.
        let otherRecords = downloads.filter { $0.isPrivate || $0.spaceID != spaceID }
        let mergedForSpace = activeNormalForSpace + reconciledPersisted
        downloads = (mergedForSpace + otherRecords).sorted { $0.startedAt > $1.startedAt }
    }

    /// Removes the download entry from UI and storage without EVER deleting the downloaded file on disk.
    public func removeDownloadRecord(id: UUID) {
        cancelledOrClearedDownloadIDs.insert(id)
        if let active = activeDownloads.removeValue(forKey: id) {
            for token in active.progressObservers {
                token.invalidate()
            }
            active.wkDownload?.cancel { _ in }
            if let wkDownload = active.wkDownload {
                downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
            }
        }
        privateSessionByDownloadID.removeValue(forKey: id)
        unresolvedFailedRecords.removeValue(forKey: id)

        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let removed = downloads.remove(at: index)
        if !removed.isPrivate {
            let storage = self.storage
            let token = generationToken(for: removed.spaceID)
            enqueuePersistenceWrite(spaceID: removed.spaceID, token: token, failedRecord: nil) {
                try await storage.deleteDownload(id: removed.id)
            }
        }
    }

    public func flushPendingPersistenceWrites() async {
        _ = await flushPendingPersistenceWritesCapturingErrors()
    }

    public func flushPendingPersistenceWritesCapturingErrors() async -> [String] {
        if let task = lastPersistenceTask {
            await task.value
        }
        let captured = pendingPersistenceErrors
        pendingPersistenceErrors.removeAll()
        return captured
    }

    /// A80: Retries still-valid unresolved failed download upserts (never resurrecting cleared or
    /// cancelled records), removes those that succeed, and returns any remaining failure reasons.
    public func retryUnresolvedPersistenceFailuresCapturingErrors() async -> [String] {
        if let task = lastPersistenceTask {
            await task.value
        }

        // Prune stale/cleared/cancelled failures first.
        unresolvedFailedRecords = unresolvedFailedRecords.filter { id, failure in
            !cancelledOrClearedDownloadIDs.contains(id)
                && matchesGeneration(failure.token, spaceID: failure.record.spaceID)
        }

        var remainingErrors: [String] = []
        let candidates = Array(unresolvedFailedRecords)
        for (id, failure) in candidates {
            guard !cancelledOrClearedDownloadIDs.contains(id),
                  matchesGeneration(failure.token, spaceID: failure.record.spaceID)
            else {
                unresolvedFailedRecords.removeValue(forKey: id)
                continue
            }
            do {
                try await storage.upsertDownload(failure.record)
                unresolvedFailedRecords.removeValue(forKey: id)
            } catch is CancellationError {
                remainingErrors.append("Download persistence retry was cancelled.")
            } catch {
                let message = error.localizedDescription
                unresolvedFailedRecords[id] = UnresolvedDownloadFailure(
                    record: failure.record,
                    token: failure.token,
                    reason: message
                )
                remainingErrors.append(message)
            }
        }

        if !pendingPersistenceErrors.isEmpty {
            for message in pendingPersistenceErrors where !remainingErrors.contains(message) {
                if !unresolvedFailedRecords.isEmpty {
                    remainingErrors.append(message)
                }
            }
            pendingPersistenceErrors.removeAll()
        }

        return remainingErrors
    }

    public func discardUnresolvedPersistenceFailures() {
        unresolvedFailedRecords.removeAll()
        pendingPersistenceErrors.removeAll()
    }

    @discardableResult
    public func openDownloadedFileExplicitly(id: UUID) -> Result<Void, DownloadActionError> {
        let result = withResolvedCompletedFileURL(for: id) { url, filename in
            guard !runtime.isRunningTests else {
                return .success(())
            }
            if NSWorkspace.shared.open(url) {
                return .success(())
            }
            return .failure(
                DownloadActionError(
                    downloadID: id,
                    message: "macOS could not open \"\(filename)\"."
                )
            )
        }
        switch result {
        case .success:
            lastActionError = nil
        case .failure(let error):
            lastActionError = error
        }
        return result
    }

    @discardableResult
    public func revealDownloadedFileInFinder(id: UUID) -> Result<Void, DownloadActionError> {
        let result = withResolvedCompletedFileURL(for: id) { url, _ in
            guard !runtime.isRunningTests else {
                return .success(())
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return .success(())
        }
        switch result {
        case .success:
            lastActionError = nil
        case .failure(let error):
            lastActionError = error
        }
        return result
    }

    // MARK: - WKDownloadDelegate

    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let completion = OnceCompletion<URL?>(fallback: nil, handler: completionHandler)
        guard let downloadID = downloadIDByWKDownload[ObjectIdentifier(download)] else {
            completion.cancel()
            return
        }

        let expectedLength = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        Task { @MainActor [weak self] in
            guard let self else {
                completion.cancel()
                return
            }
            let destination = await self.resolveDestination(
                for: downloadID,
                suggestedFilename: suggestedFilename,
                expectedTotalBytes: expectedLength
            )
            completion.complete(with: destination)
        }
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let downloadID = downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(download)) else {
            return
        }
        completeDownload(id: downloadID)
    }

    public func download(
        _ download: WKDownload,
        didFailWithError error: any Error,
        resumeData: Data?
    ) {
        guard let downloadID = downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(download)) else {
            return
        }
        failDownload(id: downloadID, error: error)
    }

    // MARK: - Testable Core Transitions

    internal func resolveDestination(
        for downloadID: UUID,
        suggestedFilename: String,
        expectedTotalBytes: Int64?
    ) async -> URL? {
        guard let active = activeDownloads[downloadID],
              !cancelledOrClearedDownloadIDs.contains(downloadID),
              let index = downloads.firstIndex(where: { $0.id == downloadID })
        else {
            return nil
        }

        let identity = active.identity
        let startToken = generationToken(for: identity.spaceID)

        let sanitized = PrivacyBoundary.sanitizeDownloadFilename(suggestedFilename)
        downloads[index].filename = sanitized
        if let expectedTotalBytes {
            downloads[index].totalBytes = expectedTotalBytes
        }

        let chosenURL = await destinationChooser.chooseDestination(
            suggestedFilename: sanitized,
            isPrivate: identity.isPrivate
        )

        // A24/A68: Revalidate after suspending on the Save Panel — abort cleanly if cancelled, removed,
        // cleared for this Space, or if the owning private session was destroyed while the panel was open!
        guard activeDownloads[downloadID] != nil,
              !cancelledOrClearedDownloadIDs.contains(downloadID),
              matchesGeneration(startToken, spaceID: identity.spaceID)
        else {
            return nil
        }
        if case .privateSession(let sessionID) = identity,
           destroyedPrivateSessionIDs.contains(sessionID)
        {
            return nil
        }

        guard let chosenURL else {
            cancelledOrClearedDownloadIDs.insert(downloadID)
            invalidateObservers(for: downloadID)
            if let removedActive = activeDownloads.removeValue(forKey: downloadID),
               let wkDownload = removedActive.wkDownload
            {
                downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
            }
            if let currentIndex = downloads.firstIndex(where: { $0.id == downloadID }) {
                downloads[currentIndex].state = .cancelled
            }
            return nil
        }

        // A26: Respect the exact sandbox-authorized URL chosen in interactive NSSavePanel (macOS prompts
        // before overwriting); apply collision-free resolution for non-interactive/test choosers.
        let finalURL: URL
        if runtime.isRunningTests {
            finalURL = PrivacyBoundary.resolveCollisionFreeDestination(desiredURL: chosenURL)
        } else {
            finalURL = chosenURL
        }

        let bookmarkData: Data?
        if identity.isPrivate {
            bookmarkData = nil
        } else if FileManager.default.fileExists(atPath: finalURL.path) {
            bookmarkData = try? finalURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } else {
            bookmarkData = nil
        }

        if let currentIndex = downloads.firstIndex(where: { $0.id == downloadID }) {
            downloads[currentIndex].destinationURL = finalURL
            downloads[currentIndex].filename = finalURL.lastPathComponent
            downloads[currentIndex].destinationBookmark = bookmarkData
            let updated = downloads[currentIndex]
            persistIfNormal(updated, token: startToken)
        }

        return finalURL
    }

    internal func completeDownload(id: UUID) {
        invalidateObservers(for: id)
        activeDownloads.removeValue(forKey: id)
        guard !cancelledOrClearedDownloadIDs.contains(id) else { return }

        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].state = .completed
        if let total = downloads[index].totalBytes {
            downloads[index].receivedBytes = max(downloads[index].receivedBytes, total)
        }

        // Capture a security-scoped bookmark once WebKit finishes writing the file (normal downloads only).
        if !downloads[index].isPrivate,
           downloads[index].destinationBookmark == nil,
           let destinationURL = downloads[index].destinationURL,
           FileManager.default.fileExists(atPath: destinationURL.path)
        {
            downloads[index].destinationBookmark = try? destinationURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        let updated = downloads[index]
        persistIfNormal(updated)
    }

    internal func failDownload(id: UUID, error: any Error) {
        invalidateObservers(for: id)
        activeDownloads.removeValue(forKey: id)
        guard !cancelledOrClearedDownloadIDs.contains(id) else { return }

        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            downloads[index].state = .cancelled
            downloads[index].errorMessage = nil
        } else {
            downloads[index].state = .failed
            downloads[index].errorMessage = nsError.localizedDescription
        }

        let updated = downloads[index]
        persistIfNormal(updated)
    }

    // MARK: - Internal Helpers

    private func updateProgress(for id: UUID, receivedBytes: Int64, totalBytes: Int64?) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].receivedBytes = max(0, receivedBytes)
        if let totalBytes, totalBytes > 0 {
            downloads[index].totalBytes = totalBytes
        }
    }

    private func invalidateObservers(for id: UUID) {
        guard let observers = activeDownloads[id]?.progressObservers else { return }
        for token in observers {
            token.invalidate()
        }
        activeDownloads[id]?.progressObservers = []
    }

    private struct GenerationToken: Sendable, Equatable {
        let global: UInt64
        let space: UInt64
    }

    private func generationToken(for spaceID: UUID?) -> GenerationToken {
        GenerationToken(
            global: globalClearingGeneration,
            space: spaceID.flatMap { clearingGenerationBySpace[$0] } ?? 0
        )
    }

    private func matchesGeneration(_ token: GenerationToken, spaceID: UUID?) -> Bool {
        guard globalClearingGeneration == token.global else {
            return false
        }
        if let spaceID {
            return (clearingGenerationBySpace[spaceID] ?? 0) == token.space
        }
        return true
    }

    private func persistIfNormal(_ record: DownloadRecord, token: GenerationToken? = nil) {
        guard !record.isPrivate else { return }
        let expectedToken = token ?? generationToken(for: record.spaceID)
        let storage = self.storage
        enqueuePersistenceWrite(spaceID: record.spaceID, token: expectedToken, failedRecord: record) {
            try await storage.upsertDownload(record)
        }
    }

    private func enqueuePersistenceWrite(
        spaceID: UUID?,
        token: GenerationToken,
        failedRecord: DownloadRecord?,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        pendingPersistenceCount += 1
        let previous = lastPersistenceTask
        let next = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.pendingPersistenceCount = max(0, self.pendingPersistenceCount - 1)
                }
            }
            if let previous {
                await previous.value
            }
            guard let self, !Task.isCancelled, self.matchesGeneration(token, spaceID: spaceID) else {
                return
            }
            do {
                try await operation()
                if let failedRecord {
                    self.unresolvedFailedRecords.removeValue(forKey: failedRecord.id)
                }
            } catch is CancellationError {
                return
            } catch let storageError as StorageRuntimeError {
                if case .rejectedByPrivacyPolicy = storageError {
                    return
                }
                let message = storageError.localizedDescription
                if let failedRecord {
                    self.unresolvedFailedRecords[failedRecord.id] = UnresolvedDownloadFailure(
                        record: failedRecord,
                        token: token,
                        reason: message
                    )
                }
                self.pendingPersistenceErrors.append(message)
                self.onPersistenceError?(message)
            } catch {
                let message = error.localizedDescription
                if let failedRecord {
                    self.unresolvedFailedRecords[failedRecord.id] = UnresolvedDownloadFailure(
                        record: failedRecord,
                        token: token,
                        reason: message
                    )
                }
                self.pendingPersistenceErrors.append(message)
                self.onPersistenceError?(message)
            }
        }
        lastPersistenceTask = next
    }

    private func withResolvedCompletedFileURL(
        for id: UUID,
        action: (URL, String) -> Result<Void, DownloadActionError>
    ) -> Result<Void, DownloadActionError> {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            return .failure(
                DownloadActionError(downloadID: id, message: "Download record is no longer available.")
            )
        }
        let record = downloads[index]
        guard record.state == .completed else {
            return .failure(
                DownloadActionError(
                    downloadID: id,
                    message: "Wait for \"\(record.filename)\" to finish downloading first."
                )
            )
        }

        var resolvedURL: URL?
        var resolvedFromBookmark = false
        var bookmarkIsStale = false
        var bookmarkFailureReason: String?

        if let bookmarkData = record.destinationBookmark {
            do {
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &bookmarkIsStale
                )
                resolvedFromBookmark = true
            } catch {
                bookmarkFailureReason = error.localizedDescription
            }
        }

        if resolvedURL == nil {
            resolvedURL = record.destinationURL
        }

        guard let url = resolvedURL else {
            let reason = bookmarkFailureReason ?? "File location permission could not be resolved."
            return .failure(
                DownloadActionError(
                    downloadID: id,
                    message: "Cannot open \"\(record.filename)\": \(reason)"
                )
            )
        }

        let didStartAccessing = url.startAccessingSecurityScopedResource()
        if resolvedFromBookmark && !didStartAccessing && !runtime.isRunningTests {
            return .failure(
                DownloadActionError(
                    downloadID: id,
                    message: "macOS denied sandbox access to \"\(record.filename)\"."
                )
            )
        }
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(
                DownloadActionError(
                    downloadID: id,
                    message: "\"\(record.filename)\" could not be found. It may have been moved or deleted."
                )
            )
        }

        // A27: Refresh stale security-scoped bookmark while access is active (normal downloads only).
        if bookmarkIsStale && !record.isPrivate {
            if let refreshed = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                downloads[index].destinationBookmark = refreshed
                persistIfNormal(downloads[index])
            }
        }

        return action(url, record.filename)
    }
}
