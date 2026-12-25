import AppKit
import Foundation
import MediaPlayer
import Observation
import UniformTypeIdentifiers

// MARK: - Unified Music & Web Media Controller (Contract C)

/// Coordinates offline Ambient Synth (`AVAudioEngine`), Local Audio (`AVPlayer`), and isolated
/// WebKit Tab Media (`WKContentWorld` bridge) behind a single `@MainActor @Observable` state model.
///
/// Strictly enforces `PRIVACY.md`: Private Browsing media NEVER publishes metadata to
/// `MPNowPlayingInfoCenter`, NEVER persists to disk/UserDefaults/SQLite, and NEVER logs titles or origins.
@MainActor
@Observable
public final class MusicController: MusicPlaybackControlling {
    public let runtime: RuntimeEnvironment
    public let enableSystemNowPlaying: Bool
    public let ambientEngine: AmbientSynthEngine
    public let localPlayer: LocalAudioPlayer

    public weak var commandDispatcher: WebMediaCommandDispatching?

    public private(set) var activeSource: MusicSourceKind = .ambient
    public private(set) var isPlaying: Bool = false
    public private(set) var isMuted: Bool = false
    public private(set) var volume: Double = 0.72
    public private(set) var currentTimeSeconds: Double = 0
    public private(set) var durationSeconds: Double? = nil
    public private(set) var activeAmbientPresetIndex: Int = 0
    public private(set) var localTracks: [LocalAudioTrack] = []
    public private(set) var activeLocalTrackID: UUID? = nil
    public private(set) var webMediaByTab: [UUID: WebMediaSnapshot] = [:]
    public private(set) var activeWebMediaTabID: UUID? = nil
    public private(set) var lastPlaybackError: String? = nil

    @ObservationIgnored private var userSelectedWebMediaTabID: UUID? = nil

    /// Reflects whether non-private playback metadata is currently eligible & published for Now Playing.
    /// Always `false` for Private Browsing tabs and paused states.
    public private(set) var isNowPlayingPublished: Bool = false
    /// Records the exact title last published to Now Playing (`nil` whenever cleared or private).
    public private(set) var lastPublishedNowPlayingTitle: String? = nil

    @ObservationIgnored private var ambientElapsedTask: Task<Void, Never>?
    @ObservationIgnored private var remoteCommandTargetsInstalled: Bool = false
    @ObservationIgnored private var playCommandTarget: Any?
    @ObservationIgnored private var pauseCommandTarget: Any?
    @ObservationIgnored private var toggleCommandTarget: Any?
    @ObservationIgnored private var nextCommandTarget: Any?
    @ObservationIgnored private var previousCommandTarget: Any?
    @ObservationIgnored private var seekCommandTarget: Any?

    public init(
        runtime: RuntimeEnvironment = RuntimeEnvironment.detect(),
        commandDispatcher: WebMediaCommandDispatching? = nil,
        enableSystemNowPlaying: Bool? = nil
    ) {
        self.runtime = runtime
        self.commandDispatcher = commandDispatcher
        self.enableSystemNowPlaying = enableSystemNowPlaying ?? !runtime.isRunningTests
        self.ambientEngine = AmbientSynthEngine(
            initialPreset: AmbientPreset.allPresets[0],
            enableAudioHardware: !runtime.isRunningTests
        )
        self.localPlayer = LocalAudioPlayer()
        wireLocalPlayerCallbacks()
    }

    // MARK: - Computed Display & Capability Properties

    public var activeAmbientPreset: AmbientPreset {
        let presets = AmbientPreset.allPresets
        let safeIndex = ((activeAmbientPresetIndex % presets.count) + presets.count) % presets.count
        return presets[safeIndex]
    }

    public var activeLocalTrack: LocalAudioTrack? {
        if let activeLocalTrackID, let found = localTracks.first(where: { $0.id == activeLocalTrackID }) {
            return found
        }
        return localTracks.first
    }

    public var activeWebMedia: WebMediaSnapshot? {
        if let activeWebMediaTabID, let snapshot = webMediaByTab[activeWebMediaTabID] {
            return snapshot
        }
        return orderedWebMediaTabs.first
    }

    /// Identifies muted, non-user-initiated background autoplay previews that must never hijack
    /// active playback ownership from user-selected/user-initiated web media or Ambient/Local audio.
    private static func isMutedBackgroundAutoplay(_ snapshot: WebMediaSnapshot) -> Bool {
        snapshot.isMuted && !snapshot.isUserInitiated
    }

    /// Live web media tabs ordered by foreground playback relevance:
    /// active non-background playing -> user-selected playing -> user-initiated playing -> other playing -> recency.
    public var orderedWebMediaTabs: [WebMediaSnapshot] {
        let preferredTabID = userSelectedWebMediaTabID
        return webMediaByTab.values.sorted { lhs, rhs in
            let lhsBackground = Self.isMutedBackgroundAutoplay(lhs)
            let rhsBackground = Self.isMutedBackgroundAutoplay(rhs)

            let lhsForegroundPlaying = lhs.isPlaying && !lhsBackground
            let rhsForegroundPlaying = rhs.isPlaying && !rhsBackground
            if lhsForegroundPlaying != rhsForegroundPlaying {
                return lhsForegroundPlaying && !rhsForegroundPlaying
            }

            let lhsUserSelectedPlaying = lhs.isPlaying && lhs.tabID == preferredTabID
            let rhsUserSelectedPlaying = rhs.isPlaying && rhs.tabID == preferredTabID
            if lhsUserSelectedPlaying != rhsUserSelectedPlaying {
                return lhsUserSelectedPlaying && !rhsUserSelectedPlaying
            }

            let lhsUserPlaying = lhs.isPlaying && lhs.isUserInitiated
            let rhsUserPlaying = rhs.isPlaying && rhs.isUserInitiated
            if lhsUserPlaying != rhsUserPlaying {
                return lhsUserPlaying && !rhsUserPlaying
            }

            if lhs.isPlaying != rhs.isPlaying {
                return lhs.isPlaying && !rhs.isPlaying
            }

            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.tabID.uuidString < rhs.tabID.uuidString
        }
    }

    public var isActiveSourcePrivate: Bool {
        activeSource == .webMedia && (activeWebMedia?.isPrivate == true)
    }

    public var isIndefiniteStream: Bool {
        switch activeSource {
        case .ambient:
            return true
        case .localFile:
            guard let durationSeconds else { return true }
            return !durationSeconds.isFinite || durationSeconds.isNaN || durationSeconds <= 0
        case .webMedia:
            guard let media = activeWebMedia else { return true }
            if media.isLive { return true }
            guard let dur = media.duration else { return true }
            return !dur.isFinite || dur.isNaN || dur <= 0
        }
    }

    public var canSeekActiveSource: Bool {
        switch activeSource {
        case .ambient:
            return false
        case .localFile:
            return activeLocalTrack != nil && !isIndefiniteStream
        case .webMedia:
            guard let media = activeWebMedia else { return false }
            return media.canControl && !isIndefiniteStream
        }
    }

    public var activeProgressFraction: Double {
        guard !isIndefiniteStream,
              let duration = durationSeconds,
              duration.isFinite,
              duration > 0
        else {
            return 0
        }
        return min(1.0, max(0.0, currentTimeSeconds / duration))
    }

    public var displayTitle: String {
        switch activeSource {
        case .ambient:
            return activeAmbientPreset.title
        case .localFile:
            return activeLocalTrack?.title ?? activeAmbientPreset.title
        case .webMedia:
            let raw = activeWebMedia?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? "Tab Media" : raw
        }
    }

    public var displayArtist: String {
        switch activeSource {
        case .ambient:
            return activeAmbientPreset.artist
        case .localFile:
            return activeLocalTrack?.artist ?? "Local Track"
        case .webMedia:
            let origin = activeWebMedia?.origin.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return origin.isEmpty ? "Web Tab" : origin
        }
    }

    public var displayAlbum: String {
        switch activeSource {
        case .ambient:
            return activeAmbientPreset.album
        case .localFile:
            return activeLocalTrack?.album ?? "Local Audio"
        case .webMedia:
            if activeWebMedia?.isPrivate == true {
                return "Private Tab"
            }
            return activeWebMedia?.hasVideo == true ? "Web Video" : "Web Audio"
        }
    }

    public var displaySourceSubtitle: String {
        switch activeSource {
        case .ambient:
            return MusicSourceKind.ambient.sourceSubtitle
        case .localFile:
            if let format = activeLocalTrack?.formatLabel, !format.isEmpty {
                return "Local Audio · \(format)"
            }
            return MusicSourceKind.localFile.sourceSubtitle
        case .webMedia:
            if activeWebMedia?.isLive == true {
                return "Tab Media · Live"
            }
            return MusicSourceKind.webMedia.sourceSubtitle
        }
    }

    // MARK: - Playback & Transport Controls

    public func togglePlayPause() {
        switch activeSource {
        case .ambient:
            localPlayer.pause()
            isPlaying.toggle()
            durationSeconds = nil
            lastPlaybackError = nil
            syncAmbientEngine()
            updateAmbientElapsedTimer()
            if let err = ambientEngine.lastErrorMessage {
                lastPlaybackError = err
            }
            updateSystemNowPlaying()

        case .localFile:
            guard let track = activeLocalTrack else {
                lastPlaybackError = "Add a local audio file to start playback."
                isPlaying = false
                updateSystemNowPlaying()
                return
            }
            ambientEngine.stop()
            stopAmbientElapsedTimer()

            if isPlaying {
                localPlayer.pause()
                isPlaying = false
                updateSystemNowPlaying()
            } else {
                do {
                    if localPlayer.loadedTrackID != track.id {
                        try localPlayer.prepare(track: track, volume: volume, isMuted: isMuted)
                        currentTimeSeconds = 0
                        durationSeconds = track.durationSeconds
                    }
                    localPlayer.play()
                    isPlaying = true
                    lastPlaybackError = nil
                    updateSystemNowPlaying()
                } catch {
                    isPlaying = false
                    lastPlaybackError = error.localizedDescription
                    updateSystemNowPlaying()
                }
            }

        case .webMedia:
            guard let media = activeWebMedia else {
                lastPlaybackError = "No active web media tab is available."
                isPlaying = false
                updateSystemNowPlaying()
                return
            }
            guard media.canControl else {
                lastPlaybackError = media.unavailableReason
                    ?? "Playback controls are unavailable for this tab."
                updateSystemNowPlaying()
                return
            }
            ambientEngine.stop()
            stopAmbientElapsedTimer()
            localPlayer.pause()
            lastPlaybackError = nil
            commandDispatcher?.sendMediaCommand(.togglePlayPause, to: media.tabID)
            isPlaying.toggle()
            updateSystemNowPlaying()
        }
    }

    public func nextTrack() {
        switch activeSource {
        case .ambient:
            let nextIndex = MusicTimeFormatter.nextTrackIndex(
                currentIndex: activeAmbientPresetIndex,
                total: AmbientPreset.allPresets.count
            )
            selectAmbientPreset(index: nextIndex, autoPlay: isPlaying)

        case .localFile:
            guard !localTracks.isEmpty else { return }
            let currentIdx = localTracks.firstIndex(where: { $0.id == activeLocalTrack?.id }) ?? 0
            let nextIdx = MusicTimeFormatter.nextTrackIndex(
                currentIndex: currentIdx,
                total: localTracks.count
            )
            selectLocalTrack(id: localTracks[nextIdx].id, autoPlay: isPlaying)

        case .webMedia:
            let tabs = orderedWebMediaTabs
            if tabs.count > 1,
               let currentID = activeWebMedia?.tabID,
               let currentIdx = tabs.firstIndex(where: { $0.id == currentID })
            {
                let nextIdx = MusicTimeFormatter.nextTrackIndex(currentIndex: currentIdx, total: tabs.count)
                selectWebMediaTab(tabID: tabs[nextIdx].tabID)
            } else if let media = activeWebMedia, media.canControl, !isIndefiniteStream {
                commandDispatcher?.sendMediaCommand(.seekBy(15), to: media.tabID)
            }
        }
    }

    public func previousTrack() {
        switch activeSource {
        case .ambient:
            let prevIndex = MusicTimeFormatter.previousTrackIndex(
                currentIndex: activeAmbientPresetIndex,
                total: AmbientPreset.allPresets.count
            )
            selectAmbientPreset(index: prevIndex, autoPlay: isPlaying)

        case .localFile:
            guard !localTracks.isEmpty else { return }
            let currentIdx = localTracks.firstIndex(where: { $0.id == activeLocalTrack?.id }) ?? 0
            let prevIdx = MusicTimeFormatter.previousTrackIndex(
                currentIndex: currentIdx,
                total: localTracks.count
            )
            selectLocalTrack(id: localTracks[prevIdx].id, autoPlay: isPlaying)

        case .webMedia:
            let tabs = orderedWebMediaTabs
            if tabs.count > 1,
               let currentID = activeWebMedia?.tabID,
               let currentIdx = tabs.firstIndex(where: { $0.id == currentID })
            {
                let prevIdx = MusicTimeFormatter.previousTrackIndex(currentIndex: currentIdx, total: tabs.count)
                selectWebMediaTab(tabID: tabs[prevIdx].tabID)
            } else if let media = activeWebMedia, media.canControl, !isIndefiniteStream {
                commandDispatcher?.sendMediaCommand(.seekBy(-15), to: media.tabID)
            }
        }
    }

    public func seek(to seconds: Double) {
        guard canSeekActiveSource else { return }
        let clamped = MusicTimeFormatter.clampProgress(seconds, duration: durationSeconds)

        switch activeSource {
        case .ambient:
            break
        case .localFile:
            localPlayer.seek(to: clamped)
            currentTimeSeconds = clamped
            updateSystemNowPlaying()
        case .webMedia:
            guard let media = activeWebMedia, media.canControl else { return }
            commandDispatcher?.sendMediaCommand(.seekTo(clamped), to: media.tabID)
            currentTimeSeconds = clamped
            updateSystemNowPlaying()
        }
    }

    public func setVolume(_ newVolume: Double) {
        let clamped = (newVolume.isFinite && !newVolume.isNaN) ? max(0.0, min(1.0, newVolume)) : 0.0
        volume = clamped
        if clamped > 0 && isMuted {
            isMuted = false
        } else if clamped == 0 {
            isMuted = true
        }

        switch activeSource {
        case .ambient:
            syncAmbientEngine()
        case .localFile:
            localPlayer.setVolume(volume, isMuted: isMuted)
        case .webMedia:
            if let media = activeWebMedia, media.canControl {
                commandDispatcher?.sendMediaCommand(.setVolume(volume), to: media.tabID)
            }
        }
    }

    public func toggleMute() {
        isMuted.toggle()
        if !isMuted && volume == 0 {
            volume = 0.5
        }

        switch activeSource {
        case .ambient:
            syncAmbientEngine()
        case .localFile:
            localPlayer.setVolume(volume, isMuted: isMuted)
        case .webMedia:
            if let media = activeWebMedia, media.canControl {
                commandDispatcher?.sendMediaCommand(.setMuted(isMuted), to: media.tabID)
            }
        }
    }

    // MARK: - Source Switching & Queue Management

    public func selectSource(_ source: MusicSourceKind) {
        switch source {
        case .ambient:
            if activeSource != .ambient {
                localPlayer.pause()
                activeSource = .ambient
                isPlaying = false
                currentTimeSeconds = 0
                durationSeconds = nil
                lastPlaybackError = nil
                syncAmbientEngine()
                stopAmbientElapsedTimer()
                updateSystemNowPlaying()
            }
        case .localFile:
            guard let track = activeLocalTrack else {
                activeSource = .localFile
                ambientEngine.stop()
                stopAmbientElapsedTimer()
                isPlaying = false
                currentTimeSeconds = 0
                durationSeconds = nil
                updateSystemNowPlaying()
                return
            }
            selectLocalTrack(id: track.id, autoPlay: false)
        case .webMedia:
            if let tab = activeWebMedia ?? orderedWebMediaTabs.first {
                selectWebMediaTab(tabID: tab.tabID)
            }
        }
    }

    public func selectAmbientPreset(index: Int) {
        selectAmbientPreset(index: index, autoPlay: true)
    }

    private func selectAmbientPreset(index: Int, autoPlay: Bool) {
        let presets = AmbientPreset.allPresets
        guard !presets.isEmpty else { return }
        let normalized = ((index % presets.count) + presets.count) % presets.count

        localPlayer.pause()
        activeSource = .ambient
        activeAmbientPresetIndex = normalized
        currentTimeSeconds = 0
        durationSeconds = nil
        lastPlaybackError = nil
        isPlaying = autoPlay

        syncAmbientEngine()
        updateAmbientElapsedTimer()
        if let err = ambientEngine.lastErrorMessage {
            lastPlaybackError = err
        }
        updateSystemNowPlaying()
    }

    public func selectLocalTrack(id: UUID) {
        selectLocalTrack(id: id, autoPlay: true)
    }

    private func selectLocalTrack(id: UUID, autoPlay: Bool) {
        guard let track = localTracks.first(where: { $0.id == id }) else { return }

        ambientEngine.stop()
        stopAmbientElapsedTimer()

        activeSource = .localFile
        activeLocalTrackID = track.id
        currentTimeSeconds = 0
        durationSeconds = track.durationSeconds
        lastPlaybackError = nil

        do {
            try localPlayer.prepare(track: track, volume: volume, isMuted: isMuted)
            if autoPlay {
                localPlayer.play()
                isPlaying = true
            } else {
                localPlayer.pause()
                isPlaying = false
            }
        } catch {
            isPlaying = false
            lastPlaybackError = error.localizedDescription
        }
        updateSystemNowPlaying()
    }

    public func selectWebMediaTab(tabID: UUID) {
        guard let snapshot = webMediaByTab[tabID] else { return }

        // Switching to web media pauses local/ambient playback so sources never overlap involuntarily.
        ambientEngine.stop()
        stopAmbientElapsedTimer()
        localPlayer.pause()

        activeSource = .webMedia
        activeWebMediaTabID = tabID
        userSelectedWebMediaTabID = tabID
        applyWebMediaSnapshotToActiveState(snapshot)
    }

    public func addLocalAudioFiles(urls: [URL]) async {
        guard !urls.isEmpty else { return }

        let hadExistingLocalTracks = !localTracks.isEmpty
        let hadActiveLocalTrack = activeLocalTrackID != nil
            && localTracks.contains(where: { $0.id == activeLocalTrackID })

        var addedTracks: [LocalAudioTrack] = []
        var firstError: String?

        for url in urls {
            let standardized = url.standardizedFileURL
            if let existing = localTracks.first(where: { $0.fileURL.standardizedFileURL == standardized }) {
                addedTracks.append(existing)
                continue
            }

            do {
                let track = try await localPlayer.loadTrackMetadata(from: url)
                localTracks.append(track)
                addedTracks.append(track)
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }

        if let firstAdded = addedTracks.first {
            let shouldAutoSelect = !hadExistingLocalTracks || !hadActiveLocalTrack
            if shouldAutoSelect {
                activeLocalTrackID = firstAdded.id

                // If nothing is currently playing, switch cleanly to the newly added local audio track ready to play.
                if !isPlaying {
                    ambientEngine.stop()
                    stopAmbientElapsedTimer()
                    activeSource = .localFile
                    currentTimeSeconds = 0
                    durationSeconds = firstAdded.durationSeconds
                    do {
                        try localPlayer.prepare(track: firstAdded, volume: volume, isMuted: isMuted)
                    } catch {
                        firstError = firstError ?? error.localizedDescription
                    }
                    updateSystemNowPlaying()
                }
            }
        }

        lastPlaybackError = firstError
    }

    public func removeLocalTrack(id: UUID) {
        guard let removedIndex = localTracks.firstIndex(where: { $0.id == id }) else { return }
        localTracks.remove(at: removedIndex)

        guard activeLocalTrackID == id else { return }

        if localTracks.isEmpty {
            localPlayer.stop()
            activeLocalTrackID = nil
            if activeSource == .localFile {
                activeSource = .ambient
                isPlaying = false
                currentTimeSeconds = 0
                durationSeconds = nil
                lastPlaybackError = nil
                updateSystemNowPlaying()
            }
        } else {
            let nextIndex = min(removedIndex, localTracks.count - 1)
            let nextTrack = localTracks[nextIndex]
            activeLocalTrackID = nextTrack.id
            if activeSource == .localFile {
                selectLocalTrack(id: nextTrack.id, autoPlay: isPlaying)
            }
        }
    }

    /// Presents a sandbox-safe `NSOpenPanel` filtered to supported audio types (`MP3`, `M4A`, `WAV`, `FLAC`).
    public func openLocalFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Add Local Audio"
        panel.prompt = "Add"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = LocalAudioPlayer.supportedContentTypes

        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let selectedURLs = panel.urls
            guard !selectedURLs.isEmpty else { return }
            Task { @MainActor [weak self] in
                await self?.addLocalAudioFiles(urls: selectedURLs)
            }
        }
    }

    // MARK: - Web Media Bridge Ingestion & Arbitration

    public func handleWebMediaSnapshot(_ snapshot: WebMediaSnapshot) {
        webMediaByTab[snapshot.tabID] = snapshot

        if activeSource == .webMedia && activeWebMediaTabID == snapshot.tabID {
            applyWebMediaSnapshotToActiveState(snapshot)
            return
        }

        // Surface newly playing web media automatically ONLY when neither Ambient nor Local Audio
        // is actively playing (never steal active ownership from user-started Ambient/Local playback).
        let isLocalOrAmbientActivelyPlaying =
            (activeSource == .ambient || activeSource == .localFile) && isPlaying

        if snapshot.isPlaying && !isLocalOrAmbientActivelyPlaying {
            let incomingIsMutedAutoplay = Self.isMutedBackgroundAutoplay(snapshot)

            // Never allow a muted non-user-initiated background autoplay preview to hijack
            // an active user-selected or foreground-playing web media tab.
            if activeSource == .webMedia, let current = activeWebMedia {
                let currentIsProtected =
                    current.isPlaying
                    && (!Self.isMutedBackgroundAutoplay(current) || current.tabID == userSelectedWebMediaTabID)
                if incomingIsMutedAutoplay && currentIsProtected {
                    return
                }
                if current.isPlaying
                    && current.tabID == userSelectedWebMediaTabID
                    && !snapshot.isUserInitiated
                {
                    return
                }
            }

            activeSource = .webMedia
            activeWebMediaTabID = snapshot.tabID
            applyWebMediaSnapshotToActiveState(snapshot)
        } else if activeWebMediaTabID == nil {
            activeWebMediaTabID = snapshot.tabID
        }
    }

    public func clearWebMedia(for tabID: UUID) {
        webMediaByTab.removeValue(forKey: tabID)

        if userSelectedWebMediaTabID == tabID {
            userSelectedWebMediaTabID = nil
        }

        if activeWebMediaTabID == tabID {
            activeWebMediaTabID = orderedWebMediaTabs.first?.tabID
        }

        guard activeSource == .webMedia else { return }

        if let replacementID = activeWebMediaTabID,
           let replacement = webMediaByTab[replacementID]
        {
            applyWebMediaSnapshotToActiveState(replacement)
        } else {
            activeSource = .ambient
            activeWebMediaTabID = nil
            isPlaying = false
            currentTimeSeconds = 0
            durationSeconds = nil
            lastPlaybackError = nil
            updateSystemNowPlaying()
        }
    }

    private func applyWebMediaSnapshotToActiveState(_ snapshot: WebMediaSnapshot) {
        isPlaying = snapshot.isPlaying
        isMuted = snapshot.isMuted
        volume = (snapshot.volume.isFinite && !snapshot.volume.isNaN)
            ? max(0.0, min(1.0, snapshot.volume))
            : volume
        currentTimeSeconds = (snapshot.currentTime.isFinite && !snapshot.currentTime.isNaN)
            ? max(0.0, snapshot.currentTime)
            : 0
        if snapshot.isLive {
            durationSeconds = nil
        } else if let dur = snapshot.duration, dur.isFinite, !dur.isNaN, dur > 0 {
            durationSeconds = dur
        } else {
            durationSeconds = nil
        }
        lastPlaybackError = snapshot.canControl ? nil : snapshot.unavailableReason
        updateSystemNowPlaying()
    }

    // MARK: - Teardown

    public func shutdown() {
        stopAmbientElapsedTimer()
        ambientEngine.shutdown()
        localPlayer.shutdown()
        webMediaByTab.removeAll()
        activeWebMediaTabID = nil
        userSelectedWebMediaTabID = nil
        isPlaying = false
        clearSystemNowPlaying()
        removeRemoteCommands()
    }

    // MARK: - Internal Helpers

    private func wireLocalPlayerCallbacks() {
        localPlayer.onTimeUpdate = { [weak self] seconds in
            guard let self, self.activeSource == .localFile else { return }
            self.currentTimeSeconds = seconds
        }

        localPlayer.onDurationUpdate = { [weak self] duration in
            guard let self, self.activeSource == .localFile else { return }
            self.durationSeconds = duration
            if let trackID = self.activeLocalTrackID,
               let idx = self.localTracks.firstIndex(where: { $0.id == trackID }),
               self.localTracks[idx].durationSeconds == nil
            {
                self.localTracks[idx].durationSeconds = duration
            }
            self.updateSystemNowPlaying()
        }

        localPlayer.onPlaybackEnded = { [weak self] in
            guard let self, self.activeSource == .localFile else { return }
            if self.localTracks.count > 1,
               let currentID = self.activeLocalTrackID,
               let currentIndex = self.localTracks.firstIndex(where: { $0.id == currentID })
            {
                let nextIndex = MusicTimeFormatter.nextTrackIndex(
                    currentIndex: currentIndex,
                    total: self.localTracks.count
                )
                self.selectLocalTrack(id: self.localTracks[nextIndex].id, autoPlay: true)
            } else {
                self.isPlaying = false
                if let dur = self.durationSeconds {
                    self.currentTimeSeconds = dur
                }
                self.updateSystemNowPlaying()
            }
        }

        localPlayer.onPlaybackError = { [weak self] message in
            guard let self, self.activeSource == .localFile else { return }
            self.isPlaying = false
            self.lastPlaybackError = message
            self.updateSystemNowPlaying()
        }
    }

    private func syncAmbientEngine() {
        ambientEngine.sync(
            preset: activeAmbientPreset,
            isPlaying: activeSource == .ambient && isPlaying,
            volume: volume,
            isMuted: isMuted
        )
    }

    private func updateAmbientElapsedTimer() {
        if activeSource == .ambient && isPlaying {
            guard ambientElapsedTask == nil else { return }
            ambientElapsedTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { break }
                    guard self.activeSource == .ambient && self.isPlaying else { break }
                    self.currentTimeSeconds += 1
                }
            }
        } else {
            stopAmbientElapsedTimer()
        }
    }

    private func stopAmbientElapsedTimer() {
        ambientElapsedTask?.cancel()
        ambientElapsedTask = nil
    }

    // MARK: - System Now Playing & MPRemoteCommandCenter (Strictly Private-Safe)

    private func updateSystemNowPlaying() {
        // STRICT PRIVACY BOUNDARY (PRIVACY.md):
        // Never publish private tab title, artist, duration, artwork, or playback state to macOS Now Playing.
        if isActiveSourcePrivate {
            clearSystemNowPlaying()
            removeRemoteCommands()
            return
        }

        guard isPlaying else {
            clearSystemNowPlaying()
            return
        }

        let title = displayTitle
        let artist = displayArtist
        let album = displayAlbum

        isNowPlayingPublished = true
        lastPublishedNowPlayingTitle = title

        guard enableSystemNowPlaying else {
            return
        }

        installRemoteCommandsIfNeeded()

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: album,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTimeSeconds,
            MPNowPlayingInfoPropertyIsLiveStream: isIndefiniteStream,
        ]

        if let duration = durationSeconds, duration.isFinite, !duration.isNaN, duration > 0, !isIndefiniteStream {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        if activeSource == .localFile,
           let artworkData = activeLocalTrack?.artworkJPEGData,
           let initialImage = NSImage(data: artworkData)
        {
            let boundsSize = initialImage.size.width > 0 ? initialImage.size : NSSize(width: 256, height: 256)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: boundsSize) { requestedSize in
                NSImage(data: artworkData) ?? NSImage(size: requestedSize)
            }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    private func clearSystemNowPlaying() {
        isNowPlayingPublished = false
        lastPublishedNowPlayingTitle = nil

        guard enableSystemNowPlaying else {
            return
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func installRemoteCommandsIfNeeded() {
        guard enableSystemNowPlaying, !remoteCommandTargetsInstalled, !isActiveSourcePrivate else {
            return
        }

        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        playCommandTarget = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        pauseCommandTarget = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        toggleCommandTarget = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate else { return }
                self.togglePlayPause()
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        nextCommandTarget = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate else { return }
                self.nextTrack()
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        previousCommandTarget = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate else { return }
                self.previousTrack()
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        seekCommandTarget = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = positionEvent.positionTime
            Task { @MainActor [weak self] in
                guard let self, !self.isActiveSourcePrivate, self.canSeekActiveSource else { return }
                self.seek(to: position)
            }
            return .success
        }

        remoteCommandTargetsInstalled = true
    }

    private func removeRemoteCommands() {
        guard remoteCommandTargetsInstalled else { return }
        let center = MPRemoteCommandCenter.shared()

        if let target = playCommandTarget {
            center.playCommand.removeTarget(target)
            playCommandTarget = nil
        }
        if let target = pauseCommandTarget {
            center.pauseCommand.removeTarget(target)
            pauseCommandTarget = nil
        }
        if let target = toggleCommandTarget {
            center.togglePlayPauseCommand.removeTarget(target)
            toggleCommandTarget = nil
        }
        if let target = nextCommandTarget {
            center.nextTrackCommand.removeTarget(target)
            nextCommandTarget = nil
        }
        if let target = previousCommandTarget {
            center.previousTrackCommand.removeTarget(target)
            previousCommandTarget = nil
        }
        if let target = seekCommandTarget {
            center.changePlaybackPositionCommand.removeTarget(target)
            seekCommandTarget = nil
        }

        center.playCommand.isEnabled = false
        center.pauseCommand.isEnabled = false
        center.togglePlayPauseCommand.isEnabled = false
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false

        remoteCommandTargetsInstalled = false
    }
}

private extension WebMediaSnapshot {
    var id: UUID { tabID }
}
