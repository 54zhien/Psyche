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

struct BotEditorSheet: View {
    let existingBot: BotProfile?
    let onSaved: (BotProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var providerStore = ProviderConfigStore.shared
    @ObservedObject private var mcpStore = MCPStore.shared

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
    @State private var didLoadSoul = false
    @State private var isSaving = false

    private static let quickIcons = ["✨", "🤖", "💻", "📚", "🎨", "🔍", "🔒", "⚡️"]

    init(existingBot: BotProfile?, initialIsPrivate: Bool = false, onSaved: @escaping (BotProfile) -> Void) {
        self.existingBot = existingBot
        self.onSaved = onSaved

        let policy = existingBot?.toolPolicy ?? .default
        let allowedMCP = policy.allowedMCPServerIds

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
                personalitySection
                modelSection
                capabilitiesSection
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
            .onChange(of: inheritAllMCPServers) { inherit in
                guard !inherit, selectedMCPIds.isEmpty else { return }
                selectedMCPIds = Set(mcpStore.servers.filter(\.enabled).map(\.id))
            }
        }
    }

    // MARK: - Identity

    private var identitySection: some View {
        Section {
            TextField("Name", text: $name)

            HStack(spacing: PsycheSpacing.md) {
                SoulIconView(icon: icon, size: 36)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                            .fill(PsycheColors.bgListIcon)
                    )

                TextField("Emoji or image", text: $icon)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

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
                Text(verbatim: "\(tokenCount) / \(SoulStore.bodyTokenLimit) tokens")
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

    // MARK: - Execution Target

    private var executionSection: some View {
        Section {
            LabeledContent("Runs on", value: "This iPhone (Local iSH + Native)")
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
            allowedSkillIds: existingBot?.toolPolicy.allowedSkillIds
        )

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

            await botStore.updateBot(updated, soulFile: soulFile)
            let saved = botStore.bot(id: updated.id) ?? updated
            onSaved(saved)
        } else {
            let created = await botStore.createBot(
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
            onSaved(created)
        }
        dismiss()
    }
}
