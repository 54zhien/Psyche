import SwiftUI

/// Detail view for editing a ModelGroup: name, strategy, ordered member list.
struct ModelGroupDetailView: View {
    let groupId: String
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editingName = ""
    @State private var showAddModels = false
    /// Provider whose quota sheet a member's pill opened; hosted at page level, not on the row.
    @State private var quotaDetailProviderId: QuotaSheetTarget?
    @State private var showDeleteConfirm = false
    /// Holding `EditMode` directly (rather than a `Bool` + a derived `editMode` binding) lets SwiftUI own
    /// the same value the ForEach internals read from the environment.
    @State private var editMode: EditMode = .inactive

    private var group: ModelGroup? {
        store.group(for: groupId)
    }

    private func groupMaxThinkingLevel(_ group: ModelGroup) -> ThinkingLevel {
        let levels = group.memberEntryIds
            .compactMap { store.entry(for: $0)?.effectiveMaxThinkingLevel }
            .filter { $0 != .off }
        return levels.max() ?? .xhigh
    }

    /// The levels the group's Intensity picker offers.
    private func groupThinkingLevels(_ group: ModelGroup) -> [ThinkingLevel] {
        let ceiling = groupMaxThinkingLevel(group)
        let union = Set(group.memberEntryIds.compactMap { store.entry(for: $0) }
            .filter { $0.effectiveMaxThinkingLevel != .off }
            .flatMap { $0.selectableThinkingLevels })
        guard !union.isEmpty else {
            return ThinkingLevel.allCases.filter { $0 != .off && $0 <= ceiling }
        }
        return union.filter { $0 <= ceiling }.sorted()
    }

    var body: some View {
        Group {
            if let group = group {
                groupContent(group)
            } else {
                Text("Group not found")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(group?.name ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                if let group {
                    Button {
                        UIPasteboard.general.string = "group:\(group.id)"
                        PsycheToast.show(AppLocalized("Copied: \(group.name)"))
                    } label: {
                        PsycheLabel(AppLocalized("Copy Shortcut Model ID"), icon: .link)
                    }
                }
            }
        }
        .alert("Delete Group", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                store.removeGroup(groupId)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will delete the group. Model entries and provider instances are not affected.")
        }
    }

    @ViewBuilder
    private func groupContent(_ group: ModelGroup) -> some View {
        List {
            // MARK: Name
            Section {
                HStack {
                    TextField("Group name", text: $editingName)
                        .onAppear { editingName = group.name }
                    if editingName != group.name && !editingName.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button("Save") {
                            var updated = group
                            updated.name = editingName.trimmingCharacters(in: .whitespaces)
                            store.updateGroup(updated)
                        }
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.textAccent)
                    }
                }
                .psycheSettingsFlatRow()
            } header: {
                Text("Name")
                    .psycheSectionHeaderText()
            }

            // MARK: Strategy
            Section {
                Picker("Strategy", selection: Binding(
                    get: { group.strategy },
                    set: { newStrategy in
                        var updated = group
                        updated.strategy = newStrategy
                        store.updateGroup(updated)
                    }
                )) {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "arrow.down.circle", tint: .blue)
                        Text("Fallback")
                    }
                    .tag(RoutingStrategy.fallback)
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "arrow.triangle.branch", tint: .orange)
                        Text("Load Balance")
                    }
                    .tag(RoutingStrategy.loadBalance)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .psycheSettingsFlatRow()
            } header: {
                Text("Routing Strategy")
                    .psycheSectionHeaderText()
            } footer: {
                if group.strategy == .fallback {
                    Text("Models are tried in order. If one fails, the next is used.")
                } else {
                    Text("Sessions are distributed across models. Each session sticks to its assigned model unless it fails.")
                }
            }

            // MARK: Fallback Strategy
            if group.strategy == .fallback {
                Section {
                    Picker("Fallback Strategy", selection: Binding(
                        get: { group.fallbackStrategy },
                        set: { newStrategy in
                            var updated = group
                            updated.fallbackStrategy = newStrategy
                            store.updateGroup(updated)
                        }
                    )) {
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheSettingsIconBadge(systemImage: "hand.raised.circle", tint: .blue)
                            Text("Default")
                        }
                        .tag(FallbackStrategy.limited)
                        HStack(spacing: PsycheSpacing.md) {
                            PsycheSettingsIconBadge(systemImage: "arrow.2.squarepath", tint: .green)
                            Text("Always")
                        }
                        .tag(FallbackStrategy.always)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .psycheSettingsFlatRow()
                } header: {
                    Text("Fallback Strategy")
                        .psycheSectionHeaderText()
                } footer: {
                    if group.fallbackStrategy == .limited {
                        Text("Only switch to the next model on provider-level errors such as rate limiting, invalid API key, or provider rejection. Network and server errors are retried on the current model first.")
                    } else {
                        Text("Switch to the next model on any error — including network failures and server unavailability — without retrying. All models in the group are tried in order until one succeeds.")
                    }
                }
            }

            // MARK: Members
            Section {
                if group.memberEntryIds.isEmpty {
                    Text("No models in this group")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .psycheSettingsFlatRow()
                } else {
                    ForEach(group.memberEntryIds, id: \.self) { entryId in
                        if let sysEntry = UnifiedModelPicker.systemEntry(for: entryId) {
                            systemMemberRow(entry: sysEntry)
                                .psycheSettingsFlatRow()
                        } else if let entry = store.entry(for: entryId) {
                            memberRow(entry: entry, group: group)
                                .psycheSettingsFlatRow()
                        } else {
                            staleMemberRow(entryId: entryId, group: group)
                                .psycheSettingsFlatRow()
                        }
                    }
                    .onMove { from, to in
                        moveMember(from: from, to: to, in: group)
                    }
                    .onDelete { offsets in
                        deleteMember(at: offsets, from: group)
                    }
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
                    Text("Models")
                        .psycheSectionHeaderText()
                    Spacer()
                    Button(editMode.isEditing ? AppLocalized("Done") : AppLocalized("Edit")) {
                        withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                    .font(PsycheTypography.bodySmall)
                }
            } footer: {
                if group.strategy == .fallback {
                    Text("Drag to reorder. The first model is tried first.")
                }
            }

            // MARK: Session Defaults
            Section {
                Toggle(isOn: Binding(
                    get: { group.defaultThinkingLevel != nil },
                    set: { enabled in
                        var updated = group
                        updated.defaultThinkingLevel = enabled ? .medium : nil
                        store.updateGroup(updated)
                    }
                )) {
                    HStack(spacing: PsycheSpacing.md) {
                        thinkingIconBadge
                        Text("Enable Reasoning")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                    }
                }
                .psycheSettingsFlatRow()

                if group.defaultThinkingLevel != nil {
                    let maxLevel = groupMaxThinkingLevel(group)
                    let levels = groupThinkingLevels(group)
                    Picker("Intensity", selection: Binding(
                        get: {
                            let current = group.defaultThinkingLevel ?? .medium
                            if levels.contains(current) { return current }
                            return levels.last(where: { $0 <= current })
                                ?? levels.first
                                ?? current
                        },
                        set: { level in
                            var updated = group
                            updated.defaultThinkingLevel = min(level, maxLevel)
                            store.updateGroup(updated)
                        }
                    )) {
                        ForEach(levels, id: \.self) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .psycheSettingsFlatRow()
                }

                Toggle(isOn: Binding(
                    get: { group.contextLimitTokens != nil },
                    set: { enabled in
                        var updated = group
                        if enabled {
                            updated.contextLimitTokens = updated.lastContextLimitTokens ?? 128_000
                        } else {
                            if let cur = updated.contextLimitTokens {
                                updated.lastContextLimitTokens = cur
                            }
                            updated.contextLimitTokens = nil
                        }
                        store.updateGroup(updated)
                    }
                )) {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "memorychip", tint: .purple)
                        Text("Limit Context Window")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                    }
                }
                .psycheSettingsFlatRow()

                if group.contextLimitTokens != nil {
                    ContextLimitSlider(
                        value: Binding(
                            get: { group.contextLimitTokens },
                            set: { newVal in
                                var updated = group
                                updated.contextLimitTokens = newVal
                                if let v = newVal {
                                    updated.lastContextLimitTokens = v
                                }
                                store.updateGroup(updated)
                            }
                        )
                    )
                    .psycheSettingsFlatRow()
                }
            } header: {
                Text("Session Defaults")
                    .psycheSectionHeaderText()
            } footer: {
                Text("Applied automatically when a new session is bound to this group.")
            }

            // MARK: Danger Zone
            Section {
                Button("Delete Group", role: .destructive) {
                    showDeleteConfirm = true
                }
                .foregroundStyle(PsycheColors.statusErrorText)
                .psycheSettingsFlatRow()
            }
        }
        .psycheSettingsFlatListCanvas()
        .scrollDismissesKeyboard(.immediately)
        .environment(\.editMode, $editMode)
        .sheet(isPresented: $showAddModels) {
            NavigationStack {
                UnifiedModelPicker(config: addModelsConfig())
            }
        }
        .sheet(item: $quotaDetailProviderId) { target in
            QuotaDetailSheet(instanceId: target.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Multi-select picker for adding members to this group.
    @MainActor
    private func addModelsConfig() -> ModelPickerConfig {
        let gid = groupId
        let store = self.store
        let voiceNote: String? = {
            if store.voiceInputGroupId == gid {
                return AppLocalized("This group drives Voice Input — only models that accept audio input are listed.", comment: "Add-models filter note for the bound voice input group")
            }
            if store.voiceOutputGroupId == gid {
                return AppLocalized("This group drives Voice Output — only models that can output audio are listed.", comment: "Add-models filter note for the bound voice output group")
            }
            if store.visionGroupId == gid {
                return AppLocalized("This group describes images for models that cannot see them — only models that accept image input are listed.", comment: "Add-models filter note for the bound vision group")
            }
            return nil
        }()
        return ModelPickerConfig(
            title: "Add Models",
            mode: .multi,
            groupScope: .single(gid),
            existingIds: { Set(store.group(for: gid)?.memberEntryIds ?? []) },
            headerNote: voiceNote,
            showGroups: false,
            onAddMulti: { ids in
                guard var group = store.group(for: gid) else { return }
                group.memberEntryIds.append(contentsOf: ids.sorted())
                store.updateGroup(group, orderReason: "user-add")
            }
        )
    }

    // MARK: - Member Row

    private func memberRow(entry: ModelEntry, group: ModelGroup) -> some View {
        let instance = store.instance(for: entry.providerInstanceId)
        let providerDisabled = instance?.isEnabled == false
        return HStack(spacing: PsycheSpacing.smPlus) {
            providerDot(entry)
                .opacity(providerDisabled ? 0.35 : 1)

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .quotaCapCenter, spacing: PsycheSpacing.xs) {
                    Text(entry.model.displayName)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(providerDisabled ? PsycheColors.textSecondary : PsycheColors.textPrimary)
                        .alignmentGuide(.quotaCapCenter) { $0.quotaCapCenter }
                    if !providerDisabled {
                        ModelQuotaMemberPill(instanceId: entry.providerInstanceId,
                                             modelId: entry.baseModel.id) {
                            quotaDetailProviderId = QuotaSheetTarget(id: entry.providerInstanceId)
                        }
                    }
                }
                if let instance = instance {
                    HStack(spacing: PsycheSpacing.xs) {
                        Text(instance.label)
                        if providerDisabled {
                            Text("·")
                            Text("Provider disabled")
                                .foregroundStyle(PsycheColors.statusWarningText)
                        }
                    }
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                }
            }

            Spacer()

            Text({
                if let instance {
                    let label = instance.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    return label.isEmpty ? instance.providerType.displayName : label
                }
                return entry.model.provider
            }())
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .opacity(providerDisabled ? 0.5 : 1)
        }
    }

    /// Row for the built-in System voice engine (virtual member - not in store.modelEntries).
    private func systemMemberRow(entry: ModelEntry) -> some View {
        let isTTS = entry.model.id == "system-tts"
            || (entry.model.modalityOverride?.contains(.audioOutput) ?? false)
        return HStack(spacing: PsycheSpacing.smPlus) {
            PsycheSettingsIconBadge(
                systemImage: isTTS ? "speaker.wave.2.fill" : "mic.fill",
                tint: .blue
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.model.displayName)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text("iOS built-in, works offline")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
            }

            Spacer()

            PsycheStatusPill("System", tone: .neutral)
        }
    }

    /// Row for a memberEntryId that no longer resolves to a ModelEntry - typically because the provider's
    /// model list changed and dropped this model.
    private func staleMemberRow(entryId: String, group: ModelGroup) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: "exclamationmark.triangle.fill")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("Model no longer available")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                Text(entryId)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button {
                removeMember(entryId: entryId, from: group)
            } label: {
                PsycheIconView(systemName: "trash")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete"))
        }
    }

    @ViewBuilder
    private func providerDot(_ entry: ModelEntry) -> some View {
        Circle()
            .fill(PsycheProviderVisuals.tint(forProviderName: entry.model.provider).color)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }

    private var thinkingIconBadge: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
        return PsycheIconView(.thinking, size: 13)
            .foregroundStyle(PsycheCategoryTint.purple.color)
            .frame(width: PsycheMetrics.Sidebar.iconSize, height: PsycheMetrics.Sidebar.iconSize)
            .background(shape.fill(PsycheColors.bgListIcon))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func removeMember(entryId: String, from group: ModelGroup) {
        var updated = group
        updated.memberEntryIds.removeAll { $0 == entryId }
        clampThinkingLevelIfNeeded(&updated)
        store.updateGroup(updated, orderReason: "user-delete")
    }

    private func moveMember(from source: IndexSet, to destination: Int, in group: ModelGroup) {
        var updated = group
        updated.memberEntryIds.move(fromOffsets: source, toOffset: destination)
        store.updateGroup(updated, orderReason: "user-drag")
    }

    private func deleteMember(at offsets: IndexSet, from group: ModelGroup) {
        var updated = group
        updated.memberEntryIds.remove(atOffsets: offsets)
        clampThinkingLevelIfNeeded(&updated)
        store.updateGroup(updated, orderReason: "user-delete")
    }

    private func clampThinkingLevelIfNeeded(_ group: inout ModelGroup) {
        guard let current = group.defaultThinkingLevel else { return }
        let maxLevel = groupMaxThinkingLevel(group)
        if current > maxLevel {
            group.defaultThinkingLevel = maxLevel
        }
    }

    /// Largest context window across the group's resolvable members.
}

/// Discrete slider for context window limit selection.
private struct ContextLimitSlider: View {
    @Binding var value: Int?

    /// Fixed 7-stop ladder, always shown verbatim regardless of which models (if any) are in the group.
    private let steps: [(label: String, tokens: Int)] = [
        ("32K",  32_000),
        ("64K",  64_000),
        ("128K", 128_000),
        ("200K", 200_000),
        ("400K", 400_000),
        ("1M",   1_000_000),
        (AppLocalized("Unlimited"), Int.max),
    ]

    private var sliderIndex: Double {
        guard let v = value else { return Double(steps.count - 1) }
        if v >= Int.max { return Double(steps.count - 1) }
        let idx = steps.lastIndex(where: { $0.tokens <= v }) ?? 0
        return Double(idx)
    }

    private func indexToValue(_ index: Int) -> Int {
        steps[min(max(index, 0), steps.count - 1)].tokens
    }

    private var currentLabel: String {
        guard let v = value else { return steps.last?.label ?? AppLocalized("Unlimited") }
        if v >= Int.max { return AppLocalized("Unlimited") }
        if let match = steps.first(where: { $0.tokens == v }) { return match.label }
        return "\(v / 1000)K"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
            HStack {
                Text("Max Context")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer()
                Text(currentLabel)
                    .font(PsycheTypography.labelLarge.monospacedDigit())
                    .foregroundStyle(PsycheColors.textAccent)
            }
            Slider(
                value: Binding(
                    get: { sliderIndex },
                    set: { newIndex in
                        value = indexToValue(Int(newIndex.rounded()))
                    }
                ),
                in: 0...Double(steps.count - 1),
                step: 1
            )
            HStack {
                Text(steps.first?.label ?? "32K")
                    .font(PsycheTypography.labelSmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.textTertiary)
                Spacer()
                Text("Unlimited")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
            }
        }
        .padding(.vertical, PsycheSpacing.xs)
    }
}
