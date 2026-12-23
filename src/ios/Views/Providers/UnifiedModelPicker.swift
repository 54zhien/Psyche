import SwiftUI
import AVFoundation

private let pickerLog = AppLogger(category: "UnifiedPicker")

// MARK: - Virtual System Voice Entries

extension ModelEntry {
    /// System ASR — Online (server-based / cloud). Higher accuracy + more languages,
    /// but needs network, caps at 1 min / request and 1000 requests/hour per device,
    /// and uploads audio to Apple. `system-asr` (no suffix) kept as the legacy /
    /// default id so old selections still resolve.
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
    /// System ASR — Offline (on-device). Fully offline, no time/rate limits, audio
    /// stays on device, and the recognition-language switch actually matters
    /// (on-device is monolingual per locale). Falls back to Online when the chosen
    /// language has no on-device model.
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
    /// Legacy/default ASR entry (maps to Offline-preferred behavior). Retained so
    /// existing "…/system-asr" references and the bare sentinel keep resolving.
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

    /// One selectable ModelEntry per filtered Apple TTS voice (Stage 1). The
    /// entry id is the composite "<sentinel>/<voice.identifier>" so selection is
    /// preserved through VoiceSelectionStore and resolved back to a concrete
    /// AVSpeechSynthesisVoice at synthesis time. The always-present "System Voice
    /// (Auto)" default (`.systemTTS`) leads the list for by-language auto-select.
    @MainActor
    static func systemTTSVoiceEntries() -> [ModelEntry] {
        // providerInstanceId = the bare sentinel keeps isSystemEntry(...) true;
        // model.id = the voice identifier makes ModelEntry.id (= "{provider}/{model.id}")
        // the composite "<sentinel>/<voice.identifier>" the resolver reads back.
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
    /// `.settings` adopts the Settings page's outlined-card surface for the
    /// composer sheet. Other pickers keep the standard grouped look.
    var chrome: Chrome = .standard

    var explicitPreferModality: [ModelModality]?

    var candidateFilter: ((ModelEntry) -> Bool)?
    var isDisabled: ((ModelEntry) -> Bool)?
    var existingIds: (@MainActor () -> Set<String>)?
    var headerNote: String?
    var dismissOnSelect: Bool = true

    var currentEntryId: (@MainActor () -> String?)?

    var onSelect: (@MainActor (ModelEntry) -> Void)?
    var onAddMulti: (@MainActor (Set<String>) -> Void)?

    enum Mode { case single, multi }
    enum Chrome { case standard, settings }
    var effectivePreferModality: [ModelModality]? {
        explicitPreferModality
    }

    // MARK: - Factory Methods

    /// Whether `model` can serve the voice direction: dedicated voice model OR
    /// multimodal with the required audio modality (chat-based transcription).
    /// A catalog-tagged OpenRouter model is judged by its voice role
    /// ([T-openrouter-voice-catalog]); everything else keeps the audio-bit rule.
    private static func canServe(_ model: LLMModel, direction: VoiceDirection) -> Bool {
        direction == .input ? model.isVoiceInputCandidate : model.isVoiceOutputCandidate
    }

    @MainActor
    static func voiceInput() -> ModelPickerConfig {
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Input",
            mode: .single,
            explicitPreferModality: [.audioInput],
            isDisabled: { !canServe($0.model, direction: .input) },
            currentEntryId: {
                if let sel = selection.inputEntryId { return sel }
                return VoiceProviderResolver.systemEntryId
            },
            onSelect: { entry in
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    // Preserve the Online/Offline composite id (entry.id =
                    // "<sentinel>/system-asr-online|offline") so the choice survives;
                    // the bare/legacy System entry collapses to the sentinel.
                    let eid = entry.id
                    selection.inputEntryId = (eid.hasSuffix("/system-asr-online")
                        || eid.hasSuffix("/system-asr-offline")) ? eid : VoiceProviderResolver.systemEntryId
                } else {
                    selection.inputEntryId = entry.id
                }
            }
        )
    }

    @MainActor
    static func voiceOutput() -> ModelPickerConfig {
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Output",
            mode: .single,
            explicitPreferModality: [.audioOutput],
            isDisabled: { !canServe($0.model, direction: .output) },
            currentEntryId: {
                if let sel = selection.outputEntryId { return sel }
                return VoiceProviderResolver.systemEntryId
            },
            onSelect: { entry in
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    // A specific System voice (composite id "<sentinel>/<voiceId>")
                    // is preserved so synthesis uses that exact AVSpeechSynthesisVoice;
                    // the bare "System Voice (auto)" default collapses to the sentinel.
                    selection.outputEntryId = VoiceProviderResolver.selectedSystemVoiceId(entry.id) != nil
                        ? entry.id
                        : VoiceProviderResolver.systemEntryId
                } else {
                    selection.outputEntryId = entry.id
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
            existingIds: { Set(store.agentLoopModelEntryIds) },
            onAddMulti: { ids in for id in ids.sorted() { store.addAgentLoopEntry(id) } }
        )
    }
}

// MARK: - UnifiedModelPicker

struct UnifiedModelPicker: View {
    let config: ModelPickerConfig
    @ObservedObject private var store = ProviderConfigStore.shared
    /// Observed so the System voice rows rebuild when the available-voices roster
    /// changes (Enhanced/Premium pack download, Personal Voice creation).
    @ObservedObject private var systemVoiceRoster = SystemVoiceRoster.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var searchText = ""
    @State private var capabilityFilter: CapabilityFilter = .all
    /// [T-picker-search-debounce] The query the LIST actually filters on (GH#271).
    ///
    /// `searchText` follows the keyboard; this trails it by `searchDebounce`.
    /// Binding the filter straight to `searchText` meant every keystroke ran the
    /// whole filter+sort pass synchronously during view evaluation — at 7,000+
    /// models that is a visible freeze per character. Debouncing collapses a
    /// burst of typing into ONE pass.
    @State private var debouncedSearch = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedEntryIds: Set<String> = []
    @State private var collapsedInstanceIds: Set<String> = []
    @State private var collapseSeeded = false
    @State private var quickTestEntry: ModelEntry?
    /// [T-picker-provider-edit] The provider whose detail page is open from its
    /// section header's edit button (nil = none).
    @State private var editingProvider: ProviderEditTarget?
    /// [T-quota-badge-ui] The provider whose quota detail sheet is open from its
    /// header pill. Hosted here like `editingProvider`, not on the header.
    @State private var quotaDetailProvider: ProviderEditTarget?

    /// [T-picker-provider-edit] Identifiable wrapper so `.sheet(item:)` can drive
    /// the provider detail page.
    struct ProviderEditTarget: Identifiable, Equatable { let id: String }

    /// [T-picker-provider-edit] The instance a section header's edit button may
    /// open, or nil when there is none: only a provider saved in the store has a
    /// detail page. The built-in System voice section is a synthetic, local-only
    /// instance (never stored) - `instance(for:)` resolves it, but there is
    /// nothing to edit, so it is excluded explicitly as well as by the lookup.
    static func providerEditTarget(forSectionInstanceId id: String,
                                   storedInstanceIds: [String]) -> ProviderEditTarget? {
        guard !id.isEmpty,
              id != SystemVoiceProvider.builtinProviderId,
              !id.hasPrefix(SystemVoiceProvider.builtinProviderId + "/"),
              storedInstanceIds.contains(id) else { return nil }
        return ProviderEditTarget(id: id)
    }

    // [T-picker-cache-first] The rows this render draws, and where they came
    // from. `nil` means "nothing computed yet" — only then does the list show a
    // spinner. A warm cache renders on the FIRST frame, so the sheet is never
    // waiting on the model list.
    @State private var sections: [InstanceSection]?
    /// The `configRevision` the current `sections` were built from, so a refresh
    /// that produces identical input can skip re-publishing (and re-rendering).
    @State private var sectionsRevision: UInt?
    @State private var refreshTask: Task<Void, Never>?

    typealias InstanceSection = (instance: ProviderInstance, entries: [ModelEntry])

    /// Process-wide, keyed by the picker's identity (its config) + the store
    /// revision. Reopening the same picker while nothing changed is a cache hit,
    /// which is the common case: the user taps the model button repeatedly.
    @MainActor
    private enum SectionCache {
        static var revision: UInt?
        static var byKey: [String: [InstanceSection]] = [:]

        static func read(key: String, revision current: UInt) -> [InstanceSection]? {
            guard revision == current else { return nil }
            return byKey[key]
        }

        static func write(key: String, revision current: UInt, value: [InstanceSection]) {
            // A revision bump invalidates every key at once — entries computed
            // from older config must never be served.
            if revision != current { byKey.removeAll(); revision = current }
            byKey[key] = value
        }
    }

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
                // Two selectable System ASR models: Online (cloud) leads — higher
                // accuracy + more languages — then Offline (on-device) for
                // privacy/offline. The user picks the trade-off explicitly.
                pool.append(.systemASROnline)
                pool.append(.systemASROffline)
            }
            if prefs.contains(where: { $0 == .audioOutput }) {
                // "System Voice (Auto)" default first, then one row per installed
                // Apple voice (Stage 1). `systemVoiceRoster` is observed so the
                // list rebuilds when the user downloads/removes voice packs.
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

    /// [T-picker-cache-first] The expensive build (whole-table sort + per-entry
    /// instance lookup + per-section sort). Called ONLY from `loadSections`,
    /// never from `body` — it used to be a computed property that `body` hit
    /// several times per render, re-sorting all ~1100 entries each time.
    private func buildSections() -> [InstanceSection] {
        var result: [(ProviderInstance, [ModelEntry])] = []
        // Built-in System engine FIRST — as its own provider section (Phase C), the
        // same collapsible header treatment as any cloud provider, driven by the
        // synthetic local-only instance rather than a parallel systemSection.
        if !systemEntries.isEmpty {
            result.append((SystemVoiceProvider.providerInstance, systemEntries))
        }
        let grouped = Dictionary(grouping: regularEntries, by: { $0.providerInstanceId })
        var seen = Set<String>()
        // [T-ios-model-picker-provider-order] Walk providerType-major, exactly
        // like ProviderInstancesView's section list, then `store.instances`
        // order WITHIN each type.
        //
        // Both screens already read the same `store.instances` array in the
        // same order — the bug was never a different sort key. The management
        // page renders `ForEach(ProviderType.allCases) { type in
        // store.instances.filter { $0.providerType == type } }`, i.e. it is
        // grouped by protocol ("OpenAI", "Responses API (v3)", …), so the
        // global array's type-interleaving is invisible there. This picker
        // walked the same array FLAT, which exposed that interleaving and made
        // the two orders disagree (user report: management shows
        // RelayA → RelayA-Image → RelayA-Grok …, picker shows DeepSeek → RelayA → Codex CPA
        // → RelayA-Image …).
        //
        // Reordering cannot fix this from the data side: `moveInstances`
        // deliberately permutes only WITHIN a type section and pins every other
        // instance to its existing global slot, so an OpenAI provider can never
        // be dragged past a Responses-API one. Type-major iteration here is
        // what makes the picker reproduce what the user actually arranged.
        for type in ProviderType.allCases {
            for instance in store.instances
            where instance.isEnabled && instance.providerType == type {
                guard !seen.contains(instance.id) else { continue }
                seen.insert(instance.id)
                if let entries = grouped[instance.id], !entries.isEmpty {
                    // [T-model-release-ranking] Order models WITHIN the section
                    // newest-first. This is a different axis from the provider
                    // ordering above and must not be confused with it: provider
                    // sections follow the user's arrangement, models inside a
                    // section follow release date.
                    //
                    // `candidateEntries` comes from `store.modelEntries`, whose
                    // getter applies `sortedEntries` — instance cluster, then
                    // `baseModel.id` ALPHABETICALLY. It does NOT apply
                    // `releaseRankOrder`, so this picker was showing models
                    // alphabetically and silently losing the release ranking
                    // that `visibleEntries(for:)` gives the provider-detail
                    // list. That matters most in the COLLAPSED state, where the
                    // section renders `entries.prefix(1)`: the one model on
                    // screen was the alphabetically-first, which is exactly the
                    // "first entry is a stale/dead model" hazard
                    // T-model-release-ranking exists to prevent (Psyche#83 —
                    // the unusable model's 400 renders as an empty reply and
                    // reads as "the app is broken").
                    result.append((instance, ProviderConfigStore.sortedByReleaseRank(entries)))
                }
            }
        }
        return result
    }

    // MARK: - Search

    /// [T-picker-search-debounce] How long typing must settle before the list
    /// re-filters. 120ms sits inside the 100-150ms the issue suggests: long
    /// enough that a burst of typing is one pass, short enough to feel
    /// immediate.
    private static let searchDebounce: Duration = .milliseconds(120)

    /// [T-picker-search-cap] Rows rendered for one search.
    ///
    /// A two-letter query against an aggregator can match thousands of models,
    /// and mounting that many rows at once stalls the main thread no matter how
    /// fast the filter is. The cap bounds the WORK, and the footer says the
    /// result was truncated so it never silently looks like "that's all".
    private static let maxSearchResults = 150

    /// Match + rank in one pass. 0 = no match.
    ///
    /// [T-picker-search-relevance] Replaces the old Bool `fuzzyMatch` (GH#272):
    /// filtering alone left results in the provider's default order, so a loose
    /// subsequence hit could outrank an exact one.
    private func matchScore(_ text: String, query: String) -> Int {
        ModelSearchScorer.score(text, query: query)
    }

    /// [T-picker-cache-first] Search filtering runs over the CACHED sections, not
    /// over the raw store: it is a cheap substring pass on an already-built list,
    /// and keeping it out of the cache means typing never rebuilds the pool.
    private var filteredEntriesByInstance: [InstanceSection] {
        let base: [InstanceSection] = {
            let raw = sections ?? []
            guard capabilityFilter != .all else { return raw }
            return raw.compactMap { item in
                let matched = item.entries.filter { capabilityFilter.matches($0) }
                return matched.isEmpty ? nil : (item.instance, matched)
            }
        }()
        // [T-picker-search-debounce] Filter on the DEBOUNCED query, not on
        // `searchText` — that is what keeps a keystroke from triggering this
        // whole pass during view evaluation.
        let query = debouncedSearch.lowercased()
        guard !query.isEmpty else { return base }
        return base.compactMap { item in
            if matchScore(item.instance.label, query: query) > 0 { return item }
            // [T-picker-search-relevance] Score once per entry, then sort by it
            // (GH#272). Ties fall back to `releaseRankOrder`, which is the order
            // the list already uses when nothing is being searched — so equal
            // relevance keeps the familiar newest/most-capable-first ordering.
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

    /// [T-picker-search-cap] `filteredEntriesByInstance`, truncated to
    /// `maxSearchResults` rows in total (GH#271).
    ///
    /// Applied ACROSS sections rather than per section: a single aggregator
    /// instance holding 7,000 models is the reported case, and a per-section cap
    /// would not bound it at all. Sections are consumed in their existing order,
    /// and because entries inside each one are already relevance-sorted, what
    /// survives truncation is the most relevant part rather than an arbitrary
    /// slice.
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

    /// Total matches before the cap — drives the "showing N of M" footer.
    private var totalSearchMatches: Int {
        filteredEntriesByInstance.reduce(0) { $0 + $1.entries.count }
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

            // System now renders through the generic instanceSection loop below
            // (its synthetic instance leads entriesByInstance) — no parallel section.


            // [T-picker-search-cap] Render the capped list; the footer below
            // says so when matches were truncated.
            ForEach(cappedEntriesByInstance, id: \.instance.id) { item in
                instanceSection(item)
            }
            if !debouncedSearch.isEmpty, totalSearchMatches > Self.maxSearchResults {
                Section {
                    // Format string, not interpolation into the key: an
                    // interpolated key would bake runtime numbers into the
                    // catalog lookup and never resolve.
                    Text(String(format: AppLocalized("Showing the %d best matches of %d. Type more to narrow the search."),
                                Self.maxSearchResults, totalSearchMatches))
                        .font(PsycheTypography.bodySmall.monospacedDigit())
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .modelPickerRow(settings: usesSettingsChrome)
                }
            }

            // [T-picker-cache-first] Cold path only: no cache yet, first build
            // still running. A warm open never shows this.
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
            } else if cappedEntriesByInstance.isEmpty {
                emptySection
            }

        }
        .modifier(ModelPickerCanvasChrome(settings: usesSettingsChrome))
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        // [T-picker-search-debounce] Drive the debounced query (GH#271).
        //
        // Each keystroke cancels the pending task, so a burst of typing runs the
        // filter+sort ONCE instead of once per character. Clearing is applied
        // immediately — waiting 120ms to restore the full list after the user
        // empties the field reads as lag, and restoring it costs nothing since
        // the unsearched path just returns the cached sections.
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
            // [T-picker-cache-first] Cache read is synchronous, so a warm open
            // already has its rows on this first frame; the rebuild is deferred.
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
        .sheet(item: $editingProvider) { target in
            NavigationStack {
                ProviderInstanceDetailView(instanceId: target.id)
                    .toolbar {
                        // Leading: the detail page's own action owns the trailing slot.
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { editingProvider = nil }
                        }
                    }
            }
        }
        .sheet(item: $quotaDetailProvider) { target in
            // [T-quota-badge-ui] Read-only quota details, on top of the picker.
            QuotaDetailSheet(instanceId: target.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $quickTestEntry) { entry in
            // [T-quicktest-stale-session] .id(entry.id) forces a FRESH view
            // identity per model: @StateObject's initial-value closure only
            // evaluates when the identity is first established, and an
            // interactive swipe-dismiss followed by opening another model's
            // test could reuse the previous identity — header showed the new
            // model while TestSession still ran the OLD one.
            ModelQuickTestSheet(entry: entry)
                .id(entry.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Compact per-row Quick Test button — opens the SAME ModelQuickTestSheet used
    /// by the provider model list, for a consistent experience everywhere (the
    /// sheet auto-plays audio results, so a voice test speaks on its own). Reused
    /// across cloud rows and System voices.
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

    /// A stable "which System row" key from an entry/selection id: the specific
    /// voice id, the ASR online/offline variant, or "" for the bare sentinel / auto
    /// default. Lets exactly ONE System row show selected in the generic entryRow.
    private static func systemRowKey(_ id: String?) -> String {
        guard let id else { return "" }
        if let v = VoiceProviderResolver.selectedSystemVoiceId(id) { return v }
        if id.hasSuffix("/system-asr-online")  { return "asr-online" }
        if id.hasSuffix("/system-asr-offline") { return "asr-offline" }
        return ""   // bare sentinel / auto default
    }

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
    @ViewBuilder
    private func instanceSection(_ item: (instance: ProviderInstance, entries: [ModelEntry])) -> some View {
        let isCollapsed = searchText.isEmpty && capabilityFilter == .all && collapsedInstanceIds.contains(item.instance.id)
        // When collapsed, surface the currently-selected entry (if it lives in
        // this section) rather than blindly the first — so the active model stays
        // visible with its checkmark even while the section is folded.
        let collapsedEntry: [ModelEntry] = {
            if !isMulti, let eid = config.currentEntryId?() {
                // System selection may be the bare sentinel — match by row key.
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
                // [T-picker-provider-edit] A long provider name truncates rather
                // than pushing the two fixed-size buttons off the row.
                Text(item.instance.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .modelPickerSectionHeader(settings: usesSettingsChrome)
                // [T-provider-quota P2] The account's balance / quota, the only
                // place a shared pool is shown in the picker. Empty without data.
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
            guard let eid = config.currentEntryId?() else { return false }
            // Built-in System entries select by their row key (voice / asr-online|
            // offline / auto), since the stored selection may be the bare sentinel;
            // regular entries match by exact id.
            if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                return VoiceProviderResolver.isSystemEntry(eid)
                    && Self.systemRowKey(eid) == Self.systemRowKey(entry.id)
            }
            return eid == entry.id
        }()

        // Tap-gesture pattern (not a Button wrapper) so the trailing Quick Test
        // Button nests correctly — a Button inside a Button's label doesn't route
        // taps in SwiftUI.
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
            // [T-provider-quota P2] Only a warning on a pool bound to
            // THIS model; the shared account is on the section header.
            ModelQuotaHintView(instanceId: entry.providerInstanceId,
                               modelId: entry.baseModel.id)
            // Subtitle from traits (e.g. "iOS built-in, works offline")
            // for built-ins; the raw model id for cloud models.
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

    /// Serve the cache synchronously (so the sheet's FIRST frame already has
    /// rows), then recompute off the main actor and publish only if the result
    /// actually differs. With no cache, `sections` stays nil and the list shows
    /// its loading row until the first compute lands.
    private func loadSections() {
        let revision = store.configRevision
        let key = cacheKey

        // Warm path — no spinner, no work on the presentation frame.
        if let cached = SectionCache.read(key: key, revision: revision) {
            if sections == nil { sections = cached; sectionsRevision = revision }
        }
        // Already current for this revision: nothing to recompute.
        if sectionsRevision == revision, sections != nil { return }

        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            // Yield first so the sheet's presentation animation gets its frames
            // before the rebuild runs. This is what keeps "open" feeling instant
            // even on the cold path.
            await Task.yield()
            guard !Task.isCancelled else { return }
            let rebuilt = buildSections()
            guard !Task.isCancelled else { return }
            SectionCache.write(key: key, revision: revision, value: rebuilt)
            // Skip a no-op publish so a refresh that changes nothing does not
            // re-render the list under the user.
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
        // [T-picker-cache-first] Nothing to seed from until rows exist; on the
        // cold path this is re-run once the first build publishes.
        guard !collapseSeeded, sections != nil else { return }
        collapseSeeded = true
        let prefs = config.effectivePreferModality
        let isVoiceScenario = prefs?.contains { $0 == .audioInput || $0 == .audioOutput } == true
        guard !isVoiceScenario else {
            collapsedInstanceIds = []
            return
        }
        var ids = Set<String>()
        // System is now an ordinary entry in the section list (its synthetic
        // instance), so this single loop collapses it too when it has >1 model
        // (the ~60 voice roster shouldn't fill the list).
        // [T-picker-cache-first] Seeds from whatever is loaded now; re-seeded
        // when the first async build lands (see `.onChange(of: sections)`).
        for item in (sections ?? []) where item.entries.count > 1 {
            ids.insert(item.instance.id)
        }
        collapsedInstanceIds = ids
    }
}
