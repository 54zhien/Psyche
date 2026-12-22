import Foundation

private let logger = AppLogger(category: "ModelsDevAPI")

/// Fetches and caches the models.dev provider registry.
enum ModelsDevAPI {

    private static let sourceURL = "https://models.dev/api.json"
    private static let cacheTTL: TimeInterval = 48 * 3600

    // MARK: - Provider-key mapping for enrichment lookups

    /// Maps the `provider` string stored in LLMModel to one or more models.dev provider keys.
    private static let providerKeyMap: [String: [String]] = [
        "Anthropic": ["anthropic"],
        "Google": ["google", "google-vertex"],
        "OpenAI": ["openai"],
        "OpenRouter": ["openrouter"],
        "Antigravity": [],
    ]

    // MARK: - Public: Fetch models by base URL

    /// Look up models for a provider by matching its API base URL against models.dev entries.
    static func fetchModels(forBaseURL baseURL: String) -> [LLMModel] {
        guard let registry = loadRegistry() else {
            logger.info("models.dev registry not loaded")
            return []
        }

        logger.info("models.dev lookup: baseURL=\(baseURL), registry has \(registry.count) providers")

        let candidates = normalizedCandidates(for: baseURL)
        logger.info("models.dev phase1: candidates=\(candidates)")
        for (_, provider) in registry {
            guard let api = provider.api, !api.isEmpty else { continue }
            let normalizedAPI = stripTrailingSlash(api)
            for candidate in candidates {
                if candidate == normalizedAPI {
                    let models = buildModels(from: provider)
                    logger.info("Exact match \(provider.id) (api=\(api)) — \(models.count) models")
                    return models
                }
            }
        }

        let inputHost = extractHost(from: baseURL)
        logger.info("models.dev phase2: inputHost=\(inputHost ?? "nil")")
        if let inputHost {
            for (_, provider) in registry {
                guard let api = provider.api, !api.isEmpty,
                      let providerHost = extractHost(from: api) else { continue }
                if inputHost == providerHost {
                    let models = buildModels(from: provider)
                    logger.info("Host match \(provider.id) (host=\(providerHost), api=\(api)) — \(models.count) models")
                    return models
                }
            }
        }

        logger.info("No models.dev match for base URL: \(baseURL)")
        return []
    }

    private static func buildModels(from provider: ModelsDevProvider) -> [LLMModel] {
        provider.models.compactMap { (_, model) -> LLMModel? in
            let family = model.family?.lowercased() ?? ""
            if family.contains("embedding") || family.contains("moderation") { return nil }
            var built = LLMModel(
                id: model.id,
                displayName: model.name ?? model.id,
                provider: provider.name ?? provider.id,
                modalityOverride: model.resolvedModality,
                contextWindow: model.limit?.context,
                maxOutputTokens: model.limit?.output,
                supportsReasoning: model.reasoning,
                interleavedReasoningField: model.interleaved?.field,
                reasoningEffortValues: model.effortValues,
                declaresNoEffortTiers: model.declaresNoEffortTiers
            )
            built.effortDeclarationIsAuthoritative = (model.effortValues != nil) ? true : nil
            return built
        }
    }

    /// Extract the full hostname from a URL string. e.g. "https://coding.dashscope.aliyuncs.com/v1" →
    /// "coding.dashscope.aliyuncs.com".
    private static func extractHost(from urlString: String) -> String? {
        URL(string: stripTrailingSlash(urlString))?.host?.lowercased()
    }

    // MARK: - Public: Enrich a single model with models.dev data

    /// Enrich an LLMModel with capabilities from models.dev (modality, context window, output limit).
    static func enrichModel(_ model: LLMModel) -> LLMModel {
        guard let registry = loadRegistry() else { return model }
        guard let match = resolveDevModel(for: model, in: registry) else { return model }
        return applyDevData(to: model, from: match.model, authoritative: match.authoritative)
    }

    /// Normalize a model id for catalog lookup.
    static func normalizedModelKey(_ id: String) -> String {
        let bare = id.split(separator: "/").last.map(String.init) ?? id
        return bare.lowercased()
            .replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "_", with: "-")
    }

    /// Find the best catalog entry for a model, deterministically.
    private struct DevModelMatch {
        let model: ModelsDevModel
        let authoritative: Bool
    }

    private static func resolveDevModel(
        for model: LLMModel, in registry: [String: ModelsDevProvider]
    ) -> DevModelMatch? {
        let wanted = normalizedModelKey(model.id)

        for key in providerKeyMap[model.provider] ?? [] {
            guard let prov = registry[key] else { continue }
            if let devModel = prov.models[model.id] {
                return DevModelMatch(model: devModel, authoritative: true)
            }
            for id in prov.models.keys.sorted() where normalizedModelKey(id) == wanted {
                if let devModel = prov.models[id] {
                    return DevModelMatch(model: devModel, authoritative: true)
                }
            }
        }

        guard let index = stage2Index(for: registry) else { return nil }
        if let hit = index[wanted] { return hit }

        if let hit = prefixMatch(wanted, in: index) { return hit }

        guard isUnrecognizedProvider(model.provider),
              let aggIndex = aggregateIndex(for: registry) else { return nil }
        var segments = wanted.split(separator: "-").map(String.init)
        while segments.count >= minPrefixSegments {
            if let agg = aggIndex[segments.joined(separator: "-")] {
                logger.info("[ModelsDev] aggregate fallback: \(model.id) → prefix \(segments.joined(separator: "-"))")
                return DevModelMatch(model: agg, authoritative: false)
            }
            segments.removeLast()
        }
        return nil
    }

    /// The longest catalog id that `wanted` extends at a SEGMENT boundary.
    private static func prefixMatch(_ wanted: String,
                                    in index: [String: DevModelMatch]) -> DevModelMatch? {
        var segments = wanted.split(separator: "-").map(String.init)
        guard segments.count > minPrefixSegments else { return nil }
        while segments.count > minPrefixSegments {
            segments.removeLast()
            let candidate = segments.joined(separator: "-")
            if let hit = index[candidate] {
                return DevModelMatch(model: hit.model, authoritative: false)
            }
        }
        return nil
    }

    /// Fewest segments a prefix may be reduced to before matching is abandoned.
    private static let minPrefixSegments = 2

    // MARK: - [T-modelsdev-aggregate-fallback] Stage 4: aggregate fallback

    /// True when this provider has no models.dev channel identity.
    private static func isUnrecognizedProvider(_ providerName: String) -> Bool {
        (providerKeyMap[providerName] ?? []).isEmpty
    }

    /// Per-prefix aggregate of every catalog record whose normalized id starts with that prefix at a
    /// segment boundary.
    private static var cachedAggregateIndex: [String: ModelsDevModel]?
    private static var aggregateIndexBuiltFrom: Date?

    /// Build (and memoize) the aggregate index.
    private static func aggregateIndex(for registry: [String: ModelsDevProvider]) -> [String: ModelsDevModel]? {
        if let cached = cachedAggregateIndex, aggregateIndexBuiltFrom == cacheTimestamp {
            return cached
        }
        let index = buildAggregateIndex(registry)
        cachedAggregateIndex = index
        aggregateIndexBuiltFrom = cacheTimestamp
        logger.info("[ModelsDev] aggregate index built: \(index.count) prefixes")
        return index
    }

    /// Group every catalog record under each of its own id prefixes, then fold each group into one
    /// synthetic record.
    private static func buildAggregateIndex(_ registry: [String: ModelsDevProvider]) -> [String: ModelsDevModel] {
        var grouped: [String: [ModelsDevModel]] = [:]
        for key in registry.keys.sorted() {
            guard let prov = registry[key] else { continue }
            for id in prov.models.keys.sorted() {
                guard let devModel = prov.models[id] else { continue }
                var segments = normalizedModelKey(id).split(separator: "-").map(String.init)
                while segments.count >= minPrefixSegments {
                    grouped[segments.joined(separator: "-"), default: []].append(devModel)
                    segments.removeLast()
                }
            }
        }

        var index: [String: ModelsDevModel] = [:]
        index.reserveCapacity(grouped.count)
        for (prefix, records) in grouped {
            index[prefix] = aggregate(records, id: prefix)
        }
        return index
    }

    /// Fold several catalog records into one: max for numbers, OR for flags.
    private static func aggregate(_ records: [ModelsDevModel], id: String) -> ModelsDevModel {
        var maxContext: Int?
        var maxOutput: Int?
        var anyReasoning = false
        var sawReasoning = false
        var unionInput: Set<String> = []
        var unionOutput: Set<String> = []
        var interleaved: ModelsDevInterleaved?
        var effortUnion: [String] = []
        var sawEffort = false

        for r in records {
            if let c = r.limit?.context { maxContext = max(maxContext ?? c, c) }
            if let o = r.limit?.output { maxOutput = max(maxOutput ?? o, o) }
            if let reasoning = r.reasoning {
                sawReasoning = true
                anyReasoning = anyReasoning || reasoning
            }
            unionInput.formUnion(r.modalities?.input ?? [])
            unionOutput.formUnion(r.modalities?.output ?? [])
            if interleaved == nil { interleaved = r.interleaved }
            if let efforts = r.effortValues {
                sawEffort = true
                for e in efforts where !effortUnion.contains(e) { effortUnion.append(e) }
            }
        }

        return ModelsDevModel(
            id: id,
            modalities: (unionInput.isEmpty && unionOutput.isEmpty)
                ? nil
                : ModelsDevModalities(input: unionInput.sorted(), output: unionOutput.sorted()),
            limit: (maxContext == nil && maxOutput == nil)
                ? nil
                : ModelsDevLimit(context: maxContext, output: maxOutput),
            reasoning: sawReasoning ? anyReasoning : nil,
            interleaved: interleaved,
            reasoningOptions: sawEffort
                ? [ModelsDevReasoningOption(type: "effort", values: effortUnion)]
                : nil
        )
    }

    /// The stage-2 winner for every normalized id in the catalog.
    private static var cachedStage2Index: [String: DevModelMatch]?
    private static var stage2IndexBuiltFrom: Date?

    /// Build (and memoize) the stage-2 index.
    private static func stage2Index(for registry: [String: ModelsDevProvider]) -> [String: DevModelMatch]? {
        if let cached = cachedStage2Index, stage2IndexBuiltFrom == cacheTimestamp {
            return cached
        }
        let index = buildStage2Index(registry)
        cachedStage2Index = index
        stage2IndexBuiltFrom = cacheTimestamp
        logger.info("[ModelsDev] stage-2 index built: \(index.count) normalized keys")
        return index
    }

    /// Group every catalog entry by normalized id, then resolve each group with the original majority-vote
    /// rule.
    private static func buildStage2Index(_ registry: [String: ModelsDevProvider]) -> [String: DevModelMatch] {
        var grouped: [String: [ModelsDevModel]] = [:]
        for key in registry.keys.sorted() {
            guard let prov = registry[key] else { continue }
            for id in prov.models.keys.sorted() {
                guard let devModel = prov.models[id] else { continue }
                grouped[normalizedModelKey(id), default: []].append(devModel)
            }
        }

        var index: [String: DevModelMatch] = [:]
        index.reserveCapacity(grouped.count)
        for (normalized, candidates) in grouped {
            // Majority vote over the declared effort sets (see doc comment on
            // `resolveDevModel`). The scan order above is deterministic, so equal
            // counts resolve to the first-seen set and the whole result is
            // reproducible across launches.
            //
            // Everything here is NON-authoritative: it describes whichever
            // publishers happen to serve this bare id, not the endpoint being
            // called.
            let declaring = candidates.filter { $0.effortValues != nil }
            guard !declaring.isEmpty else {
                if let first = candidates.first {
                    index[normalized] = DevModelMatch(model: first, authoritative: false)
                }
                continue
            }
            var counts: [[String]: Int] = [:]
            for candidate in declaring {
                guard let values = candidate.effortValues else { continue }
                counts[values, default: 0] += 1
            }
            var winner: [String]?
            var winnerCount = 0
            for candidate in declaring {
                guard let values = candidate.effortValues else { continue }
                let count = counts[values] ?? 0
                if count > winnerCount {
                    winnerCount = count
                    winner = values
                }
            }
            let picked = declaring.first { $0.effortValues == winner } ?? declaring[0]
            index[normalized] = DevModelMatch(model: picked, authoritative: false)
        }
        return index
    }

    /// Enrich an array of models in bulk.
    static func enrichModels(_ models: [LLMModel]) -> [LLMModel] {
        guard let registry = loadRegistry() else { return models }
        return models.map { model in
            guard let match = resolveDevModel(for: model, in: registry) else { return model }
            return applyDevData(to: model, from: match.model, authoritative: match.authoritative)
        }
    }

    // MARK: - Apply models.dev data to LLMModel

    private static func applyDevData(
        to model: LLMModel, from devModel: ModelsDevModel, authoritative: Bool = false
    ) -> LLMModel {
        var result = model

        if let devModality = devModel.resolvedModality {
            result.modalityOverride = devModality
        }

        let keepReported = model.limitsReportedByEndpoint == true
        if let ctx = devModel.limit?.context, !(keepReported && result.contextWindow != nil) {
            result.contextWindow = ctx
        }
        if let out = devModel.limit?.output, !(keepReported && result.maxOutputTokens != nil) {
            result.maxOutputTokens = out
        }

        // Reasoning capability
        if let reasoning = devModel.reasoning {
            result.supportsReasoning = reasoning
        }

        if let field = devModel.interleaved?.field {
            result.interleavedReasoningField = field
        }

        if let efforts = devModel.effortValues {
            result.reasoningEffortValues = efforts
            result.effortDeclarationIsAuthoritative = authoritative
        }
        if devModel.declaresNoEffortTiers {
            result.declaresNoEffortTiers = true
        }

        return result
    }

    // MARK: - URL Matching Helpers

    private static func normalizedCandidates(for url: String) -> [String] {
        let stripped = stripTrailingSlash(url)
        var results = [stripped]
        if stripped.hasSuffix("/v1") {
            results.append(String(stripped.dropLast(3)))
        } else {
            results.append(stripped + "/v1")
        }
        return results
    }

    private static func stripTrailingSlash(_ s: String) -> String {
        var r = s
        while r.hasSuffix("/") { r = String(r.dropLast()) }
        return r
    }

    // MARK: - Registry Cache

    private static var cachedRegistry: [String: ModelsDevProvider]?
    private static var cacheTimestamp: Date?
    /// True while a background network fetch is in flight (prevents concurrent fetches).
    private static var isRefreshing = false

    /// Returns the registry immediately from memory/disk/bundle (never blocks on network).
    // MARK: - Release ranking index [T-model-release-ranking]

    /// One catalog entry reduced to just what ranking needs.
    struct ReleaseEntry {
        let date: Date
        let day: Int
        let outputCost: Double?
        let context: Int?
    }

    /// Lookup tables consumed by `ModelReleaseIndex`.
    struct ReleaseIndex {
        /// Keyed by the full catalog id, vendor prefix included.
        let byFullId: [String: ReleaseEntry]
        /// Keyed by the id's last `/` segment.
        let byTail: [String: ReleaseEntry]
    }

    private static var cachedReleaseIndex: ReleaseIndex?
    private static var releaseIndexBuiltFrom: Date?

    /// Build (and memoize) the release index from whatever registry is loaded.
    static func releaseIndex() -> ReleaseIndex? {
        guard let registry = loadRegistry() else { return nil }
        if let cached = cachedReleaseIndex, releaseIndexBuiltFrom == cacheTimestamp {
            return cached
        }
        var byFullId: [String: ReleaseEntry] = [:]
        var byTail: [String: ReleaseEntry] = [:]
        for provider in registry.values {
            for (rawId, model) in provider.models {
                guard let raw = model.releaseDate,
                      let parsed = ModelReleaseIndex.parseReleaseDate(raw) else { continue }
                let entry = ReleaseEntry(
                    date: parsed.date,
                    day: parsed.day,
                    outputCost: model.cost?.output,
                    context: model.limit?.context
                )
                let full = rawId.lowercased()
                if let existing = byFullId[full], existing.day >= entry.day {} else { byFullId[full] = entry }
                let tail = full.split(separator: "/").last.map(String.init) ?? full
                if let existing = byTail[tail], existing.day >= entry.day {} else { byTail[tail] = entry }
            }
        }
        let index = ReleaseIndex(byFullId: byFullId, byTail: byTail)
        cachedReleaseIndex = index
        releaseIndexBuiltFrom = cacheTimestamp
        logger.info("[ModelRank] release index built: full=\(byFullId.count) tail=\(byTail.count)")
        return index
    }

    private static func loadRegistry() -> [String: ModelsDevProvider]? {
        if let cached = cachedRegistry, let ts = cacheTimestamp,
           Date().timeIntervalSince(ts) < cacheTTL {
            return cached
        }

        if let cached = cachedRegistry {
            scheduleBackgroundRefresh()
            return cached
        }

        if let (diskData, diskDate) = loadDiskCache() {
            if let parsed = parseRegistry(diskData) {
                cachedRegistry = parsed
                cacheTimestamp = diskDate
                if Date().timeIntervalSince(diskDate) >= cacheTTL {
                    scheduleBackgroundRefresh()
                }
                return parsed
            } else {
                logger.error("Downloaded models.dev cache failed to parse, falling back to bundled")
            }
        }

        if let bundled = loadBundledRegistry() {
            cachedRegistry = bundled
            cacheTimestamp = Date()
            scheduleBackgroundRefresh()
            return bundled
        }

        return nil
    }

    /// Schedule a background refresh if one is not already in flight.
    private static func scheduleBackgroundRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task.detached(priority: .utility) {
            await refreshFromNetwork()
        }
    }

    private static func refreshFromNetwork() async {
        defer { isRefreshing = false }
        do {
            guard let url = URL(string: sourceURL) else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                logger.error("models.dev HTTP error: \((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return
            }
            if let parsed = parseRegistry(data) {
                cachedRegistry = parsed
                cacheTimestamp = Date()
                saveDiskCache(data)
                logger.info("Background-refreshed models.dev registry: \(parsed.count) providers")
            }
        } catch {
            logger.error("Failed to fetch models.dev: \(error.localizedDescription)")
        }
    }

    private static func parseRegistry(_ data: Data) -> [String: ModelsDevProvider]? {
        do {
            return try JSONDecoder().decode([String: ModelsDevProvider].self, from: data)
        } catch {
            logger.error("Failed to parse models.dev JSON (\(data.count) bytes): \(error)")
            return nil
        }
    }

    // MARK: - Bundled Fallback

    private static func loadBundledRegistry() -> [String: ModelsDevProvider]? {
        guard let url = Bundle.main.url(forResource: "models-dev-api", withExtension: "json") else {
            logger.error("Bundled models-dev-api.json not found in bundle")
            assertionFailure("Bundled models-dev-api.json missing from app bundle")
            return nil
        }
        guard let data = try? Data(contentsOf: url) else {
            logger.error("Bundled models-dev-api.json failed to read: \(url.path)")
            assertionFailure("Bundled models-dev-api.json unreadable")
            return nil
        }
        guard let parsed = parseRegistry(data) else {
            logger.error("Bundled models-dev-api.json failed to parse (\(data.count) bytes)")
            assertionFailure("Bundled models-dev-api.json failed to parse — update the bundled file or fix ModelsDevModel decoding")
            return nil
        }
        logger.info("Loaded bundled models.dev registry: \(parsed.count) providers")
        return parsed
    }

    // MARK: - Disk Cache

    private static var cacheFileURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("com.psyche.app.models-dev-cache").appendingPathComponent("api.json")
    }

    private static func loadDiskCache() -> (Data, Date)? {
        let url = cacheFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date else { return nil }
        return (data, modified)
    }

    private static func saveDiskCache(_ data: Data) {
        let url = cacheFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - models.dev JSON Models

private struct ModelsDevProvider: Decodable {
    let id: String
    let name: String?
    let api: String?
    let models: [String: ModelsDevModel]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        api = try container.decodeIfPresent(String.self, forKey: .api)
        models = try container.decodeIfPresent([String: ModelsDevModel].self, forKey: .models) ?? [:]
    }

    enum CodingKeys: String, CodingKey {
        case id, name, api, models
    }
}

private struct ModelsDevModel: Decodable {
    let id: String
    let name: String?
    let family: String?
    let modalities: ModelsDevModalities?
    let limit: ModelsDevLimit?
    let reasoning: Bool?
    let interleaved: ModelsDevInterleaved?
    let reasoningOptions: [ModelsDevReasoningOption]?
    /// Raw `release_date`. models.dev populates this for 100% of entries, but not always as a full ISO day:
    /// 181 entries in the bundled catalog carry `YYYY-MM` only.
    let releaseDate: String?
    /// Per-million-token pricing. `output` is the tie-breaker for models that share a release date.
    let cost: ModelsDevCost?

    /// Synthesise an entry that no single catalog record backs - used only by the aggregate fallback, which
    /// folds several records into one.
    init(id: String,
         name: String? = nil,
         family: String? = nil,
         modalities: ModelsDevModalities? = nil,
         limit: ModelsDevLimit? = nil,
         reasoning: Bool? = nil,
         interleaved: ModelsDevInterleaved? = nil,
         reasoningOptions: [ModelsDevReasoningOption]? = nil,
         releaseDate: String? = nil,
         cost: ModelsDevCost? = nil) {
        self.id = id
        self.name = name
        self.family = family
        self.modalities = modalities
        self.limit = limit
        self.reasoning = reasoning
        self.interleaved = interleaved
        self.reasoningOptions = reasoningOptions
        self.releaseDate = releaseDate
        self.cost = cost
    }

    /// Effort tiers declared by the catalog, or nil when this model exposes no `effort`-type reasoning
    /// option.
    var effortValues: [String]? {
        guard let opts = reasoningOptions else { return nil }
        let values = opts
            .first { $0.type == "effort" }?
            .values?
            .map { $0.lowercased() }
        guard let values, !values.isEmpty else { return nil }
        return values
    }

    /// [Psyche#163] True when the catalog AFFIRMATIVELY says this model has no effort tiers, as opposed to
    /// saying nothing at all.
    var declaresNoEffortTiers: Bool {
        guard reasoningOptions != nil else { return false }
        return effortValues == nil
    }

    enum CodingKeys: String, CodingKey {
        case id, name, family, modalities, limit, reasoning, interleaved, cost
        case reasoningOptions = "reasoning_options"
        case releaseDate = "release_date"
    }

    /// Convert models.dev modalities to app ModelModality.
    var resolvedModality: ModelModality? {
        guard let mod = modalities else { return nil }
        var result: ModelModality = []
        let inp = mod.input ?? []
        let out = mod.output ?? []
        if inp.contains("text")  { result.insert(.textInput) }
        if inp.contains("image") { result.insert(.imageInput) }
        if inp.contains("pdf")   { result.insert(.pdfInput) }
        if inp.contains("audio") { result.insert(.audioInput) }
        if inp.contains("video") { result.insert(.videoInput) }
        if out.contains("text")  { result.insert(.textOutput) }
        if out.contains("image") { result.insert(.imageOutput) }
        if out.contains("audio") { result.insert(.audioOutput) }
        if out.contains("video") { result.insert(.videoOutput) }
        return result.isEmpty ? nil : result
    }
}

private struct ModelsDevModalities: Decodable {
    let input: [String]?
    let output: [String]?

    /// For synthesising a union of several records' modalities.
    init(input: [String]?, output: [String]?) {
        self.input = input
        self.output = output
    }
}

private struct ModelsDevLimit: Decodable {
    let context: Int?
    let output: Int?

    /// For synthesising per-field maxima.
    init(context: Int?, output: Int?) {
        self.context = context
        self.output = output
    }
}

/// models.dev `cost` block (USD per million tokens).
private struct ModelsDevCost: Decodable {
    let input: Double?
    let output: Double?
}

/// `interleaved` can be either a bool (`true`) or an object (`{"field": "reasoning_content"}`).
private struct ModelsDevReasoningOption: Decodable {
    let type: String?
    let values: [String]?

    /// For synthesising the union of effort tiers across aggregated records.
    init(type: String?, values: [String]?) {
        self.type = type
        self.values = values
    }

    enum CodingKeys: String, CodingKey { case type, values }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        guard var list = try? container.nestedUnkeyedContainer(forKey: .values) else {
            values = nil
            return
        }
        var parsed: [String] = []
        while !list.isAtEnd {
            if let s = try? list.decode(String.self) {
                parsed.append(s)
            } else {
                _ = try? list.decode(AnyDecodableSkip.self)
            }
        }
        values = parsed.isEmpty ? nil : parsed
    }
}

/// Consumes exactly one value of unknown type so an unkeyed container can skip past elements it cannot
/// use.
private struct AnyDecodableSkip: Decodable {
    init(from decoder: Decoder) throws {
        if let c = try? decoder.singleValueContainer(), c.decodeNil() { return }
    }
}

private struct ModelsDevInterleaved: Decodable {
    let field: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let dict = try? container.decode([String: String].self) {
            field = dict["field"]
        } else if let flag = try? container.decode(Bool.self) {
            field = flag ? "reasoning_content" : nil
        } else {
            field = nil
        }
    }
}
