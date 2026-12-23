import Foundation

private let logger = AppLogger(category: "SubAgentModelResolver")

enum HelperModelOrigin: String {
    case pinned
    /// Auto + `same_as_me`: the child runs on the parent conversation's binding.
    case inherited
    case defaultModel = "default_model"
    case subModel = "sub_model"
}

enum SubAgentModelChoice: String {
    /// Continue with the same model this conversation runs on.
    case sameAsParent = "same_as_me"
    case defaultModel = "default_model"
    case subModel = "sub_model"

    /// Unknown / absent values fall back to the parent's model: the safe
    /// direction, since it is what the conversation is already using.
    static func parse(_ raw: String?) -> SubAgentModelChoice {
        guard let raw, let v = SubAgentModelChoice(rawValue: raw.lowercased()) else { return .sameAsParent }
        return v
    }
}

/// The resolved binding for a sub agent session plus where it came from.
struct HelperModelResolution {
    let source: SessionModelSource
    let entry: ModelEntry
    let origin: HelperModelOrigin
    var modelUnavailable: Bool = false
    /// Human label for the result JSON / helper sheet badge.
    var modelLabel: String { entry.model.displayName }
}

@MainActor
enum SubAgentModelResolver {

    static func resolve(subAgent: SubAgentDefinition?,
                        parent: AIChatViewModel,
                        choice: SubAgentModelChoice = .sameAsParent) -> HelperModelResolution? {
        let store = ProviderConfigStore.shared

        func inherited() -> HelperModelResolution? {
            if let sid = parent.sessionId, let binding = store.binding(for: sid),
               let entry = store.availableEntry(binding.primarySource.preferredReference) {
                return HelperModelResolution(source: binding.primarySource, entry: entry, origin: .inherited)
            }
            guard let entry = parent.resolveCurrentEntry() else {
                logger.warning("resolve(inherited): parent has no resolvable model")
                return nil
            }
            return HelperModelResolution(source: entry.sessionSource, entry: entry, origin: .inherited)
        }

        if let pinned = subAgent?.modelEntryId {
            guard let entry = store.availableEntry(pinned) else {
                guard var fallback = inherited() else { return nil }
                fallback.modelUnavailable = true
                return fallback
            }
            return HelperModelResolution(source: entry.sessionSource, entry: entry, origin: .pinned)
        }
        let selected: ModelEntry?
        let origin: HelperModelOrigin
        switch choice {
        case .sameAsParent: return inherited()
        case .defaultModel: selected = store.defaultPrimaryEntry; origin = .defaultModel
        case .subModel: selected = store.defaultSubEntry; origin = .subModel
        }
        guard let selected else { return inherited() }
        return HelperModelResolution(source: selected.sessionSource, entry: selected, origin: origin)
    }
}
