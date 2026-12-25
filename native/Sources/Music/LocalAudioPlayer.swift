import AppKit
import AVFoundation
import Foundation
import UniformTypeIdentifiers

// MARK: - Local Audio Errors

public enum LocalAudioError: Error, Sendable, Equatable, LocalizedError {
    case fileNotFound(String)
    case unreadableFile(String)
    case unsupportedFormat(String)
    case protectedContent(String)
    case playbackFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let name):
            return "Could not find audio file \"\(name)\"."
        case .unreadableFile(let name):
            return "Could not read audio file \"\(name)\". Check file permissions and try again."
        case .unsupportedFormat(let name):
            return "\"\(name)\" is corrupted or uses an unsupported audio format."
        case .protectedContent(let name):
            return "\"\(name)\" contains DRM-protected audio and cannot be played."
        case .playbackFailed(let message):
            return message
        }
    }
}

// MARK: - Local Audio Player (AVPlayer + Async AVURLAsset + Security-Scoped Bookmarks)

/// Plays user-selected local audio files (`.mp3`, `.m4a`, `.wav`, `.flac`, and other `AVURLAsset`-decodable
/// `UTType.audio` formats) using Apple `AVPlayer`, Swift 6 async `AVURLAsset` metadata loading, and balanced
/// security-scoped bookmark access.
@MainActor
public final class LocalAudioPlayer {
    /// Allowed content types for `NSOpenPanel`, matching Requirements §3C.
    public static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav]
        if let flac = UTType(filenameExtension: "flac", conformingTo: .audio),
           !types.contains(flac)
        {
            types.append(flac)
        }
        return types
    }

    public var onTimeUpdate: ((Double) -> Void)?
    public var onDurationUpdate: ((Double?) -> Void)?
    public var onPlaybackEnded: (() -> Void)?
    public var onPlaybackError: ((String) -> Void)?

    public private(set) var loadedTrackID: UUID?
    public private(set) var isPlaying: Bool = false

    private let player: AVPlayer
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var failedToEndObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var activeSecurityScopedURL: URL?

    public init() {
        self.player = AVPlayer()
        self.player.actionAtItemEnd = .pause
    }

    // MARK: - Async Metadata & Security-Scoped Bookmark Inspection

    /// Validates a local file URL, checks playability & DRM protection asynchronously via `AVURLAsset`,
    /// reads embedded tags/artwork, and captures an app-scoped security-scoped bookmark when available.
    public func loadTrackMetadata(from url: URL) async throws -> LocalAudioTrack {
        let filename = url.lastPathComponent.isEmpty ? "Audio File" : url.lastPathComponent
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard url.isFileURL else {
            throw LocalAudioError.unsupportedFormat(filename)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalAudioError.fileNotFound(filename)
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw LocalAudioError.unreadableFile(filename)
        }

        // Fast fail on empty files or malformed WAV containers so corrupt files never stall XPC media probes.
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 0 else {
            throw LocalAudioError.unsupportedFormat(filename)
        }
        let extLower = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if extLower == "wav" || extLower == "wave" {
            guard Self.hasValidWaveHeader(at: url) else {
                throw LocalAudioError.unsupportedFormat(filename)
            }
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let isPlayable: Bool
        let hasProtectedContent: Bool
        let rawDuration: CMTime

        do {
            (isPlayable, hasProtectedContent, rawDuration) = try await Self.loadAssetPlayabilityWithTimeout(
                asset: asset,
                filename: filename,
                timeoutSeconds: 4.0
            )
        } catch let localError as LocalAudioError {
            throw localError
        } catch {
            throw LocalAudioError.unsupportedFormat(filename)
        }

        if hasProtectedContent {
            throw LocalAudioError.protectedContent(filename)
        }
        guard isPlayable else {
            throw LocalAudioError.unsupportedFormat(filename)
        }

        // Verify the file actually contains at least one decodable audio track.
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard !audioTracks.isEmpty else {
            throw LocalAudioError.unsupportedFormat(filename)
        }

        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []

        let rawSeconds = CMTimeGetSeconds(rawDuration)
        let durationSeconds: Double? = (rawSeconds.isFinite && !rawSeconds.isNaN && rawSeconds > 0)
            ? rawSeconds
            : nil

        var title = url.deletingPathExtension().lastPathComponent
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = filename
        }
        var artist = "Local Track"
        var album = "Local Audio"
        var artworkJPEGData: Data?

        for item in commonMetadata {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:
                if let value = try? await item.load(.stringValue) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        title = String(trimmed.prefix(MediaBridgeConfiguration.maxTitleLength))
                    }
                }
            case .commonKeyArtist:
                if let value = try? await item.load(.stringValue) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        artist = String(trimmed.prefix(160))
                    }
                }
            case .commonKeyAlbumName:
                if let value = try? await item.load(.stringValue) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        album = String(trimmed.prefix(160))
                    }
                }
            case .commonKeyArtwork:
                if artworkJPEGData == nil, let rawData = try? await item.load(.dataValue) {
                    artworkJPEGData = Self.normalizedArtworkJPEG(from: rawData)
                }
            default:
                break
            }
        }

        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let formatLabel = ext.isEmpty ? "Audio" : ext

        let bookmarkData: Data?
        if Self.isInsideTemporaryDirectory(url) {
            bookmarkData = nil
        } else {
            bookmarkData = try? url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        return LocalAudioTrack(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            fileURL: url,
            securityScopedBookmarkData: bookmarkData,
            formatLabel: formatLabel,
            artworkJPEGData: artworkJPEGData
        )
    }

    // MARK: - Playback Controls

    /// Prepares a `LocalAudioTrack` for playback, resolving its security-scoped bookmark when present.
    public func prepare(track: LocalAudioTrack, volume: Double, isMuted: Bool) throws {
        teardownCurrentItemObservers()
        releaseActiveSecurityScope()

        let resolvedURL = resolvePlayableURL(for: track)
        let filename = resolvedURL.lastPathComponent.isEmpty ? track.title : resolvedURL.lastPathComponent

        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            releaseActiveSecurityScope()
            throw LocalAudioError.fileNotFound(filename)
        }
        guard FileManager.default.isReadableFile(atPath: resolvedURL.path) else {
            releaseActiveSecurityScope()
            throw LocalAudioError.unreadableFile(filename)
        }

        let asset = AVURLAsset(url: resolvedURL)
        let item = AVPlayerItem(asset: asset)

        player.replaceCurrentItem(with: item)
        setVolume(volume, isMuted: isMuted)
        loadedTrackID = track.id

        installObservers(for: item, trackTitle: track.title)
    }

    public func play() {
        guard player.currentItem != nil else { return }
        player.play()
        isPlaying = true
    }

    public func pause() {
        player.pause()
        isPlaying = false
    }

    public func stop() {
        player.pause()
        isPlaying = false
        teardownCurrentItemObservers()
        player.replaceCurrentItem(with: nil)
        loadedTrackID = nil
        releaseActiveSecurityScope()
    }

    public func seek(to seconds: Double) {
        guard player.currentItem != nil, seconds.isFinite, !seconds.isNaN else { return }
        let clamped = max(0, seconds)
        let targetTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    public func setVolume(_ volume: Double, isMuted: Bool) {
        let clamped = (volume.isFinite && !volume.isNaN) ? Float(max(0.0, min(1.0, volume))) : 0.0
        player.volume = clamped
        player.isMuted = isMuted
    }

    public func shutdown() {
        stop()
        onTimeUpdate = nil
        onDurationUpdate = nil
        onPlaybackEnded = nil
        onPlaybackError = nil
    }

    // MARK: - Security-Scoped Access Balancing

    private func resolvePlayableURL(for track: LocalAudioTrack) -> URL {
        if let bookmarkData = track.securityScopedBookmarkData {
            var isStale = false
            if let bookmarkedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if bookmarkedURL.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURL = bookmarkedURL
                }
                return bookmarkedURL
            }
        }

        if track.fileURL.startAccessingSecurityScopedResource() {
            activeSecurityScopedURL = track.fileURL
        }
        return track.fileURL
    }

    private func releaseActiveSecurityScope() {
        if let scopedURL = activeSecurityScopedURL {
            scopedURL.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = nil
        }
    }

    // MARK: - Observers

    private func installObservers(for item: AVPlayerItem, trackTitle: String) {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = CMTimeGetSeconds(time)
            guard seconds.isFinite, !seconds.isNaN else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onTimeUpdate?(max(0, seconds))
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.onPlaybackEnded?()
            }
        }

        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let errorMessage = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?
                .localizedDescription ?? "Playback failed for \"\(trackTitle)\"."
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.onPlaybackError?(errorMessage)
            }
        }

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            let errorDescription = observedItem.error?.localizedDescription
            let durationSec = CMTimeGetSeconds(observedItem.duration)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch status {
                case .readyToPlay:
                    if durationSec.isFinite, !durationSec.isNaN, durationSec > 0 {
                        self.onDurationUpdate?(durationSec)
                    }
                case .failed:
                    self.isPlaying = false
                    self.onPlaybackError?(errorDescription ?? "Could not decode \"\(trackTitle)\".")
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }
    }

    private func teardownCurrentItemObservers() {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
    }

    // MARK: - Fast Container Validation & Bounded Metadata Loading

    private static func isInsideTemporaryDirectory(_ url: URL) -> Bool {
        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let filePath = url.standardizedFileURL.resolvingSymlinksInPath().path
        return filePath == tempPath || filePath.hasPrefix(tempPath.hasSuffix("/") ? tempPath : tempPath + "/")
    }

    private static func hasValidWaveHeader(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count == 12 else {
            return false
        }
        let chunkID = header.subdata(in: 0..<4)
        let formatID = header.subdata(in: 8..<12)
        let isRIFF = chunkID == Data("RIFF".utf8) || chunkID == Data("RF64".utf8)
        let isWAVE = formatID == Data("WAVE".utf8)
        return isRIFF && isWAVE
    }

    private static func loadAssetPlayabilityWithTimeout(
        asset: AVURLAsset,
        filename: String,
        timeoutSeconds: Double
    ) async throws -> (Bool, Bool, CMTime) {
        try await withThrowingTaskGroup(of: (Bool, Bool, CMTime).self) { group in
            group.addTask {
                try await asset.load(
                    .isPlayable,
                    .hasProtectedContent,
                    .duration
                )
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                asset.cancelLoading()
                throw LocalAudioError.unsupportedFormat(filename)
            }
            guard let firstResult = try await group.next() else {
                throw LocalAudioError.unsupportedFormat(filename)
            }
            group.cancelAll()
            return firstResult
        }
    }

    // MARK: - Embedded Artwork Normalization

    /// Validates embedded artwork bytes with `NSImage` and bounds dimensions to `<= 512pt` JPEG
    /// so oversized album covers cannot bloat memory.
    private static func normalizedArtworkJPEG(from rawData: Data) -> Data? {
        guard !rawData.isEmpty, rawData.count <= 20_000_000,
              let image = NSImage(data: rawData)
        else {
            return nil
        }

        let maxDimension: CGFloat = 512
        let originalSize = image.size
        guard originalSize.width > 0, originalSize.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(originalSize.width, originalSize.height))
        let targetSize = NSSize(
            width: max(1, floor(originalSize.width * scale)),
            height: max(1, floor(originalSize.height * scale))
        )

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(targetSize.width),
            pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: originalSize),
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
