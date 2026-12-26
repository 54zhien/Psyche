import SwiftUI

/// Shown for a freshly created Main Bot until a person saves a choice.
struct BotFirstRunAccessSheet: View {
    let sessionId: String?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var bots = BotStore.shared
    @ObservedObject private var providers = ProviderConfigStore.shared
    @State private var modelId: String?
    @State private var access: BotFirstRunAccess?
    @State private var tools = BotToolPolicy.default
    @State private var saving = false
    @State private var failed = false

    private var entry: ModelEntry? { providers.availableEntry(modelId) }
    private var instance: ProviderInstance? {
        entry.flatMap { providers.instance(for: $0.providerInstanceId) }
    }

    var body: some View {
        NavigationStack {
            PsycheSettingsScrollPage {
                PsycheSettingsNovaSection("Model and destination") {
                    Text(AppLocalized("Choose how the Main Bot may work before its first request."))
                        .settingsNovaFooter()
                        .padding(.bottom, PsycheSpacing.sm)
                    NavigationLink {
                        BotModelChooser(selection: $modelId, allowDefault: false)
                    } label: {
                        HStack {
                            Text("Model")
                            Spacer()
                            if let entry {
                                BotModelMark(entry: entry)
                                Text(verbatim: entry.model.displayName)
                            } else { Text("Select a model") }
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 52)
                    if let instance {
                        PsycheSettingsNovaDivider(leadingInset: 0)
                        LabeledContent(AppLocalized("Data destination")) {
                            Text(verbatim: destination(for: instance))
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                        .frame(minHeight: 52)
                        Text(AppLocalized("Conversation content, attachments and tool results may be sent to this provider."))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(AppLocalized("Configure a provider in Settings to select a model."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                PsycheSettingsNovaSection("Approval mode") {
                    accessButton(.ask, title: AppLocalized("Ask every time"),
                                 detail: AppLocalized("Ask before actions except safe reads of the Bot's own files."))
                    PsycheSettingsNovaDivider(leadingInset: 0)
                    accessButton(.full, title: AppLocalized("Full access"),
                                 detail: AppLocalized("Automatically approve tool calls, including writes, destructive commands and network sends."))
                }
                PsycheSettingsNovaSection("Tools") {
                    Toggle(AppLocalized("Shell"), isOn: $tools.shellEnabled)
                        .frame(minHeight: 52)
                    PsycheSettingsNovaDivider(leadingInset: 0)
                    Toggle(AppLocalized("Browser"), isOn: $tools.browserEnabled)
                        .frame(minHeight: 52)
                    PsycheSettingsNovaDivider(leadingInset: 0)
                    Toggle(AppLocalized("Memory"), isOn: $tools.memoryEnabled)
                        .frame(minHeight: 52)
                    PsycheSettingsNovaDivider(leadingInset: 0)
                    Toggle(AppLocalized("Sub Agents"), isOn: $tools.subAgentsEnabled)
                        .frame(minHeight: 52)
                    Text(AppLocalized("Other tools follow the configured tool and skill settings. Shell access can run commands and access files within its permissions."))
                        .settingsNovaFooter()
                }
                PsycheSettingsNovaSection {
                    Button {
                        guard let access, let entry else { return }
                        saving = true
                        Task { @MainActor in
                            let saved = await bots.confirmMainBotAccess(access, modelId: entry.id,
                                                                        sessionId: sessionId, tools: tools)
                            saving = false
                            if saved { dismiss() } else { failed = true }
                        }
                    } label: {
                        Text(AppLocalized("Save and continue"))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                    }
                    .buttonStyle(.plain)
                    .disabled(access == nil || entry == nil || saving)
                }
            }
            .navigationTitle(AppLocalized("Main Bot access"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Later")) { dismiss() }.disabled(saving)
                }
            }
            .onAppear {
                if modelId == nil {
                    modelId = (try? providers.chatModel(sessionId: sessionId, botModelId: bots.mainBot?.modelIdOverride).get())?.id
                }
            }
            .alert(AppLocalized("Unable to save Bot data to local database."), isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
        }
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
    }

    private func accessButton(_ value: BotFirstRunAccess, title: String, detail: String) -> some View {
        Button {
            access = value
        } label: {
            HStack(alignment: .top, spacing: 12) {
                PsycheInlineIcon(access == value ? "largecircle.fill.circle" : "circle", size: PsycheIconMetrics.menu)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title).foregroundStyle(.primary)
                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, PsycheSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(access == value ? .isSelected : [])
    }

    private func destination(for instance: ProviderInstance) -> String {
        if let custom = instance.effectiveCustomBaseURL,
           var components = URLComponents(string: custom), components.host != nil {
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            return components.string ?? instance.label
        }
        switch instance.providerType {
        case .anthropic: return "api.anthropic.com"
        case .openAI, .openAIResponses:
            return instance.credentialType == .oauth ? "api.openai.com / chatgpt.com" : "api.openai.com"
        case .gemini:
            return instance.credentialType == .oauth
                ? "generativelanguage.googleapis.com / cloudcode-pa.googleapis.com"
                : "generativelanguage.googleapis.com"
        case .antigravity: return "cloudcode-pa.googleapis.com"
        case .openRouter: return "openrouter.ai"
        case .xAI: return "api.x.ai"
        case .kimiCode: return "api.kimi.com"
        case .githubCopilot: return "api.githubcopilot.com"
        case .unsupported: return instance.label
        }
    }
}
