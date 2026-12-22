import SwiftUI
import AVFoundation

private let pickerLog = AppLogger(category: "UnifiedPicker")

// MARK: - Virtual System Voice Entries

extension ModelEntry {
    /// System ASR - Online (server-based / cloud).
    static let systemASROnline = ModelEntry(
        uuid: "system-asr-online",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr-online",
            displayName: AppLocalized("System Recognition (Online)", comment: "Built-in cloud ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    /// System ASR - Offline (on-device).
    static let systemASROffline = ModelEntry(
        uuid: "system-asr-offline",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr-offline",
            displayName: AppLocalized("System Recognition (Offline)", comment: "Built-in on-device ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    /// Legacy/default ASR entry (maps to Offline-preferred behavior).
    static let systemASR = ModelEntry(
        uuid: "system-asr",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr",
            displayName: AppLocalized("System Speech Recognition", comment: "Built-in ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    static let systemTTS = ModelEntry(
        uuid: "system-tts",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-tts",
            displayName: AppLocalized("System Voice (Auto)", comment: "Built-in TTS auto-by-language option"),
            provider: "system",
            modalityOverride: [.audioOutput]
        ),
        isHidden: true
    )

    /// One selectable ModelEntry per filtered Apple TTS voice (Stage 1).
    @MainActor
    static func systemTTSVoiceEntries() -> [ModelEntry] {
        SystemVoiceCatalog.ttsModels().map { model in
            ModelEntry(
                providerInstanceId: SystemVoiceProvider.builtinProviderId,
                model: model,
                isHidden: true
            )
        }
    }
}

// MARK: - ModelPickerConfig

struct ModelPickerConfig {
    var title: LocalizedStringKey = "Select Model"
    var mode: Mode = .single
    /// `.settings` adopts the Settings page's outlined-card surface for the composer sheet.
    var chrome: Chrome = .standard

    var explicitPreferModality: [ModelModality]?

    var groupScope: GroupScope = .all

    var candidateFilter: ((ModelEntry) -> Bool)?
    var isDisabled: ((ModelEntry) -> Bool)?
    var existingIds: (@MainActor () -> Set<String>)?
    var headerNote: String?
    var showGroups: Bool = true
    var showCreateGroup: Bool = false
    var createGroupDirection: VoiceDirection?
    var dismissOnSelect: Bool = true

    var currentEntryId: (@MainActor () -> String?)?
    var currentGroupId: (@MainActor () -> String?)?

    var onSelect: (@MainActor (ModelEntry) -> Void)?
    var onSelectGroup: (@MainActor (ModelGroup) -> Void)?
    /// Tap on a member row inside an expanded group.
    var onSelectInGroup: (@MainActor (ModelEntry, ModelGroup) -> Void)?
    var onAddMulti: (@MainActor (Set<String>) -> Void)?

    enum Mode { case single, multi }
    enum Chrome { case standard, settings }
    enum GroupScope {
        case all
        case single(String?)
        case none
    }

    @MainActor
    var effectivePreferModality: [ModelModality]? {
        if let explicit = explicitPreferModality { return explicit }
        guard case .single(let groupId) = groupScope, let gid = groupId else { return nil }
        let store = ProviderConfigStore.shared
        if gid == store.voiceInputGroupId  { return [.audioInput] }
        if gid == store.voiceOutputGroupId { return [.audioOutput] }
        if gid == store.visionGroupId      { return [.imageInput] }
        return nil
    }

    // MARK: - Factory Methods

    /// Whether `model` can serve the voice direction: dedicated voice model OR multimodal with the required
    /// audio modality (chat-based transcription).
    private static func canServe(_ model: LLMModel, direction: VoiceDirection) -> Bool {
        direction == .input ? model.isVoiceInputCandidate : model.isVoiceOutputCandidate
    }

    @MainActor
    static func voiceInput() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Input",
            mode: .single,
            explicitPreferModality: [.audioInput],
            groupScope: .single(store.voiceInputGroupId),
            isDisabled: { !canServe($0.model, direction: .input) },
            showCreateGroup: true,
            createGroupDirection: .input,
            currentEntryId: {
                if let sel = selection.inputEntryId { return sel }
                return store.voiceInputGroupId == nil ? VoiceProviderResolver.systemEntryId : nil
            },
            currentGroupId: {
                selection.inputEntryId == nil ? store.voiceInputGroupId : nil
            },
            onSelect: { entry in
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    let eid = entry.id
                    selection.inputEntryId = (eid.hasSuffix("/system-asr-online")
                        || eid.hasSuffix("/system-asr-offline")) ? eid : VoiceProviderResolver.systemEntryId
                } else {
                    selection.inputEntryId = entry.id
                }
            },
            onSelectGroup: { group in
                let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
                if let e = entries.first(where: { canServe($0.model, direction: .input) }) ?? entries.first {
                    selection.inputEntryId = e.id
                }
            }
        )
    }

    @MainActor
    static func voiceOutput() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Output",
            mode: .single,
            explicitPreferModality: [.audioOutput],
            groupScope: .single(store.voiceOutputGroupId),
            isDisabled: { !canServe($0.model, direction: .output) },
            showCreateGroup: true,
            createGroupDirection: .output,
            currentEntryId: {
                if let sel = selection.outputEntryId { return sel }
                return store.voiceOutputGroupId == nil ? VoiceProviderResolver.systemEntryId : nil
            },
            currentGroupId: {
                selection.outputEntryId == nil ? store.voiceOutputGroupId : nil
            },
            onSelect: { entry in
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    selection.outputEntryId = VoiceProviderResolver.selectedSystemVoiceId(entry.id) != nil
                        ? entry.id
                        : VoiceProviderResolver.systemEntryId
                } else {
                    selection.outputEntryId = entry.id
                }
                VoiceOutputPlayer.shared.resetActiveModel()
            },
            onSelectGroup: { group in
                let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
                if let e = entries.first(where: { canServe($0.model, direction: .output) }) ?? entries.first {
                    selection.outputEntryId = e.id
                }
                VoiceOutputPlayer.shared.resetActiveModel()
            }
        )
    }

    @MainActor
    static func agentLoopAddModels() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        return ModelPickerConfig(
            mode: .multi,
            groupScope: .none,
            existingIds: {
                let entries = Set(store.agentLoopModelEntryIds)
                let groupEntryIds = Set(store.agentLoopGroupIds.compactMap { store.group(for: $0) }.flatMap(\.memberEntryIds))
                return entries.union(groupEntryIds)
            },
            onAddMulti: { ids in for id in ids.sorted() { store.addAgentLoopEntry(id) } }
        )
    }
}

// MARK: - UnifiedModelPicker

struct UnifiedModelPicker: View {
    let config: ModelPickerConfig
    @ObservedObject private var store = ProviderConfigStore.shared
    /// Observed so the System voice rows rebuild when the available-voices roster changes (Enhanced/Premium
    /// pack download, Personal Voice creation).
    @ObservedObject private var systemVoiceRoster = SystemVoiceRoster.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var searchText = ""
    @State private var capabilityFilter: CapabilityFilter = .all
    /// The query the LIST actually filters on (GH#271).
    @State private var debouncedSearch = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedEntryIds: Set<String> = []
    @State private var expandedGroupIds: Set<String> = []
    @State private var collapsedInstanceIds: Set<String> = []
    @State private var collapseSeeded = false
    @State private var showCreateGroupSheet = false
    /// Presents the full Model Groups management page (Settings → Model Groups) on top of the picker via
    /// the "Edit" affordance in the group section header.
    @State private var showGroupsManager = false
    /// The model row whose Quick Test sheet is open (nil = none).
    @State private var quickTestEntry: ModelEntry?
    /// The provider whose detail page is open from its section header's edit button (nil = none).
    @State private var editingProvider: ProviderEditTarget?
    /// The provider whose quota detail sheet is open from its header pill.
    @State private var quotaDetailProvider: ProviderEditTarget?

    /// Identifiable wrapper so `.sheet(item:)` can drive the provider detail page.
    struct ProviderEditTarget: Identifiable, Equatable { let id: String }

    /// The instance a section header's edit button may open, or nil when there is none: only a provider
    /// saved in the store has a detail page.
    static func providerEditTarget(forSectionInstanceId id: String,
                                   storedInstanceIds: [String]) -> ProviderEditTarget? {
        guard !id.isEmpty,
              id != SystemVoiceProvider.builtinProviderId,
              !id.hasPrefix(SystemVoiceProvider.builtinProviderId + "/"),
              storedInstanceIds.contains(id) else { return nil }
        return ProviderEditTarget(id: id)
    }

    @State private var sections: [InstanceSection]?
    /// The `configRevision` the current `sections` were built from, so a refresh that produces identical
    /// input can skip re-publishing (and re-rendering).
    @State private var sectionsRevision: UInt?
    @State private var refreshTask: Task<Void, Never>?

    typealias InstanceSection = (instance: ProviderInstance, entries: [ModelEntry])

    /// Process-wide, keyed by the picker's identity (its config) + the store revision.
    @MainActor
    private enum SectionCache {
        static var revision: UInt?
        static var byKey: [String: [InstanceSection]] = [:]

        static func read(key: String, revision current: UInt) -> [InstanceSection]? {
            guard revision == current else { return nil }
            return byKey[key]
        }

        static func write(key: String, revision current: UInt, value: [InstanceSection]) {
            if revision != current { byKey.removeAll(); revision = current }
            byKey[key] = value
        }
    }

    /// Distinguishes the pickers that share this view (session picker, group builder, agent-loop add, voice
    /// pickers): each filters the pool differently, so they cannot share a cache slot.
    private var cacheKey: String {
        let prefs = (config.effectivePreferModality ?? []).map { String(describing: $0) }.sorted().joined(separator: ",")
        let existing = config.existingIds?().sorted().joined(separator: ",") ?? ""
        let hasFilter = config.candidateFilter != nil ? "f" : "-"
        return "\(config.title)|\(config.mode)|\(prefs)|\(hasFilter)|\(existing.hashValue)|\(systemVoiceRoster.revision)"
    }

    private var isMulti: Bool { config.mode == .multi }

    private enum CapabilityFilter: String, CaseIterable, Identifiable {
        case all
        case thinking
        case vision
        case imageGen
        case audio

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .all: return "All models"
            case .thinking: return "Thinking"
            case .vision: return "Image input"
            case .imageGen: return "Image generation"
            case .audio: return "Audio"
            }
        }

        func matches(_ entry: ModelEntry) -> Bool {
            let m = entry.model.modalityOverride ?? entry.model.capabilities.supportedModalities
            switch self {
            case .all: return true
            case .thinking: return entry.model.supportsReasoning == true
            case .vision: return m.contains(.imageInput)
            case .imageGen: return m.contains(.imageOutput)
            case .audio: return m.contains(.audioInput) || m.contains(.audioOutput)
            }
        }
    }

    private var availableCapabilityFilters: [CapabilityFilter] {
        guard config.effectivePreferModality == nil, let sections, !sections.isEmpty else {
            return []
        }
        let allEntries = sections.flatMap(\.entries)
        let matching = CapabilityFilter.allCases.filter { filter in
            filter == .all || allEntries.contains(where: { filter.matches($0) })
        }
        return matching.count > 1 ? matching : []
    }

    // MARK: - Candidate Filtering

    private func matchesPreference(_ modality: ModelModality, prefs: [ModelModality]) -> Bool {
        prefs.contains { modality.isSuperset(of: $0) }
    }

    private var candidateEntries: [ModelEntry] {
        let prefs = config.effectivePreferModality
        var pool = store.modelEntries.filter { entry in
            guard !entry.isHidden else { return false }
            guard store.instance(for: entry.providerInstanceId)?.isEnabled == true else { return false }
            guard let prefs, !prefs.isEmpty else { return true }
            return matchesPreference(entry.model.capabilities.supportedModalities, prefs: prefs)
        }
        if let prefs, !prefs.isEmpty {
            if prefs.contains(where: { $0 == .audioInput }) {
                pool.append(.systemASROnline)
                pool.append(.systemASROffline)
            }
            if prefs.contains(where: { $0 == .audioOutput }) {
                pool.append(.systemTTS)
                pool.append(contentsOf: ModelEntry.systemTTSVoiceEntries())
            }
        }
        if let f = config.candidateFilter { pool = pool.filter(f) }
        if let existing = config.existingIds?() { pool = pool.filter { !existing.contains($0.id) } }
        return pool
    }

    private var systemEntries: [ModelEntry] {
        candidateEntries.filter { VoiceProviderResolver.isSystemEntry($0.providerInstanceId) }
    }

    private var regularEntries: [ModelEntry] {
        candidateEntries.filter { !VoiceProviderResolver.isSystemEntry($0.providerInstanceId) }
    }

    /// The expensive build (whole-table sort + per-entry instance lookup + per-section sort).
    private func buildSections() -> [InstanceSection] {
        var result: [(ProviderInstance, [ModelEntry])] = []
        if !systemEntries.isEmpty {
            result.append((SystemVoiceProvider.providerInstance, systemEntries))
        }
        let grouped = Dictionary(grouping: regularEntries, by: { $0.providerInstanceId })
        var seen = Set<String>()
        for type in ProviderType.allCases {
            for instance in store.instances
            where instance.isEnabled && instance.providerType == type {
                guard !seen.contains(instance.id) else { continue }
                seen.insert(instance.id)
                if let entries = grouped[instance.id], !entries.isEmpty {
                    result.append((instance, ProviderConfigStore.sortedByReleaseRank(entries)))
                }
            }
        }
        return result
    }

    // MARK: - Search

    /// How long typing must settle before the list re-filters. 120ms sits inside the 100-150ms the issue
    /// suggests: long enough that a burst of typing is one pass, short enough to feel immediate.
    private static let searchDebounce: Duration = .milliseconds(120)

    /// Rows rendered for one search.
    private static let maxSearchResults = 150

    /// Match + rank in one pass. 0 = no match.
    private func matchScore(_ text: String, query: String) -> Int {
        ModelSearchScorer.score(text, query: query)
    }

    /// Search filtering runs over the CACHED sections, not over the raw store: it is a cheap substring pass
    /// on an already-built list, and keeping it out of the cache means typing never rebuilds the pool.
    private var filteredEntriesByInstance: [InstanceSection] {
        let base: [InstanceSection] = {
            let raw = sections ?? []
            guard capabilityFilter != .all else { return raw }
            return raw.compactMap { item in
                let matched = item.entries.filter { capabilityFilter.matches($0) }
                return matched.isEmpty ? nil : (item.instance, matched)
            }
        }()
        let query = debouncedSearch.lowercased()
        guard !query.isEmpty else { return base }
        return base.compactMap { item in
            if matchScore(item.instance.label, query: query) > 0 { return item }
            let scored: [(entry: ModelEntry, score: Int)] = item.entries.compactMap { entry in
                let s = ModelSearchScorer.bestScore(
                    of: [entry.model.displayName, entry.model.id], query: query)
                return s > 0 ? (entry, s) : nil
            }
            guard !scored.isEmpty else { return nil }
            let ranked = scored.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return ProviderConfigStore.releaseRankOrder(a.entry, b.entry)
            }.map(\.entry)
            return (item.instance, ranked)
        }
    }

    /// `filteredEntriesByInstance`, truncated to `maxSearchResults` rows in total (GH#271).
    private var cappedEntriesByInstance: [InstanceSection] {
        let all = filteredEntriesByInstance
        guard !debouncedSearch.isEmpty else { return all }
        var remaining = Self.maxSearchResults
        var out: [InstanceSection] = []
        for section in all {
            if remaining <= 0 { break }
            if section.entries.count <= remaining {
                out.append(section)
                remaining -= section.entries.count
            } else {
                out.append((section.instance, Array(section.entries.prefix(remaining))))
                remaining = 0
            }
        }
        return out
    }

    /// Total matches before the cap - drives the "showing N of M" footer.
    private var totalSearchMatches: Int {
        filteredEntriesByInstance.reduce(0) { $0 + $1.entries.count }
    }

    // MARK: - Groups

    private var visibleGroups: [ModelGroup] {
        switch config.groupScope {
        case .all:
            let groups = store.modelGroups
            let query = debouncedSearch.lowercased()
            guard !query.isEmpty else { return groups }
            return groups.filter { matchScore($0.name, query: query) > 0 }
        case .single(let groupId):
            guard let gid = groupId, let g = store.group(for: gid) else { return [] }
            let query = debouncedSearch.lowercased()
            guard !query.isEmpty else { return [g] }
            if matchScore(g.name, query: query) > 0 { return [g] }
            let memberMatch = g.memberEntryIds.contains { id in
                store.entry(for: id).map { matchScore($0.model.displayName, query: query) > 0 } ?? false
            }
            return memberMatch ? [g] : []
        case .none:
            return []
        }
    }

    // MARK: - Body

    private var usesSettingsChrome: Bool { config.chrome == .settings }

    /// Position of `index` among `count` rows in one Settings card.
    private func settingsPosition(_ index: Int, of count: Int) -> SettingsCardPosition {
        guard usesSettingsChrome else { return .only }
        guard count > 1 else { return .only }
        if index <= 0 { return .first }
        if index >= count - 1 { return .last }
        return .middle
    }

    var body: some View {
        List {
            if !availableCapabilityFilters.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: PsycheSpacing.sm) {
                            ForEach(availableCapabilityFilters) { filter in
                                let isSelected = capabilityFilter == filter
                                Button {
                                    withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                                        capabilityFilter = filter
                                    }
                                } label: {
                                    Text(filter.title)
                                        .font(PsycheTypography.labelMedium)
                                        .foregroundStyle(isSelected ? PsycheColors.interactivePrimaryLabel : PsycheColors.textSecondary)
                                        .padding(.horizontal, PsycheSpacing.md)
                                        .frame(minHeight: PsycheControlHeight.sm)
                                        .background(
                                            isSelected ? PsycheColors.interactivePrimaryBg :
                                                (usesSettingsChrome ? PsycheSettingsHairline.cardFill : PsycheColors.bgSecondary),
                                            in: Capsule()
                                        )
                                        .overlay {
                                            if usesSettingsChrome && !isSelected {
                                                Capsule().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px)
                                            }
                                        }
                                }
                                .buttonStyle(PsychePressableButtonStyle())
                            }
                        }
                        .padding(.vertical, PsycheSpacing.xxs)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowSeparator(.hidden)
                }
            }

            if let note = config.headerNote {
                Section {
                    HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                        PsycheIconView(systemName: "info.circle")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.iconSecondary)
                            .accessibilityHidden(true)
                        Text(note)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .modelPickerRow(settings: usesSettingsChrome)
                }
            }


            if config.showGroups && !visibleGroups.isEmpty && capabilityFilter == .all {
                Section {
                    ForEach(visibleGroups) { group in
                        let isExpanded = expandedGroupIds.contains(group.id)
                        let hasMembers = !group.memberEntryIds.isEmpty
                        groupRow(group)
                            .modelPickerRow(settings: usesSettingsChrome,
                                            position: isExpanded && hasMembers ? .first : .only)
                        if isExpanded {
                            groupMemberRows(group)
                        }
                    }
                } header: {
                    HStack {
                        Text("Model Groups")
                            .modelPickerSectionHeader(settings: usesSettingsChrome)
                        Spacer()
                        Button {
                            showGroupsManager = true
                        } label: {
                            Text("Edit")
                                .font(.caption)
                                .textCase(nil)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                    }
                } footer: {
                    if searchText.isEmpty {
                        switch config.groupScope {
                        case .all:
                            Text("Bind this session to a group for automatic fallback or load balancing.")
                        case .single:
                            Text("Pick a group whose audio-capable models drive this direction.")
                        case .none:
                            EmptyView()
                        }
                    }
                }
            }

            ForEach(cappedEntriesByInstance, id: \.instance.id) { item in
                instanceSection(item)
            }
            if !debouncedSearch.isEmpty, totalSearchMatches > Self.maxSearchResults {
                Section {
                    Text(String(format: AppLocalized("Showing the %d best matches of %d. Type more to narrow the search."),
                                Self.maxSearchResults, totalSearchMatches))
                        .font(PsycheTypography.bodySmall.monospacedDigit())
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .modelPickerRow(settings: usesSettingsChrome)
                }
            }

            if sections == nil {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: PsycheSpacing.sm) {
                            ProgressView()
                            Text("Loading models...")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, PsycheSpacing.sm)
                    .modelPickerRow(settings: usesSettingsChrome)
                }
            } else if visibleGroups.isEmpty && cappedEntriesByInstance.isEmpty {
                emptySection
            }

            if config.showCreateGroup {
                Section {
                    Button {
                        showCreateGroupSheet = true
                    } label: {
                        PsycheLabel("Create group from models…", icon: .folderPlus, iconSize: 16)
                            .font(PsycheTypography.bodyMedium.weight(.medium))
                            .foregroundStyle(PsycheColors.textAccent)
                    }
                    .modelPickerRow(settings: usesSettingsChrome)
                }
            }
        }
        .modifier(ModelPickerCanvasChrome(settings: usesSettingsChrome))
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .onChange(of: searchText) { newValue in
            searchDebounceTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                debouncedSearch = ""
                return
            }
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: Self.searchDebounce)
                guard !Task.isCancelled else { return }
                debouncedSearch = trimmed
            }
        }
        .onDisappear { searchDebounceTask?.cancel() }
        .navigationTitle(config.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadSections()
            seedCollapse()
            SystemVoiceCatalog.startObservingVoiceChanges()
        }
        .onDisappear { refreshTask?.cancel() }
        .onChange(of: sections == nil) { _ in seedCollapse() }
        .onChange(of: store.configRevision) { _ in loadSections() }
        .onChange(of: systemVoiceRoster.revision) { _ in
            sectionsRevision = nil
            loadSections()
        }
        .toolbar { toolbarContent }
        .sheet(isPresented: $showCreateGroupSheet) {
            NavigationStack {
                UnifiedModelPicker(config: createGroupConfig())
            }
        }
        .sheet(isPresented: $showGroupsManager) {
            NavigationStack {
                ModelGroupsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showGroupsManager = false }
                        }
                    }
            }
        }
        .sheet(item: $editingProvider) { target in
            NavigationStack {
                ProviderInstanceDetailView(instanceId: target.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { editingProvider = nil }
                        }
                    }
            }
        }
        .sheet(item: $quotaDetailProvider) { target in
            QuotaDetailSheet(instanceId: target.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $quickTestEntry) { entry in
            ModelQuickTestSheet(entry: entry)
                .id(entry.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Green "Active" capsule for the model a group is currently using.
    private var activeBadge: some View {
        PsycheStatusPill("Active", tone: .success)
    }

    /// Compact per-row Quick Test button - opens the same ModelQuickTestSheet used by the provider model
    /// list, for a consistent experience everywhere (the sheet auto-plays audio results, so a voice test
    /// speaks on its own).
    private func quickTestButton(_ entry: ModelEntry) -> some View {
        Button {
            quickTestEntry = entry
        } label: {
            PsycheIconView(systemName: "bolt.badge.checkmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Quick Test \(entry.model.displayName)"))
    }

    /// Nested multi-select picker for "Create group from models…".
    @MainActor
    private func createGroupConfig() -> ModelPickerConfig {
        let dir = config.createGroupDirection
        let parentConfig = config
        let dismissPicker = dismiss
        return ModelPickerConfig(
            title: "Create Group",
            mode: .multi,
            explicitPreferModality: dir.map { $0 == .input ? [.audioInput] : [.audioOutput] },
            groupScope: .none,
            headerNote: dir?.filterNote,
            onAddMulti: { ids in
                guard !ids.isEmpty else { return }
                let store = ProviderConfigStore.shared
                let name = Self.uniqueGroupName(for: dir, store: store)
                let group = ModelGroup(name: name, memberEntryIds: ids.sorted())
                store.addGroup(group)
                if let dir {
                    if dir == .input { store.voiceInputGroupId = group.id }
                    else { store.voiceOutputGroupId = group.id }
                }
                if let firstId = ids.sorted().first {
                    if let entry = store.entry(for: firstId) {
                        parentConfig.onSelect?(entry)
                    } else if VoiceProviderResolver.isSystemEntry(firstId) {
                        parentConfig.onSelect?(dir == .output ? .systemTTS : .systemASR)
                    }
                }
                dismissPicker()
            }
        )
    }

    private static func uniqueGroupName(for dir: VoiceDirection?, store: ProviderConfigStore) -> String {
        let base: String
        switch dir {
        case .input:  base = AppLocalized("Voice Input", comment: "Default voice input group name")
        case .output: base = AppLocalized("Voice Output", comment: "Default voice output group name")
        case nil:     base = AppLocalized("New Group", comment: "Default group name")
        }
        let existing = Set(store.modelGroups.map(\.name))
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isMulti {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add (\(selectedEntryIds.count))") {
                    config.onAddMulti?(selectedEntryIds)
                    dismiss()
                }
                .font(.body.weight(.semibold))
                .disabled(selectedEntryIds.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
            }
        }
    }

    /// A stable "which System row" key from an entry/selection id: the specific voice id, the ASR
    /// online/offline variant, or "" for the bare sentinel / auto default.
    private static func systemRowKey(_ id: String?) -> String {
        guard let id else { return "" }
        if let v = VoiceProviderResolver.selectedSystemVoiceId(id) { return v }
        if id.hasSuffix("/system-asr-online")  { return "asr-online" }
        if id.hasSuffix("/system-asr-offline") { return "asr-offline" }
        return ""
    }

    // MARK: - Group Row

    @ViewBuilder
    private func groupRow(_ group: ModelGroup) -> some View {
        let isSelected = isGroupSelected(group)

        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: isSelected ? "checkmark.circle.fill" : "circle", size: 20)
                .foregroundStyle(isSelected ? PsycheColors.interactivePrimaryBg : PsycheColors.iconTertiary)
                .accessibilityHidden(true)
            PsycheIconView(.navModelGroups)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheCategoryTint.blue.color)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(group.name)
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                    strategyBadge(group.strategy)
                }
                groupSubtitle(group)
            }

            Spacer()

            if case .all = config.groupScope,
               store.defaultPrimaryGroupId == group.id {
                Text("Default (badge)", comment: "Short tag on the default model group in the model picker; keep it as short as possible")
                    .font(PsycheTypography.labelSmall.weight(.semibold))
                    .foregroundStyle(PsycheColors.textAccent)
                    .lineLimit(1)
                    .padding(.horizontal, PsycheSpacing.xsPlus)
                    .padding(.vertical, 1)
                    .background(PsycheColors.bgSecondary)
                    .clipShape(Capsule())
                    .fixedSize()
            }

            Button {
                withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                    if expandedGroupIds.contains(group.id) {
                        _ = expandedGroupIds.remove(group.id)
                    } else {
                        expandedGroupIds.insert(group.id)
                    }
                }
            } label: {
                PsycheIconView(systemName: expandedGroupIds.contains(group.id) ? "chevron.up" : "chevron.down", size: 11, fallbackWeight: .semibold)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .frame(width: 28, height: 28)
                    .background(PsycheColors.bgSecondary)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expandedGroupIds.contains(group.id) ? AppLocalized("Hide") : AppLocalized("Show"))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            config.onSelectGroup?(group)
            dismissIfNeeded()
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "group:\(group.id)"
                PsycheToast.show(AppLocalized("Copied: \(group.name)"))
            } label: {
                PsycheLabel(AppLocalized("Copy Shortcut Model ID"), icon: .link)
            }
        }
    }

    private func isGroupSelected(_ group: ModelGroup) -> Bool {
        config.currentGroupId?() == group.id
    }

    @ViewBuilder
    private func groupSubtitle(_ group: ModelGroup) -> some View {
        if group.memberEntryIds.isEmpty {
            Text(AppLocalized("No models"))
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textTertiary)
        } else if isGroupSelected(group),
                  let eid = config.currentEntryId?(),
                  let entry = store.entry(for: eid) {
            Text("→ \(entry.model.displayName)")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
        } else {
            let available = availableMemberEntryIds(group).count
            let total = group.memberEntryIds.count
            if available == total {
                Text(AppLocalized("\(total) models"))
                    .font(PsycheTypography.bodySmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.textTertiary)
            } else if available == 0 {
                Text(AppLocalized("\(total) models · all unavailable"))
                    .font(PsycheTypography.bodySmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.statusErrorText)
            } else {
                Text(AppLocalized("\(available)/\(total) available"))
                    .font(PsycheTypography.bodySmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.statusWarningText)
            }
        }
    }

    private func strategyBadge(_ strategy: RoutingStrategy) -> some View {
        HStack(spacing: 2) {
            PsycheIconView(systemName: strategy == .fallback ? "arrow.down.circle" : "arrow.triangle.branch", size: 8)
                .accessibilityHidden(true)
            Text(strategy == .fallback ? "FB" : "LB")
                .font(.system(size: 9, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(PsycheColors.textSecondary)
        .padding(.horizontal, PsycheSpacing.xsPlus)
        .padding(.vertical, 1)
        .background(PsycheColors.bgSecondary)
        .clipShape(Capsule())
    }

    private func availableMemberEntryIds(_ group: ModelGroup) -> [String] {
        group.memberEntryIds.filter { memberUnavailableReason($0) == nil }
    }

    private func memberUnavailableReason(_ entryId: String) -> String? {
        guard let entry = store.entry(for: entryId) ?? Self.systemEntry(for: entryId) else {
            return AppLocalized("Model not found")
        }
        if !entry.displayTraits.requiresCredential { return nil }
        if entry.isHidden { return AppLocalized("Hidden") }
        if entry.isUnavailableFromProvider { return AppLocalized("Not listed by provider") }
        guard let instance = store.instance(for: entry.providerInstanceId) else {
            return AppLocalized("Provider not found")
        }
        if !instance.isEnabled { return AppLocalized("Provider disabled") }
        if !instance.hasAnyCredential { return AppLocalized("Not signed in") }
        return nil
    }

    /// Maps an entry id that refers to the built-in System engine to the matching virtual entry, nil for
    /// regular ids.
    @MainActor
    static func systemEntry(for id: String) -> ModelEntry? {
        guard VoiceProviderResolver.isSystemEntry(id) else { return nil }
        if let voiceId = VoiceProviderResolver.selectedSystemVoiceId(id) {
            let name: String
            if let voice = AVSpeechSynthesisVoice(identifier: voiceId) {
                name = SystemVoiceCatalog.displayName(for: voice)
            } else {
                let parts = voiceId.split(separator: ".").map(String.init)
                let leaf = parts.last ?? voiceId
                let lang = parts.count >= 2 ? parts[parts.count - 2] : ""
                let notInstalled = AppLocalized("not installed", comment: "voice pack not downloaded")
                name = lang.isEmpty ? "\(leaf) · \(notInstalled)" : "\(leaf) (\(lang)) · \(notInstalled)"
            }
            return ModelEntry(
                providerInstanceId: SystemVoiceProvider.builtinProviderId,
                model: LLMModel(
                    id: voiceId,
                    displayName: name,
                    provider: SystemVoiceProvider.builtinProviderId,
                    modalityOverride: [.audioOutput]),
                isHidden: true)
        }
        if id.hasSuffix("/output") || id.hasSuffix("/system-tts") { return .systemTTS }
        if id.hasSuffix("/system-asr-online") { return .systemASROnline }
        if id.hasSuffix("/system-asr-offline") { return .systemASROffline }
        return .systemASR
    }

    /// Instance variant that resolves a bare sentinel by the picker's own modality preference (TTS context
    /// → System Voice).
    private func systemVirtualEntry(forMemberId id: String) -> ModelEntry {
        if VoiceProviderResolver.selectedSystemVoiceId(id) != nil,
           let e = Self.systemEntry(for: id) { return e }
        if id.hasSuffix("/output") || id.hasSuffix("/system-tts") { return .systemTTS }
        if id.hasSuffix("/input") || id.hasSuffix("/system-asr") { return .systemASR }
        if config.effectivePreferModality?.contains(where: { $0 == .audioOutput }) == true {
            return .systemTTS
        }
        return .systemASR
    }

    @ViewBuilder
    private func groupMemberRows(_ group: ModelGroup) -> some View {
        if group.memberEntryIds.isEmpty {
            Text("No models in this group")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 30)
                .padding(.vertical, 4)
                .modelPickerRow(settings: usesSettingsChrome, position: .only)
        } else {
            let memberIds = renderedGroupMemberIds(group)
            ForEach(Array(memberIds.enumerated()), id: \.element) { index, entryId in
                Group {
                    if VoiceProviderResolver.isSystemEntry(entryId), config.effectivePreferModality != nil {
                        expandedEntryRow(systemVirtualEntry(forMemberId: entryId), parentGroup: group)
                            .padding(.leading, 30)
                    } else if let reason = memberUnavailableReason(entryId) {
                        unavailableMemberRow(entryId: entryId, reason: reason, group: group)
                            .padding(.leading, 30)
                    } else if let entry = store.entry(for: entryId) {
                        expandedEntryRow(entry, parentGroup: group)
                            .padding(.leading, 30)
                    }
                }
                .modelPickerRow(settings: usesSettingsChrome,
                                position: settingsPosition(index, of: memberIds.count))
            }
        }
    }

    /// The member ids `groupMemberRows` will actually draw, so the last visible row is the one that closes
    /// the card's outline.
    private func renderedGroupMemberIds(_ group: ModelGroup) -> [String] {
        group.memberEntryIds.filter { entryId in
            if VoiceProviderResolver.isSystemEntry(entryId), config.effectivePreferModality != nil {
                return true
            }
            if memberUnavailableReason(entryId) != nil { return true }
            return store.entry(for: entryId) != nil
        }
    }

    @ViewBuilder
    private func expandedEntryRow(_ entry: ModelEntry, parentGroup: ModelGroup) -> some View {
        let isSystem = VoiceProviderResolver.isSystemEntry(entry.providerInstanceId)
        let isActive = (config.currentGroupId?() == parentGroup.id && config.currentEntryId?() == entry.id)
            || (isSystem && VoiceProviderResolver.isSystemEntry(config.currentEntryId?()))
        let disabled = config.isDisabled?(entry) ?? false

        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: isActive ? "checkmark.circle.fill" : "circle", size: 17)
                .foregroundStyle(isActive ? PsycheColors.interactivePrimaryBg : PsycheColors.iconTertiary)
                .accessibilityHidden(true)

            providerDot(entry.model.provider)
                .opacity(disabled ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 1) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .quotaCapCenter, spacing: PsycheSpacing.xs) {
                        memberRowName(entry, disabled: disabled)
                            .fixedSize(horizontal: true, vertical: false)
                        memberRowTags(entry, isSystem: isSystem, isActive: isActive, disabled: disabled)
                    }
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        memberRowName(entry, disabled: disabled)
                        HStack(alignment: .center, spacing: PsycheSpacing.xs) {
                            memberRowTags(entry, isSystem: isSystem, isActive: isActive, disabled: disabled)
                        }
                    }
                }
                HStack(spacing: PsycheSpacing.xs) {
                    if let instanceLabel = store.instance(for: entry.providerInstanceId)?.label {
                        Text(instanceLabel)
                            .font(PsycheTypography.labelSmall.weight(.medium))
                            .foregroundStyle(PsycheColors.textSecondary)
                        Text("·")
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                    }
                    Text(entry.model.id)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            quickTestButton(entry)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            if let inGroup = config.onSelectInGroup {
                inGroup(entry, parentGroup)
            } else {
                config.onSelect?(entry)
            }
            dismissIfNeeded()
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "entry:\(entry.compositeKey)"
                PsycheToast.show(AppLocalized("Copied: \(entry.model.displayName)"))
            } label: {
                PsycheLabel(AppLocalized("Copy Shortcut Model ID"), icon: .link)
            }
        }
    }

    /// Model name on a group member row.
    private func memberRowName(_ entry: ModelEntry, disabled: Bool) -> some View {
        Text(entry.model.displayName)
            .font(PsycheTypography.bodyMedium)
            .foregroundStyle(disabled ? PsycheColors.textTertiary : PsycheColors.textPrimary)
            .alignmentGuide(.quotaCapCenter) { $0.quotaCapCenter }
    }

    /// Tags after a group member's name: quota pill, Active badge, "unavailable".
    @ViewBuilder
    private func memberRowTags(_ entry: ModelEntry, isSystem: Bool, isActive: Bool, disabled: Bool) -> some View {
        if !isSystem {
            ModelQuotaMemberPill(instanceId: entry.providerInstanceId,
                                 modelId: entry.baseModel.id) {
                quotaDetailProvider = ProviderEditTarget(id: entry.providerInstanceId)
            }
        }
        if isActive {
            activeBadge
        }
        if disabled {
            Text("unavailable", comment: "Modality-incompatible model tag")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PsycheColors.statusWarningText)
                .padding(.horizontal, PsycheSpacing.xs)
                .padding(.vertical, 1)
                .background(PsycheColors.statusWarningBg, in: Capsule())
        }
    }

    /// True when this member refers to an entry that no longer exists at all - the "Model not found" case,
    /// where the row can only render the bare id because there is nothing to resolve.
    private func isDanglingMember(_ entryId: String) -> Bool {
        store.entry(for: entryId) == nil && Self.systemEntry(for: entryId) == nil
    }

    /// Drop one dangling member from a group.
    private func removeDanglingMember(_ entryId: String, from group: ModelGroup) {
        guard var fresh = store.group(for: group.id) else { return }
        guard fresh.memberEntryIds.contains(entryId) else { return }
        fresh.memberEntryIds.removeAll { $0 == entryId }
        store.updateGroup(fresh, orderReason: "user-delete")
        PsycheToast.show(AppLocalized("Removed from group"))
    }

    @ViewBuilder
    private func unavailableMemberRow(entryId: String, reason: String, group: ModelGroup) -> some View {
        let entry = store.entry(for: entryId)
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(.circle, size: 17)
                .foregroundStyle(PsycheColors.iconTertiary.opacity(0.45))
                .accessibilityHidden(true)

            if let entry {
                providerDot(entry.model.provider)
                    .opacity(0.4)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.model.displayName)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textTertiary)
                    HStack(spacing: PsycheSpacing.xs) {
                        if let instanceLabel = store.instance(for: entry.providerInstanceId)?.label {
                            Text(instanceLabel)
                                .font(PsycheTypography.labelSmall.weight(.medium))
                                .foregroundStyle(PsycheColors.textTertiary)
                        }
                        Text("·")
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                        Text(reason)
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entryId.components(separatedBy: "/").last ?? entryId)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textTertiary)
                    Text(reason)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.statusErrorText)
                }
            }

            Spacer()

            if isDanglingMember(entryId) {
                Button {
                    removeDanglingMember(entryId, from: group)
                } label: {
                    PsycheIconView(systemName: "minus.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(PsycheColors.statusErrorText)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(AppLocalized("Remove from group"))
            }
        }
    }

    // MARK: - Instance Section

    @ViewBuilder
    private func instanceSection(_ item: (instance: ProviderInstance, entries: [ModelEntry])) -> some View {
        let isCollapsed = searchText.isEmpty && capabilityFilter == .all && collapsedInstanceIds.contains(item.instance.id)
        let collapsedEntry: [ModelEntry] = {
            if !isMulti, config.currentGroupId?() == nil, let eid = config.currentEntryId?() {
                if VoiceProviderResolver.isSystemEntry(item.instance.id),
                   let sel = item.entries.first(where: { Self.systemRowKey($0.id) == Self.systemRowKey(eid) }) {
                    return [sel]
                }
                if let selected = item.entries.first(where: { $0.id == eid }) {
                    return [selected]
                }
            }
            return Array(item.entries.prefix(1))
        }()
        let visibleEntries = isCollapsed ? collapsedEntry : item.entries
        let showsExpandButton = isCollapsed && item.entries.count > 1
        let rowCount = visibleEntries.count + (showsExpandButton ? 1 : 0)
        Section {
            ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                entryRow(entry)
                    .modelPickerRow(settings: usesSettingsChrome,
                                    position: settingsPosition(index, of: rowCount))
            }
            if showsExpandButton {
                Button {
                    withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                        _ = collapsedInstanceIds.remove(item.instance.id)
                    }
                } label: {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(AppLocalized("Show \(item.entries.count) models"))
                            .font(PsycheTypography.bodySmall.monospacedDigit())
                    }
                    .foregroundStyle(PsycheColors.textAccent)
                }
                .modelPickerRow(settings: usesSettingsChrome,
                                position: settingsPosition(visibleEntries.count, of: rowCount))
            }
        } header: {
            HStack(spacing: 8) {
                Text(item.instance.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .modelPickerSectionHeader(settings: usesSettingsChrome)
                QuotaSectionHeaderBadge(instanceId: item.instance.id) {
                    quotaDetailProvider = ProviderEditTarget(id: item.instance.id)
                }
                Spacer(minLength: 8)
                if let target = Self.providerEditTarget(forSectionInstanceId: item.instance.id,
                                                        storedInstanceIds: store.instances.map(\.id)) {
                    Button {
                        editingProvider = target
                    } label: {
                        Text("Edit")
                            .font(.caption)
                            .textCase(nil)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .fixedSize()
                    .accessibilityLabel(Text("Edit \(item.instance.label)"))
                }
                if searchText.isEmpty && capabilityFilter == .all && item.entries.count > 1 {
                    let collapsed = collapsedInstanceIds.contains(item.instance.id)
                    Button {
                        withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                            if collapsed {
                                _ = collapsedInstanceIds.remove(item.instance.id)
                            } else {
                                collapsedInstanceIds.insert(item.instance.id)
                            }
                        }
                    } label: {
                        PsycheIconView(systemName: collapsed ? "chevron.down" : "chevron.up", size: 11, fallbackWeight: .semibold)
                            .foregroundStyle(PsycheColors.iconSecondary)
                            .frame(width: 28, height: 28)
                            .background(PsycheColors.bgSecondary)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .textCase(nil)
                    .accessibilityLabel(collapsed ? AppLocalized("Show") : AppLocalized("Hide"))
                }
            }
        }
    }

    // MARK: - Entry Row

    private func entryRow(_ entry: ModelEntry) -> some View {
        let disabled = config.isDisabled?(entry) ?? false
        let traits = entry.displayTraits
        let isSelected: Bool = {
            if isMulti { return selectedEntryIds.contains(entry.id) }
            guard config.currentGroupId?() == nil, let eid = config.currentEntryId?() else { return false }
            if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                return VoiceProviderResolver.isSystemEntry(eid)
                    && Self.systemRowKey(eid) == Self.systemRowKey(entry.id)
            }
            return eid == entry.id
        }()

        return HStack(spacing: PsycheSpacing.smPlus) {
                PsycheIconView(systemName: isSelected ? "checkmark.circle.fill" : "circle", size: 20)
                    .foregroundStyle(isSelected ? PsycheColors.interactivePrimaryBg : PsycheColors.iconTertiary)
                    .accessibilityHidden(true)

                PsycheIconView(systemName: traits.iconSymbol, size: 11)
                    .foregroundStyle(
                        VoiceProviderResolver.isSystemEntry(entry.providerInstanceId)
                            ? PsycheCategoryTint.blue.color
                            : PsycheProviderVisuals.tint(forProviderName: entry.model.provider).color
                    )
                    .frame(width: 14)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: PsycheSpacing.xs) {
                        Text(entry.model.displayName)
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(disabled ? PsycheColors.textTertiary : PsycheColors.textPrimary)
                        if !isMulti, config.currentGroupId?() != nil,
                           config.currentEntryId?() == entry.id {
                            activeBadge
                        }
                    }
                    let badges = traits.subtitle == nil ? modalityBadges(entry.model) : []
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            entryRowSubtitle(entry, traits: traits)
                                .fixedSize(horizontal: true, vertical: false)
                            if !badges.isEmpty {
                                Text("·")
                                    .font(PsycheTypography.labelSmall)
                                    .foregroundStyle(PsycheColors.textTertiary)
                            }
                            entryRowTags(badges, disabled: disabled)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            entryRowSubtitle(entry, traits: traits)
                            if !badges.isEmpty || disabled {
                                HStack(spacing: 4) {
                                    entryRowTags(badges, disabled: disabled)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                quickTestButton(entry)
        }
        .opacity(disabled ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            if isMulti {
                toggleSelection(entry.id)
            } else {
                config.onSelect?(entry)
                dismissIfNeeded()
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "entry:\(entry.compositeKey)"
                PsycheToast.show(AppLocalized("Copied: \(entry.model.displayName)"))
            } label: {
                PsycheLabel(AppLocalized("Copy Shortcut Model ID"), icon: .link)
            }
        }
    }

    /// Quota hint + the subtitle (built-ins) or raw model id (cloud models).
    @ViewBuilder
    private func entryRowSubtitle(_ entry: ModelEntry, traits: ModelDisplayTraits) -> some View {
        HStack(spacing: PsycheSpacing.xs) {
            ModelQuotaHintView(instanceId: entry.providerInstanceId,
                               modelId: entry.baseModel.id)
            Text(traits.subtitle ?? entry.model.id)
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textTertiary)
        }
    }

    /// Modality tags and the "unavailable" tag, as HStack children.
    @ViewBuilder
    private func entryRowTags(_ badges: [String], disabled: Bool) -> some View {
        ForEach(badges, id: \.self) { badge in
            PsycheModalityCapsule(text: badge)
        }
        if disabled {
            Text("unavailable", comment: "Modality-incompatible model tag")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PsycheColors.statusWarningText)
                .padding(.horizontal, PsycheSpacing.xs)
                .padding(.vertical, 1)
                .background(PsycheColors.statusWarningBg, in: Capsule())
        }
    }

    // MARK: - Empty State

    private var emptySection: some View {
        let isUnfiltered = searchText.isEmpty && capabilityFilter == .all
        return Section {
            PsycheEmptyStateCard(
                systemImage: isUnfiltered ? "cpu" : "magnifyingglass",
                title: isUnfiltered ? "No models available" : "No results",
                subtitle: isUnfiltered
                    ? "Configure providers in Settings to see models here."
                    : "Try a different search term."
            )
            .modelPickerRow(settings: usesSettingsChrome)
        }
    }

    // MARK: - Helpers

    private func dismissIfNeeded() {
        if config.dismissOnSelect { dismiss() }
    }

    @ViewBuilder
    private func providerDot(_ provider: String) -> some View {
        Circle()
            .fill(PsycheProviderVisuals.tint(forProviderName: provider).color)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }

    private func modalityBadges(_ model: LLMModel) -> [String] {
        PsycheProviderVisuals.modalityBadges(for: model)
    }

    private func toggleSelection(_ entryId: String) {
        if selectedEntryIds.contains(entryId) {
            selectedEntryIds.remove(entryId)
        } else {
            selectedEntryIds.insert(entryId)
        }
    }

    // MARK: - Cache-first loading [T-picker-cache-first]

    /// Serve the cache synchronously (so the sheet's FIRST frame already has rows), then recompute off the
    /// main actor and publish only if the result actually differs.
    private func loadSections() {
        let revision = store.configRevision
        let key = cacheKey

        if let cached = SectionCache.read(key: key, revision: revision) {
            if sections == nil { sections = cached; sectionsRevision = revision }
        }
        if sectionsRevision == revision, sections != nil { return }

        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            let rebuilt = buildSections()
            guard !Task.isCancelled else { return }
            SectionCache.write(key: key, revision: revision, value: rebuilt)
            if sectionsRevision != revision || !sameSections(sections, rebuilt) {
                sections = rebuilt
                sectionsRevision = revision
            }
        }
    }

    private func sameSections(_ a: [InstanceSection]?, _ b: [InstanceSection]) -> Bool {
        guard let a, a.count == b.count else { return false }
        for (x, y) in zip(a, b) {
            if x.instance.id != y.instance.id { return false }
            if x.entries.count != y.entries.count { return false }
            if !zip(x.entries, y.entries).allSatisfy({ $0.id == $1.id }) { return false }
        }
        return true
    }

    private func seedCollapse() {
        guard !collapseSeeded, sections != nil else { return }
        collapseSeeded = true
        let prefs = config.effectivePreferModality
        let isVoiceScenario = prefs?.contains { $0 == .audioInput || $0 == .audioOutput } == true
        guard !isVoiceScenario else {
            collapsedInstanceIds = []
            return
        }
        var ids = Set<String>()
        for item in (sections ?? []) where item.entries.count > 1 {
            ids.insert(item.instance.id)
        }
        collapsedInstanceIds = ids
    }
}
