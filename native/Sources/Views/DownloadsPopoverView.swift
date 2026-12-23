import Foundation
import SwiftUI

/// Frosted `340pt` Sequoia Downloads panel showing Space-scoped or ephemeral Private downloads.
/// Never auto-opens downloaded files; Reveal in Finder and Open require explicit user action on completed rows.
@MainActor
public struct DownloadsPopoverView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    public let onDismiss: () -> Void

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self.onDismiss = onDismiss
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var isPrivateContext: Bool { engine.activeTab.isPrivate }
    private var hasPrivateDownloads: Bool { engine.downloads.contains(where: \.isPrivate) }

    public var body: some View {
        let dialogShape = RoundedRectangle(cornerRadius: radius.dialogCornerRadius, style: .continuous)

        ZStack(alignment: .topTrailing) {
            theme.dialogBackdrop.color.opacity(0.35)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                header

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                if hasPrivateDownloads || isPrivateContext {
                    privateDiskNotice
                }

                if let actionError = engine.lastDownloadActionError {
                    downloadActionErrorBanner(actionError)
                }

                if engine.downloads.isEmpty {
                    emptyState
                } else {
                    downloadsList
                }
            }
            .frame(width: 340)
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
                color: Color.black.opacity(isDark ? 0.56 : 0.22),
                radius: 28,
                y: 14
            )
            .padding(.top, 52)
            .padding(.trailing, 16)
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Downloads")
        .accessibilityIdentifier("sequoia.downloadsPopover")
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Downloads")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(isPrivateContext ? "Private Session" : "\(engine.activeSpace.name) Space")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(
                        isPrivateContext
                            ? Color(hex: isDark ? "#C084FC" : "#7E22CE")
                            : theme.textSecondary
                    )
            }

            Spacer()

            ChromeIconButton(
                systemName: "xmark",
                size: 24,
                iconSize: 11.5,
                isDark: isDark,
                helpText: "Close Downloads (Esc)",
                accessibilityLabelText: "Close Downloads",
                accessibilityID: "sequoia.downloads.close",
                action: onDismiss
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Download Action Error Banner (A27)

    private func downloadActionErrorBanner(_ actionError: DownloadActionError) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(hex: isDark ? "#F87171" : "#DC2626"))
                .padding(.top, 1)

            Text(actionError.message)
                .font(.system(size: 11))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button("Dismiss") {
                engine.dismissDownloadActionError()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isDark ? 0.14 : 0.09))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)
        }
        .accessibilityIdentifier("sequoia.downloads.actionError")
    }

    // MARK: - Private Browsing Honest Disk Notice

    private var privateDiskNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
                .padding(.top, 1)

            Text("Saved files remain on disk after closing Private Browsing. No record is saved by Sequoia Browser.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: isDark ? "#C084FC" : "#7E22CE").opacity(isDark ? 0.10 : 0.07))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)
        }
        .accessibilityIdentifier("sequoia.downloads.privateNotice")
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(theme.textMuted)

            Text(isPrivateContext ? "No private downloads" : "No downloads in this Space")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)

            Text("Files only download to destinations you explicitly choose.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("sequoia.downloads.empty")
    }

    // MARK: - Downloads List

    private var downloadsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 8) {
                ForEach(engine.downloads) { record in
                    downloadRow(record)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(maxHeight: 340)
        .clipped()
        .padding(.vertical, 4)
        .accessibilityIdentifier("sequoia.downloads.list")
    }

    private func downloadRow(_ record: DownloadRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                stateIcon(for: record.state)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(record.filename)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        if let origin = record.sourceOrigin, !origin.isEmpty {
                            Text(origin)
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        stateBadge(for: record.state)
                    }
                }
            }

            if record.state == .inProgress {
                VStack(alignment: .leading, spacing: 4) {
                    progressBar(for: record)
                    Text(formattedProgressBytes(for: record))
                        .font(.system(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(theme.textMuted)
                }
            } else if record.state == .failed, let errorMessage = record.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: isDark ? "#F87171" : "#DC2626"))
                    .lineLimit(2)
            } else if record.state == .completed && record.receivedBytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: record.receivedBytes, countStyle: .file))
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.textMuted)
            }

            // Explicit user actions (never auto-opening)
            HStack(spacing: 6) {
                if record.state == .inProgress {
                    rowActionButton(title: "Cancel", icon: "xmark", isDestructive: false) {
                        engine.cancelDownload(id: record.id)
                    }
                    .accessibilityIdentifier("sequoia.downloads.cancel.\(record.id.uuidString)")
                }

                if record.state == .completed {
                    rowActionButton(title: "Reveal in Finder", icon: "folder", isDestructive: false) {
                        engine.revealDownloadedFileInFinder(id: record.id)
                    }
                    .accessibilityIdentifier("sequoia.downloads.reveal.\(record.id.uuidString)")

                    rowActionButton(title: "Open", icon: "arrow.up.forward.square", isDestructive: false) {
                        engine.openDownloadedFileExplicitly(id: record.id)
                    }
                    .accessibilityIdentifier("sequoia.downloads.open.\(record.id.uuidString)")
                }

                Spacer(minLength: 0)

                if record.state != .inProgress {
                    rowActionButton(title: "Remove", icon: "trash", isDestructive: false) {
                        engine.removeDownloadRecord(id: record.id)
                    }
                    .help("Remove record from list (does not delete file)")
                    .accessibilityIdentifier("sequoia.downloads.remove.\(record.id.uuidString)")
                }
            }
        }
        .padding(10)
        .background(radius.innerShape.fill(theme.cardFill.color))
        .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.downloads.row.\(record.id.uuidString)")
    }

    @ViewBuilder
    private func stateIcon(for state: DownloadState) -> some View {
        switch state {
        case .inProgress:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(palette.accent(isDark: isDark))
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(hex: isDark ? "#34D399" : "#059669"))
        case .cancelled:
            Image(systemName: "xmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(theme.textMuted)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(Color(hex: isDark ? "#F87171" : "#DC2626"))
        }
    }

    private func stateBadge(for state: DownloadState) -> some View {
        let label: String
        let color: Color
        switch state {
        case .inProgress:
            label = "In Progress"
            color = palette.accent(isDark: isDark)
        case .completed:
            label = "Completed"
            color = Color(hex: isDark ? "#34D399" : "#059669")
        case .cancelled:
            label = "Cancelled"
            color = theme.textMuted
        case .failed:
            label = "Failed"
            color = Color(hex: isDark ? "#F87171" : "#DC2626")
        }

        return Text(label)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(color.opacity(isDark ? 0.15 : 0.11)))
    }

    private func progressBar(for record: DownloadRecord) -> some View {
        GeometryReader { proxy in
            let fraction: CGFloat = {
                guard let total = record.totalBytes, total > 0 else { return 0.35 }
                return min(max(CGFloat(record.receivedBytes) / CGFloat(total), 0.04), 1.0)
            }()
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(theme.segmentedTrackFill.color)
                Capsule(style: .continuous)
                    .fill(palette.accent(isDark: isDark))
                    .frame(width: proxy.size.width * fraction)
                    .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: fraction)
            }
        }
        .frame(height: 3)
    }

    private func formattedProgressBytes(for record: DownloadRecord) -> String {
        let received = ByteCountFormatter.string(fromByteCount: record.receivedBytes, countStyle: .file)
        if let total = record.totalBytes, total > 0 {
            let totalString = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(received) / \(totalString)"
        }
        return received
    }

    private func rowActionButton(
        title: String,
        icon: String,
        isDestructive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(
                isDestructive ? Color(hex: isDark ? "#F87171" : "#DC2626") : theme.textSecondary
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(theme.controlFill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(theme.controlBorder.color, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
