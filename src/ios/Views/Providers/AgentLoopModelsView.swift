import SwiftUI

/// Inline section for ModelGroupsView — manages models available via psyche-model-use.
/// Supports both individual model entries and entire model groups.
/// Sheet bindings are passed in from the parent to avoid hanging .sheet on a Section inside a List.
struct AgentLoopModelsSection: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Binding var showAddModels: Bool
    @Binding var showAddGroups: Bool

    private var currentEntries: [ModelEntry] {
        store.agentLoopModelEntryIds.compactMap { store.entry(for: $0) }
    }

    private var currentGroups: [ModelGroup] {
        store.agentLoopGroupIds.compactMap { store.group(for: $0) }
    }

    var body: some View {
        Section {
            if currentGroups.isEmpty && currentEntries.isEmpty {
                Text("No models or groups added")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .psycheSettingsFlatRow()
            }

            if !currentGroups.isEmpty {
                ForEach(currentGroups) { group in
                    groupRow(group)
                        .psycheSettingsFlatRow()
                }
                .onMove(perform: moveGroups)
                .onDelete(perform: deleteGroups)
            }

            if !currentEntries.isEmpty {
                ForEach(currentEntries) { entry in
                    entryRow(entry)
                        .psycheSettingsFlatRow()
                }
                .onMove(perform: moveEntries)
                .onDelete(perform: deleteEntries)
            }

            Menu {
                Button {
                    showAddModels = true
                } label: {
                    PsycheLabel("Add Models", icon: .cpu)
                }
                if !availableGroups.isEmpty {
                    Button {
                        showAddGroups = true
                    } label: {
                        PsycheLabel("Add Group", icon: .navModelGroups)
                    }
                }
            } label: {
                PsycheLabel("Add Models or Groups", icon: .plusCircle, iconSize: 16)
                    .font(PsycheTypography.bodyMedium.weight(.medium))
                    .foregroundStyle(PsycheColors.textAccent)
                    .psycheGoldOutline()
            }
            .psycheSettingsFlatRow()
        } header: {
            HStack {
                Text("Models Psyche Can Call at Runtime")
                    .psycheSectionHeaderText()
                Spacer()
                if !currentEntries.isEmpty || !currentGroups.isEmpty {
                    EditButton()
                        .font(PsycheTypography.bodySmall)
                }
            }
        } footer: {
            Text("During a Psyche task, the agent calls these models for sub-tasks such as generating an image or summarizing text — work its own model can't do. Also callable from the terminal via psyche-model-use. Only these are visible to the agent.")
        }
    }

    // MARK: - Rows

    private func groupRow(_ group: ModelGroup) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(systemImage: "square.stack.3d.up.fill", tint: .blue)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(group.name)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                let count = group.memberEntryIds.count
                Text(AppLocalized("\(count) models") + " · \(group.strategy == .fallback ? AppLocalized("Fallback") : AppLocalized("Load Balance"))")
                    .font(PsycheTypography.labelSmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.textTertiary)
            }

            Spacer()

            PsycheStatusPill("Group", tone: .neutral)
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

    private var availableGroups: [ModelGroup] {
        let existing = Set(store.agentLoopGroupIds)
        return store.modelGroups.filter { !existing.contains($0.id) }
    }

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

    private func moveGroups(from source: IndexSet, to destination: Int) {
        var visibleIds = currentGroups.map { $0.id }
        visibleIds.move(fromOffsets: source, toOffset: destination)
        store.agentLoopGroupIds = visibleIds
    }

    private func deleteGroups(at offsets: IndexSet) {
        var visibleIds = currentGroups.map { $0.id }
        visibleIds.remove(atOffsets: offsets)
        store.agentLoopGroupIds = visibleIds
    }
}

// MARK: - Add Groups Sheet

struct AddAgentLoopGroupsSheet: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selectedGroupIds: Set<String> = []

    private var availableGroups: [ModelGroup] {
        let existing = Set(store.agentLoopGroupIds)
        return store.modelGroups.filter { !existing.contains($0.id) }
    }

    var body: some View {
        List {
            if availableGroups.isEmpty {
                Section {
                    Text("All groups are already added.")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, PsycheSpacing.lg)
                        .psycheSettingsFlatRow()
                }
            }

            ForEach(availableGroups) { group in
                Button {
                    toggleSelection(group.id)
                } label: {
                    HStack(spacing: PsycheSpacing.smPlus) {
                        PsycheIconView(systemName: selectedGroupIds.contains(group.id) ? "checkmark.circle.fill" : "circle", size: 20)
                            .foregroundStyle(selectedGroupIds.contains(group.id) ? PsycheColors.iconAccent : PsycheColors.iconTertiary)
                            .psycheGoldOutline(selectedGroupIds.contains(group.id))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                            Text(group.name)
                                .font(PsycheTypography.titleSmall)
                                .foregroundStyle(PsycheColors.textPrimary)
                            let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
                            let names = entries.prefix(3).map(\.model.displayName)
                            let suffix = entries.count > 3 ? " +\(entries.count - 3)" : ""
                            Text(names.joined(separator: ", ") + suffix)
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textTertiary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text("\(group.memberEntryIds.count) models")
                            .font(PsycheTypography.labelSmall.monospacedDigit())
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .psycheSettingsFlatRow()
            }
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle("Add Groups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add (\(selectedGroupIds.count))") {
                    addSelected()
                }
                .font(.body.weight(.semibold))
                .disabled(selectedGroupIds.isEmpty)
            }
        }
    }

    private func toggleSelection(_ groupId: String) {
        if selectedGroupIds.contains(groupId) {
            selectedGroupIds.remove(groupId)
        } else {
            selectedGroupIds.insert(groupId)
        }
    }

    private func addSelected() {
        for id in selectedGroupIds.sorted() {
            store.addAgentLoopGroup(id)
        }
        dismiss()
    }
}
