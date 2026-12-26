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
            } header: {
                Text("General").settingsSectionHeading()
            }
            .listSectionSeparator(.hidden)
            Section {
                voiceRow("Voice Input", id: voice.inputEntryId, config: .voiceInput())
                voiceRow("Voice Output", id: voice.outputEntryId, config: .voiceOutput())
            } header: {
                Text("Voice").settingsSectionHeading()
            }
            .listSectionSeparator(.hidden)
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
                },
                onClear: { entryId.wrappedValue = nil }
            ))
            .psycheSettingsScope()
        } label: {
            LabeledContent {
                HStack(spacing: PsycheSpacing.xs) {
                    if let id = entryId.wrappedValue, let entry = store.entry(for: id) {
                        ModelBrandMark(
                            model: entry.model,
                            providerBrand: store.instance(for: entry.providerInstanceId).flatMap { ProviderBrand.resolve($0) }
                        )
                    }
                    Text(selectionLabel(for: entryId.wrappedValue))
                }
            } label: {
                Text(title)
            }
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
                .psycheSettingsScope()
        } label: {
            LabeledContent {
                HStack(spacing: PsycheSpacing.xs) {
                    if let id, let entry = store.entry(for: id) ?? UnifiedModelPicker.systemEntry(for: id) {
                        ModelBrandMark(
                            model: entry.model,
                            providerBrand: store.instance(for: entry.providerInstanceId).flatMap { ProviderBrand.resolve($0) }
                        )
                        Text(entry.model.displayName)
                    } else {
                        Text("System")
                    }
                }
            } label: {
                Text(title)
            }
        }
        .settingsNovaListCardRow()
    }
}
