import Foundation

/// Model discovery for GitHub Copilot.
enum CopilotModelsAPI {

    private static let logger = AppLogger(category: "CopilotModels")

    /// Copilot's `/models` payload.
    private struct ModelsResponse: Decodable {
        struct Entry: Decodable {
            let id: String
            let name: String?
            let modelPickerEnabled: Bool?
            let capabilities: Capabilities?

            struct Capabilities: Decodable {
                let type: String?
                let limits: Limits?
                let supports: Supports?

                struct Limits: Decodable {
                    let maxContextWindowTokens: Int?
                    let maxOutputTokens: Int?
                    enum CodingKeys: String, CodingKey {
                        case maxContextWindowTokens = "max_context_window_tokens"
                        case maxOutputTokens = "max_output_tokens"
                    }
                }
                struct Supports: Decodable {
                    let vision: Bool?
                    /// Copilot does not send this.
                    let thinking: Bool?
                }

                /// What Copilot actually sends for a reasoning-capable model, captured from a live payload:.
                let adaptiveThinking: Bool?
                let maxThinkingBudget: Int?
                let reasoningEffort: [String]?

                enum CodingKeys: String, CodingKey {
                    case type, limits, supports
                    case adaptiveThinking = "adaptive_thinking"
                    case maxThinkingBudget = "max_thinking_budget"
                    case reasoningEffort = "reasoning_effort"
                }
            }
            enum CodingKeys: String, CodingKey {
                case id, name, capabilities
                case modelPickerEnabled = "model_picker_enabled"
            }
        }
        let data: [Entry]
    }

    /// Fetch the models this account may actually use.
    static func fetchModels(sessionToken: String) async throws -> [LLMModel] {
        guard let url = URL(string: CopilotConstants.apiBaseURL + "/models") else {
            throw LLMError.providerError(message: "Bad Copilot models URL")
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        for (k, v) in CopilotConstants.baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            throw LLMError.providerError(message: "Copilot /models returned HTTP \(code)")
        }
        guard let parsed = try? JSONDecoder().decode(ModelsResponse.self, from: data) else {
            throw LLMError.providerError(message: "Could not read the Copilot model list")
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let arr = root["data"] as? [[String: Any]],
           let first = arr.first(where: { ($0["capabilities"] as? [String: Any])?["type"] as? String == "chat" }) ?? arr.first,
           let caps = first["capabilities"],
           let capData = try? JSONSerialization.data(withJSONObject: caps),
           let capStr = String(data: capData, encoding: .utf8) {
            logger.info("[Copilot] raw capabilities sample id=\(first["id"] ?? "?"): \(capStr.prefix(400))")
        }

        var seen = Set<String>()
        var hiddenByPolicy: [String] = []
        var droppedByType: [String] = []
        var reasoningCapable: [String] = []
        let models: [LLMModel] = parsed.data.compactMap { entry in
            guard entry.modelPickerEnabled ?? true else {
                hiddenByPolicy.append(entry.id)
                return nil
            }
            if let type = entry.capabilities?.type, type != "chat" {
                droppedByType.append("\(entry.id):\(type)")
                return nil
            }
            guard seen.insert(entry.id).inserted else { return nil }
            let supports = entry.capabilities?.supports
            let caps = entry.capabilities

            let effortTiers = caps?.reasoningEffort?.filter { !$0.isEmpty }
            let reasoning: Bool = (supports?.thinking ?? false)
                || (caps?.adaptiveThinking ?? false)
                || ((caps?.maxThinkingBudget ?? 0) > 0)
                || !(effortTiers?.isEmpty ?? true)
            if reasoning { reasoningCapable.append(entry.id) }

            return LLMModel(
                id: entry.id,
                displayName: entry.name ?? entry.id,
                provider: "GitHub Copilot",
                modalityOverride: (supports?.vision ?? false) ? .vision : .textOnly,
                contextWindow: caps?.limits?.maxContextWindowTokens,
                maxOutputTokens: caps?.limits?.maxOutputTokens,
                supportsReasoning: reasoning,
                reasoningEffortValues: effortTiers
            )
        }
        logger.info("[Copilot] \(models.count) selectable models of \(parsed.data.count) returned; ids=[\(models.map(\.id).joined(separator: ","))]")
        if !hiddenByPolicy.isEmpty {
            logger.info("[Copilot] hidden by model_picker_enabled=false: \(hiddenByPolicy.joined(separator: ","))")
        }
        if !droppedByType.isEmpty {
            logger.info("[Copilot] dropped by capabilities.type != chat: \(droppedByType.joined(separator: ","))")
        }
        logger.info("[Copilot] reasoning-capable: \(reasoningCapable.isEmpty ? "none" : reasoningCapable.joined(separator: ","))")
        if models.isEmpty {
            logger.error("[Copilot] model list is EMPTY after filtering — \(parsed.data.count) entries returned by /models")
        }
        return models
    }
}
