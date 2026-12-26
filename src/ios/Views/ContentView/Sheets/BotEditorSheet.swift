//
//  BotEditorSheet.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//

import SwiftUI
import UIKit

private enum BotFeatureDestination: String, Identifiable {
    case routines
    case approvals
    case aboutMe
    case findings
    case proactivity

    var id: String { rawValue }
}

enum BotEditorAppearanceDefaults {
    static func shape(for bot: BotProfile?) -> BotAvatarShape {
        guard let bot else { return .nephele }
        return bot.flatShape.olympusShape ?? bot.flatShape
    }

    static func color(for bot: BotProfile?) -> String {
        bot?.flatColor ?? shape(for: bot).avatarHex
    }

    static func colorFollowsShape(for bot: BotProfile?) -> Bool {
        bot?.flatColor == nil
    }

    static func savedColor(current: String?, draft: String, edited: Bool) -> String? {
        edited ? draft : current
    }

    static func normalizedHex(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.count == 6,
              digits.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
              }) else { return nil }
        return "#" + digits.uppercased()
    }

    static func hex(_ color: Color) -> String? {
        let uiColor = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        // UIColor can return extended sRGB values for a Display P3 swatch.
        func byte(_ channel: CGFloat) -> Int { Int((min(1, max(0, channel)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

struct BotEditorSheet: View {
    let existingBot: BotProfile?
    let onSaved: (BotProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var providerStore = ProviderConfigStore.shared
    @ObservedObject private var mcpStore = MCPStore.shared
    @ObservedObject private var skillStore = SkillStore.shared

    @State private var name: String
    @State private var isPrivate: Bool
    @State private var style: String
    @State private var soulBody: String
    @State private var soulLang: String
    @State private var flatShape: BotAvatarShape
    @State private var flatColor: String
    @State private var partialHex: String?
    @State private var colorEdited = false
    @State private var colorFollowsShape: Bool
    @State private var avatarShapeEdited = false
    @State private var avatarPreviewActivity: BloubActivity = .idle
    @State private var avatarPreviewReplay = 0
    @State private var modelEntryId: String?
    @State private var creationError: String?
    @State private var thinkingLevel: ThinkingLevel?
    @State private var shellEnabled: Bool
    @State private var browserEnabled: Bool
    @State private var memoryEnabled: Bool
    @State private var subAgentsEnabled: Bool
    @State private var inheritAllMCPServers: Bool
    @State private var selectedMCPIds: Set<String>
    @State private var inheritAllSkills: Bool
    @State private var selectedSkillIds: Set<String>
    @State private var approvalMode: BotApprovalMode
    @State private var autoApproveRules: BotAutoApproveRules
    @State private var alwaysAllow: [String]
    @State private var newAlwaysAllowEntry: String
    @State private var alwaysAllowError: String?
    @State private var didLoadSoul = false
    @State private var isSaving = false
    @State private var presentedFeature: BotFeatureDestination?

    init(existingBot: BotProfile?, initialIsPrivate: Bool = false, onSaved: @escaping (BotProfile) -> Void) {
        self.existingBot = existingBot
        self.onSaved = onSaved

        let policy = existingBot?.toolPolicy ?? .default
        let allowedMCP = policy.allowedMCPServerIds
        let allowedSkills = policy.allowedSkillIds

        _name = State(initialValue: existingBot?.name ?? "")
        _isPrivate = State(initialValue: existingBot?.isPrivate ?? (!BotStore.shared.bots.isEmpty && initialIsPrivate))
        _style = State(initialValue: "")
        _soulBody = State(initialValue: "")
        _soulLang = State(initialValue: "auto")
        _flatShape = State(initialValue: BotEditorAppearanceDefaults.shape(for: existingBot))
        _flatColor = State(initialValue: BotEditorAppearanceDefaults.color(for: existingBot))
        _colorFollowsShape = State(initialValue: BotEditorAppearanceDefaults.colorFollowsShape(for: existingBot))
        let modelReference = existingBot?.modelIdOverride
        let currentModel = modelReference.flatMap { id in
            try? ProviderConfigStore.shared.chatModel(sessionId: nil, botModelId: id).get()
        }
        _modelEntryId = State(initialValue: currentModel?.id ?? modelReference)
        _thinkingLevel = State(initialValue: existingBot?.thinkingLevelOverride)
        _shellEnabled = State(initialValue: policy.shellEnabled)
        _browserEnabled = State(initialValue: policy.browserEnabled)
        _memoryEnabled = State(initialValue: policy.memoryEnabled)
        _subAgentsEnabled = State(initialValue: policy.subAgentsEnabled)
        _inheritAllMCPServers = State(initialValue: allowedMCP == nil)
        _selectedMCPIds = State(initialValue: Set(allowedMCP ?? []))
        _inheritAllSkills = State(initialValue: allowedSkills == nil)
        _selectedSkillIds = State(initialValue: Set(allowedSkills ?? []))
        _approvalMode = State(initialValue: existingBot?.approvalMode ?? (BotStore.shared.bots.isEmpty ? .ask : .defaultMode))
        _autoApproveRules = State(initialValue: existingBot?.autoApproveRules ?? .default)
        _alwaysAllow = State(initialValue: BotApprovalPolicy.normalizedAlwaysAllowList(existingBot?.alwaysAllow ?? []))
        _newAlwaysAllowEntry = State(initialValue: "")
        _alwaysAllowError = State(initialValue: nil)
    }

    private var isMain: Bool { existingBot?.isMain ?? botStore.bots.isEmpty }

    private var avatarChoices: [BotAvatarShape] {
        guard let existingBot, existingBot.flatShape.olympusShape == nil else {
            return BotAvatarShape.olympusChoices
        }
        return BotAvatarShape.olympusChoices + [existingBot.flatShape]
    }

    private var modelIsValid: Bool {
        BotCreationRules.canSave(isNew: existingBot == nil, selectedID: modelEntryId,
                                 availableIDs: providerStore.chatEntries.map(\.id))
    }

    private var tokenCount: Int { SoulStore.tokenCount(soulBody) }

    private var isOverTokenLimit: Bool { tokenCount > SoulStore.bodyTokenLimit }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isOverTokenLimit
            && partialHex == nil && BotEditorAppearanceDefaults.normalizedHex(flatColor) != nil
            && !isSaving && modelIsValid
            && (existingBot == nil || didLoadSoul)
    }

    var body: some View {
        NavigationStack {
            PsycheSettingsScrollPage {
                identitySection
                avatarSection
                if !isMain {
                    outlinedSection {
                        Toggle("Private Bot", isOn: $isPrivate)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 56)
                    }
                }
                modelSection
                personalitySection
                approvalsSection
                allowedToolsSection
                capabilitiesSection
                if existingBot != nil {
                    featuresSection
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(Text(LocalizedStringKey(existingBot == nil ? "New Bot" : "Edit Bot")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("bot.editor.save")
                }
            }
            .task {
                loadSoulIfNeeded()
            }
            .alert("Couldn’t create Bot", isPresented: Binding(
                get: { creationError != nil }, set: { if !$0 { creationError = nil } }
            )) { Button("OK", role: .cancel) {} } message: {
                Text(verbatim: creationError ?? "")
            }
            .sheet(item: $presentedFeature) { feature in
                featureSheet(feature)
            }
            .onChange(of: inheritAllMCPServers) { inherit in
                guard !inherit, selectedMCPIds.isEmpty else { return }
                selectedMCPIds = Set(mcpStore.servers.filter(\.enabled).map(\.id))
            }
            .onChange(of: inheritAllSkills) { inherit in
                guard !inherit, selectedSkillIds.isEmpty else { return }
                selectedSkillIds = Set(skillStore.skills.filter(\.isEnabled).map(\.id))
            }
        }
    }

    private func outlinedSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .psycheSettingsCapsulePill()
    }

    private var identitySection: some View {
        VStack(spacing: 2) {
            Button { startAvatarPreview(.wink) } label: {
                Color.clear.frame(width: 128, height: 106)
                    .overlay {
                        BloubAvatar(name: name, size: 128, activity: avatarPreviewActivity, live: true,
                                    shape: flatShape, expression: existingBot?.flatExpression ?? .curious,
                                    hex: flatColor, playground: true, replay: avatarPreviewReplay)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Preview avatar animation"))
            .task(id: avatarPreviewReplay) {
                let activity = avatarPreviewActivity
                guard activity == .wink || activity == .burst else { return }
                do {
                    try await Task.sleep(for: .seconds(activity.duration))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                avatarPreviewActivity = .idle
            }
            TextField("Enter Bot name", text: $name)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .submitLabel(.done)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, -12)
    }

    private var avatarSection: some View {
        outlinedSection {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Shape").font(.headline)
                    Spacer()
                    Text(verbatim: flatShape.avatarTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 5), spacing: 5) {
                    ForEach(avatarChoices, id: \.self) { shape in avatarChoice(shape) }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Preview avatar animation")
                            .font(.subheadline.weight(.medium))
                        Text(verbatim: previewTitle(avatarPreviewActivity))
                            .font(.caption)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Menu {
                        ForEach(BloubActivity.allCases, id: \.self) { activity in
                            Button {
                                startAvatarPreview(activity)
                            } label: {
                                if avatarPreviewActivity == activity {
                                    PsycheLabel(previewTitle(activity), icon: .check)
                                } else {
                                    Text(verbatim: previewTitle(activity))
                                }
                            }
                            .accessibilityIdentifier("bot.editor.avatar.preview." + activity.rawValue)
                        }
                    } label: {
                        PsycheLabel("Preview", icon: .playCircle)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 40)
                            .background(PsycheColors.bgSecondary, in: Capsule())
                    }
                    .accessibilityIdentifier("bot.editor.avatar.preview.menu")
                }

                HStack(spacing: 8) {
                    Text("Color").font(.headline)
                    ColorPicker("Choose avatar color", selection: avatarColorBinding, supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 38, height: 38)
                        .accessibilityLabel(Text(verbatim: BotAvatarShape.usesChineseNames
                            ? "自定义头像颜色" : AppLocalized("Choose avatar color")))
                    TextField(flatShape.avatarHex, text: Binding(
                        get: { partialHex ?? flatColor },
                        set: { value in
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let normalized = BotEditorAppearanceDefaults.normalizedHex(trimmed) {
                                setAvatarColor(normalized)
                            } else {
                                // Keep the last complete colour on the portrait while typing.
                                partialHex = trimmed
                            }
                        }))
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: BotAvatarShape.usesChineseNames
                            ? "头像颜色十六进制值" : AppLocalized("Avatar color in RGB hex")))
                    if !colorFollowsShape || partialHex != nil {
                        Button("Reset") { resetAvatarColor() }
                            .font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("bot.editor.avatar.color.reset")
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                    ForEach(BloubStyle.palette, id: \.self) { hex in
                        Button { setAvatarColor(hex) } label: {
                            Circle().fill(Color(uiColor: BloubStyle.color(hex)))
                                .frame(width: 30, height: 30)
                                .padding(4)
                                .overlay {
                                    if flatColor.uppercased() == hex { Circle().strokeBorder(.primary, lineWidth: 2) }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: hex))
                        .accessibilityIdentifier("bot.editor.color." + hex)
                        .accessibilityAddTraits(flatColor.uppercased() == hex ? .isSelected : [])
                    }
                }
            }
            .padding(16)
        }
    }

    private func avatarChoice(_ shape: BotAvatarShape) -> some View {
        let isSelected = flatShape == shape
        let color = isSelected ? flatColor : shape.avatarHex
        return Button { selectAvatar(shape) } label: {
            VStack(spacing: 2) {
                BloubAvatar(name: name, size: 36, live: false, shape: shape,
                            expression: existingBot?.flatExpression ?? .curious, hex: color, playground: true)
                    .frame(height: 37)
                Text(verbatim: shape.avatarTitle)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .foregroundStyle(isSelected ? PsycheColors.textPrimary : PsycheColors.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 2)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(PsycheColors.interactivePrimaryBg.opacity(0.12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(PsycheColors.interactivePrimaryBg.opacity(0.7), lineWidth: 1.5)
                        }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: shape.avatarTitle))
        .accessibilityIdentifier("bot.editor.shape." + shape.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectAvatar(_ shape: BotAvatarShape) {
        guard flatShape != shape else { return }
        flatShape = shape
        avatarShapeEdited = true
        partialHex = nil
        if colorFollowsShape {
            flatColor = shape.avatarHex
            colorEdited = true
        }
        avatarPreviewActivity = .idle
        avatarPreviewReplay &+= 1
    }

    private func setAvatarColor(_ color: String) {
        partialHex = nil
        flatColor = color
        colorEdited = true
        colorFollowsShape = false
    }

    private var avatarColorBinding: Binding<Color> {
        Binding(
            get: { Color(uiColor: BloubStyle.color(flatColor)) },
            set: { color in
                guard let hex = BotEditorAppearanceDefaults.hex(color) else { return }
                setAvatarColor(hex)
            }
        )
    }

    private func resetAvatarColor() {
        partialHex = nil
        flatColor = flatShape.avatarHex
        colorEdited = true
        colorFollowsShape = true
    }

    private func startAvatarPreview(_ activity: BloubActivity) {
        // A replay restarts the clip and its timer without replacing the view.
        avatarPreviewReplay &+= 1
        avatarPreviewActivity = activity
    }

    private func previewTitle(_ activity: BloubActivity) -> String {
        let (key, chineseFallback): (String, String) = switch activity {
        case .idle: ("Idle", "待机")
        case .thinking: ("Thinking", "思考")
        case .wink: ("Reading finished", "朗读结束")
        case .wide: ("Image and audio", "看图与听音")
        case .alert: ("Error", "错误")
        case .notify: ("Waiting for reply", "等待回复")
        case .exclaim: ("Task interrupted", "任务中断")
        case .sleep: ("Scheduled wait", "定时等待")
        case .egg: ("Loading session", "加载会话")
        case .hexagon: ("Read and write files", "读写文件")
        case .play: ("Reply and narration", "回复与朗读")
        case .orbit: ("Calling tools", "调用工具")
        case .burst: ("Reply complete", "回复完成")
        case .comet: ("Delegating task", "委派任务")
        case .swirl: ("Organizing memory", "整理记忆")
        }
        if BotAvatarShape.usesChineseNames { return chineseFallback }
        return AppLocalized(String.LocalizationValue(stringLiteral: key))
    }

    // MARK: - Personality

    private var personalitySection: some View {
        PsycheSettingsNovaSection("Personality") {
            TextField("Reply style (optional)", text: $style)
                .frame(minHeight: 52)
            PsycheSettingsNovaDivider()
            TextEditor(text: $soulBody)
                .font(.body)
                .frame(minHeight: 132)
                .scrollContentBackground(.hidden)
                .accessibilityLabel(Text("Personality"))
            Text(verbatim: AppLocalized("\(tokenCount) / \(SoulStore.bodyTokenLimit) tokens"))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(isOverTokenLimit ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, 14)
            if isOverTokenLimit {
                Text("Over the \(SoulStore.bodyTokenLimit)-token limit. Shorten the personality body before saving.")
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: - Model & Thinking

    private var selectedEntry: ModelEntry? {
        if existingBot == nil { return providerStore.chatEntries.first { $0.id == modelEntryId } }
        return try? providerStore.chatModel(sessionId: nil, botModelId: modelEntryId).get()
    }

    private var thinkingSteps: [ThinkingLevel] {
        selectedEntry?.selectableThinkingLevels ?? []
    }

    /// An unavailable model may recover after unlocking the keychain. Preserve
    /// its stored preference when editing unrelated Bot details.
    private var savedThinkingLevel: ThinkingLevel? {
        guard let entry = selectedEntry, let level = thinkingLevel else { return thinkingLevel }
        return level == .off || entry.selectableThinkingLevels.contains(level) ? level : nil
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            outlinedSection {
                VStack(spacing: 0) {
                    NavigationLink {
                        BotModelChooser(selection: $modelEntryId, allowDefault: existingBot != nil)
                    } label: {
                        HStack(spacing: 10) {
                            Text("Model").fixedSize()
                            Spacer(minLength: 8)
                            if let entry = selectedEntry {
                                BotModelMark(entry: entry)
                                Text(verbatim: entry.model.displayName)
                                    .lineLimit(1).truncationMode(.middle)
                                if existingBot != nil && modelEntryId == nil {
                                    Text("Default").font(.caption).foregroundStyle(.secondary)
                                }
                            } else if modelEntryId != nil {
                                Text("Unavailable").foregroundStyle(.secondary)
                            } else {
                                Text("Select a model").foregroundStyle(.secondary)
                            }
                            PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.compact)
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bot.editor.model")
                    let levels = thinkingSteps
                    if !levels.isEmpty {
                        PsycheSettingsNovaDivider()
                        BotThinkingControl(levels: levels, selection: $thinkingLevel)
                            .padding(.bottom, 14)
                    }
                }
                .padding(.horizontal, 18)
            }
            if !modelIsValid {
                Text("Choose a model before creating this Bot.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .accessibilityIdentifier("bot.editor.model.required")
                if providerStore.chatEntries.isEmpty {
                    NavigationLink { ProviderInstancesView() } label: {
                        PsycheLabel("Add AI Provider", icon: .plus).frame(minHeight: 44)
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
        .onChange(of: modelEntryId) { _ in
            if let current = thinkingLevel, current != .off, !thinkingSteps.contains(current) {
                thinkingLevel = nil
            }
        }
    }

    // MARK: - Capabilities

    private var capabilitiesSection: some View {
        PsycheSettingsNovaSection("Capabilities") {
            Toggle("Shell & Terminal (iSH)", isOn: $shellEnabled).frame(minHeight: 52)
            PsycheSettingsNovaDivider()
            Toggle("Built-in Browser", isOn: $browserEnabled)
                .frame(minHeight: 52)
            PsycheSettingsNovaDivider()
            Toggle("Per-Bot Memory", isOn: $memoryEnabled)
                .frame(minHeight: 52)
            PsycheSettingsNovaDivider()
            Toggle("Sub-Agents", isOn: $subAgentsEnabled)
                .frame(minHeight: 52)

            PsycheSettingsNovaDivider()
            Toggle("Inherit All Enabled MCP Servers", isOn: $inheritAllMCPServers)
                .frame(minHeight: 52)

            if !inheritAllMCPServers {
                if mcpStore.servers.isEmpty {
                    Text("No MCP servers configured").frame(minHeight: 48)
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(mcpStore.servers) { server in
                        PsycheSettingsNovaDivider()
                        Toggle(isOn: mcpBinding(for: server.id)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: server.id)
                                if !server.enabled {
                                    Text("Globally disabled")
                                        .font(.caption)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                            }
                        }
                        .frame(minHeight: 52)
                    }
                }
            }

            PsycheSettingsNovaDivider()
            Toggle("Inherit All Enabled Skills", isOn: $inheritAllSkills)
                .frame(minHeight: 52)

            if !inheritAllSkills {
                if skillStore.skills.isEmpty {
                    Text("No skills installed").frame(minHeight: 48)
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(skillStore.skills) { skill in
                        PsycheSettingsNovaDivider()
                        Toggle(isOn: skillBinding(for: skill.id)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: skill.name)
                                if !skill.description.isEmpty {
                                    Text(verbatim: skill.description)
                                        .font(.caption)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                                if !skill.isEnabled {
                                    Text("Globally disabled")
                                        .font(.caption)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                            }
                        }
                        .frame(minHeight: 52)
                    }
                }
            }
        }
    }

    private func mcpBinding(for serverId: String) -> Binding<Bool> {
        Binding(
            get: { selectedMCPIds.contains(serverId) },
            set: { isOn in
                if isOn {
                    selectedMCPIds.insert(serverId)
                } else {
                    selectedMCPIds.remove(serverId)
                }
            }
        )
    }

    private func skillBinding(for skillId: String) -> Binding<Bool> {
        Binding(
            get: { selectedSkillIds.contains(skillId) },
            set: { isOn in
                if isOn {
                    selectedSkillIds.insert(skillId)
                } else {
                    selectedSkillIds.remove(skillId)
                }
            }
        )
    }

    // MARK: - Approvals

    private var approvalsSection: some View {
        PsycheSettingsNovaSection("Approvals") {
            HStack {
                Text("Approval Mode")
                Spacer()
                Menu {
                    Picker("Approval Mode", selection: $approvalMode) {
                        ForEach(BotApprovalMode.allCases, id: \.self) { mode in
                            Text(verbatim: mode.localizedDisplayName).tag(mode)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: approvalMode.localizedDisplayName)
                        PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minHeight: 48)
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 54)
            if approvalMode != .full {
                PsycheSettingsNovaDivider()
                Toggle("Own-file reads", isOn: $autoApproveRules.ownFileReads)
                    .frame(minHeight: 52)
                if approvalMode != .ask {
                    PsycheSettingsNovaDivider()
                    Toggle("Read-only shell commands", isOn: $autoApproveRules.readOnlyShell)
                        .frame(minHeight: 52)
                    PsycheSettingsNovaDivider()
                    Toggle("Read-only browser actions", isOn: $autoApproveRules.readOnlyBrowser)
                        .frame(minHeight: 52)
                    PsycheSettingsNovaDivider()
                    Toggle("Web search", isOn: $autoApproveRules.webSearch)
                        .frame(minHeight: 52)
                }
            }
            Text(verbatim: approvalMode.localizedDetail)
                .font(.footnote)
                .foregroundStyle(PsycheColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 14)
        }
    }

    private var allowedToolsSection: some View {
        PsycheSettingsNovaSection("Always allowed tools", footer: "Matching tools can write, delete, or send without asking. Use * to match multiple names.") {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(spacing: PsycheSpacing.sm) {
                    TextField("Tool name or pattern", text: $newAlwaysAllowEntry)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    let canAdd = !newAlwaysAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && alwaysAllow.count < BotApprovalPolicy.maxAlwaysAllowEntries
                    Button(action: addAlwaysAllowEntry) {
                        Text("Add")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canAdd ? PsycheColors.interactivePrimaryLabel : PsycheColors.textSecondary)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 34)
                            .background(canAdd ? PsycheColors.interactivePrimaryBg : PsycheColors.textPrimary.opacity(0.08), in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAdd)
                }

                Text(verbatim: "\(alwaysAllow.count) / \(BotApprovalPolicy.maxAlwaysAllowEntries)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(alwaysAllow.count >= BotApprovalPolicy.maxAlwaysAllowEntries ? PsycheColors.statusErrorText : PsycheColors.textSecondary)

                if let alwaysAllowError {
                    Text(verbatim: alwaysAllowError)
                        .font(.caption)
                        .foregroundStyle(PsycheColors.statusErrorText)
                }
            }

            .padding(.vertical, 12)
            ForEach(alwaysAllow, id: \.self) { entry in
                    PsycheSettingsNovaDivider()
                    HStack(spacing: PsycheSpacing.sm) {
                        Text(verbatim: entry)
                        Spacer(minLength: PsycheSpacing.sm)
                        Button(role: .destructive) {
                            removeAlwaysAllowEntry(entry)
                        } label: {
                            PsycheIconView(.minusCircle, size: PsycheIconMetrics.action)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: AppLocalized("Remove \(entry)")))
                    }
            }
        }
    }

    private func addAlwaysAllowEntry() {
        switch BotApprovalPolicy.addAlwaysAllowEntry(newAlwaysAllowEntry, to: alwaysAllow) {
        case .success(let next):
            alwaysAllow = next
            newAlwaysAllowEntry = ""
            alwaysAllowError = nil
        case .failure(let error):
            alwaysAllowError = AppLocalized(String.LocalizationValue(stringLiteral: error.message))
        }
    }

    private func removeAlwaysAllowEntry(_ entry: String) {
        alwaysAllow.removeAll { $0 == entry }
        alwaysAllowError = nil
    }

    // MARK: - Features

    private var featuresSection: some View {
        PsycheSettingsNovaSection("Bot features") {
            featureButton("Routines", "clock.arrow.circlepath", .routines)
            PsycheSettingsNovaDivider()
            featureButton("Approvals", "hand.raised", .approvals)
            PsycheSettingsNovaDivider()
            featureButton("About Me", "person.text.rectangle", .aboutMe)
            PsycheSettingsNovaDivider()
            featureButton("Findings", "list.bullet.rectangle", .findings)
            PsycheSettingsNovaDivider()
            featureButton("Proactivity", "bolt", .proactivity)
        }
    }

    private func featureButton(
        _ title: LocalizedStringKey, _ icon: String, _ feature: BotFeatureDestination
    ) -> some View {
        Button {
            presentedFeature = feature
        } label: {
            HStack(spacing: 12) {
                PsycheIconView(systemName: icon, size: PsycheIconMetrics.action)
                Text(title)
                Spacer()
                PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.compact)
                    .foregroundStyle(PsycheColors.textTertiary)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func featureSheet(_ feature: BotFeatureDestination) -> some View {
        if let bot = existingBot {
            switch feature {
            case .routines:
                BotRoutineListView(botId: bot.id, botName: bot.name)
            case .approvals:
                BotApprovalInboxView(botId: bot.id, botName: bot.name)
            case .aboutMe:
                BotAboutMeView(botName: bot.name, isPrivate: bot.isPrivate)
            case .findings:
                BotFindingsView(botId: bot.id, botName: bot.name)
            case .proactivity:
                BotProactivityView(botId: bot.id, botName: bot.name)
            }
        }
    }

    // MARK: - Load / save

    private func loadSoulIfNeeded() {
        guard !didLoadSoul else { return }
        didLoadSoul = true
        guard let existingBot,
              let soul = SoulStore.load(botId: existingBot.id) else { return }
        style = soul.metadata.style
        soulBody = soul.body
        soulLang = soul.metadata.lang
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let policy = BotToolPolicy(
            shellEnabled: shellEnabled,
            browserEnabled: browserEnabled,
            memoryEnabled: memoryEnabled,
            subAgentsEnabled: subAgentsEnabled,
            allowedMCPServerIds: inheritAllMCPServers ? nil : selectedMCPIds.sorted(),
            allowedSkillIds: inheritAllSkills ? nil : selectedSkillIds.sorted()
        )
        let normalizedAlwaysAllow = BotApprovalPolicy.normalizedAlwaysAllowList(alwaysAllow)

        if let existingBot {
            var metadata = SoulStore.load(botId: existingBot.id)?.metadata ?? .default
            metadata.name = trimmedName
            metadata.style = style
            metadata.lang = soulLang
            let soulFile = SoulFile(metadata: metadata, body: soulBody)

            var updated = botStore.bot(id: existingBot.id) ?? existingBot
            updated.name = trimmedName
            updated.isPrivate = isMain ? existingBot.isPrivate : isPrivate
            if avatarShapeEdited { updated.flatShape = flatShape }
            updated.flatColor = colorFollowsShape && colorEdited
                ? nil
                : BotEditorAppearanceDefaults.savedColor(current: updated.flatColor,
                                                         draft: flatColor, edited: colorEdited)
            updated.modelIdOverride = modelEntryId
            updated.thinkingLevelOverride = savedThinkingLevel
            updated.toolPolicy = policy
            updated.approvalMode = approvalMode
            updated.autoApproveRules = autoApproveRules
            updated.alwaysAllow = normalizedAlwaysAllow

            await botStore.updateBot(updated, soulFile: soulFile)
            var saved = botStore.bot(id: updated.id) ?? updated
            saved.approvalMode = updated.approvalMode
            saved.autoApproveRules = updated.autoApproveRules
            saved.alwaysAllow = updated.alwaysAllow
            onSaved(saved)
        } else {
            guard let created = await botStore.createBot(
                name: trimmedName,
                flatColor: colorFollowsShape ? nil : flatColor,
                isPrivate: isPrivate,
                flatShape: flatShape,
                flatExpression: .curious,
                modelIdOverride: modelEntryId,
                thinkingLevelOverride: savedThinkingLevel,
                toolPolicy: policy,
                approvalMode: approvalMode,
                autoApproveRules: autoApproveRules,
                alwaysAllow: normalizedAlwaysAllow,
                soulStyle: style,
                soulLang: soulLang,
                soulBody: soulBody
            ) else {
                creationError = botStore.lastPersistenceError ?? AppLocalized("Choose a model before creating this Bot.")
                return
            }
            onSaved(created)
        }
        dismiss()
    }
}

// MARK: - Localized display

extension BotApprovalMode {
    var localizedDisplayName: String {
        AppLocalized(String.LocalizationValue(stringLiteral: displayName))
    }

    var localizedDetail: String {
        AppLocalized(String.LocalizationValue(stringLiteral: detail))
    }
}
