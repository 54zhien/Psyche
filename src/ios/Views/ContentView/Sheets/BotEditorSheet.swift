//
//  BotEditorSheet.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//

import SwiftUI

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
    @State private var isPrivate: Bool
    @State private var style: String
    @State private var soulBody: String
    @State private var soulLang: String
    @State private var avatarShape: BotAvatarShape
    @State private var accentHex: String
    @State private var modelEntryId: String?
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
        _isPrivate = State(initialValue: existingBot?.isPrivate ?? initialIsPrivate)
        _style = State(initialValue: "")
        _soulBody = State(initialValue: "")
        _soulLang = State(initialValue: "auto")
        _avatarShape = State(initialValue: existingBot?.avatarShape ?? .robot)
        _accentHex = State(initialValue: existingBot?.accentHex ?? existingBot.map { BotAvatarView.defaultHex(for: $0.name) } ?? "#2563EB")
        let modelReference = existingBot?.modelIdOverride
        let currentModel = modelReference.flatMap { id in
            ProviderConfigStore.shared.entry(for: id) ??
            ProviderConfigStore.shared.chatEntries.first { $0.model.id == id }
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
        _approvalMode = State(initialValue: existingBot?.approvalMode ?? .defaultMode)
        _autoApproveRules = State(initialValue: existingBot?.autoApproveRules ?? .default)
        _alwaysAllow = State(initialValue: BotApprovalPolicy.normalizedAlwaysAllowList(existingBot?.alwaysAllow ?? []))
        _newAlwaysAllowEntry = State(initialValue: "")
        _alwaysAllowError = State(initialValue: nil)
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
            Form {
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
        }
    }

    private func outlinedSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Section {
            VStack(spacing: 0) { content() }
                .psycheSettingsCapsulePill()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    private var identitySection: some View {
        Section {
            VStack(spacing: 14) {
                BotAvatarView(name: name, size: 104, shape: avatarShape, accentHex: accentHex)
                    .accessibilityHidden(true)
                TextField("Enter Bot name", text: $name)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .submitLabel(.done)
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var avatarSection: some View {
        outlinedSection {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(BotAvatarView.paletteHex.indices, id: \.self) { index in
                            let hex = BotAvatarView.paletteHex[index]
                            let selected = accentHex.uppercased() == hex
                            Button { accentHex = hex } label: {
                                Circle()
                                    .fill(BotAvatarView.color(hex: hex))
                                    .frame(width: 32, height: 32)
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(.white)
                                        }
                                    }
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(hex)
                            .accessibilityLabel(Text(BotAvatarView.colorNames[index]))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .onAppear { proxy.scrollTo(accentHex.uppercased(), anchor: .center) }
            }
            .padding(.vertical, 10)
            PsycheSettingsNovaDivider().padding(.horizontal, 18)
            HStack(spacing: 0) {
                ForEach(BotAvatarShape.allCases, id: \.self) { shape in
                    let selected = shape == avatarShape
                    Button { avatarShape = shape } label: {
                        BotAvatarView(name: name, size: 34, shape: shape, accentHex: accentHex)
                            .frame(width: 46, height: 46)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(PsycheColors.textPrimary, lineWidth: 1.5)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(shape.label))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(12)
        }
    }

    // MARK: - Personality

    private var personalitySection: some View {
        Section {
            TextField("Reply style (optional)", text: $style)

            TextEditor(text: $soulBody)
                .font(.body)
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)

            HStack {
                Text("SOUL.md body")
                    .font(.footnote)
                    .foregroundStyle(PsycheColors.textSecondary)
                Spacer(minLength: PsycheSpacing.sm)
                Text(verbatim: AppLocalized("\(tokenCount) / \(SoulStore.bodyTokenLimit) tokens"))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(isOverTokenLimit ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
            }
        } header: {
            Text("Personality (SOUL.md)")
        } footer: {
            if isOverTokenLimit {
                Text("Over the \(SoulStore.bodyTokenLimit)-token limit. Shorten the personality body before saving.")
                    .foregroundStyle(PsycheColors.statusErrorText)
            } else {
                Text("Injected as the Bot's system-prompt personality. Leave empty to use the default behavior.")
            }
        }
    }

    // MARK: - Model & Thinking

    private var selectedEntry: ModelEntry? {
        guard let id = modelEntryId else { return providerStore.defaultPrimaryEntry }
        return providerStore.entry(for: id)
    }

    private var thinkingSteps: [ThinkingLevel?] {
        let levels = selectedEntry?.selectableThinkingLevels ?? ThinkingLevel.allCases.filter { $0 != .off }
        return [nil, .off] + levels.map { Optional($0) }
    }

    private var modelSection: some View {
        outlinedSection {
            VStack(spacing: 0) {
                HStack {
                    Text("Model").fixedSize()
                    Spacer(minLength: 12)
                    let defaultLabel = providerStore.defaultPrimaryEntry == nil
                        ? AppLocalized("No model selected") : AppLocalized("Default")
                    Menu {
                        let choices = providerStore.chatEntries
                        Picker("Model", selection: $modelEntryId) {
                            Text(verbatim: defaultLabel).tag(String?.none)
                            ForEach(choices) { entry in
                                let provider = providerStore.instance(for: entry.providerInstanceId)?.label ?? ""
                                Text(verbatim: "\(entry.model.displayName) · \(provider)").tag(Optional(entry.id))
                            }
                        }
                        .pickerStyle(.inline)
                        if choices.isEmpty {
                            Text("No available models")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: modelEntryId == nil ? defaultLabel :
                                selectedEntry?.model.displayName ?? AppLocalized("Unavailable"))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.medium))
                        }
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Model"))
                }
                .frame(minHeight: 56)
                PsycheSettingsNovaDivider()
                let steps = thinkingSteps
                let level = thinkingLevel?.displayName ?? AppLocalized("Default")
                HStack {
                    Text("Thinking Level")
                    Spacer()
                    Text(verbatim: level).foregroundStyle(PsycheColors.textSecondary)
                }
                .padding(.top, 14)
                Slider(value: Binding(
                    get: { Double(steps.firstIndex(of: thinkingLevel) ?? 0) },
                    set: { thinkingLevel = steps[min(steps.count - 1, max(0, Int($0.rounded())))] }
                ), in: 0...Double(steps.count - 1), step: 1)
                .accessibilityLabel(Text("Thinking Level"))
                .accessibilityValue(Text(verbatim: level))
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 18)
        }
        .onChange(of: modelEntryId) { _ in
            if !thinkingSteps.contains(thinkingLevel) { thinkingLevel = nil }
        }
    }

    // MARK: - Capabilities

    private var capabilitiesSection: some View {
        Section {
            Toggle("Shell & Terminal (iSH)", isOn: $shellEnabled)
            Toggle("Built-in Browser", isOn: $browserEnabled)
            Toggle("Per-Bot Memory", isOn: $memoryEnabled)
            Toggle("Sub-Agents", isOn: $subAgentsEnabled)

            Toggle("Inherit All Enabled MCP Servers", isOn: $inheritAllMCPServers)

            if !inheritAllMCPServers {
                if mcpStore.servers.isEmpty {
                    Text("No MCP servers configured")
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(mcpStore.servers) { server in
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
                    }
                }
            }

            Toggle("Inherit All Enabled Skills", isOn: $inheritAllSkills)

            if !inheritAllSkills {
                if skillStore.skills.isEmpty {
                    Text("No skills installed")
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(skillStore.skills) { skill in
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
                    }
                }
            }
        } header: {
            Text("Capabilities")
        } footer: {
            Text("A capability switched off is removed from this Bot's tool set for every turn, even if it is enabled globally.")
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
        Section {
            Picker("Approval Mode", selection: $approvalMode) {
                ForEach(BotApprovalMode.allCases, id: \.self) { mode in
                    Text(verbatim: mode.localizedDisplayName).tag(mode)
                }
            }

            if approvalMode != .full {
                Toggle("Own-file reads", isOn: $autoApproveRules.ownFileReads)
                if approvalMode != .ask {
                    Toggle("Read-only shell commands", isOn: $autoApproveRules.readOnlyShell)
                    Toggle("Read-only browser actions", isOn: $autoApproveRules.readOnlyBrowser)
                    Toggle("Web search", isOn: $autoApproveRules.webSearch)
                }
            }
        } header: {
            Text("Approvals")
        } footer: {
            Text(verbatim: approvalMode.localizedDetail)
        }
    }

    private var allowedToolsSection: some View {
        Section {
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

            if alwaysAllow.isEmpty {
                Text("No always-allowed tools")
                    .foregroundStyle(PsycheColors.textSecondary)
            } else {
                ForEach(alwaysAllow, id: \.self) { entry in
                    HStack(spacing: PsycheSpacing.sm) {
                        Text(verbatim: entry)
                        Spacer(minLength: PsycheSpacing.sm)
                        Button(role: .destructive) {
                            removeAlwaysAllowEntry(entry)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: AppLocalized("Remove \(entry)")))
                    }
                }
            }
        } header: {
            Text("Always allowed tools")
        } footer: {
            Text("Matching tools can write, delete, or send without asking. Use * to match multiple names.")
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
        Section {
            featureButton(
                title: "Routines",
                subtitle: "Scheduled tasks this Bot runs on its own.",
                systemName: "clock.arrow.circlepath",
                feature: .routines
            )
            featureButton(
                title: "Approvals",
                subtitle: "Tool calls waiting for your Allow or Deny.",
                systemName: "hand.raised",
                feature: .approvals
            )
            featureButton(
                title: "About Me",
                subtitle: "The profile your Bots read about you.",
                systemName: "person.text.rectangle",
                feature: .aboutMe
            )
            featureButton(
                title: "Findings",
                subtitle: "Things this Bot flagged for your attention.",
                systemName: "list.bullet.rectangle",
                feature: .findings
            )
            featureButton(
                title: "Proactivity",
                subtitle: "Recent proactive runs and open items.",
                systemName: "bolt",
                feature: .proactivity
            )
        } header: {
            Text("Features")
        } footer: {
            Text("Manage the scheduled work, approvals, and reports for this Bot.")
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
            updated.isPrivate = isMain ? existingBot.isPrivate : isPrivate
            updated.avatarShape = avatarShape
            updated.accentHex = accentHex
            updated.modelIdOverride = modelEntryId
            updated.thinkingLevelOverride = thinkingLevel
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
            let created = await botStore.createBot(
                name: trimmedName,
                accentHex: accentHex,
                isPrivate: isPrivate,
                avatarShape: avatarShape,
                modelIdOverride: modelEntryId,
                thinkingLevelOverride: thinkingLevel,
                toolPolicy: policy,
                approvalMode: approvalMode,
                autoApproveRules: autoApproveRules,
                alwaysAllow: normalizedAlwaysAllow,
                soulStyle: style,
                soulLang: soulLang,
                soulBody: soulBody
            )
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
