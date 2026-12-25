import SwiftUI

/// Integrated Frosted Glass Music Player Dialog (`⇧⌘M`).
/// Exact visual parity with `design-assets/ui-dark-music-player.png` and `src/components/MusicPlayerPopover.tsx`:
/// centered `380pt` frosted glass dialog with native optical-glass artwork, honest live/finite scrubber,
/// high-contrast accented transport controls, source switcher pills, and Up Next queue.
@MainActor
public struct MusicPlayerPopoverView: View {
    public static let shortcutHintLabel: String = "⇧⌘M"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let controller: MusicController
    public let settings: BrowserSettings
    public let isDark: Bool
    public let onClose: () -> Void
    public let onAddLocalMusic: (() -> Void)?

    @State private var selectedQueueTab: MusicSourceKind = .ambient
    @State private var isScrubbing: Bool = false
    @State private var scrubPreviewSeconds: Double = 0
    @State private var hoveredRowID: String?
    @State private var isPlayButtonHovered: Bool = false
    @State private var isCloseHovered: Bool = false

    public init(
        controller: MusicController,
        settings: BrowserSettings,
        isDark: Bool,
        onClose: @escaping () -> Void,
        onAddLocalMusic: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.settings = settings
        self.isDark = isDark
        self.onClose = onClose
        self.onAddLocalMusic = onAddLocalMusic
        self._selectedQueueTab = State(initialValue: controller.activeSource)
    }

    public init(
        music: MusicController,
        settings: BrowserSettings,
        isDark: Bool,
        onDismiss: @escaping () -> Void,
        onAddLocalMusic: (() -> Void)? = nil
    ) {
        self.init(
            controller: music,
            settings: settings,
            isDark: isDark,
            onClose: onDismiss,
            onAddLocalMusic: onAddLocalMusic
        )
    }

    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentForeground: Color { palette.accentForeground(isDark: isDark) }
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }

    private var dialogShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius.dialogCornerRadius, style: .continuous)
    }

    private var displayedCurrentTime: Double {
        isScrubbing ? scrubPreviewSeconds : controller.currentTimeSeconds
    }

    private var activeErrorOrUnavailableBanner: String? {
        if let err = controller.lastPlaybackError, !err.isEmpty {
            return err
        }
        if controller.activeSource == .webMedia,
           let media = controller.activeWebMedia,
           !media.canControl
        {
            return media.unavailableReason ?? "Playback controls are unavailable for this tab."
        }
        return nil
    }

    public var body: some View {
        ZStack {
            // Click-to-dismiss dimmed backdrop
            theme.dialogBackdrop.color
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onClose()
                }
                .accessibilityHidden(true)

            // Centered 380pt Frosted Glass Dialog
            VStack(spacing: 0) {
                headerBar

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                VStack(spacing: 0) {
                    heroRow

                    if let notice = activeErrorOrUnavailableBanner {
                        unavailableBanner(message: notice)
                            .padding(.top, 12)
                    }

                    timelineSection
                        .padding(.top, 18)

                    transportRow
                        .padding(.top, 14)

                    Rectangle()
                        .fill(theme.subtleDivider.color)
                        .frame(height: 1)
                        .padding(.top, 18)

                    sourceSwitcherAndQueue
                        .padding(.top, 12)
                }
                .padding(20)
            }
            .frame(maxWidth: 380)
            .background(
                ZStack {
                    if reduceTransparency {
                        dialogShape.fill(theme.windowBackground)
                    } else {
                        dialogShape.fill(.ultraThinMaterial)
                        dialogShape.fill(theme.dialogSurface.color)
                    }
                }
            )
            .clipShape(dialogShape)
            .overlay(
                dialogShape.strokeBorder(theme.dialogBorder.color, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.68 : 0.26),
                radius: 34,
                y: 18
            )
            .padding(.horizontal, 16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Music Player")
            .accessibilityIdentifier("sequoia.music.popover")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            selectedQueueTab = controller.activeSource
        }
        .onChange(of: controller.activeSource) { _, newSource in
            selectedQueueTab = newSource
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .onExitCommand {
            onClose()
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack {
            HStack(spacing: 8) {
                Text("Now Playing")
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.12)
                    .foregroundStyle(theme.textPrimary)

                if controller.isPlaying && !controller.isMuted {
                    MusicEqualizerBarsView(
                        accentColor: accentColor,
                        isAnimating: true
                    )
                }
            }

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isCloseHovered ? theme.textPrimary : theme.textMuted)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isCloseHovered ? theme.controlHoverFill.color : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isCloseHovered = hovering
            }
            .help("Close Music Player (Esc)")
            .accessibilityLabel("Close Music Player")
            .accessibilityIdentifier("sequoia.music.close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Hero Artwork & Metadata

    private var heroRow: some View {
        HStack(spacing: 16) {
            SequoiaMusicArtworkView(
                controller: controller,
                size: 84,
                cornerRadius: radius.outerCGFloat,
                isDark: isDark
            )

            VStack(alignment: .leading, spacing: 0) {
                Text(controller.displayTitle)
                    .font(.system(size: 17, weight: .semibold, design: .default))
                    .tracking(-0.34)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("\(controller.displayArtist) · \(controller.displayAlbum)")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, 2)

                HStack(spacing: 6) {
                    Text(controller.displaySourceSubtitle)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(theme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if controller.isActiveSourcePrivate {
                        privatePillBadge
                    }
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var privatePillBadge: some View {
        let purple = Color(hex: isDark ? "#C084FC" : "#7E22CE")
        return HStack(spacing: 3) {
            Image(systemName: "eye.slash")
                .font(.system(size: 8.5, weight: .semibold))
            Text("Private")
                .font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(purple)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(purple.opacity(isDark ? 0.18 : 0.11))
        )
        .help("Private tab media metadata is excluded from macOS Now Playing and never persisted.")
        .accessibilityLabel("Private tab media — hidden from system Now Playing")
    }

    // MARK: - Honest Unavailable / Error Banner

    private func unavailableBanner(message: String) -> some View {
        let warnColor = Color(hex: isDark ? "#FBBF24" : "#B45309")
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(warnColor)
                .accessibilityHidden(true)

            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                .fill(warnColor.opacity(isDark ? 0.14 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                .strokeBorder(warnColor.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Timeline Scrubber & Tabular Timestamps

    private var timelineSection: some View {
        let canSeek = controller.canSeekActiveSource
        let maxDuration = max(1.0, controller.durationSeconds ?? 1.0)
        let sliderBinding = Binding<Double>(
            get: {
                guard canSeek else { return 0 }
                return min(maxDuration, max(0, displayedCurrentTime))
            },
            set: { newValue in
                guard canSeek else { return }
                scrubPreviewSeconds = newValue
                if !isScrubbing {
                    controller.seek(to: newValue)
                }
            }
        )

        return VStack(spacing: 6) {
            Slider(
                value: sliderBinding,
                in: 0...maxDuration,
                onEditingChanged: { editing in
                    guard canSeek else { return }
                    isScrubbing = editing
                    if !editing {
                        controller.seek(to: scrubPreviewSeconds)
                    }
                }
            )
            .tint(accentColor)
            .controlSize(.mini)
            .disabled(!canSeek)
            .opacity(canSeek ? 1.0 : 0.42)
            .accessibilityLabel("Track progress")
            .accessibilityValue(
                canSeek
                    ? "\(MusicTimeFormatter.formatDuration(displayedCurrentTime)) of \(MusicTimeFormatter.formatOptionalDuration(controller.durationSeconds))"
                    : (controller.isIndefiniteStream ? "Live stream" : "Seeking unavailable")
            )

            HStack {
                Text(MusicTimeFormatter.formatDuration(displayedCurrentTime))
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.textMuted)

                Spacer()

                Text(
                    MusicTimeFormatter.formatRemaining(
                        current: displayedCurrentTime,
                        duration: controller.durationSeconds,
                        isLive: controller.isIndefiniteStream
                    )
                )
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(theme.textMuted)
            }
        }
    }

    // MARK: - Transport Row

    private var transportRow: some View {
        let volumeBinding = Binding<Double>(
            get: { controller.isMuted ? 0 : controller.volume },
            set: { newValue in
                controller.setVolume(newValue)
            }
        )

        return HStack(spacing: 0) {
            // Left: Mute + 68pt Volume Slider
            HStack(spacing: 6) {
                Button {
                    controller.toggleMute()
                } label: {
                    Image(systemName: (controller.isMuted || controller.volume == 0) ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(controller.isMuted ? "Unmute music" : "Mute music")
                .accessibilityLabel(controller.isMuted ? "Unmute music" : "Mute music")
                .accessibilityIdentifier("sequoia.music.mute")

                Slider(value: volumeBinding, in: 0...1)
                    .tint(accentColor)
                    .controlSize(.mini)
                    .frame(width: 68)
                    .accessibilityLabel("Music volume")
            }

            Spacer(minLength: 8)

            // Center: Prev · 40pt High-Contrast Accent Play/Pause · Next
            HStack(spacing: 8) {
                Button {
                    controller.previousTrack()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Previous track")
                .accessibilityLabel("Previous track")
                .accessibilityIdentifier("sequoia.music.prev")

                Button {
                    controller.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 40, height: 40)
                            .shadow(
                                color: Color.black.opacity(isDark ? 0.35 : 0.16),
                                radius: 5,
                                y: 2
                            )

                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(accentForeground)
                            .offset(x: controller.isPlaying ? 0 : 1.25)
                    }
                    .scaleEffect((isPlayButtonHovered && !reduceMotion) ? 1.03 : 1.0)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isPlayButtonHovered = hovering
                }
                .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isPlayButtonHovered)
                .help(controller.isPlaying ? "Pause track" : "Play track")
                .accessibilityLabel(controller.isPlaying ? "Pause track" : "Play track")
                .accessibilityIdentifier("sequoia.music.playPause")

                Button {
                    controller.nextTrack()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Next track")
                .accessibilityLabel("Next track")
                .accessibilityIdentifier("sequoia.music.next")
            }

            Spacer(minLength: 8)

            // Right: Shortcut Hint (⇧⌘M — never ⌘M!)
            Text(Self.shortcutHintLabel)
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(theme.textMuted)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityLabel("Shortcut Shift Command M")
        }
    }

    // MARK: - Source Switcher & Up Next Queue

    private var sourceSwitcherAndQueue: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Source Switcher Pills
            HStack(spacing: 6) {
                sourcePill(
                    kind: .ambient,
                    label: "Ambient"
                )

                sourcePill(
                    kind: .localFile,
                    label: controller.localTracks.isEmpty
                        ? "Local"
                        : "Local (\(controller.localTracks.count))"
                )

                if !controller.orderedWebMediaTabs.isEmpty {
                    sourcePill(
                        kind: .webMedia,
                        label: "Tab Media (\(controller.orderedWebMediaTabs.count))"
                    )
                }

                Spacer(minLength: 0)
            }

            // Queue Header + Add Local Music Button
            HStack {
                Text(queueHeaderTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.textMuted)

                Spacer()

                Button {
                    if let onAddLocalMusic {
                        onAddLocalMusic()
                    } else {
                        controller.openLocalFilePicker()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Add Local Music")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                            .fill(theme.controlFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                            .strokeBorder(theme.controlBorder.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Add local audio files (MP3, M4A, WAV, FLAC)")
                .accessibilityLabel("Add Local Music")
                .accessibilityIdentifier("sequoia.music.addLocal")
            }

            queueListContent
        }
    }

    private var queueHeaderTitle: String {
        switch selectedQueueTab {
        case .ambient: return "Up Next"
        case .localFile: return "Local Queue"
        case .webMedia: return "Active Tab Media"
        }
    }

    private func sourcePill(kind: MusicSourceKind, label: String) -> some View {
        let isSelected = selectedQueueTab == kind
        let pillShape = RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)

        return Button {
            selectedQueueTab = kind
            if kind == .webMedia || (kind == .localFile && !controller.localTracks.isEmpty) {
                controller.selectSource(kind)
            } else if kind == .ambient && controller.activeSource != .ambient {
                controller.selectSource(.ambient)
            }
        } label: {
            Text(label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    pillShape.fill(isSelected ? accentSoft : theme.controlFill.color)
                )
                .overlay(
                    pillShape.strokeBorder(
                        isSelected ? theme.controlActiveBorder.color : theme.controlBorder.color,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var queueListContent: some View {
        switch selectedQueueTab {
        case .ambient:
            VStack(spacing: 2) {
                ForEach(Array(AmbientPreset.allPresets.enumerated()), id: \.element.id) { index, preset in
                    let isCurrent = controller.activeSource == .ambient
                        && controller.activeAmbientPresetIndex == index
                    queueRow(
                        rowID: "ambient-\(preset.id)",
                        artwork: .ambient(preset),
                        title: preset.title,
                        subtitle: preset.artist,
                        trailingBadge: "LIVE",
                        isCurrent: isCurrent,
                        onSelect: {
                            controller.selectAmbientPreset(index: index)
                        },
                        onRemove: nil
                    )
                }
            }

        case .localFile:
            if controller.localTracks.isEmpty {
                VStack(spacing: 6) {
                    Text("No local audio files queued")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textSecondary)

                    Text("Supports MP3, M4A, WAV, and FLAC decoded locally via AVPlayer.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                        .fill(theme.cardFill.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)
                        .strokeBorder(theme.cardBorder.color, lineWidth: 1)
                )
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(controller.localTracks) { track in
                            let isCurrent = controller.activeSource == .localFile
                                && controller.activeLocalTrack?.id == track.id
                            queueRow(
                                rowID: "local-\(track.id.uuidString)",
                                artwork: .local(track),
                                title: track.title,
                                subtitle: "\(track.artist) · \(track.formatLabel)",
                                trailingBadge: MusicTimeFormatter.formatOptionalDuration(track.durationSeconds),
                                isCurrent: isCurrent,
                                onSelect: {
                                    controller.selectLocalTrack(id: track.id)
                                },
                                onRemove: {
                                    controller.removeLocalTrack(id: track.id)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 176)
            }

        case .webMedia:
            let tabs = controller.orderedWebMediaTabs
            if tabs.isEmpty {
                Text("No tabs are currently playing supported web media.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(tabs, id: \.tabID) { snapshot in
                            let isCurrent = controller.activeSource == .webMedia
                                && controller.activeWebMedia?.tabID == snapshot.tabID
                            let subtitle = snapshot.isPrivate
                                ? "\(snapshot.origin) · Private"
                                : snapshot.origin
                            queueRow(
                                rowID: "web-\(snapshot.tabID.uuidString)",
                                artwork: .webMedia(snapshot),
                                title: snapshot.title.isEmpty ? "Tab Media" : snapshot.title,
                                subtitle: subtitle,
                                trailingBadge: MusicTimeFormatter.formatOptionalDuration(
                                    snapshot.duration,
                                    isLive: snapshot.isLive
                                ),
                                isCurrent: isCurrent,
                                onSelect: {
                                    controller.selectWebMediaTab(tabID: snapshot.tabID)
                                },
                                onRemove: nil
                            )
                        }
                    }
                }
                .frame(maxHeight: 176)
            }
        }
    }

    private func queueRow(
        rowID: String,
        artwork: SequoiaMusicArtworkContent,
        title: String,
        subtitle: String,
        trailingBadge: String,
        isCurrent: Bool,
        onSelect: @escaping () -> Void,
        onRemove: (() -> Void)?
    ) -> some View {
        let isHovered = hoveredRowID == rowID
        let rowShape = RoundedRectangle(cornerRadius: radius.innerCGFloat, style: .continuous)

        return HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    SequoiaMusicArtworkView(
                        content: artwork,
                        size: 26,
                        cornerRadius: 4,
                        isDark: isDark
                    )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isCurrent ? theme.textPrimary : theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onRemove, isHovered {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.textMuted)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("Remove from queue")
                .accessibilityLabel("Remove \(title)")
            } else {
                Text(trailingBadge)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.textMuted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            rowShape.fill(
                isCurrent
                    ? accentSoft
                    : (isHovered ? theme.controlFill.color : Color.clear)
            )
        )
        .onHover { hovering in
            hoveredRowID = hovering ? rowID : nil
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isCurrent)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
    }
}
