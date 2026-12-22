import SwiftUI

/// Lists all model groups with default badges, and allows creating new groups.
struct ModelGroupsView: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var showAddAgentModels = false
    @State private var showAddAgentGroups = false
    @State private var forceSyncToast: String?
    /// Swipe-to-edit / swipe-to-delete targets.
    @State private var editingGroupId: String?
    @State private var pendingDeleteGroup: ModelGroup?
    @AppStorage("cloudSync.v2.enabled") private var iCloudSyncEnabled: Bool = false

    var body: some View {
        List {
            if store.modelGroups.isEmpty {
                Section {
                    PsycheEmptyStateCard(
                        systemImage: "square.3.layers.3d",
                        title: "No model groups",
                        subtitle: "Groups let you combine models for fallback or load balancing."
                    ) {
                        Button {
                            showCreateGroup = true
                            newGroupName = ""
                        } label: {
                            PsycheLabel(AppLocalized("New Group"), icon: .plus, iconSize: 15)
                                .font(PsycheTypography.labelLarge)
                        }
                        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    }
                    .psycheSettingsFlatRow()
                }
            }

            if !store.modelGroups.isEmpty {
                Section {
                    ForEach(store.modelGroups) { group in
                        NavigationLink {
                            ModelGroupDetailView(groupId: group.id)
                        } label: {
                            GroupRow(group: group)
                        }
                        .psycheSettingsFlatRow()
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeleteGroup = group
                            } label: {
                                PsycheLabel("Delete", icon: .trash)
                            }
                            Button {
                                editingGroupId = group.id
                            } label: {
                                PsycheLabel("Edit", icon: .pencil)
                            }
                            .tint(PsycheColors.textAccent)
                        }
                    }
                    .onMove(perform: moveGroups)
                    .onDelete(perform: deleteGroups)
                } header: {
                    HStack {
                        Text("Groups")
                            .psycheSectionHeaderText()
                        Spacer()
                        EditButton()
                            .font(PsycheTypography.bodySmall)
                            .textCase(nil)
                    }
                }
            }

            if !store.modelGroups.isEmpty {
                Section {
                    GroupSlotPicker(
                        label: "Default Primary",
                        selection: Binding(
                            get: { store.defaultPrimaryGroupId },
                            set: { store.defaultPrimaryGroupId = $0 }
                        )
                    )
                    .psycheSettingsFlatRow()
                    GroupSlotPicker(
                        label: "Default Sub",
                        selection: Binding(
                            get: { store.defaultSubGroupId },
                            set: { store.defaultSubGroupId = $0 }
                        )
                    )
                    .psycheSettingsFlatRow()
                    GroupSlotPicker(
                        label: "Voice Input",
                        selection: Binding(
                            get: { store.voiceInputGroupId },
                            set: { store.voiceInputGroupId = $0 }
                        ),
                        voiceDirection: .input
                    )
                    .psycheSettingsFlatRow()
                    GroupSlotPicker(
                        label: "Voice Output",
                        selection: Binding(
                            get: { store.voiceOutputGroupId },
                            set: { store.voiceOutputGroupId = $0 }
                        ),
                        voiceDirection: .output
                    )
                    .psycheSettingsFlatRow()
                    GroupSlotPicker(
                        label: "Vision Input",
                        selection: Binding(
                            get: { store.visionGroupId },
                            set: { store.visionGroupId = $0 }
                        ),
                        isVision: true
                    )
                    .psycheSettingsFlatRow()
                } header: {
                    Text("Defaults")
                        .psycheSectionHeaderText()
                } footer: {
                    Text("Primary is used for main agent tasks. Sub is used for lightweight tasks like title generation. Voice Input/Output pick a group whose audio-capable models drive speech-to-text and text-to-speech; if none is set, the offline System voice is used. Vision Input picks a group whose image-capable models describe images when the chat model cannot see them itself; if none is set, models without vision cannot read images at all.")
                }
            }

            AgentLoopModelsSection(showAddModels: $showAddAgentModels,
                                   showAddGroups: $showAddAgentGroups)
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle("Model Groups")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddAgentModels) {
            NavigationStack {
                UnifiedModelPicker(config: .agentLoopAddModels())
            }
        }
        .sheet(isPresented: $showAddAgentGroups) {
            NavigationStack {
                AddAgentLoopGroupsSheet()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showCreateGroup = true
                        newGroupName = ""
                    } label: {
                        PsycheLabel(AppLocalized("New Group"), icon: .plus)
                    }
                    if #available(iOS 17.0, *), iCloudSyncEnabled {
                        Divider()
                        Button {
                            Task { await forceSyncGroups() }
                        } label: {
                            PsycheLabel(AppLocalized("Force iCloud Sync"), icon: .cloudSync)
                        }
                    }
                } label: {
                    PsycheIconView(.plus, size: 17)
                }
                .accessibilityLabel(AppLocalized("New Group"))
            }
        }
        .overlay(alignment: .top) {
            if let msg = forceSyncToast {
                Text(msg)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                    .padding(.top, PsycheSpacing.sm)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: forceSyncToast)
        .swipeEditDestination(item: $editingGroupId) { id in
            ModelGroupDetailView(groupId: id)
        }
        .alert(
            AppLocalized("Delete Group"),
            isPresented: Binding(
                get: { pendingDeleteGroup != nil },
                set: { if !$0 { pendingDeleteGroup = nil } }
            ),
            presenting: pendingDeleteGroup
        ) { group in
            Button("Delete", role: .destructive) {
                store.removeGroup(group.id)
                pendingDeleteGroup = nil
            }
            Button("Cancel", role: .cancel) { pendingDeleteGroup = nil }
        } message: { group in
            Text("Delete \"\(group.name)\"? Any default, voice, or vision selection pointing at this group will be cleared. The models themselves are not deleted.")
        }
        .alert("New Group", isPresented: $showCreateGroup) {
            TextField("Group name", text: $newGroupName)
            Button("Create") { createGroup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a name for the new model group.")
        }
    }

    // MARK: - Actions

    private func createGroup() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let group = ModelGroup(name: trimmed, memberEntryIds: [])
        store.addGroup(group)
        if store.modelGroups.count == 1 {
            store.defaultPrimaryGroupId = group.id
        }
    }

    /// Edit-mode (red minus) deletion.
    private func deleteGroups(at offsets: IndexSet) {
        let groups = store.modelGroups
        guard let index = offsets.first, groups.indices.contains(index) else { return }
        pendingDeleteGroup = groups[index]
    }

    private func moveGroups(from source: IndexSet, to destination: Int) {
        var ids = store.modelGroups.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        store.reorderGroups(ids)
    }

    @available(iOS 17.0, *)
    private func forceSyncGroups() async {
        _ = await ForceSyncHelper.markProvidersDirty()
        await ForceSyncHelper.bidirectionalSync(recordTypes: ["ProviderConfig", "ProviderConfigV2"])
        forceSyncToast = AppLocalized("Syncing model groups via iCloud")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            forceSyncToast = nil
        }
    }
}

// MARK: - Group Row

private struct GroupRow: View {
    @ScaledMetric(relativeTo: .caption) private var modalityIconSize: CGFloat = 13

    let group: ModelGroup
    @ObservedObject private var store = ProviderConfigStore.shared

    private var isPrimaryDefault: Bool {
        store.defaultPrimaryGroupId == group.id
    }

    private var isSubDefault: Bool {
        store.defaultSubGroupId == group.id
    }

    private var memberSummary: String {
        let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
        if entries.isEmpty { return AppLocalized("No models") }
        let names = entries.prefix(3).map(\.model.displayName)
        let suffix = entries.count > 3 ? " +\(entries.count - 3)" : ""
        return names.joined(separator: ", ") + suffix
    }

    /// The group's TOP-2 most distinctive modalities (across both inputs AND outputs), shown as icons after
    /// the title so the user can tell at a glance what the group is for (and which to avoid in a model
    /// picker).
    private static let modalityPriority: [ModelModality] = [
        .videoOutput, .imageOutput, .audioOutput,
        .audioInput, .videoInput, .imageInput, .pdfInput,
        .textOutput,
    ]

    private var topModalities: [ModelModality] {
        var combined: ModelModality = []
        for entry in group.memberEntryIds.compactMap({ store.entry(for: $0) }) {
            let model = entry.model
            combined.formUnion(model.modalityOverride ?? model.capabilities.supportedModalities)
        }
        return Self.modalityPriority.filter { combined.contains($0) }.prefix(2).map { $0 }
    }

    /// Icon + accessibility label + color for a single modality flag.
    @ViewBuilder
    private func modalityIcon(_ modality: ModelModality) -> some View {
        switch modality {
        case .videoOutput:
            PsycheIconView(.videoGenerate, size: modalityIconSize).foregroundStyle(PsycheCategoryTint.blue.color)
                .accessibilityLabel(AppLocalized("Video generation"))
        case .imageOutput:
            PsycheIconView(.photoGenerate, size: modalityIconSize).foregroundStyle(PsycheCategoryTint.blue.color)
                .accessibilityLabel(AppLocalized("Image generation"))
        case .audioOutput:
            PsycheIconView(.speakerPlain, size: modalityIconSize).foregroundStyle(PsycheCategoryTint.blue.color)
                .accessibilityLabel(AppLocalized("Speech output"))
        case .audioInput:
            PsycheIconView(.dictation, size: modalityIconSize).foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityLabel(AppLocalized("Speech transcription"))
        case .videoInput:
            PsycheIconView(.videoCamera, size: modalityIconSize).foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityLabel(AppLocalized("Video input"))
        case .imageInput:
            PsycheIconView(.photo, size: modalityIconSize).foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityLabel(AppLocalized("Image input"))
        case .pdfInput:
            PsycheIconView(.doc, size: modalityIconSize).foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityLabel(AppLocalized("PDF input"))
        case .textOutput:
            PsycheIconView(.textAlignLeft, size: modalityIconSize).foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityLabel(AppLocalized("Text generation"))
        default:
            EmptyView()
        }
    }

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(
                systemImage: group.strategy == .fallback ? "arrow.down.circle" : "arrow.triangle.branch",
                tint: group.strategy == .fallback ? .blue : .orange
            )

            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(group.name)
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                    ForEach(topModalities, id: \.rawValue) { modality in
                        modalityIcon(modality)
                    }
                    Spacer()
                    if isPrimaryDefault {
                        PsycheStatusPill(localized: AppLocalized("Primary"), tone: .accent)
                    }
                    if isSubDefault {
                        PsycheStatusPill(localized: AppLocalized("Sub"), tone: .warning)
                    }
                }

                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(group.strategy == .fallback ? "Fallback" : "Load Balance")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                    if group.strategy == .fallback {
                        Text("·")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                        Text(group.fallbackStrategy == .always ? AppLocalized("Always") : AppLocalized("Default"))
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(group.fallbackStrategy == .always ? PsycheColors.statusWarningText : PsycheColors.textSecondary)
                    }
                    Text("·")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                    Text(AppLocalized("\(group.memberEntryIds.count) models"))
                        .font(PsycheTypography.bodySmall.monospacedDigit())
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Text(memberSummary)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }
}
