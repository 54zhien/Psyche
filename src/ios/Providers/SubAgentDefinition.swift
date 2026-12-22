import Foundation

/// Hard limits on the Sub Agent roster.
enum SubAgentLimits {
    /// Including the built-in one.
    static let maxCount = 10
    static let nameMaxLength = 40
    /// The only free text that reaches the main conversation.
    static let descriptionMaxLength = 200
    /// Child-session only; bounded so one definition cannot eat the child's context.
    static let instructionsMaxLength = 4000
}

/// One named sub agent the main model can delegate to by name.
struct SubAgentDefinition: Identifiable, Codable, Hashable {
    /// The built-in definition's fixed id.
    static let builtInId = "builtin.general"

    /// The sub agent tool's wire name.
    static let toolName = "subagent_task"

    /// The built-in's stored name, deliberately not localized.
    static let builtInName = "General Sub Agent"

    /// Also not localized: this goes into the system-prompt roster the model reads to decide what to
    /// delegate.
    static let builtInDescription =
        "Open-ended work that needs its own tool loop: exploring a codebase or the web over many rounds, "
        + "digesting bulk output into a conclusion, or running independent branches in parallel."

    /// Localized label for the settings list and editor.
    var displayName: String {
        isBuiltIn ? AppLocalized("General Sub Agent") : name
    }

    /// Localized description for the settings screen, mirroring `displayName`.
    var displayDescription: String {
        isBuiltIn
            ? AppLocalized("Open-ended work that needs its own tool loop: exploring a codebase or the web over many rounds, digesting bulk output into a conclusion, or running independent branches in parallel.")
            : description
    }

    let id: String
    var name: String
    /// What the main model reads to decide whether to pick this agent.
    var description: String
    /// Appended to the child session's brief.
    var instructions: String
    /// nil = the delegating model chooses primary/sub per task (today's behaviour).
    var modelGroupId: String?
    /// Reasoning intensity for runs of this sub agent, overriding whatever the resolved model group
    /// defaults to.
    var thinkingLevelOverride: ThinkingLevel?
    let isBuiltIn: Bool
    var sortOrder: Int
    var updatedAt: Date

    init(id: String = UUID().uuidString,
         name: String,
         description: String,
         instructions: String = "",
         modelGroupId: String? = nil,
         thinkingLevelOverride: ThinkingLevel? = nil,
         isBuiltIn: Bool = false,
         sortOrder: Int = 0,
         updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.description = description
        self.instructions = instructions
        self.modelGroupId = modelGroupId
        self.thinkingLevelOverride = thinkingLevelOverride
        self.isBuiltIn = isBuiltIn
        self.sortOrder = sortOrder
        self.updatedAt = updatedAt
    }

    /// The built-in general sub agent, inserted by `ensureBuiltIn` when absent.
    static func makeBuiltIn(sortOrder: Int = 0) -> SubAgentDefinition {
        SubAgentDefinition(
            id: builtInId,
            name: builtInName,
            description: builtInDescription,
            instructions: "",
            modelGroupId: nil,
            isBuiltIn: true,
            sortOrder: sortOrder
        )
    }

    // MARK: - Clamping

    /// Field-level clamp applied on load and on save.
    func clamped() -> SubAgentDefinition {
        var copy = self
        copy.name = String(name.prefix(SubAgentLimits.nameMaxLength))
        copy.description = String(description.prefix(SubAgentLimits.descriptionMaxLength))
        copy.instructions = String(instructions.prefix(SubAgentLimits.instructionsMaxLength))
        return copy
    }

    /// Whether any field was over its limit - used only to decide whether to log.
    var exceedsLimits: Bool {
        name.count > SubAgentLimits.nameMaxLength
            || description.count > SubAgentLimits.descriptionMaxLength
            || instructions.count > SubAgentLimits.instructionsMaxLength
    }
}

/// Roster-level rules: the built-in must exist, the list is bounded, ordering is the disclosure order.
enum SubAgentRoster {

    /// Normalise a decoded roster: guarantee the built-in, clamp every field, bound the count, and renumber
    /// `sortOrder` densely from 0.
    static func normalize(_ input: [SubAgentDefinition],
                          log: ((String) -> Void)? = nil) -> [SubAgentDefinition] {
        var list = input

        let builtInIndex = list.firstIndex { $0.id == SubAgentDefinition.builtInId }
        var builtIn: SubAgentDefinition
        if let idx = builtInIndex {
            builtIn = list.remove(at: idx)
            if builtIn.name != SubAgentDefinition.builtInName
                || builtIn.description != SubAgentDefinition.builtInDescription {
                log?("[SubAgents] restoring the built-in's canonical name/description")
                builtIn.name = SubAgentDefinition.builtInName
                builtIn.description = SubAgentDefinition.builtInDescription
            }
        } else {
            builtIn = SubAgentDefinition.makeBuiltIn()
            log?("[SubAgents] built-in definition missing — reinserting")
        }

        list.sort { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }

        let allowedCustom = max(0, SubAgentLimits.maxCount - 1)
        if list.count > allowedCustom {
            let dropped = list.suffix(from: allowedCustom).map(\.name)
            log?("[SubAgents] roster over the limit — keeping \(allowedCustom) of \(list.count) custom definitions, dropping: \(dropped.joined(separator: ", "))")
            list = Array(list.prefix(allowedCustom))
        }

        if builtIn.exceedsLimits || list.contains(where: { $0.exceedsLimits }) {
            log?("[SubAgents] one or more definitions exceeded field limits — truncating")
        }

        builtIn = builtIn.clamped()
        var out: [SubAgentDefinition] = [builtIn]
        for (i, def) in list.enumerated() {
            var d = def.clamped()
            if d.isBuiltIn || d.id == SubAgentDefinition.builtInId { continue }
            d.sortOrder = i + 1
            out.append(d)
        }
        out[0].sortOrder = 0
        return out
    }

    /// The definition a delegation should run under.
    static func resolve(name: String?, in roster: [SubAgentDefinition]) -> SubAgentDefinition? {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return roster.first { $0.id == SubAgentDefinition.builtInId } ?? roster.first
        }
        return roster.first { nameKey($0.name) == nameKey(raw) }
    }

    /// The canonical form two names are compared by.
    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Merge two rosters, collapsing same-NAME records that carry different ids.
    static func merge(local: [SubAgentDefinition],
                      remote: [SubAgentDefinition],
                      log: ((String) -> Void)? = nil) -> [SubAgentDefinition] {
        var winners: [String: SubAgentDefinition] = [:]
        var order: [String] = []

        func consider(_ def: SubAgentDefinition) {
            let key = nameKey(def.name)
            guard let held = winners[key] else {
                winners[key] = def
                order.append(key)
                return
            }
            if held.id == def.id {
                if def.updatedAt > held.updatedAt { winners[key] = def }
                return
            }
            if held.id == SubAgentDefinition.builtInId { return }
            if def.id == SubAgentDefinition.builtInId {
                winners[key] = def
                return
            }
            let winner: SubAgentDefinition
            if def.updatedAt != held.updatedAt {
                winner = def.updatedAt > held.updatedAt ? def : held
            } else {
                winner = def.id < held.id ? def : held
            }
            let loser = winner.id == def.id ? held : def
            winners[key] = winner
            log?("[SubAgents] name collision '\(def.name)' — kept \(winner.id.prefix(8)), dropped \(loser.id.prefix(8))")
        }

        for d in local { consider(d) }
        for d in remote { consider(d) }

        return normalize(order.compactMap { winners[$0] }, log: log)
    }
}
