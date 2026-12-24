import SwiftUI

struct ModelSettingsView: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @ObservedObject private var voice = VoiceSelectionStore.shared
    @State private var showAddModels = false

    var body: some View {
        List {
            Section {
                selection("Default Primary", entryId: $store.defaultPrimaryEntryId)
                selection("Default Sub", entryId: $store.defaultSubEntryId)
                selection("Vision Input", entryId: $store.visionEntryId, vision: true)
            } footer: {
                Text("The vision model reads images when the chat model cannot.")
            }
            Section {
                voiceRow("Voice Input", id: voice.inputEntryId, config: .voiceInput())
                voiceRow("Voice Output", id: voice.outputEntryId, config: .voiceOutput())
            }
            AgentLoopModelsSection(showAddModels: $showAddModels)
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddModels) {
            NavigationStack { UnifiedModelPicker(config: .agentLoopAddModels()) }
        }
    }

    private func selection(_ title: LocalizedStringKey, entryId: Binding<String?>, vision: Bool = false) -> some View {
        NavigationLink {
            UnifiedModelPicker(config: .init(
                title: title,
                chrome: .settings,
                explicitPreferModality: vision ? [.imageInput] : nil,
                candidateFilter: { entry in
                    guard store.availableEntry(entry.id) != nil else { return false }
                    let modes = entry.model.modalityOverride ?? entry.model.capabilities.supportedModalities
                    return modes.isSuperset(of: vision ? [.imageInput, .textOutput] : .textOnly)
                },
                currentEntryId: { entryId.wrappedValue },
                onSelect: { entry in
                    guard store.availableEntry(entry.id) != nil else { return }
                    entryId.wrappedValue = entry.id
                }
            ))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") { entryId.wrappedValue = nil }
                        .disabled(entryId.wrappedValue == nil)
                }
            }
        } label: {
            LabeledContent(title, value: selectionLabel(for: entryId.wrappedValue))
        }
        .settingsNovaListCardRow()
    }

    private func selectionLabel(for id: String?) -> String {
        guard let id else { return ChatModelIssue.noSelection.message }
        switch store.checkedEntry(store.entry(for: id)) {
        case .success(let entry): return entry.model.displayName
        case .failure(let issue): return issue.message
        }
    }

    private func voiceRow(_ title: LocalizedStringKey, id: String?, config: ModelPickerConfig) -> some View {
        NavigationLink {
            UnifiedModelPicker(config: config)
        } label: {
            LabeledContent(title, value: id.flatMap {
                (store.entry(for: $0) ?? UnifiedModelPicker.systemEntry(for: $0))?.model.displayName
            } ?? AppLocalized("System"))
        }
        .settingsNovaListCardRow()
    }
}
