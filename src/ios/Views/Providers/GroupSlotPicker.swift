import SwiftUI

// MARK: - GroupSlotPicker

struct GroupSlotPicker: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    let label: LocalizedStringKey
    @Binding var selection: String?
    var voiceDirection: VoiceDirection? = nil
    /// image-capable models.
    var isVision: Bool = false

    @State private var showCreate = false

    private var selectedName: String {
        if let id = selection, let g = store.group(for: id) { return g.name }
        return AppLocalized("None", comment: "No group selected")
    }

    var body: some View {
        Menu {
            Button {
                selection = nil
            } label: {
                if selection == nil {
                    PsycheLabel(AppLocalized("None", comment: "No group selected"), icon: .check)
                } else {
                    Text("None", comment: "No group selected")
                }
            }
            ForEach(store.modelGroups) { group in
                Button {
                    selection = group.id
                } label: {
                    if selection == group.id {
                        PsycheLabel(group.name, icon: .check)
                    } else {
                        Text(group.name)
                    }
                }
            }

            Divider()
            Button {
                showCreate = true
            } label: {
                PsycheLabel("Create group from models…", icon: .plusRectangleOnFolder)
            }
        } label: {
            HStack {
                Text(label)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer()
                Text(selectedName)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                PsycheIconView(systemName: "chevron.up.chevron.down")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            }
        }
        .sheet(isPresented: $showCreate) {
            NavigationStack {
                UnifiedModelPicker(config: createGroupConfig())
            }
        }
    }

    @MainActor
    private func createGroupConfig() -> ModelPickerConfig {
        let dir = voiceDirection
        let assign: (String) -> Void = { selection = $0 }
        return ModelPickerConfig(
            title: "Create Group",
            mode: .multi,
            explicitPreferModality: isVision
                ? [.imageInput]
                : dir.map { $0 == .input ? [.audioInput] : [.audioOutput] },
            groupScope: .none,
            headerNote: isVision
                ? AppLocalized("Showing models that can read images.", comment: "Vision group picker filter note")
                : dir?.filterNote,
            onAddMulti: { ids in
                guard !ids.isEmpty else { return }
                let name = Self.suggestedName(for: dir, isVision: isVision, store: ProviderConfigStore.shared)
                let group = ModelGroup(name: name, memberEntryIds: ids.sorted())
                ProviderConfigStore.shared.addGroup(group)
                assign(group.id)
            }
        )
    }

    private static func suggestedName(for dir: VoiceDirection?, isVision: Bool = false, store: ProviderConfigStore) -> String {
        let base: String
        if isVision {
            base = AppLocalized("Vision Input", comment: "Default vision group name")
        } else {
            switch dir {
            case .input:  base = AppLocalized("Voice Input", comment: "Default voice input group name")
            case .output: base = AppLocalized("Voice Output", comment: "Default voice output group name")
            case nil:     base = AppLocalized("New Group", comment: "Default group name")
            }
        }
        let existing = Set(store.modelGroups.map(\.name))
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}
