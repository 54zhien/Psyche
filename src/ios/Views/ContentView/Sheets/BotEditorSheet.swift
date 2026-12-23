//
//  BotEditorSheet.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Create / edit a first-class Bot. Modeled on the native Settings forms:
//  a NavigationStack + Form with Identity, Personality (SOUL.md), Model &
//  Thinking, Capabilities and Execution Target sections. Saving writes the
//  profile through BotStore and the personality through SoulStore in one
//  update, with the same 2000-token body cap the rest of the app enforces.
//

import SwiftUI

/// Shared creation-form card treatment: pure light/dark surfaces, a crisp
/// outline, and inset separators, matching the app's outlined Settings cards.
struct PsycheBotSetupCard<Content: View>: View {
    let title: LocalizedStringKey?
    private let content: Content

    init(_ title: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            if let title {
                Text(title)
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .accessibilityAddTraits(.isHeader)
            }

            let shape = RoundedRectangle(cornerRadius: PsycheRadius.section, style: .continuous)
            VStack(spacing: 0) {
                content
            }
            .background(shape.fill(PsycheSettingsHairline.cardFill))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct PsycheBotSetupDivider: View {
    var leadingInset: CGFloat = PsycheSpacing.lg

    var body: some View {
        Rectangle()
            .fill(PsycheSettingsHairline.dividerColor)
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}

private enum BotFeatureDestination: String, Identifiable {
    case routines
    case approvals
    case aboutMe
    case findings
    case proactivity

    var id: String { rawValue }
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
    @State private var roleSummary: String
    @State private var isPrivate: Bool
    @State private var style: String
    @State private var soulBody: String
    @State private var soulLang: String
    @State private var modelGroupId: String?
    @State private var thinkingLevel: ThinkingLevel?
    @State private var shellEnabled: Bool
    @State private var browserEnabled: Bool
    @State private var memoryEnabled: Bool
    @State private var subAgentsEnabled: Bool
    @State private var inheritAllMCPServers: Bool
    @State private var selectedMCPIds: Set<String>
    @State private var inheritAllSkills: Bool
    @State private var selectedSkillIds: Set<String>
    @State private var selectedTemplateId: String?
    @State private var approvalMode: BotApprovalMode
    @State private var autoApproveRules: BotAutoApproveRules
    @State private var alwaysAllow: [String]
    @State private var newAlwaysAllowEntry: String
    @State private var alwaysAllowError: String?
    @State private var isPaused: Bool
    @State private var pausedAt: Date?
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
        _roleSummary = State(initialValue: existingBot?.roleSummary ?? "")
        _isPrivate = State(initialValue: existingBot?.isPrivate ?? initialIsPrivate)
        _style = State(initialValue: "")
        _soulBody = State(initialValue: "")
        _soulLang = State(initialValue: "auto")
        _modelGroupId = State(initialValue: existingBot?.modelGroupId)
        _thinkingLevel = State(initialValue: existingBot?.thinkingLevelOverride)
        _shellEnabled = State(initialValue: policy.shellEnabled)
        _browserEnabled = State(initialValue: policy.browserEnabled)
        _memoryEnabled = State(initialValue: policy.memoryEnabled)
        _subAgentsEnabled = State(initialValue: policy.subAgentsEnabled)
        _inheritAllMCPServers = State(initialValue: allowedMCP == nil)
        _selectedMCPIds = State(initialValue: Set(allowedMCP ?? []))
        _inheritAllSkills = State(initialValue: allowedSkills == nil)
        _selectedSkillIds = State(initialValue: Set(allowedSkills ?? []))
        _selectedTemplateId = State(initialValue: nil)
        _approvalMode = State(initialValue: existingBot?.approvalMode ?? .defaultMode)
        _autoApproveRules = State(initialValue: existingBot?.autoApproveRules ?? .default)
        _alwaysAllow = State(initialValue: BotApprovalPolicy.normalizedAlwaysAllowList(existingBot?.alwaysAllow ?? []))
        _newAlwaysAllowEntry = State(initialValue: "")
        _alwaysAllowError = State(initialValue: nil)
        _isPaused = State(initialValue: existingBot?.isPaused ?? false)
        _pausedAt = State(initialValue: existingBot?.pausedAt)
    }

    private var isMain: Bool { existingBot?.isMain == true }

    private var tokenCount: Int { SoulStore.tokenCount(soulBody) }

    private var isOverTokenLimit: Bool { tokenCount > SoulStore.bodyTokenLimit }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isOverTokenLimit
            && !isSaving
            && (existingBot == nil || didLoadSoul)
    }

    var body: some View {
        NavigationStack {
            botForm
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
                }
            }
            .task {
                loadSoulIfNeeded()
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
            .onChange(of: selectedTemplateId) { templateId in
                guard let id = templateId,
                      let template = BotTemplates.template(id: id) else { return }
                applyTemplate(template)
            }
            .onChange(of: isPaused) { paused in
                if paused {
                    if pausedAt == nil {
                        pausedAt = existingBot?.pausedAt ?? Date()
                    }
                } else {
                    pausedAt = nil
                }
            }
        }
    }

    private var botForm: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PsycheSpacing.xxl) {
                if existingBot == nil {
                    createTemplateSection
                }
                identitySection
                personalitySection
                modelSection
                capabilitiesSection
                approvalsSection
                if existingBot != nil {
                    featuresSection
                }
                pauseSection
                executionSection
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, PsycheSpacing.md)
            .padding(.bottom, PsycheSpacing.xxxl)
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Creation layout

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Identity") {
                HStack(spacing: PsycheSpacing.md) {
                    BloubAvatar(name: name, size: 48)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                        TextField("Name", text: $name)
                            .font(PsycheTypography.bodyLarge.weight(.medium))
                            .textInputAutocapitalization(.words)
                            .accessibilityLabel(Text("Name"))
                        TextField("e.g. Coding assistant, Daily planner", text: $roleSummary)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .accessibilityLabel(Text("e.g. Coding assistant, Daily planner"))
                    }
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, PsycheSpacing.mdPlus)

                if !isMain {
                    PsycheBotSetupDivider(leadingInset: PsycheSpacing.lg)
                    createToggleRow("Private Bot", systemImage: "lock", isOn: $isPrivate)
                }
            }

            if !isMain {
                Text("Private Bots get an isolated workspace and memory. They never read the global GLOBAL.md or shared directory, and they will not join group chats in a future release.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.sm)
            }
        }
    }

    private var personalitySection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Personality (SOUL.md)") {
                TextField("Reply style (optional)", text: $style)
                    .font(PsycheTypography.bodyMedium)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .frame(minHeight: PsycheControlHeight.settingsRow)
                    .accessibilityLabel(Text("Reply style (optional)"))

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.lg)

                TextEditor(text: $soulBody)
                    .font(PsycheTypography.bodyMedium)
                    .frame(minHeight: 156)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.vertical, PsycheSpacing.sm)
                    .accessibilityLabel(Text("SOUL.md body"))

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.lg)

                HStack(spacing: PsycheSpacing.sm) {
                    Text("SOUL.md body")
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Text(verbatim: AppLocalized("\(tokenCount) / \(SoulStore.bodyTokenLimit) tokens"))
                        .font(PsycheTypography.labelSmall.monospacedDigit())
                        .foregroundStyle(isOverTokenLimit ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.standard)
            }

            if isOverTokenLimit {
                Text("Over the \(SoulStore.bodyTokenLimit)-token limit. Shorten the personality body before saving.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.horizontal, PsycheSpacing.sm)
            } else {
                Text("Injected as the Bot's system-prompt personality. Leave empty to use the default behavior.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.sm)
            }
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Model & Thinking") {
                HStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: "cpu", size: 18, fallbackWeight: .medium)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: PsycheSpacing.xl)
                        .accessibilityHidden(true)
                    Text("Model Group")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Picker("Model Group", selection: $modelGroupId) {
                        Text("Default").tag(String?.none)
                        ForEach(providerStore.modelGroups) { group in
                            Text(verbatim: group.name).tag(Optional(group.id))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(PsycheColors.textSecondary)
                    .accessibilityLabel(Text("Model Group"))
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)

                HStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(.thinking, size: 18)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: PsycheSpacing.xl)
                        .accessibilityHidden(true)
                    Text("Thinking Level")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Picker("Thinking Level", selection: $thinkingLevel) {
                        Text("Default").tag(ThinkingLevel?.none)
                        ForEach(ThinkingLevel.allCases, id: \.self) { level in
                            Text(verbatim: level.displayName).tag(Optional(level))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(PsycheColors.textSecondary)
                    .accessibilityLabel(Text("Thinking Level"))
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)
            }

            Text("Default follows the app-wide model selection and thinking settings. A group routes requests across its member models.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    private var capabilitiesSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Capabilities") {
                createToggleRow("Shell & Terminal (iSH)", systemImage: "terminal", isOn: $shellEnabled)
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow("Built-in Browser", systemImage: "safari", isOn: $browserEnabled)
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow("Per-Bot Memory", systemImage: "brain", isOn: $memoryEnabled)
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow("Sub-Agents", systemImage: "person.3", isOn: $subAgentsEnabled)
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow("Inherit All Enabled MCP Servers", systemImage: "server.rack", isOn: $inheritAllMCPServers)

                if !inheritAllMCPServers { mcpServerRows }

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow("Inherit All Enabled Skills", systemImage: "wand.and.stars", isOn: $inheritAllSkills)
                if !inheritAllSkills { skillRows }
            }

            Text("A capability switched off is removed from this Bot's tool set for every turn, even if it is enabled globally.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    @ViewBuilder
    private var mcpServerRows: some View {
        if mcpStore.servers.isEmpty {
            Text("No MCP servers configured")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.standard, alignment: .leading)
        } else {
            ForEach(mcpStore.servers) { server in
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow(
                    systemImage: "server.rack",
                    isOn: mcpBinding(for: server.id)
                ) {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text(verbatim: server.id)
                            .font(PsycheTypography.bodyMedium)
                        if !server.enabled {
                            Text("Globally disabled")
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var skillRows: some View {
        if skillStore.skills.isEmpty {
            PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
            Text("No skills installed")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.standard, alignment: .leading)
        } else {
            ForEach(skillStore.skills) { skill in
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                createToggleRow(
                    systemImage: "wand.and.stars",
                    isOn: skillBinding(for: skill.id)
                ) {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text(verbatim: skill.name)
                            .font(PsycheTypography.bodyMedium)
                        if !skill.description.isEmpty {
                            Text(verbatim: skill.description)
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                        if !skill.isEnabled {
                            Text("Globally disabled")
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                    }
                }
            }
        }
    }

    private var approvalsSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Approvals") {
                HStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: "hand.raised", size: 18, fallbackWeight: .medium)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: PsycheSpacing.xl)
                        .accessibilityHidden(true)
                    Text("Approval Mode")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Picker("Approval Mode", selection: $approvalMode) {
                        ForEach(BotApprovalMode.allCases, id: \.self) { mode in
                            Text(verbatim: mode.localizedDisplayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(PsycheColors.textSecondary)
                    .accessibilityLabel(Text("Approval Mode"))
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)

                if approvalMode != .full {
                    PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                    createToggleRow("Own-file reads", systemImage: "doc.text", isOn: $autoApproveRules.ownFileReads)
                    if approvalMode != .ask {
                        PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                        createToggleRow("Read-only shell commands", systemImage: "terminal", isOn: $autoApproveRules.readOnlyShell)
                        PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                        createToggleRow("Read-only browser actions", systemImage: "safari", isOn: $autoApproveRules.readOnlyBrowser)
                        PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                        createToggleRow("Web search", systemImage: "magnifyingglass", isOn: $autoApproveRules.webSearch)
                    }
                }

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                HStack(spacing: PsycheSpacing.sm) {
                    TextField("Tool name or pattern", text: $newAlwaysAllowEntry)
                        .font(PsycheTypography.bodyMedium)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(Text("Tool name or pattern"))
                    Button("Add") { addAlwaysAllowEntry() }
                        .font(PsycheTypography.labelMedium.weight(.semibold))
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, PsycheSpacing.md)
                        .frame(minHeight: PsycheControlHeight.standard)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule(style: .continuous))
                        .buttonStyle(PsychePressableButtonStyle())
                        .disabled(newAlwaysAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, PsycheSpacing.sm)

                PsycheBotSetupDivider(leadingInset: PsycheSpacing.lg)
                VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                    HStack {
                        Text(verbatim: "\(alwaysAllow.count) / \(BotApprovalPolicy.maxAlwaysAllowEntries)")
                            .font(PsycheTypography.labelSmall.monospacedDigit())
                            .foregroundStyle(alwaysAllow.count >= BotApprovalPolicy.maxAlwaysAllowEntries ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                        Spacer()
                    }
                    if let alwaysAllowError {
                        Text(verbatim: alwaysAllowError)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                    }
                    if alwaysAllow.isEmpty {
                        Text("No always-allowed tools")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    } else {
                        ForEach(alwaysAllow, id: \.self) { entry in
                            HStack(spacing: PsycheSpacing.sm) {
                                Text(verbatim: entry)
                                    .font(PsycheTypography.bodyMedium)
                                    .lineLimit(1)
                                Spacer(minLength: PsycheSpacing.sm)
                                Button(role: .destructive) {
                                    removeAlwaysAllowEntry(entry)
                                } label: {
                                    PsycheIconView(systemName: "minus.circle", size: 19)
                                        .foregroundStyle(PsycheColors.statusErrorText)
                                        .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(PsychePressableButtonStyle())
                                .accessibilityLabel(Text(verbatim: AppLocalized("Remove \(entry)")))
                            }
                        }
                    }
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, PsycheSpacing.smPlus)
            }

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: approvalMode.localizedDetail)
                Text("Always allow matches tool names or patterns (for example mcp__*__read_*). Up to 200 entries, normalized to lowercase. Entries can approve writes, destructive actions, or sends, but never a question to a person.")
            }
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    private var pauseSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Paused") {
                createToggleRow("Pause this Bot", systemImage: "pause", isOn: $isPaused)
            }
            Text(isPaused
                 ? "This Bot is paused: new messages, routines, and handoffs are held or skipped until you resume it. Existing conversations, memory, settings, and routines are kept."
                 : "Pausing keeps conversations, memory, settings, and routines, and stops new work immediately. Turn this off to resume.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(isPaused ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    private var executionSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Execution Target") {
                HStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: "iphone", size: 18, fallbackWeight: .medium)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: PsycheSpacing.xl)
                        .accessibilityHidden(true)
                    Text("Runs on")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Text(verbatim: AppLocalized("This iPhone (Local iSH + Native)"))
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: PsycheControlHeight.settingsRow)
            }
            Text("Remote Windows/macOS host arrives in Phase 3.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    private func createToggleRow(_ title: LocalizedStringKey, systemImage: String, isOn: Binding<Bool>) -> some View {
        createToggleRow(systemImage: systemImage, isOn: isOn) { Text(title) }
    }

    private func createToggleRow<Label: View>(
        systemImage: String,
        isOn: Binding<Bool>,
        @ViewBuilder label: () -> Label
    ) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheIconView(systemName: systemImage, size: 18, fallbackWeight: .medium)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheSpacing.xl)
                .accessibilityHidden(true)
            Toggle(isOn: isOn, label: label)
                .font(PsycheTypography.bodyMedium)
                .tint(PsycheColors.connectionReady)
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .frame(minHeight: PsycheControlHeight.settingsRow)
    }

    // MARK: - Template

    private var selectedTemplate: BotTemplate? {
        guard let selectedTemplateId else { return nil }
        return BotTemplates.template(id: selectedTemplateId)
    }

    private var createTemplateSection: some View {
        PsycheBotSetupCard("Template") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.sm) {
                    templateChoice(id: nil, title: AppLocalized("Blank"), summary: nil, category: nil)
                    ForEach(BotTemplates.all) { template in
                        templateChoice(
                            id: template.id,
                            title: template.localizedName,
                            summary: template.localizedSummary,
                            category: template.localizedCategory
                        )
                    }
                }
                .padding(PsycheSpacing.md)
            }

            PsycheBotSetupDivider(leadingInset: 0)
                .padding(.horizontal, PsycheSpacing.md)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                if let template = selectedTemplate {
                    Text(verbatim: template.localizedSummary)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(verbatim: template.localizedNeeds)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    Text("Choose a template to fill in the name, role and personality. You can edit every field afterwards.")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.smPlus)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func templateChoice(
        id: String?,
        title: String,
        summary: String?,
        category: String?
    ) -> some View {
        let isSelected = selectedTemplateId == id
        return Button {
            selectedTemplateId = id
        } label: {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(alignment: .top) {
                    PsycheIconView(systemName: id == nil ? "square.dashed" : "sparkles", size: 16, fallbackWeight: .medium)
                        .foregroundStyle(PsycheColors.iconSecondary)
                    Spacer(minLength: PsycheSpacing.xs)
                    PsycheIconView(isSelected ? .checkCircleFilled : .circle, size: 16)
                        .foregroundStyle(isSelected ? PsycheColors.textPrimary : PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: title)
                        .font(PsycheTypography.bodyMedium.weight(.medium))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    if let category {
                        Text(verbatim: category)
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(1)
                    } else if let summary {
                        Text(verbatim: summary)
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(PsycheSpacing.md)
            .frame(width: 178, height: 104, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                    .fill(isSelected ? PsycheColors.bgUserBubble : PsycheSettingsHairline.cardFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                    .strokeBorder(isSelected ? PsycheColors.borderHeavy : PsycheSettingsHairline.strokeColor,
                                  lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func applyTemplate(_ template: BotTemplate) {
        name = template.localizedName
        roleSummary = template.localizedSummary
        soulBody = Self.bodyFittingTokenLimit(template.instructions)
    }

    /// Truncates a template's prompt on a word boundary so the SOUL.md body stays within the token cap.
    private static func bodyFittingTokenLimit(_ body: String) -> String {
        guard SoulStore.tokenCount(body) > SoulStore.bodyTokenLimit else { return body }
        let words = body.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        var low = 0
        var high = words.count
        var best = ""
        while low <= high {
            let mid = (low + high) / 2
            let candidate = words.prefix(mid).joined(separator: " ")
            if SoulStore.tokenCount(candidate) <= SoulStore.bodyTokenLimit {
                best = candidate
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best
    }

    // MARK: - Capability bindings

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
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheBotSetupCard("Features") {
                featureButton(
                    title: "Routines",
                    subtitle: "Scheduled tasks this Bot runs on its own.",
                    systemName: "clock.arrow.circlepath",
                    feature: .routines
                )
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                featureButton(
                    title: "Approvals",
                    subtitle: "Tool calls waiting for your Allow or Deny.",
                    systemName: "hand.raised",
                    feature: .approvals
                )
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                featureButton(
                    title: "About Me",
                    subtitle: "The profile your Bots read about you.",
                    systemName: "person.text.rectangle",
                    feature: .aboutMe
                )
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                featureButton(
                    title: "Findings",
                    subtitle: "Things this Bot flagged for your attention.",
                    systemName: "list.bullet.rectangle",
                    feature: .findings
                )
                PsycheBotSetupDivider(leadingInset: PsycheSpacing.xxxl)
                featureButton(
                    title: "Proactivity",
                    subtitle: "Recent proactive runs and open items.",
                    systemName: "bolt",
                    feature: .proactivity
                )
            }

            Text("Manage the scheduled work, approvals, and reports for this Bot.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .padding(.horizontal, PsycheSpacing.sm)
        }
    }

    private func featureButton(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        systemName: String,
        feature: BotFeatureDestination
    ) -> some View {
        Button {
            presentedFeature = feature
        } label: {
            HStack(spacing: PsycheSpacing.smPlus) {
                PsycheIconView(systemName: systemName, size: 16, fallbackWeight: .medium)
                    .foregroundStyle(PsycheColors.iconAccent)
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(title)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PsycheColors.textTertiary)
            }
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

            var updated = existingBot
            updated.name = trimmedName
            updated.roleSummary = roleSummary
            updated.isPrivate = isMain ? existingBot.isPrivate : isPrivate
            updated.modelGroupId = modelGroupId
            updated.thinkingLevelOverride = thinkingLevel
            updated.toolPolicy = policy
            updated.approvalMode = approvalMode
            updated.autoApproveRules = autoApproveRules
            updated.alwaysAllow = normalizedAlwaysAllow
            updated.pausedAt = isPaused ? (pausedAt ?? existingBot.pausedAt ?? Date()) : nil

            await botStore.updateBot(updated, soulFile: soulFile)
            var saved = botStore.bot(id: updated.id) ?? updated
            saved.approvalMode = updated.approvalMode
            saved.autoApproveRules = updated.autoApproveRules
            saved.alwaysAllow = updated.alwaysAllow
            saved.pausedAt = updated.pausedAt
            onSaved(saved)
        } else {
            var created = await botStore.createBot(
                name: trimmedName,
                roleSummary: roleSummary,
                isPrivate: isPrivate,
                modelGroupId: modelGroupId,
                thinkingLevelOverride: thinkingLevel,
                toolPolicy: policy,
                soulStyle: style,
                soulLang: soulLang,
                soulBody: soulBody
            )
            let desiredPausedAt = isPaused ? (pausedAt ?? Date()) : nil
            let needsProfileUpdate = created.approvalMode != approvalMode
                || created.autoApproveRules != autoApproveRules
                || created.alwaysAllow != normalizedAlwaysAllow
                || created.pausedAt != desiredPausedAt
            if needsProfileUpdate {
                created.approvalMode = approvalMode
                created.autoApproveRules = autoApproveRules
                created.alwaysAllow = normalizedAlwaysAllow
                created.pausedAt = desiredPausedAt
                await botStore.updateBot(created)
                let reloaded = botStore.bot(id: created.id) ?? created
                created = reloaded
                created.approvalMode = approvalMode
                created.autoApproveRules = autoApproveRules
                created.alwaysAllow = normalizedAlwaysAllow
                created.pausedAt = desiredPausedAt
            }
            onSaved(created)
        }
        dismiss()
    }
}

// MARK: - Localized display

// BotTemplates and BotModels stay Foundation-only so their standalone
// typechecks keep passing; localized display values live at the UI layer.
extension BotTemplate {
    var localizedName: String {
        AppLocalized(String.LocalizationValue(stringLiteral: name))
    }

    var localizedSummary: String {
        AppLocalized(String.LocalizationValue(stringLiteral: summary))
    }

    var localizedDescription: String {
        AppLocalized(String.LocalizationValue(stringLiteral: description))
    }

    var localizedCategory: String {
        AppLocalized(String.LocalizationValue(stringLiteral: category))
    }

    var localizedNeeds: String {
        AppLocalized(String.LocalizationValue(stringLiteral: needs))
    }

    var localizedExamples: [String] {
        examples.map { AppLocalized(String.LocalizationValue(stringLiteral: $0)) }
    }
}

extension BotTemplateSkill {
    var localizedTitle: String {
        AppLocalized(String.LocalizationValue(stringLiteral: title))
    }

    var localizedSummary: String {
        AppLocalized(String.LocalizationValue(stringLiteral: summary))
    }
}

extension BotApprovalMode {
    var localizedDisplayName: String {
        AppLocalized(String.LocalizationValue(stringLiteral: displayName))
    }

    var localizedDetail: String {
        AppLocalized(String.LocalizationValue(stringLiteral: detail))
    }
}
