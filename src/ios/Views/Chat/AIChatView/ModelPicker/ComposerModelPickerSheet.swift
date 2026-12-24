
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
    }

    @MainActor
    private enum BaseSnapshotCache {
        private(set) static var revision: UInt?
        private static var providerIDs = Set<String>()
        private(set) static var snapshot: BaseSnapshot?

        static func read(revision current: UInt, available: Set<String>) -> BaseSnapshot? {
            guard revision == current, providerIDs == available else { return nil }
            return snapshot
        }

        static func write(_ value: BaseSnapshot, revision current: UInt, available: Set<String>) {
            snapshot = value
            revision = current
            providerIDs = available
        }
    }

    private struct DisplaySnapshot {
        let sections: [ProviderSection]
        let totalMatchCount: Int
    }

    private struct PendingSelection: Identifiable {
        let id = UUID()
        let entry: ModelEntry
        let modalityLabel: String
    }

    /// 120ms debounce keeps a burst of typing to one filter pass; mirrors the
    /// legacy picker so search responsiveness feels the same.
    private static let searchDebounce: Duration = .milliseconds(120)
    private static let maxSearchResults = 150

    // MARK: - Current selection

    private var currentEntryId: String? {
        vm.resolveCurrentEntry()?.id
    }

    private var currentSelectionSummary: String? {
        vm.resolveCurrentEntry()?.model.displayName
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
                pendingNonTextOutput = nil
                bindToEntry(entry)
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
        .onChange(of: store.authRevision) { _ in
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
            if snapshot.sections.isEmpty && snapshot.totalMatchCount == 0 {
                emptyState(isSearching: !trimmedQuery.isEmpty)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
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
                .scrollDismissesKeyboard(.immediately)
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
            if !isSearching {
                Button("Settings") {
                    onDismiss()
                    DeepLinkCoordinator.shared.pendingSettingsTarget = .providers
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xl)
        .padding(.vertical, PsycheSpacing.xl)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Providers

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
            modelRow(entry)
        }
    }

    // MARK: - Model row

    private func modelRow(_ entry: ModelEntry) -> some View {
        let isSelected = currentEntryId == entry.id
        let supportsReasoning = entry.model.supportsReasoning == true
        let symbol = monochromeSymbol(for: entry.displayTraits.iconSymbol)

        return Button {
            handleEntryTap(entry)
        } label: {
            HStack(spacing: PsycheSpacing.smPlus) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(PsycheColors.bgUserBubble)
                    PsycheIconView(systemName: symbol, size: 14)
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
        // Keychain synchronization can unlock a provider without a config write.
        let available = Set(store.instances.lazy.filter { $0.isEnabled && $0.hasAnyCredential }.map(\.id))
        if let cached = BaseSnapshotCache.read(revision: revision, available: available) {
            base = cached
            applyFilter(query: trimmedQuery, base: cached)
            return
        }
        let base = buildBase(available: available)
        BaseSnapshotCache.write(base, revision: revision, available: available)
        self.base = base
        applyFilter(query: trimmedQuery, base: base)
    }

    private func applyFilter(query: String, base: BaseSnapshot? = nil) {
        guard let base = base ?? self.base else {
            displayed = nil
            return
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            displayed = DisplaySnapshot(sections: base.sections, totalMatchCount: 0)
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
        displayed = DisplaySnapshot(sections: capped, totalMatchCount: totalMatches)
    }

    private func buildBase(available: Set<String>) -> BaseSnapshot {
        let enabledEntries = store.modelEntries.filter { entry in
            !entry.isHidden && available.contains(entry.providerInstanceId)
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
        return BaseSnapshot(sections: sections)
    }

    // MARK: - Non-text output guard

    private func nonTextOutputLabel(for model: LLMModel) -> String? {
        guard let modality = model.modalityOverride else { return nil }
        if modality.contains(.imageOutput) { return AppLocalized("image") }
        if modality.contains(.audioOutput) { return AppLocalized("audio") }
        if modality.contains(.videoOutput) { return AppLocalized("video") }
        return nil
    }

    private func handleEntryTap(_ entry: ModelEntry) {
        if let label = nonTextOutputLabel(for: entry.model) {
            pendingNonTextOutput = PendingSelection(
                entry: entry,
                modalityLabel: label
            )
            return
        }
        bindToEntry(entry)
    }

    private func resolveSessionId() async -> String? {
        if let sessionId { return sessionId }
        let created = await ensureSessionId()
        return created.isEmpty ? nil : created
    }

    private func bindToEntry(_ entry: ModelEntry) {
        guard !isBinding else { return }
        isBinding = true
        Task { @MainActor in
            defer { isBinding = false }
            guard let sid = await resolveSessionId() else { return }
            guard store.availableEntry(entry.id) != nil else {
                refreshBase()
                return
            }
            let source = entry.sessionSource
            let existing = store.binding(for: sid)
            let binding = SessionModelBinding(
                sessionId: sid,
                primarySource: source,
                subModelSource: existing?.subModelSource
            )
            store.setBinding(binding, for: sid)
            let info: [String: Any] = ["sessionId": sid]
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
