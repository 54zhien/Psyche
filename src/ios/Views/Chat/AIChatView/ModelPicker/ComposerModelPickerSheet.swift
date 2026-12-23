//
//  ComposerModelPickerSheet.swift
//  Psyche - new composer model picker (content of the pull-up glass sheet)
//
//  A fresh, flat monochrome picker built for the glass sheet: a compact header,
//  an inline search field, the Thinking Intensity tier strip (when the current
//  model reasons), Model Groups, then models grouped by provider instance.
//
//  Selection semantics intentionally MIRROR SessionModelPicker (the legacy
//  sheet) exactly, because that code owns the session-binding side effects:
//  - Provider ordering: ProviderType.allCases, then `store.instances` order;
//    models inside a provider follow `sortedByReleaseRank`.
//  - Search: debounced 120ms, same `ModelSearchScorer` ranking + 150-row cap
//    and the same "Showing the %d best matches of %d" footer.
//  - Group tap resolves through `ModelGroupRouter`; a non-text-output model
//    (image/audio/video output) asks for confirmation with the same copy.
//  - Binding creates the session if needed, preserves `subModelSource`, applies
//    the group's default thinking level, posts `.sessionModelBindingChanged`,
//    updates the chat session's model id, then collapses the sheet.
//
//  Unlike the legacy sheet, tapping a row never presents a system sheet; the
//  host owns dismissal (`onDismiss` collapses the pull-up sheet) and the user
//  cannot tap outside / tap the handle to close.
//

import SwiftUI

struct ComposerModelPickerSheet: View {
    let vm: AIChatViewModel
    let sessionId: String?
    let ensureSessionId: () async -> String
    let onDismiss: () -> Void

    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var searchText = ""
    @State private var debouncedSearch = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var base: BaseSnapshot?
    @State private var displayed: DisplaySnapshot?
    @State private var expandedGroupIds: Set<String> = []
    @State private var pendingNonTextOutput: PendingSelection?
    @State private var isBinding = false

    init(
        vm: AIChatViewModel,
        sessionId: String?,
        ensureSessionId: @escaping () async -> String,
        onDismiss: @escaping () -> Void
    ) {
        self.vm = vm
        self.sessionId = sessionId
        self.ensureSessionId = ensureSessionId
        self.onDismiss = onDismiss
    }

    // MARK: - Snapshots

    private struct ProviderSection: Identifiable {
        let instance: ProviderInstance
        let entries: [ModelEntry]
        var id: String { instance.id }
    }

    private struct BaseSnapshot {
        let sections: [ProviderSection]
        let groups: [ModelGroup]
        let entriesById: [String: ModelEntry]
        let enabledInstanceIds: Set<String>
    }

    /// The provider roster is shared between chat sessions. Keep one immutable
    /// snapshot for the current provider revision so reopening this sheet does
    /// not re-sort the entire model catalog on the first pull frame.
    @MainActor
    private enum BaseSnapshotCache {
        private(set) static var revision: UInt?
        private(set) static var snapshot: BaseSnapshot?

        static func read(revision current: UInt) -> BaseSnapshot? {
            guard revision == current else { return nil }
            return snapshot
        }

        static func write(_ value: BaseSnapshot, revision current: UInt) {
            snapshot = value
            revision = current
        }
    }

    private struct DisplaySnapshot {
        let sections: [ProviderSection]
        let groups: [ModelGroup]
        let totalMatchCount: Int
    }

    private struct PendingSelection: Identifiable {
        let id = UUID()
        let entry: ModelEntry
        let group: ModelGroup?
        let modalityLabel: String
        let isGroupBind: Bool
    }

    /// 120ms debounce keeps a burst of typing to one filter pass; mirrors the
    /// legacy picker so search responsiveness feels the same.
    private static let searchDebounce: Duration = .milliseconds(120)
    private static let maxSearchResults = 150

    // MARK: - Current selection (mirrors SessionModelPicker)

    private var currentEntryId: String? {
        guard let sid = sessionId,
              let binding = store.binding(for: sid) else { return nil }
        switch binding.primarySource {
        case .directEntry(let entryId, _): return entryId
        case .group(_, let resolvedEntryId): return resolvedEntryId
        }
    }

    private var currentGroupId: String? {
        guard let sid = sessionId else { return store.defaultPrimaryGroupId }
        guard let binding = store.binding(for: sid) else {
            return store.defaultPrimaryGroupId
        }
        if case .group(let groupId, _) = binding.primarySource {
            return groupId
        }
        return nil
    }

    private var currentSelectionSummary: String? {
        guard let currentEntryId, let entry = store.entry(for: currentEntryId) else { return nil }
        if let currentGroupId, let group = store.group(for: currentGroupId) {
            return "\(group.name) · \(entry.model.displayName)"
        }
        return entry.model.displayName
    }

    private var trimmedQuery: String {
        debouncedSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchField
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.top, PsycheSpacing.sm)

            ComposerThinkingSection(vm: vm)

            Divider()
                .overlay(PsycheColors.separator.opacity(0.7))
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.top, PsycheSpacing.smPlus)

            listContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert(
            AppLocalized("This model may not work as an Agent"),
            isPresented: Binding(
                get: { pendingNonTextOutput != nil },
                set: { if !$0 { pendingNonTextOutput = nil } }
            ),
            presenting: pendingNonTextOutput
        ) { selection in
            Button(AppLocalized("Choose another model"), role: .cancel) {
                pendingNonTextOutput = nil
            }
            Button(AppLocalized("Use anyway")) {
                let entry = selection.entry
                let group = selection.group
                let isGroupBind = selection.isGroupBind
                pendingNonTextOutput = nil
                if isGroupBind, let group {
                    bindToGroup(group)
                } else {
                    bindToEntry(entry, inGroup: group)
                }
            }
        } message: { selection in
            Text(AppLocalized("\(selection.entry.model.displayName) outputs \(selection.modalityLabel) and usually can't drive an Agent task. Pick a text-output model for the session, or add this model to Available Models in Agent Loop so the agent can call it via psyche-model-use when it needs to generate \(selection.modalityLabel)."))
        }
        .onAppear {
            refreshBase()
        }
        .onChange(of: searchText) { newValue in
            scheduleSearch(newValue)
        }
        .onChange(of: store.configRevision) { _ in
            refreshBase()
        }
        .onDisappear {
            searchDebounceTask?.cancel()
        }
    }

    // MARK: - Header & Search

    private var header: some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            ZStack {
                RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                    .fill(PsycheColors.bgUserBubble)
                PsycheIconView(.cpu, size: 17)
                    .foregroundStyle(PsycheColors.iconSecondary)
            }
            .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text("Models")
                    .font(PsycheTypography.titleLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let currentSelectionSummary {
                    Text(verbatim: currentSelectionSummary)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            if isBinding {
                ProgressView()
                    .controlSize(.small)
                    .tint(PsycheColors.iconSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .padding(.top, PsycheSpacing.xs)
    }

    private var searchField: some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(.search, size: 15)
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)

            TextField("Search models", text: $searchText)
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .tint(PsycheColors.textPrimary)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel(Text("Search models"))

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    PsycheIconView(.closeCircleFilled, size: 17)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, PsycheSpacing.md)
        .frame(height: 36)
        .background {
            Capsule(style: .continuous)
                .fill(PsycheColors.bgUserBubble)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
        .contentShape(Capsule(style: .continuous))
    }

    // MARK: - List

    @ViewBuilder
    private var listContent: some View {
        if let snapshot = displayed {
            if snapshot.groups.isEmpty && snapshot.sections.isEmpty && snapshot.totalMatchCount == 0 {
                emptyState(isSearching: !trimmedQuery.isEmpty)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        if !snapshot.groups.isEmpty {
                            groupSection(snapshot.groups)
                        }
                        ForEach(snapshot.sections) { section in
                            providerSection(section)
                        }
                        if !trimmedQuery.isEmpty && snapshot.totalMatchCount > Self.maxSearchResults {
                            Text(String(
                                format: AppLocalized("Showing the %d best matches of %d. Type more to narrow the search."),
                                Self.maxSearchResults,
                                snapshot.totalMatchCount
                            ))
                            .font(PsycheTypography.bodySmall.monospacedDigit())
                            .foregroundStyle(PsycheColors.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .multilineTextAlignment(.center)
                            .padding(.top, PsycheSpacing.sm)
                        }
                    }
                    .padding(.horizontal, PsycheSpacing.md)
                    .padding(.top, PsycheSpacing.xs)
                    .padding(.bottom, PsycheSpacing.lg)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        } else {
            loadingState
        }
    }

    private var loadingState: some View {
        VStack(spacing: PsycheSpacing.sm) {
            ProgressView()
                .controlSize(.small)
                .tint(PsycheColors.iconSecondary)
            Text("Loading models...")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, PsycheSpacing.xl)
        .accessibilityElement(children: .combine)
    }

    private func emptyState(isSearching: Bool) -> some View {
        // Reuses the legacy picker's empty-state copy (already localized) so
        // the new sheet and the rest of the app speak the same words. Typed as
        // LocalizedStringKey so a ternary never resolves to verbatim Text(String).
        let title: LocalizedStringKey = isSearching ? "No results" : "No models available"
        let subtitle: LocalizedStringKey = isSearching
            ? "Try a different search term."
            : "Configure providers in Settings to see models here."
        return VStack(spacing: PsycheSpacing.xsPlus) {
            PsycheIconView(isSearching ? .search : .cpu, size: 22)
                .foregroundStyle(PsycheColors.iconTertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textPrimary)
            Text(subtitle)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xl)
        .padding(.vertical, PsycheSpacing.xl)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Groups

    @ViewBuilder
    private func groupSection(_ groups: [ModelGroup]) -> some View {
        sectionHeader(Text("Model Groups"))
        ForEach(groups) { group in
            groupRow(group)
            if expandedGroupIds.contains(group.id) {
                groupMemberRows(group)
            }
        }
    }

    private func groupRow(_ group: ModelGroup) -> some View {
        let isSelected = currentGroupId == group.id
        let activeEntry: ModelEntry? = {
            guard isSelected, let eid = currentEntryId else { return nil }
            return store.entry(for: eid)
        }()
        let visibleMembers = visibleMemberEntries(for: group)
        let isExpanded = expandedGroupIds.contains(group.id)

        return HStack(spacing: PsycheSpacing.xs) {
            Button {
                handleGroupTap(group)
            } label: {
                HStack(spacing: PsycheSpacing.smPlus) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(PsycheColors.bgUserBubble)
                        PsycheIconView(.navModelGroups, size: 15)
                            .foregroundStyle(PsycheColors.iconSecondary)
                    }
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: group.name)
                            .font(PsycheTypography.bodyMedium.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)
                        if let activeEntry {
                            Text(verbatim: activeEntry.model.displayName)
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(1)
                        } else if visibleMembers.isEmpty {
                            Text("No models")
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textTertiary)
                        } else {
                            Text(AppLocalized("\(visibleMembers.count) models"))
                                .font(PsycheTypography.labelSmall.monospacedDigit())
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isSelected {
                        PsycheIconView(.checkCircleFilled, size: 18)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, PsycheSpacing.smPlus)
                .frame(minHeight: 48)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isSelected ? PsycheColors.bgUserBubble : Color.clear)
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(isBinding)
            .accessibilityLabel(Text(verbatim: group.name))
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if !group.memberEntryIds.isEmpty {
                Button {
                    withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                        if isExpanded {
                            expandedGroupIds.remove(group.id)
                        } else {
                            expandedGroupIds.insert(group.id)
                        }
                    }
                } label: {
                    PsycheIconView(systemName: isExpanded ? "chevron.up" : "chevron.down", size: 11, fallbackWeight: .semibold)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: 32, height: 32)
                        .background(PsycheColors.bgUserBubble, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(isExpanded ? Text("Hide") : Text("Show"))
            }
        }
    }

    @ViewBuilder
    private func groupMemberRows(_ group: ModelGroup) -> some View {
        let members = visibleMemberEntries(for: group)
        if members.isEmpty {
            Text("No models")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textTertiary)
                .padding(.leading, 46)
                .padding(.vertical, PsycheSpacing.sm)
        } else {
            ForEach(members) { entry in
                modelRow(entry, inGroup: group)
                    .padding(.leading, PsycheSpacing.xl)
            }
        }
    }

    // MARK: - Provider sections

    @ViewBuilder
    private func providerSection(_ section: ProviderSection) -> some View {
        HStack(spacing: PsycheSpacing.xs) {
            Text(verbatim: section.instance.label)
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if section.instance.providerType.displayName != section.instance.label {
                Text(verbatim: section.instance.providerType.displayName)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: PsycheSpacing.xs)
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.top, PsycheSpacing.sm)
        .padding(.bottom, PsycheSpacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(Text(verbatim: section.instance.label))

        ForEach(section.entries) { entry in
            modelRow(entry, inGroup: nil)
        }
    }

    // MARK: - Model row

    private func modelRow(_ entry: ModelEntry, inGroup group: ModelGroup?) -> some View {
        let isSelected: Bool = {
            guard let eid = currentEntryId else { return false }
            if let group {
                return currentGroupId == group.id && eid == entry.id
            }
            return currentGroupId == nil && eid == entry.id
        }()
        let supportsReasoning = entry.model.supportsReasoning == true
        let symbol = monochromeSymbol(for: entry.displayTraits.iconSymbol)

        return Button {
            handleEntryTap(entry, inGroup: group)
        } label: {
            HStack(spacing: PsycheSpacing.smPlus) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(PsycheColors.bgUserBubble)
                    PsycheIconView(systemName: symbol, size: 14, fallbackWeight: .medium)
                        .foregroundStyle(supportsReasoning ? PsycheColors.iconPrimary : PsycheColors.iconSecondary)
                }
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: entry.model.displayName)
                        .font(PsycheTypography.bodyMedium.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: entry.model.id)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if supportsReasoning {
                    PsycheIconView(.thinking, size: 13)
                        .foregroundStyle(PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                }

                if isSelected {
                    PsycheIconView(.checkCircleFilled, size: 18)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PsycheSpacing.smPlus)
            .frame(minHeight: 46)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? PsycheColors.bgUserBubble : Color.clear)
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(isBinding)
        .accessibilityLabel(Text(verbatim: entry.model.displayName))
        .accessibilityValue(Text(verbatim: entry.model.id))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sectionHeader(_ title: Text) -> some View {
        title
            .font(PsycheTypography.labelMedium)
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.smPlus)
            .padding(.top, PsycheSpacing.sm)
            .padding(.bottom, PsycheSpacing.xxs)
            .accessibilityAddTraits(.isHeader)
    }

    /// The picker is monochrome by design: map the trait's SF Symbol down to a
    /// neutral glyph family, keeping the modality meaning without provider
    /// colors leaking into the glass surface.
    private func monochromeSymbol(for traitSymbol: String) -> String {
        switch traitSymbol {
        case "circle.fill", "cpu": return "cpu"
        case "speaker.wave.2", "speaker.wave.2.fill": return "speaker.wave.2"
        case "waveform.badge.mic", "mic.fill": return "waveform.badge.mic"
        case "photo": return "photo"
        default: return "cpu"
        }
    }

    private func visibleMemberEntries(for group: ModelGroup) -> [ModelEntry] {
        guard let base else { return [] }
        return group.memberEntryIds.compactMap { entryId in
            // The fast map covers the normal visible roster. Fall back for
            // virtual System entries and stale/disabled references, matching
            // ProviderConfigStore's legacy lookup behavior.
            guard let entry = base.entriesById[entryId] ?? store.entry(for: entryId), !entry.isHidden else { return nil }
            let isEnabled = base.enabledInstanceIds.contains(entry.providerInstanceId)
                || store.instance(for: entry.providerInstanceId)?.isEnabled == true
            guard isEnabled else { return nil }
            return entry
        }
    }

    // MARK: - Search & snapshots

    private func scheduleSearch(_ newValue: String) {
        searchDebounceTask?.cancel()
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            debouncedSearch = ""
            applyFilter(query: "")
            return
        }
        searchDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: Self.searchDebounce)
            guard !Task.isCancelled else { return }
            debouncedSearch = trimmed
            applyFilter(query: trimmed)
        }
    }

    private func refreshBase() {
        let revision = store.configRevision
        if let cached = BaseSnapshotCache.read(revision: revision) {
            base = cached
            applyFilter(query: trimmedQuery, base: cached)
            return
        }
        let base = buildBase()
        BaseSnapshotCache.write(base, revision: revision)
        self.base = base
        applyFilter(query: trimmedQuery, base: base)
    }

    private func applyFilter(query: String, base: BaseSnapshot? = nil) {
        guard let base = base ?? self.base else {
            displayed = nil
            return
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let groups: [ModelGroup] = {
            guard !query.isEmpty else { return base.groups }
            return base.groups.filter { ModelSearchScorer.score($0.name, query: query) > 0 }
        }()
        guard !query.isEmpty else {
            displayed = DisplaySnapshot(sections: base.sections, groups: groups, totalMatchCount: 0)
            return
        }

        var filtered: [ProviderSection] = []
        for section in base.sections {
            // A provider-name hit keeps the whole provider list, same as the
            // legacy picker (self-hosted labels are often the only useful text).
            if ModelSearchScorer.score(section.instance.label, query: query) > 0 {
                filtered.append(section)
                continue
            }
            let scored: [(entry: ModelEntry, score: Int)] = section.entries.compactMap { entry in
                let score = ModelSearchScorer.bestScore(
                    of: [entry.model.displayName, entry.model.id],
                    query: query
                )
                return score > 0 ? (entry, score) : nil
            }
            guard !scored.isEmpty else { continue }
            let ranked = scored.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return ProviderConfigStore.releaseRankOrder(a.entry, b.entry)
            }.map(\.entry)
            filtered.append(ProviderSection(instance: section.instance, entries: ranked))
        }

        let totalMatches = filtered.reduce(0) { $0 + $1.entries.count }
        var capped: [ProviderSection] = []
        var remaining = Self.maxSearchResults
        for section in filtered {
            if remaining <= 0 { break }
            if section.entries.count <= remaining {
                capped.append(section)
                remaining -= section.entries.count
            } else {
                capped.append(ProviderSection(
                    instance: section.instance,
                    entries: Array(section.entries.prefix(remaining))
                ))
                remaining = 0
            }
        }
        displayed = DisplaySnapshot(sections: capped, groups: groups, totalMatchCount: totalMatches)
    }

    private func buildBase() -> BaseSnapshot {
        let enabledInstanceIds = Set(store.instances.lazy.filter(\.isEnabled).map(\.id))
        let enabledEntries = store.modelEntries.filter { entry in
            !entry.isHidden && enabledInstanceIds.contains(entry.providerInstanceId)
        }
        let grouped = Dictionary(grouping: enabledEntries, by: { $0.providerInstanceId })
        var sections: [ProviderSection] = []
        var seen = Set<String>()
        for type in ProviderType.allCases {
            for instance in store.instances where instance.isEnabled && instance.providerType == type {
                guard !seen.contains(instance.id) else { continue }
                seen.insert(instance.id)
                if let entries = grouped[instance.id], !entries.isEmpty {
                    sections.append(ProviderSection(
                        instance: instance,
                        entries: ProviderConfigStore.sortedByReleaseRank(entries)
                    ))
                }
            }
        }
        var entriesById: [String: ModelEntry] = [:]
        entriesById.reserveCapacity(enabledEntries.count)
        for entry in enabledEntries where entriesById[entry.id] == nil {
            entriesById[entry.id] = entry
        }
        return BaseSnapshot(
            sections: sections,
            groups: store.modelGroups,
            entriesById: entriesById,
            enabledInstanceIds: enabledInstanceIds
        )
    }

    // MARK: - Non-text output guard (mirrors SessionModelPicker)

    private func nonTextOutputLabel(for model: LLMModel) -> String? {
        guard let modality = model.modalityOverride else { return nil }
        if modality.contains(.imageOutput) { return AppLocalized("image") }
        if modality.contains(.audioOutput) { return AppLocalized("audio") }
        if modality.contains(.videoOutput) { return AppLocalized("video") }
        return nil
    }

    private func handleEntryTap(_ entry: ModelEntry, inGroup group: ModelGroup? = nil) {
        if let label = nonTextOutputLabel(for: entry.model) {
            pendingNonTextOutput = PendingSelection(
                entry: entry,
                group: group,
                modalityLabel: label,
                isGroupBind: false
            )
            return
        }
        bindToEntry(entry, inGroup: group)
    }

    private func handleGroupTap(_ group: ModelGroup) {
        guard let sid = sessionId,
              let resolvedEntryId = ModelGroupRouter.resolve(group: group, sessionId: sid, store: store),
              let resolvedEntry = store.entry(for: resolvedEntryId) else {
            bindToGroup(group)
            return
        }
        if let label = nonTextOutputLabel(for: resolvedEntry.model) {
            pendingNonTextOutput = PendingSelection(
                entry: resolvedEntry,
                group: group,
                modalityLabel: label,
                isGroupBind: true
            )
            return
        }
        bindToGroup(group)
    }

    // MARK: - Session binding (same side effects as SessionModelPicker)

    private func resolveSessionId() async -> String? {
        if let sessionId { return sessionId }
        let created = await ensureSessionId()
        return created.isEmpty ? nil : created
    }

    private func bindToGroup(_ group: ModelGroup) {
        guard !isBinding else { return }
        isBinding = true
        Task { @MainActor in
            defer { isBinding = false }
            guard let sid = await resolveSessionId() else { return }
            let resolvedEntryId = ModelGroupRouter.resolve(group: group, sessionId: sid, store: store) ?? ""
            let source = SessionModelSource.group(groupId: group.id, resolvedEntryId: resolvedEntryId)
            let existing = store.binding(for: sid)
            let binding = SessionModelBinding(
                sessionId: sid,
                primarySource: source,
                subModelSource: existing?.subModelSource
            )
            store.setBinding(binding, for: sid)
            if let thinkLevel = group.defaultThinkingLevel {
                var cfg = store.inferenceConfig(for: sid) ?? SessionInferenceConfig()
                cfg.thinkingLevel = thinkLevel
                store.setInferenceConfig(cfg, for: sid)
            }
            NotificationCenter.default.post(
                name: .sessionModelBindingChanged,
                object: nil,
                userInfo: ["groupId": group.id, "sessionId": sid]
            )
            if let entry = store.entry(for: resolvedEntryId) {
                await ChatStore.shared.updateSessionModelId(sid, modelId: entry.model.id)
            }
            onDismiss()
        }
    }

    private func bindToEntry(_ entry: ModelEntry, inGroup group: ModelGroup? = nil) {
        guard !isBinding else { return }
        isBinding = true
        Task { @MainActor in
            defer { isBinding = false }
            guard let sid = await resolveSessionId() else { return }
            let source: SessionModelSource
            if let group {
                source = .group(groupId: group.id, resolvedEntryId: entry.id)
            } else {
                source = .directEntry(modelEntryId: entry.id)
            }
            let existing = store.binding(for: sid)
            let binding = SessionModelBinding(
                sessionId: sid,
                primarySource: source,
                subModelSource: existing?.subModelSource
            )
            store.setBinding(binding, for: sid)
            if let group, let thinkLevel = group.defaultThinkingLevel {
                var cfg = store.inferenceConfig(for: sid) ?? SessionInferenceConfig()
                cfg.thinkingLevel = thinkLevel
                store.setInferenceConfig(cfg, for: sid)
            }
            var info: [String: Any] = ["sessionId": sid]
            if let group { info["groupId"] = group.id }
            NotificationCenter.default.post(
                name: .sessionModelBindingChanged,
                object: nil,
                userInfo: info
            )
            await ChatStore.shared.updateSessionModelId(sid, modelId: entry.model.id)
            onDismiss()
        }
    }
}

/// Keeps the rapidly changing chat view model out of the provider list's
/// observation graph. Streaming and voice state updates should refresh this
/// small controls strip without rebuilding or diffing every model row.
private struct ComposerThinkingSection: View {
    @ObservedObject var vm: AIChatViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    var body: some View {
        if !vm.availableThinkingLevels.isEmpty,
           vm.currentThinkingLevel.isEnabled || vm.currentModelSupportsReasoning {
            let levels: [ThinkingLevel] = [.off] + vm.availableThinkingLevels
            let current = vm.currentThinkingLevel
            VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(.thinking, size: 15)
                        .foregroundStyle(current.isEnabled ? PsycheColors.iconPrimary : PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                    Text("Thinking Intensity")
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Spacer(minLength: PsycheSpacing.sm)
                    Text(verbatim: current.displayName)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        ForEach(levels, id: \.self) { level in
                            let isSelected = (level == .off) ? !current.isEnabled : (current == level)
                            Button {
                                guard !isSelected else { return }
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                                    vm.setThinkingLevel(level)
                                }
                            } label: {
                                Text(verbatim: level.displayName)
                                    .font(PsycheTypography.labelMedium)
                                    .foregroundStyle(isSelected ? PsycheColors.interactivePrimaryLabel : PsycheColors.textPrimary)
                                    .padding(.horizontal, PsycheSpacing.md)
                                    .frame(minHeight: 32)
                                    .background {
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? PsycheColors.interactivePrimaryBg : PsycheColors.bgUserBubble)
                                    }
                                    .overlay {
                                        if !isSelected {
                                            Capsule(style: .continuous)
                                                .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .contentShape(Capsule(style: .continuous))
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                            .accessibilityLabel(Text(verbatim: level.displayName))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, PsycheSpacing.xxs)
                }
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, PsycheSpacing.smPlus)
        }
    }
}
