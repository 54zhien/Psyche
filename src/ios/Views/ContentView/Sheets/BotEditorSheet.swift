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
    @State private var icon: String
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
    @State private var showGrokPicker = false

    private static let quickIcons = ["✨", "🤖", "💻", "📚", "🎨", "🔍", "🔒", "⚡️"]

    init(existingBot: BotProfile?, initialIsPrivate: Bool = false, onSaved: @escaping (BotProfile) -> Void) {
        self.existingBot = existingBot
        self.onSaved = onSaved

        let policy = existingBot?.toolPolicy ?? .default
        let allowedMCP = policy.allowedMCPServerIds
        let allowedSkills = policy.allowedSkillIds

        _name = State(initialValue: existingBot?.name ?? "")
        _icon = State(initialValue: existingBot?.icon ?? "")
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
            Form {
                if existingBot == nil {
                    templateSection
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
            .sheet(isPresented: $showGrokPicker) {
                GrokAvatarPickerSheet(selectedIcon: icon) { chosen in
                    icon = chosen
                }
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

    // MARK: - Template

    private var selectedTemplate: BotTemplate? {
        guard let selectedTemplateId else { return nil }
        return BotTemplates.template(id: selectedTemplateId)
    }

    private var templateSection: some View {
        Section {
            Picker("Start from", selection: $selectedTemplateId) {
                Text("Blank").tag(String?.none)
                ForEach(BotTemplates.all) { template in
                    Text(verbatim: template.localizedName).tag(Optional(template.id))
                }
            }
        } header: {
            Text("Template")
        } footer: {
            if let template = selectedTemplate {
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: template.localizedSummary)
                    Text(verbatim: template.localizedNeeds)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            } else {
                Text("Choose a template to fill in the name, role, personality and icon. You can edit every field afterwards.")
            }
        }
    }

    private func applyTemplate(_ template: BotTemplate) {
        name = template.localizedName
        roleSummary = template.localizedSummary
        icon = Self.iconEmoji(for: template)
        soulBody = Self.bodyFittingTokenLimit(template.instructions)
    }

    private static func iconEmoji(for template: BotTemplate) -> String {
        switch template.icon {
        case "IconChartBar": return "📊"
        case "IconZoomQuestion": return "🔍"
        case "IconUsersGroup": return "👥"
        case "IconCalendarTime": return "🗓️"
        case "IconListCheck": return "✅"
        default: return template.icon.isEmpty ? "✨" : template.icon
        }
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

    // MARK: - Identity

    private var identitySection: some View {
        Section {
            TextField("Name", text: $name)

            HStack(spacing: PsycheSpacing.md) {
                SoulIconView(icon: icon, size: 36, botId: existingBot?.id)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                            .fill(PsycheColors.bgListIcon)
                    )

                TextField("Emoji, image, or greek:zeus", text: $icon)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            grokAvatarRow

            greekAvatarRow

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.sm) {
                    ForEach(Self.quickIcons, id: \.self) { emoji in
                        Button {
                            icon = emoji
                        } label: {
                            Text(emoji)
                                .font(.system(size: 21))
                                .frame(width: 34, height: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                                        .fill(icon == emoji ? PsycheColors.textAccent.opacity(0.16) : PsycheColors.bgTertiary)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: emoji))
                    }
                }
                .padding(.vertical, 2)
            }

            TextField("e.g. Coding assistant, Daily planner", text: $roleSummary)

            if !isMain {
                Toggle("Private Bot", isOn: $isPrivate)
            }
        } header: {
            Text("Identity")
        } footer: {
            if !isMain {
                Text("Private Bots get an isolated workspace and memory. They never read the global GLOBAL.md or shared directory, and they will not join group chats in a future release.")
            }
        }
    }

    /// Original Grok Bot avatars. The preview mirrors the current `icon` (or
    /// the default sphere/black while another icon kind is selected); the
    /// picker sheet writes `grok:<shape>:<color>` tokens into `icon` as soon
    /// as a shape or color is tapped.
    private var grokAvatarRow: some View {
        let selected = GrokAvatarIdentity.parse(icon: icon)
        let preview = selected ?? GrokAvatarIdentity(shape: .sphere, colorID: "black")
        return VStack(alignment: .leading, spacing: 4) {
            Text("Grok avatars")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: PsycheSpacing.sm) {
                GrokAvatarView(
                    identity: preview,
                    size: 34,
                    animated: selected != nil,
                    botId: selected != nil ? existingBot?.id : nil
                )
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                        .fill(selected != nil
                              ? PsycheColors.textAccent.opacity(0.16)
                              : PsycheColors.bgTertiary)
                )

                Button("Choose Grok avatar…") { showGrokPicker = true }
                    .buttonStyle(.borderless)

                Spacer(minLength: 0)
            }
        }
    }

    /// Animated Greek avatar strip. Tapping a god stores its `greek:<name>`
    /// token in `icon`; `SoulIconView` renders the token everywhere the icon
    /// appears (chat header, Soul Settings, this preview).
    private var greekAvatarRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Greek avatars")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.sm) {
                    ForEach(OlympusGod.allCases) { god in
                        Button {
                            icon = god.iconToken
                        } label: {
                            OlympusAvatarView(
                                god: god,
                                size: 34,
                                animated: icon == god.iconToken,
                                botId: icon == god.iconToken ? existingBot?.id : nil
                            )
                                .frame(width: 40, height: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                                        .fill(icon == god.iconToken
                                              ? PsycheColors.textAccent.opacity(0.16)
                                              : PsycheColors.bgTertiary)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: god.displayName))
                        .accessibilityAddTraits(icon == god.iconToken ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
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

    private var modelSection: some View {
        Section {
            Picker("Model Group", selection: $modelGroupId) {
                Text("Default").tag(String?.none)
                ForEach(providerStore.modelGroups) { group in
                    Text(group.name).tag(Optional(group.id))
                }
            }

            Picker("Thinking Level", selection: $thinkingLevel) {
                Text("Default").tag(ThinkingLevel?.none)
                ForEach(ThinkingLevel.allCases, id: \.self) { level in
                    Text(level.displayName).tag(Optional(level))
                }
            }
        } header: {
            Text("Model & Thinking")
        } footer: {
            Text("Default follows the app-wide model selection and thinking settings. A group routes requests across its member models.")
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

            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(spacing: PsycheSpacing.sm) {
                    TextField("Tool name or pattern", text: $newAlwaysAllowEntry)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add") {
                        addAlwaysAllowEntry()
                    }
                    .disabled(newAlwaysAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            Text("Approvals")
        } footer: {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: approvalMode.localizedDetail)
                Text("Always allow matches tool names or patterns (for example mcp__*__read_*). Up to 200 entries, normalized to lowercase. Entries can approve writes, destructive actions, or sends, but never a question to a person.")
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

    // MARK: - Pause

    private var pauseSection: some View {
        Section {
            Toggle("Pause this Bot", isOn: $isPaused)
        } header: {
            Text("Paused")
        } footer: {
            if isPaused {
                Text("This Bot is paused: new messages, routines, and handoffs are held or skipped until you resume it. Existing conversations, memory, settings, and routines are kept.")
                    .foregroundStyle(PsycheColors.statusErrorText)
            } else {
                Text("Pausing keeps conversations, memory, settings, and routines, and stops new work immediately. Turn this off to resume.")
            }
        }
    }

    // MARK: - Execution Target

    private var executionSection: some View {
        Section {
            LabeledContent("Runs on", value: AppLocalized("This iPhone (Local iSH + Native)"))
        } header: {
            Text("Execution Target")
        } footer: {
            Text("Remote Windows/macOS host arrives in Phase 3.")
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
        if icon.isEmpty {
            icon = soul.metadata.icon
        }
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
            metadata.icon = icon
            metadata.style = style
            metadata.lang = soulLang
            let soulFile = SoulFile(metadata: metadata, body: soulBody)

            var updated = existingBot
            updated.name = trimmedName
            updated.icon = icon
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
                icon: icon,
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
