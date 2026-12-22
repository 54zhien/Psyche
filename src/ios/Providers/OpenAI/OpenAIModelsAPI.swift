import Foundation
import CryptoKit
import os.log

private let logger = AppLogger(category: "OpenAIModelsAPI")

private func stripV1Suffix(_ base: String) -> String {
    var s = base
    while s.hasSuffix("/") { s = String(s.dropLast()) }
    if s.hasSuffix("/v1") { s = String(s.dropLast(3)) }
    return s
}

enum OpenAIModelsAPI {

    private static let defaultBaseURL = "https://api.openai.com"

    static func fetchModels(
        apiKey: String,
        baseURL: String? = nil,
        appendV1Suffix: Bool = true,
        forceRefresh: Bool = false,
        userAgent: String? = nil,
        expectedProtocol: ModelListParsing.EndpointProtocol? = nil
    ) async throws -> [LLMModel] {
        let isCustomBase = baseURL != nil
        let base = appendV1Suffix ? stripV1Suffix(baseURL ?? defaultBaseURL) : (baseURL ?? defaultBaseURL)
        let cacheKey = "\(apiKey)|\(base)|\(expectedProtocol?.rawValue ?? "any")"
        if !forceRefresh, let cached = OpenAIModelsCache.load(credential: cacheKey) {
            logger.info("Returning \(cached.count) cached models (API key)")
            return cached
        }

        let v1Path = appendV1Suffix ? "/v1" : ""
        guard let url = URL(string: URLBuilding.join(base, v1Path, "/models")) else {
            throw LLMError.providerError(message: "Invalid base URL: \(base)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let ua = userAgent { request.setValue(ua, forHTTPHeaderField: "User-Agent") }
        logger.info("Fetching OpenAI models (API key auth, custom base: \(isCustomBase), appendV1: \(appendV1Suffix), protocol: \(expectedProtocol?.rawValue ?? "any"))")
        let models = try await performFetch(request, filterOpenAIOnly: !isCustomBase, expectedProtocol: expectedProtocol)
        OpenAIModelsCache.save(models, credential: cacheKey)
        return models
    }

    // MARK: - [T-codex-model-discovery] Codex OAuth model discovery (issue #319)

    /// Codex OAuth model discovery, with the same three-tier degradation the other providers use:.
    static func fetchModelsOAuth(instanceId: String, forceRefresh: Bool = false) async throws -> [LLMModel] {
        var resolvedAccountId: String?

        do {
            let token = try await CodexOAuthManager.shared.validAccessToken(instanceId: instanceId)
            let accountId = await MainActor.run { CodexOAuthManager.shared.accountId(instanceId: instanceId) }
            resolvedAccountId = accountId
            let cacheKey = "codex-oauth|\(accountId ?? "-")|\(OpenAIProvider.codexClientVersion)|\(token)"

            if !forceRefresh, let cached = OpenAIModelsCache.load(credential: cacheKey) {
                logger.info("Codex discovery: returning \(cached.count) cached models")
                return cached
            }

            let fresh = try await fetchCodexBackendModels(token: token, accountId: accountId)
            if !fresh.isEmpty {
                let discovered = mergeKeepingAuthoritative(fresh: fresh,
                                                           enriched: ModelsDevAPI.enrichModels(fresh))
                let models = appendBuiltInImageModels(to: discovered)
                OpenAIModelsCache.save(models, credential: cacheKey)
                OpenAIModelsCache.save(models, credential: lastKnownGoodKey(instanceId: instanceId, accountId: resolvedAccountId))
                logger.info("Codex discovery: \(models.count) models from backend")
                return models
            }
            logger.warning("Codex discovery: endpoint returned no usable models — falling back")
        } catch let error as LLMError {
            if case .invalidAPIKey = error { throw error }
            logger.warning("Codex discovery failed (\(error.localizedDescription)) — falling back")
            if let cached = OpenAIModelsCache.load(credential: lastKnownGoodKey(instanceId: instanceId, accountId: resolvedAccountId)) {
                logger.info("Codex discovery: serving \(cached.count) previously cached models")
                return cached
            }
        } catch {
            logger.warning("Codex discovery failed (\(error.localizedDescription)) — falling back")
            if let cached = OpenAIModelsCache.load(credential: lastKnownGoodKey(instanceId: instanceId, accountId: resolvedAccountId)) {
                logger.info("Codex discovery: serving \(cached.count) previously cached models")
                return cached
            }
        }

        let enriched = ModelsDevAPI.enrichModels(LLMModel.allOpenAICodexOAuth)
        logger.info("Codex discovery: using built-in list (\(enriched.count) models, models.dev enriched)")
        return enriched
    }

    /// Combine endpoint truth with models.dev metadata.
    private static func mergeKeepingAuthoritative(fresh: [LLMModel], enriched: [LLMModel]) -> [LLMModel] {
        let byId = Dictionary(enriched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return fresh.map { authoritative in
            guard var merged = byId[authoritative.id] else { return authoritative }
            if authoritative.contextWindow != nil { merged.contextWindow = authoritative.contextWindow }
            if authoritative.maxOutputTokens != nil { merged.maxOutputTokens = authoritative.maxOutputTokens }
            if authoritative.supportsReasoning != nil { merged.supportsReasoning = authoritative.supportsReasoning }
            if authoritative.modalityOverride != nil { merged.modalityOverride = authoritative.modalityOverride }
            return merged
        }
    }

    /// Add the built-in Codex image generators to a discovered list, unless the endpoint already named one.
    private static func appendBuiltInImageModels(to discovered: [LLMModel]) -> [LLMModel] {
        let known = Set(discovered.map(\.id))
        let images = ModelsDevAPI.enrichModels(
            LLMModel.allOpenAICodexOAuth.filter {
                LLMModel.allCodexOAuthImageModelIDs.contains($0.id) && !known.contains($0.id)
            })
        guard !images.isEmpty else { return discovered }
        logger.info("Codex discovery: re-appended \(images.count) built-in image model(s)")
        return discovered + images
    }

    /// Stable per-instance key for the "last successful fetch" copy, so an offline refresh can still serve
    /// the previous catalog after the access token has rotated.
    private static func lastKnownGoodKey(instanceId: String, accountId: String?) -> String {
        "codex-oauth-last|\(instanceId)|\(accountId ?? "-")|\(OpenAIProvider.codexClientVersion)"
    }

    /// GET the Codex backend's model catalogue.
    private static func fetchCodexBackendModels(token: String, accountId: String?) async throws -> [LLMModel] {
        let version = OpenAIProvider.codexClientVersion
        guard let url = URL(string: "https://chatgpt.com/backend-api/codex/models?client_version=\(version)") else {
            throw LLMError.providerError(message: "Invalid Codex models URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("codex_cli_rs/\(version) (iOS; arm64)", forHTTPHeaderField: "User-Agent")
        request.setValue("codex_cli_rs", forHTTPHeaderField: "Originator")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId { request.setValue(accountId, forHTTPHeaderField: "Chatgpt-Account-Id") }

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            if status == 401 || status == 403 {
                throw LLMError.invalidAPIKey(
                    detail: "Codex models HTTP \(status): \(String(body.prefix(200)))")
            }
            throw LLMError.providerError(
                message: "Codex model discovery failed (HTTP \(status)): \(body.prefix(300))")
        }
        let models = parseCodexModels(data)
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["models"] as? [[String: Any]]
            ?? ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]) ?? []
        let ultrafastIds = items.filter { isListedInCodexCatalog($0) && SpeedTierSettings.catalogDeclaresUltrafast($0) }
            .compactMap { ($0["slug"] as? String) ?? ($0["id"] as? String) }
        SpeedTierSettings.recordCatalogUltrafast(modelIds: ultrafastIds)
        logger.info("Codex discovery: catalogue declares ultrafast for \(ultrafastIds.count) model(s)\(ultrafastIds.isEmpty ? "" : ": " + ultrafastIds.joined(separator: ","))")
        logger.info("Codex discovery: client_version=\(version) listed \(models.count) model ids: \(models.map(\.id).joined(separator: ","))")
        return models
    }

    // BEGIN codexCatalogVisibility
    /// `visibility` values that keep a catalogue entry out of the picker.
    static let hiddenCodexVisibilities: Set<String> = ["hide", "hidden", "internal", "none"]

    static func isListedInCodexCatalog(_ item: [String: Any]) -> Bool {
        if let visibility = (item["visibility"] as? String)?.lowercased(),
           hiddenCodexVisibilities.contains(visibility) {
            return false
        }
        for flag in ["is_visible", "visible", "enabled", "available"] {
            if let v = item[flag] as? Bool, v == false { return false }
        }
        return true
    }

    /// Reasoning support as the catalogue states it: the real payload carries `supported_reasoning_levels`
    /// (a non-empty list for reasoning models), not `supports_reasoning`.
    static func codexCatalogSupportsReasoning(_ item: [String: Any]) -> Bool? {
        if let levels = item["supported_reasoning_levels"] as? [Any] { return !levels.isEmpty }
        return (item["supports_reasoning"] as? Bool) ?? (item["reasoning"] as? Bool)
    }
    // END codexCatalogVisibility

    /// Map the Codex catalogue onto `LLMModel`.
    static func parseCodexModels(_ data: Data) -> [LLMModel] {
        let root = try? JSONSerialization.jsonObject(with: data)
        let items: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            items = arr
        } else if let obj = root as? [String: Any] {
            items = (obj["models"] as? [[String: Any]])
                ?? (obj["data"] as? [[String: Any]])
                ?? []
        } else {
            items = []
        }

        return items.compactMap { item -> LLMModel? in
            guard let id = (item["id"] as? String) ?? (item["slug"] as? String) ?? (item["model"] as? String),
                  !id.isEmpty else { return nil }

            guard isListedInCodexCatalog(item) else { return nil }

            let display = (item["display_name"] as? String)
                ?? (item["displayName"] as? String)
                ?? (item["name"] as? String)
                ?? id
            var model = LLMModel(id: id, displayName: display, provider: "OpenAI")

            if let ctx = (item["context_window"] as? Int)
                ?? (item["contextWindow"] as? Int)
                ?? ((item["limit"] as? [String: Any])?["context"] as? Int) {
                model.contextWindow = ctx
            }
            if let out = (item["max_output_tokens"] as? Int)
                ?? (item["maxOutputTokens"] as? Int)
                ?? ((item["limit"] as? [String: Any])?["output"] as? Int) {
                model.maxOutputTokens = out
            }
            if let reasoning = codexCatalogSupportsReasoning(item) {
                model.supportsReasoning = reasoning
            }
            return model
        }
    }

    private static func performFetch(
        _ request: URLRequest,
        filterOpenAIOnly: Bool = true,
        expectedProtocol: ModelListParsing.EndpointProtocol? = nil
    ) async throws -> [LLMModel] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        let statusCode = http?.statusCode ?? -1

        guard (200..<300).contains(statusCode) else {
            let reason = ModelListParsing.httpFailure(code: statusCode, body: data)
            logger.error("OpenAI models API error — \(reason)")
            if statusCode == 401 || statusCode == 403 {
                throw LLMError.invalidAPIKey(detail: reason)
            }
            throw ModelListFetchError(reason: reason)
        }

        guard let modelsArray = ModelListParsing.modelArray(data) else {
            let reason = "the response is not a model list: \(ModelListParsing.errorSnippet(data))"
            logger.error("OpenAI models API — \(reason)")
            throw ModelListFetchError(reason: reason)
        }

        let chatPrefixes = ["gpt-", "o1", "o3", "o4-", "codex-", "chatgpt-"]
        let excludeSuffixes = ["-instruct", "-realtime", "-audio", "-transcribe", "-tts", "-embedding"]

        var protocolFilteredCount = 0
        let models = modelsArray.compactMap { raw -> LLMModel? in
            guard let (id, item) = ModelListParsing.entry(raw) else { return nil }
            guard ModelListParsing.isCompatible(entry: item, with: expectedProtocol) else {
                protocolFilteredCount += 1
                return nil
            }

            if filterOpenAIOnly {
                let isChatModel = chatPrefixes.contains { id.hasPrefix($0) }
                guard isChatModel else { return nil }

                let isExcluded = excludeSuffixes.contains { id.hasSuffix($0) }
                guard !isExcluded else { return nil }

                guard !id.contains(":ft-") else { return nil }
            }

            let displayName = ModelListParsing.displayName(of: item, id: id) ?? modelDisplayName(from: id)

            let inputArr = (item["input_modalities"] as? [String])
                ?? ((item["architecture"] as? [String: Any])?["input_modalities"] as? [String])
            let outputArr = (item["output_modalities"] as? [String])
                ?? ((item["architecture"] as? [String: Any])?["output_modalities"] as? [String])

            var modality: ModelModality = (inputArr == nil && outputArr == nil) ? [.textInput, .textOutput] : []
            if let inputs = inputArr {
                let bare = Set(inputs.map(Self.normalizeModality))
                if bare.contains("text")  { modality.insert(.textInput) }
                if bare.contains("image") { modality.insert(.imageInput) }
                if bare.contains("pdf")   { modality.insert(.pdfInput) }
                if bare.contains("audio") { modality.insert(.audioInput) }
                if bare.contains("video") { modality.insert(.videoInput) }
            }
            if let outputs = outputArr {
                let bare = Set(outputs.map(Self.normalizeModality))
                if bare.contains("text")          { modality.insert(.textOutput) }
                if bare.contains("transcription") { modality.insert(.textOutput) }
                if bare.contains("image")         { modality.insert(.imageOutput) }
                if bare.contains("audio")         { modality.insert(.audioOutput) }
                if bare.contains("speech")        { modality.insert(.audioOutput) }
                if bare.contains("video")         { modality.insert(.videoOutput) }
            }

            var model = LLMModel(id: id, displayName: displayName, provider: "OpenAI", modalityOverride: modality)
            let limits = ModelListParsing.reportedLimits(of: item)
            if limits.context != nil || limits.output != nil {
                model.contextWindow = limits.context
                model.maxOutputTokens = limits.output
                model.limitsReportedByEndpoint = true
            }
            return model
        }

        let enriched = ModelsDevAPI.enrichModels(models)
        if protocolFilteredCount > 0 {
            logger.info("Filtered \(protocolFilteredCount) model(s) incompatible with protocol \(expectedProtocol?.rawValue ?? "any")")
        }
        logger.info("Fetched \(modelsArray.count) total models, \(enriched.count) returned (filterOpenAIOnly: \(filterOpenAIOnly))")
        if let first = modelsArray.first, JSONSerialization.isValidJSONObject(first),
           let debugData = try? JSONSerialization.data(withJSONObject: first, options: [.prettyPrinted, .sortedKeys]),
           let debugStr = String(data: debugData, encoding: .utf8) {
            logger.info("First model raw JSON:\n\(debugStr)")
        }
        return enriched
    }

    /// Strip `_input` / `_output` suffix and lowercase.
    static func normalizeModality(_ raw: String) -> String {
        var s = raw.lowercased()
        if s.hasSuffix("_input") { s = String(s.dropLast("_input".count)) }
        if s.hasSuffix("_output") { s = String(s.dropLast("_output".count)) }
        return s
    }
}

// MARK: - Cache

private enum OpenAIModelsCache {

    private struct Entry: Codable {
        let models: [LLMModel]
        let date: Date
    }

    private static let ttl: TimeInterval = 7 * 24 * 3600

    private static var cacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.psyche.app.openai-models-cache", isDirectory: true)
    }

    private static func cacheKey(for credential: String) -> String {
        let digest = SHA256.hash(data: Data(credential.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func cacheFile(for credential: String) -> URL {
        cacheDir.appendingPathComponent(cacheKey(for: credential) + ".json")
    }

    static func load(credential: String) -> [LLMModel]? {
        let file = cacheFile(for: credential)
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              Date().timeIntervalSince(entry.date) < ttl else {
            return nil
        }
        return entry.models
    }

    static func save(_ models: [LLMModel], credential: String) {
        let entry = Entry(models: models, date: Date())
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? data.write(to: cacheFile(for: credential), options: .atomic)
    }
}

// BEGIN ModelListParsing
/// Why a /models response could not be used, in words the Refresh row can show: "HTTP 401: <provider
/// message>", "the response is not a model list: …".
struct ModelListFetchError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// Reading an OpenAI-compatible /models body.
enum ModelListParsing {
    enum EndpointProtocol: String, Equatable, Hashable {
        case chatCompletions = "chat-completions"
        case responses = "responses"
        case messages = "messages"
        case generateContent = "generate-content"
    }

    private static let listKeys = ["data", "models", "items", "results", "result"]
    private static let idKeys = ["id", "model", "model_id", "name"]
    private static let protocolKeys = ["protocol", "protocols", "supported_protocols", "api_protocol", "endpoints"]

    /// The model list inside a response body, or nil when there is none:
    /// `{data|models|items|results|result: [...]}`, the same one level down (`{"data": {"models":
    /// [...]}}`), or a bare array.
    static func modelArray(_ body: Data) -> [Any]? {
        guard let json = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else { return nil }
        if let array = json as? [Any] { return array }
        guard let object = json as? [String: Any] else { return nil }
        for key in listKeys {
            if let array = object[key] as? [Any] { return array }
        }
        for key in listKeys {
            guard let inner = object[key] as? [String: Any] else { continue }
            for innerKey in listKeys {
                if let array = inner[innerKey] as? [Any] { return array }
            }
        }
        return nil
    }

    /// One list entry: an object with its id under id / model / model_id / name, or a bare id string. nil
    /// when it names no model.
    static func entry(_ raw: Any) -> (id: String, object: [String: Any])? {
        if let id = raw as? String {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (trimmed, ["id": trimmed])
        }
        guard let object = raw as? [String: Any] else { return nil }
        for key in idKeys {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return (trimmed, object) }
            }
        }
        return nil
    }

    /// The entry's own display name, unless it is blank or just repeats the id.
    static func displayName(of object: [String: Any], id: String) -> String? {
        guard let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != id else { return nil }
        return name
    }

    /// The provider's own message from an error body (`error.message`, `message`, or a string `error`),
    /// else the body itself; one line, at most 200 characters.
    static func errorSnippet(_ body: Data) -> String {
        let text = String(data: body, encoding: .utf8) ?? ""
        var message: String?
        if let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            if let m = (object["error"] as? [String: Any])?["message"] as? String, !isBlank(m) {
                message = m
            } else if let m = object["message"] as? String, !isBlank(m) {
                message = m
            } else if let m = object["error"] as? String, !isBlank(m) {
                message = m
            }
        }
        let oneLine = (message ?? text).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return oneLine.isEmpty ? "(empty body)" : String(oneLine.prefix(200))
    }

    static func httpFailure(code: Int, body: Data) -> String {
        "HTTP \(code): \(errorSnippet(body))"
    }

    private static func isBlank(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// [Psyche#438] The context window and output limit an entry reports about itself, each nil when
    /// absent.
    static func reportedLimits(of object: [String: Any]) -> (context: Int?, output: Int?) {
        let limit = object["limit"] as? [String: Any]
        let top = object["top_provider"] as? [String: Any]
        let context = ["context_length", "context_window", "contextWindow", "max_context_length"]
            .lazy.compactMap { positiveInt(object[$0]) }.first
            ?? positiveInt(limit?["context"])
            ?? positiveInt(top?["context_length"])
        let output = ["max_output_tokens", "maxOutputTokens", "max_completion_tokens"]
            .lazy.compactMap { positiveInt(object[$0]) }.first
            ?? positiveInt(limit?["output"])
            ?? positiveInt(top?["max_completion_tokens"])
        return (context, output)
    }

    private static func positiveInt(_ raw: Any?) -> Int? {
        let value: Int?
        switch raw {
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID():
            let d = n.doubleValue
            value = d.isFinite && d >= 1 && d < Double(Int.max) ? Int(d) : nil
        case let s as String:
            value = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            value = nil
        }
        guard let v = value, v > 0 else { return nil }
        return v
    }

    static func supportedProtocols(of object: [String: Any]) -> Set<EndpointProtocol>? {
        var rawValues: [String] = []

        func collect(_ raw: Any?) {
            if let s = raw as? String {
                rawValues.append(s)
            } else if let arr = raw as? [String] {
                rawValues.append(contentsOf: arr)
            } else if let arr = raw as? [Any] {
                for element in arr {
                    if let s = element as? String { rawValues.append(s) }
                }
            }
        }

        for key in protocolKeys {
            collect(object[key])
        }
        if let api = object["api"] as? String {
            rawValues.append(api)
        } else if let apiDict = object["api"] as? [String: Any] {
            for key in protocolKeys {
                collect(apiDict[key])
            }
        }

        var recognized = Set<EndpointProtocol>()
        for raw in rawValues {
            let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "_", with: "-")
            guard !norm.isEmpty else { continue }
            if norm == "chat-completions" || norm == "chat" || norm == "openai"
                || norm == "openai-chat" || norm.hasSuffix("/chat/completions") {
                recognized.insert(.chatCompletions)
            } else if norm == "responses" || norm == "openai-responses"
                || norm.hasSuffix("/responses") {
                recognized.insert(.responses)
            } else if norm == "messages" || norm == "anthropic"
                || norm == "anthropic-messages" || norm.hasSuffix("/messages") {
                recognized.insert(.messages)
            } else if norm == "generate-content" || norm == "gemini"
                || norm == "google" || norm.contains(":generatecontent") {
                recognized.insert(.generateContent)
            }
        }
        return recognized.isEmpty ? nil : recognized
    }

    static func isCompatible(entry object: [String: Any], with expected: EndpointProtocol?) -> Bool {
        guard let expected else { return true }
        guard let supported = supportedProtocols(of: object), !supported.isEmpty else { return true }
        return supported.contains(expected)
    }
}
// END ModelListParsing
