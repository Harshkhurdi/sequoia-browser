import SwiftUI

// MARK: - Canonical Spaces Accessibility Identifiers

public enum SpacesAccessibilityID {
    public static let popover = "sequoia.spaces.popover"
    public static let list = "sequoia.spaces.list"
    public static let trigger = "sequoia.spaces.trigger"
    public static let createNameField = "sequoia.spaces.create.nameField"
    public static let createSubmit = "sequoia.spaces.create.submit"
    public static let editNameField = "sequoia.spaces.edit.nameField"
    public static let editSave = "sequoia.spaces.edit.save"
    public static let editCancel = "sequoia.spaces.edit.cancel"
    public static let deletionNotice = "sequoia.spaces.deletionNotice"
}

// MARK: - Pure Testable Space Management Helpers

public enum SpaceManagementHelpers {
    public static let deleteDisabledTooltip = "At least one Space is required"

    public static func normalizedSpaceName(_ rawName: String) -> String {
        rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func canSubmitSpaceName(_ rawName: String) -> Bool {
        !normalizedSpaceName(rawName).isEmpty
    }

    public static func matchingColorPreset(for space: BrowserSpace) -> SpaceColorPreset {
        let dark = space.dotColorHexDark.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let light = space.dotColorHexLight.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = SpaceColorPreset.allPresets.first(where: {
            $0.darkHex.lowercased() == dark || $0.lightHex.lowercased() == light
        }) {
            return exact
        }
        return SpaceColorPreset.allPresets[0]
    }

    public static func tabCountLabel(for count: Int) -> String {
        "\(count) \(count == 1 ? "tab" : "tabs")"
    }

    public static func presetColor(_ preset: SpaceColorPreset, isDark: Bool) -> Color {
        Color(hex: isDark ? preset.darkHex : preset.lightHex)
    }
}

// MARK: - Shared Space Deletion Confirmation Alert Modifier

@MainActor
public struct SpaceDeletionAlertModifier: ViewModifier {
    public let engine: BrowserEngine
    @Binding public var pendingSummary: SpaceDeletionSummary?
    @Binding public var isDeleting: Bool
    @Binding public var lastResult: SpaceDeletionResult?

    public init(
        engine: BrowserEngine,
        pendingSummary: Binding<SpaceDeletionSummary?>,
        isDeleting: Binding<Bool>,
        lastResult: Binding<SpaceDeletionResult?>
    ) {
        self.engine = engine
        self._pendingSummary = pendingSummary
        self._isDeleting = isDeleting
        self._lastResult = lastResult
    }

    public func body(content: Content) -> some View {
        content
            .alert(
                "Delete \"\(pendingSummary?.spaceName ?? "Space")\"?",
                isPresented: Binding(
                    get: { pendingSummary != nil },
                    set: { presented in
                        if !presented {
                            pendingSummary = nil
                        }
                    }
                )
            ) {
                Button("Cancel", role: .cancel) {
                    pendingSummary = nil
                }
                Button("Delete Space", role: .destructive) {
                    guard let summary = pendingSummary else { return }
                    pendingSummary = nil
                    isDeleting = true
                    Task { @MainActor in
                        let result = await engine.deleteSpaceConfirmed(id: summary.spaceID)
                        isDeleting = false
                        lastResult = result
                    }
                }
            } message: {
                Text(pendingSummary?.confirmationMessage ?? "")
            }
    }
}

public extension View {
    @MainActor
    func spaceDeletionConfirmationAlert(
        engine: BrowserEngine,
        pendingSummary: Binding<SpaceDeletionSummary?>,
        isDeleting: Binding<Bool>,
        lastResult: Binding<SpaceDeletionResult?>
    ) -> some View {
        modifier(
            SpaceDeletionAlertModifier(
                engine: engine,
                pendingSummary: pendingSummary,
                isDeleting: isDeleting,
                lastResult: lastResult
            )
        )
    }
}

// MARK: - Reusable Space Management List & Inline Create/Rename Content

@MainActor
public struct SpaceManagementContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let compactEmbedded: Bool
    public let onDidSwitchSpace: (() -> Void)?

    @State private var hoveredSpaceID: UUID?
    @State private var editingSpaceID: UUID?
    @State private var editNameDraft: String = ""
    @State private var editColorPreset: SpaceColorPreset = SpaceColorPreset.allPresets[0]

    @State private var newSpaceName: String = ""
    @State private var newSpaceColor: SpaceColorPreset = SpaceColorPreset.allPresets[0]

    @State private var pendingDeletionSummary: SpaceDeletionSummary?
    @State private var isLoadingDeletionSummary = false
    @State private var isDeletingSpace = false
    @State private var lastDeletionResult: SpaceDeletionResult?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        compactEmbedded: Bool = false,
        onDidSwitchSpace: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.compactEmbedded = compactEmbedded
        self.onDidSwitchSpace = onDidSwitchSpace
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }
    private var accentForeground: Color { palette.accentForeground(isDark: isDark) }

    public var body: some View {
        VStack(alignment: .leading, spacing: compactEmbedded ? 10 : 12) {
            // Existing Spaces list
            VStack(spacing: 4) {
                ForEach(engine.spaces) { space in
                    if editingSpaceID == space.id {
                        inlineRenameRow(for: space)
                    } else {
                        spaceRow(for: space)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(SpacesAccessibilityID.list)

            if let result = lastDeletionResult, let message = deletionFeedbackMessage(for: result) {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(
                        result.succeeded
                            ? Color(hex: isDark ? "#FB923C" : "#D97706")
                            : Color(hex: isDark ? "#F87171" : "#DC2626")
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(SpacesAccessibilityID.deletionNotice)
            }

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)

            createSpaceSection
        }
        .spaceDeletionConfirmationAlert(
            engine: engine,
            pendingSummary: $pendingDeletionSummary,
            isDeleting: $isDeletingSpace,
            lastResult: $lastDeletionResult
        )
    }

    // MARK: - Space Row

    private func spaceRow(for space: BrowserSpace) -> some View {
        let isActive = space.id == engine.activeSpaceID && !engine.activeTab.isPrivate
        let isHovered = hoveredSpaceID == space.id
        let tabCount = engine.tabStore.tabs(inSpace: space.id).count

        return HStack(spacing: 8) {
            Button {
                engine.selectSpace(id: space.id)
                onDidSwitchSpace?()
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(space.dotColor(isDark: isDark))
                        .frame(width: 9, height: 9)

                    Text(space.name)
                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive || isHovered ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(SpaceManagementHelpers.tabCountLabel(for: tabCount))
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(theme.textMuted)

                    Spacer(minLength: 4)

                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accentColor)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(space.name) Space, \(SpaceManagementHelpers.tabCountLabel(for: tabCount))")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])
            .accessibilityIdentifier("sequoia.spaces.row.\(space.id.uuidString)")

            HStack(spacing: 2) {
                Button {
                    beginEditing(space)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isHovered ? theme.controlFill.color : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Rename or recolor \(space.name)")
                .accessibilityLabel("Rename \(space.name)")
                .accessibilityIdentifier("sequoia.spaces.rename.\(space.id.uuidString)")

                Button {
                    requestDeleteConfirmation(for: space)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(
                            engine.canDeleteSpace
                                ? Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isHovered ? 0.95 : 0.72)
                                : theme.textMuted
                        )
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isHovered && engine.canDeleteSpace ? theme.controlFill.color : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!engine.canDeleteSpace || isLoadingDeletionSummary || isDeletingSpace)
                .opacity(engine.canDeleteSpace ? 1.0 : 0.32)
                .help(
                    engine.canDeleteSpace
                        ? "Delete \(space.name) Space…"
                        : SpaceManagementHelpers.deleteDisabledTooltip
                )
                .accessibilityLabel("Delete \(space.name)")
                .accessibilityIdentifier("sequoia.spaces.delete.\(space.id.uuidString)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            radius.innerShape.fill(
                isActive
                    ? accentSoft
                    : (isHovered ? theme.controlFill.color : Color.clear)
            )
        )
        .overlay(
            radius.innerShape.strokeBorder(
                isActive ? theme.controlActiveBorder.color : Color.clear,
                lineWidth: 1
            )
        )
        .onHover { hovering in
            hoveredSpaceID = hovering ? space.id : nil
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isActive)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
    }

    // MARK: - Inline Rename & Color Picker Row

    private func inlineRenameRow(for space: BrowserSpace) -> some View {
        let canSave = SpaceManagementHelpers.canSubmitSpaceName(editNameDraft)

        return VStack(alignment: .leading, spacing: 8) {
            TextField("Space name", text: $editNameDraft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .onSubmit {
                    commitRename(for: space.id)
                }
                .accessibilityLabel("Rename Space")
                .accessibilityIdentifier(SpacesAccessibilityID.editNameField)

            colorPresetPicker(
                selected: $editColorPreset,
                accessibilityPrefix: "sequoia.spaces.edit.color"
            )

            HStack(spacing: 6) {
                Spacer(minLength: 0)

                Button("Cancel") {
                    editingSpaceID = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(radius.innerShape.fill(theme.controlFill.color))
                .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                .accessibilityIdentifier(SpacesAccessibilityID.editCancel)

                Button("Save") {
                    commitRename(for: space.id)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accentForeground)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(radius.innerShape.fill(accentColor))
                .disabled(!canSave)
                .opacity(canSave ? 1.0 : 0.45)
                .accessibilityIdentifier(SpacesAccessibilityID.editSave)
            }
        }
        .padding(9)
        .background(radius.innerShape.fill(theme.cardFill.color))
        .overlay(radius.innerShape.strokeBorder(theme.controlActiveBorder.color, lineWidth: 1))
    }

    // MARK: - Inline Create Space Form

    private var createSpaceSection: some View {
        let canCreate = SpaceManagementHelpers.canSubmitSpaceName(newSpaceName)

        return VStack(alignment: .leading, spacing: 8) {
            Text("New Space")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.textSecondary)

            HStack(spacing: 6) {
                TextField("Space name", text: $newSpaceName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .onSubmit {
                        submitCreateSpace()
                    }
                    .accessibilityLabel("New Space name")
                    .accessibilityIdentifier(SpacesAccessibilityID.createNameField)

                Button {
                    submitCreateSpace()
                } label: {
                    Text("Create")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accentForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(radius.innerShape.fill(accentColor))
                        .contentShape(radius.innerShape)
                }
                .buttonStyle(.plain)
                .disabled(!canCreate)
                .opacity(canCreate ? 1.0 : 0.45)
                .accessibilityLabel("Create Space")
                .accessibilityIdentifier(SpacesAccessibilityID.createSubmit)
            }

            colorPresetPicker(
                selected: $newSpaceColor,
                accessibilityPrefix: "sequoia.spaces.color"
            )
        }
    }

    private func colorPresetPicker(
        selected: Binding<SpaceColorPreset>,
        accessibilityPrefix: String
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(SpaceColorPreset.allPresets) { preset in
                let isSelected = selected.wrappedValue.id == preset.id
                Button {
                    selected.wrappedValue = preset
                } label: {
                    ZStack {
                        Circle()
                            .fill(SpaceManagementHelpers.presetColor(preset, isDark: isDark))
                            .frame(width: 14, height: 14)

                        if isSelected {
                            Circle()
                                .strokeBorder(theme.textPrimary, lineWidth: 1.5)
                                .frame(width: 20, height: 20)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(preset.name)
                .accessibilityLabel("\(preset.name) color")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("\(accessibilityPrefix).\(preset.id)")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Actions

    private func beginEditing(_ space: BrowserSpace) {
        editingSpaceID = space.id
        editNameDraft = space.name
        editColorPreset = SpaceManagementHelpers.matchingColorPreset(for: space)
    }

    private func commitRename(for spaceID: UUID) {
        let trimmed = SpaceManagementHelpers.normalizedSpaceName(editNameDraft)
        guard !trimmed.isEmpty else { return }
        if engine.renameSpace(id: spaceID, newName: trimmed, colorPreset: editColorPreset) {
            editingSpaceID = nil
        }
    }

    private func submitCreateSpace() {
        let trimmed = SpaceManagementHelpers.normalizedSpaceName(newSpaceName)
        guard !trimmed.isEmpty else { return }
        if engine.createSpace(name: trimmed, colorPreset: newSpaceColor, activate: true) != nil {
            newSpaceName = ""
            if let currentIndex = SpaceColorPreset.allPresets.firstIndex(where: { $0.id == newSpaceColor.id }) {
                let nextIndex = (currentIndex + 1) % SpaceColorPreset.allPresets.count
                newSpaceColor = SpaceColorPreset.allPresets[nextIndex]
            }
        }
    }

    private func requestDeleteConfirmation(for space: BrowserSpace) {
        guard engine.canDeleteSpace, !isLoadingDeletionSummary, !isDeletingSpace else { return }
        lastDeletionResult = nil
        isLoadingDeletionSummary = true
        Task { @MainActor in
            let summary = await engine.deletionSummary(forSpace: space.id)
            isLoadingDeletionSummary = false
            pendingDeletionSummary = summary
        }
    }

    private func deletionFeedbackMessage(for result: SpaceDeletionResult) -> String? {
        if let warning = result.warningMessage, !warning.isEmpty {
            return warning
        }
        if !result.succeeded {
            return "Could not delete \"\(result.spaceName)\"."
        }
        return nil
    }
}

// MARK: - Native Frosted Space Management Popover (~300pt)

@MainActor
public struct SpaceManagementPopoverView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    public let onDismiss: (() -> Void)?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        onDismiss: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.onDismiss = onDismiss
    }

    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spaces")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("\(engine.spaces.count) isolated \(engine.spaces.count == 1 ? "Space" : "Spaces")")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textSecondary)
                }

                Spacer(minLength: 0)
            }

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)

            SpaceManagementContentView(
                engine: engine,
                isDark: isDark,
                compactEmbedded: false,
                onDidSwitchSpace: onDismiss
            )
        }
        .padding(14)
        .frame(width: 300)
        .background(
            Group {
                if reduceTransparency {
                    theme.windowBackground
                } else {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        theme.dialogSurface.color
                    }
                }
            }
        )
        .preferredColorScheme(isDark ? .dark : .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Manage Spaces")
        .accessibilityIdentifier(SpacesAccessibilityID.popover)
    }
}

// MARK: - Compact Space Trigger Pill (for Compact Top / Classic Top / Collapsed Sidebar)

@MainActor
public struct SpaceManagementTriggerButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let showSpaceDotOnly: Bool
    public let arrowEdge: Edge

    @State private var isPopoverPresented = false
    @State private var isHovered = false

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        showSpaceDotOnly: Bool = false,
        arrowEdge: Edge = .bottom
    ) {
        self.engine = engine
        self.isDark = isDark
        self.showSpaceDotOnly = showSpaceDotOnly
        self.arrowEdge = arrowEdge
    }

    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }

    public var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            Group {
                if showSpaceDotOnly {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(engine.activeSpace.dotColor(isDark: isDark))
                            .frame(width: 8, height: 8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(theme.textMuted)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isHovered || isPopoverPresented ? theme.textPrimary : theme.textMuted)
                        .frame(width: 18, height: 18)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovered || isPopoverPresented ? theme.controlHoverFill.color : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .help("Manage Spaces (\(engine.activeSpace.name))")
        .accessibilityLabel("Manage Spaces, active Space \(engine.activeSpace.name)")
        .accessibilityIdentifier(SpacesAccessibilityID.trigger)
        .popover(isPresented: $isPopoverPresented, arrowEdge: arrowEdge) {
            SpaceManagementPopoverView(
                engine: engine,
                isDark: isDark,
                onDismiss: { isPopoverPresented = false }
            )
        }
    }
}
