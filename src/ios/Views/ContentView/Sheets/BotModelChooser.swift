import SwiftUI

struct BotModelMark: View {
    let entry: ModelEntry

    var body: some View {
        let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)
        ModelBrandMark(model: entry.model, providerBrand: instance.flatMap { ProviderBrand.resolve($0) }, size: 20)
            .accessibilityHidden(true)
    }
}

/// The creation form requires an explicit chat model. Existing Bots can
/// continue to inherit the user's global default.
struct BotModelChooser: View {
    @Binding var selection: String?
    let allowDefault: Bool
    @ObservedObject private var providers = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var matchingEntries: [ModelEntry] {
        providers.chatEntries.filter { entry in
            let provider = providers.instance(for: entry.providerInstanceId)?.label ?? ""
            return query.isEmpty || entry.model.displayName.localizedCaseInsensitiveContains(query)
                || provider.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection("Select a model") {
                let entries = matchingEntries
                if allowDefault && query.isEmpty {
                    choice(nil, title: AppLocalized("Default"), provider: "")
                }
                ForEach(entries) { entry in
                    let name = entry.model.displayName
                    let provider = providers.instance(for: entry.providerInstanceId)?.label ?? ""
                    if (allowDefault && query.isEmpty) || entry.id != entries.first?.id {
                        PsycheSettingsNovaDivider(leadingInset: 0)
                    }
                    choice(entry, title: name, provider: provider)
                }
                if entries.isEmpty {
                    Text(LocalizedStringKey(query.isEmpty ? "No available models" : "No matches"))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 52)
                }
                PsycheSettingsNovaDivider(leadingInset: 0)
                NavigationLink { ProviderInstancesView() } label: {
                    PsycheLabel("Add AI Provider", icon: .plus)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain)
            }
        }
        .searchable(text: $query)
        .navigationTitle("Select a model")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
    }

    private func choice(_ entry: ModelEntry?, title: String, provider: String) -> some View {
        Button {
            selection = entry?.id
            dismiss()
        } label: {
            HStack(spacing: 12) {
                if let entry { BotModelMark(entry: entry) }
                else { PsycheIconView(systemName: "slider.horizontal.3", size: 20) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.body)
                    if !provider.isEmpty {
                        Text(verbatim: provider).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if entry?.id == selection {
                    PsycheIconView(systemName: "checkmark", size: 18).foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(entry?.id == selection ? .isSelected : [])
    }
}
