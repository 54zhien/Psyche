/// Provider and wire model used by the active conversation's speed controls.
@MainActor
struct SessionModelDisplay {
    let store: ProviderConfigStore
    let botModelId: String?

    func resolvedInstanceAndModel(for sessionId: String?) -> (instance: ProviderInstance, modelId: String)? {
        guard let entry = try? store.chatModel(sessionId: sessionId, botModelId: botModelId).get(),
              let instance = store.instance(for: entry.providerInstanceId) else { return nil }
        return (instance, entry.model.id)
    }
}
