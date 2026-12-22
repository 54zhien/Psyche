import Foundation

/// Built-in Kimi Code / Coding Plan model catalog.
enum KimiModelsAPI {
    /// Default pick before the first live fetch - current flagship.
    static let defaultModelId = "kimi-k3"

    static let allModels: [LLMModel] = [
        LLMModel(id: defaultModelId, displayName: "Kimi K3", provider: "Kimi"),
        LLMModel(id: "kimi-k2", displayName: "Kimi K2", provider: "Kimi"),
    ]

    /// The real catalog comes from the OAuth model-fetch path (`OpenAIModelsAPI.fetchModels` against
    /// `/coding/v1/models`), not here.
    static func fetchModels(accessToken: String) async -> [LLMModel] {
        return allModels
    }
}
