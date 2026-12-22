import AppKit
import Foundation
import Observation
import WebKit

/// Sanitizes untrusted server-supplied filenames and resolves collision-free local paths
/// so downloads never traverse directories, create dotfiles, or silently overwrite files.
public struct DownloadFilenameSanitizer: Sendable {
    private static let maxFilenameLength = 200
    private static let forbiddenCharacters = CharacterSet(charactersIn: ":/\\*?\"<>|")

    public static func sanitize(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else {
            return "download"
        }

        // Normalize Windows and POSIX path separators and isolate only the last path component.
        let normalizedSeparators = raw.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = normalizedSeparators
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""

        // Strip ASCII control characters (including NUL, CR, LF) and filesystem-unsafe punctuation.
        var filteredScalars: [UnicodeScalar] = []
        filteredScalars.reserveCapacity(lastComponent.unicodeScalars.count)
        for scalar in lastComponent.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            }
            if forbiddenCharacters.contains(scalar) {
                continue
            }
            filteredScalars.append(scalar)
        }

        var cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip leading dots so `.env`, `..hidden`, or `..` can never be suggested.
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }

        // Strip trailing dots and whitespace.
        while cleaned.hasSuffix(".") || cleaned.hasSuffix(" ") {
            cleaned.removeLast()
        }

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "download"
        }

        if cleaned.count > maxFilenameLength {
            let ext = (cleaned as NSString).pathExtension
            if !ext.isEmpty && ext.count < 20 {
                let stemLimit = max(1, maxFilenameLength - ext.count - 1)
                let stem = String((cleaned as NSString).deletingPathExtension.prefix(stemLimit))
                cleaned = "\(stem).\(ext)"
            } else {
                cleaned = String(cleaned.prefix(maxFilenameLength))
            }
        }

        return cleaned
    }

    /// Returns `desiredURL` if no file exists there, or appends ` (1)`, ` (2)`, ... before the
    /// extension so an existing user file is never silently overwritten.
    public static func collisionFreeURL(
        for desiredURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        guard fileManager.fileExists(atPath: desiredURL.path) else {
            return desiredURL
        }

        let directory = desiredURL.deletingLastPathComponent()
        let ext = desiredURL.pathExtension
        let stem = desiredURL.deletingPathExtension().lastPathComponent

        for suffix in 1...10_000 {
            let candidateName = ext.isEmpty
                ? "\(stem) (\(suffix))"
                : "\(stem) (\(suffix)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        let fallbackName = ext.isEmpty
            ? "\(stem) (\(UUID().uuidString.prefix(8)))"
            : "\(stem) (\(UUID().uuidString.prefix(8))).\(ext)"
        return directory.appendingPathComponent(fallbackName)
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
        panel.nameFieldStringValue = DownloadFilenameSanitizer.sanitize(suggestedFilename)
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
/// Security & privacy invariants (`SECURITY.md`, `PRIVACY.md`):
/// - Every `suggestedFilename` is sanitized before reaching `NSSavePanel` or disk.
/// - Never overwrites silently and never launches, executes, or extracts downloads automatically.
/// - Normal downloads persist scoped metadata in `storage`; private downloads stay strictly in
///   memory, never store security-scoped bookmarks or DB rows, and are purged when the private
///   session ends.
/// - Removing a download record NEVER deletes the user's downloaded file on disk.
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

    public var hasActiveDownloads: Bool {
        downloads.contains(where: { $0.state == .inProgress })
    }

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

    // MARK: - Scoped Queries

    public func downloads(for identity: BrowsingIdentity) -> [DownloadRecord] {
        switch identity {
        case .space(let spaceID):
            return downloads.filter { !$0.isPrivate && $0.spaceID == spaceID }
        case .privateSession(let sessionID):
            return downloads.filter { $0.isPrivate && privateSessionByDownloadID[$0.id] == sessionID }
        }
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
        if let active = activeDownloads[id] {
            invalidateObservers(for: id)
            active.wkDownload?.cancel { _ in }
            if let wkDownload = active.wkDownload {
                downloadIDByWKDownload.removeValue(forKey: ObjectIdentifier(wkDownload))
            }
            activeDownloads.removeValue(forKey: id)
        }

        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads[index].state = .cancelled
            let updated = downloads[index]
            persistIfNormal(updated)
        }
    }

    public func clearPrivateDownloads(for sessionID: UUID) {
        let matchingIDs = privateSessionByDownloadID.compactMap { downloadID, sid in
            sid == sessionID ? downloadID : nil
        }
        for downloadID in matchingIDs {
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

    public func clearNormalDownloadRecords(for spaceID: UUID?) {
        downloads.removeAll { record in
            guard !record.isPrivate else { return false }
            if let spaceID {
                return record.spaceID == spaceID
            }
            return true
        }
    }

    public func loadNormalDownloads(for spaceID: UUID) async {
        let persisted = (try? await storage.listDownloads(spaceID: spaceID)) ?? []
        let activeNormalForSpace = downloads.filter {
            !$0.isPrivate && $0.spaceID == spaceID && activeDownloads[$0.id] != nil
        }
        let activeIDs = Set(activeNormalForSpace.map(\.id))

        // Preserve other spaces and any in-memory private downloads.
        let otherRecords = downloads.filter { $0.isPrivate || $0.spaceID != spaceID }
        let mergedForSpace = activeNormalForSpace + persisted.filter { !activeIDs.contains($0.id) }
        downloads = (mergedForSpace + otherRecords).sorted { $0.startedAt > $1.startedAt }
    }

    /// Removes the download entry from UI and storage without EVER deleting the downloaded file on disk.
    public func removeDownloadRecord(id: UUID) {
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

        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let removed = downloads.remove(at: index)
        if !removed.isPrivate {
            let storage = self.storage
            Task {
                try? await storage.deleteDownload(id: removed.id)
            }
        }
    }

    public func openDownloadedFileExplicitly(id: UUID) {
        guard !runtime.isRunningTests else { return }
        withResolvedCompletedFileURL(for: id) { url in
            NSWorkspace.shared.open(url)
        }
    }

    public func revealDownloadedFileInFinder(id: UUID) {
        guard !runtime.isRunningTests else { return }
        withResolvedCompletedFileURL(for: id) { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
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
              let index = downloads.firstIndex(where: { $0.id == downloadID })
        else {
            return nil
        }

        let sanitized = DownloadFilenameSanitizer.sanitize(suggestedFilename)
        downloads[index].filename = sanitized
        if let expectedTotalBytes {
            downloads[index].totalBytes = expectedTotalBytes
        }

        let chosenURL = await destinationChooser.chooseDestination(
            suggestedFilename: sanitized,
            isPrivate: active.identity.isPrivate
        )

        guard let chosenURL else {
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

        let finalURL = DownloadFilenameSanitizer.collisionFreeURL(for: chosenURL)
        let bookmarkData: Data?
        if active.identity.isPrivate {
            bookmarkData = nil
        } else {
            bookmarkData = try? finalURL.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        if let currentIndex = downloads.firstIndex(where: { $0.id == downloadID }) {
            downloads[currentIndex].destinationURL = finalURL
            downloads[currentIndex].filename = finalURL.lastPathComponent
            downloads[currentIndex].destinationBookmark = bookmarkData
            let updated = downloads[currentIndex]
            if !updated.isPrivate {
                try? await storage.upsertDownload(updated)
            }
        }

        return finalURL
    }

    internal func completeDownload(id: UUID) {
        invalidateObservers(for: id)
        activeDownloads.removeValue(forKey: id)

        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].state = .completed
        if let total = downloads[index].totalBytes {
            downloads[index].receivedBytes = max(downloads[index].receivedBytes, total)
        }

        // Capture a security-scoped bookmark once the file exists on disk (normal downloads only).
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

    private func persistIfNormal(_ record: DownloadRecord) {
        guard !record.isPrivate else { return }
        let storage = self.storage
        Task {
            try? await storage.upsertDownload(record)
        }
    }

    private func withResolvedCompletedFileURL(for id: UUID, action: (URL) -> Void) {
        guard let record = downloads.first(where: { $0.id == id }),
              record.state == .completed
        else {
            return
        }

        var resolvedURL: URL?
        if let bookmarkData = record.destinationBookmark {
            var isStale = false
            resolvedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        }
        if resolvedURL == nil {
            resolvedURL = record.destinationURL
        }
        guard let url = resolvedURL else { return }

        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        action(url)
    }
}
