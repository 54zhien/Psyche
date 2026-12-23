import SwiftUI

struct AgentLoopModelsSection: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Binding var showAddModels: Bool

    private var currentEntries: [ModelEntry] {
        store.agentLoopModelEntryIds.compactMap { store.entry(for: $0) }
    }

    var body: some View {
        Section {
            if currentEntries.isEmpty {
                Text("No models added")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .psycheSettingsFlatRow()
            }


            if !currentEntries.isEmpty {
                ForEach(currentEntries) { entry in
                    entryRow(entry)
                        .psycheSettingsFlatRow()
                }
                .onMove(perform: moveEntries)
                .onDelete(perform: deleteEntries)
            }

            Button {
                    showAddModels = true
            } label: {
                PsycheLabel("Add Models", icon: .plusCircle, iconSize: 16)
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textAccent)
            }
            .psycheSettingsFlatRow()
        } header: {
            HStack {
                Text("Models Psyche Can Call at Runtime")
                    .psycheSectionHeaderText()
                Spacer()
                if !currentEntries.isEmpty {
                    EditButton()
                        .font(PsycheTypography.bodySmall)
                }
            }
        } footer: {
            Text("Allow the assistant to call these models for individual tasks.")
        }
    }

    private func entryRow(_ entry: ModelEntry) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            Circle()
                .fill(PsycheProviderVisuals.tint(forProviderName: entry.model.provider).color)
                .frame(width: 6, height: 6)
                .frame(width: PsycheSpacing.lg)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(entry.model.displayName)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                HStack(spacing: PsycheSpacing.xs) {
                    if let instance = store.instance(for: entry.providerInstanceId) {
                        Text(instance.label)
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                    }
                    let badges = PsycheProviderVisuals.modalityBadges(for: entry.model)
                    if !badges.isEmpty {
                        Text("·")
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                        ForEach(badges, id: \.self) { badge in
                            PsycheModalityCapsule(text: badge)
                        }
                    }
                }
            }

            Spacer()

            Text(entry.model.provider)
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }

    // MARK: - Available groups (not yet added)


    // MARK: - Actions

    // The IndexSet SwiftUI hands us is based on `currentEntries`, which is the raw
    // id array filtered through `compactMap { store.entry(for: $0) }`. If the raw
    // `agentLoopModelEntryIds` contains any orphan ids (entries that no longer
    // resolve — e.g. from deleted providers or iCloud-synced ids with no local
    // counterpart), the two arrays have different lengths and indexing into the
    // raw array with visible indices corrupts the result — reorders snap back,
    // deletes remove the wrong row. Work on visible ids and drop orphans in the
    // same pass so the store stays clean.
    private func moveEntries(from source: IndexSet, to destination: Int) {
        var visibleIds = currentEntries.map { $0.id }
        visibleIds.move(fromOffsets: source, toOffset: destination)
        store.agentLoopModelEntryIds = visibleIds
    }

    private func deleteEntries(at offsets: IndexSet) {
        var visibleIds = currentEntries.map { $0.id }
        visibleIds.remove(atOffsets: offsets)
        store.agentLoopModelEntryIds = visibleIds
    }

}
