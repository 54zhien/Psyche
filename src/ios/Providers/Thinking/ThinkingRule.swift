import Foundation

/// One entry in a provider's thinking-rules list.
struct ThinkingRule: Equatable, Identifiable {

    enum Kind: Equatable {
        /// A user-authored rule.
        case custom
        /// A specific vendor's documented shape (DeepSeek official, Venice, Ark…).
        case officialVendor
        /// The fallback for a providerType when no vendor rule matched.
        case providerTypeDefault
    }

    /// Which models this rule applies to.
    enum Scope: Equatable {
        case allModels
        /// Glob against the model id, `*` being the only wildcard.
        case modelPattern(String)

        /// Case-insensitive, and normalises `.` to `-` before matching.
        func matches(_ modelId: String) -> Bool {
            switch self {
            case .allModels:
                return true
            case .modelPattern(let pattern):
                return Self.glob(pattern.lowercased().replacingOccurrences(of: ".", with: "-"),
                                 matches: modelId.lowercased().replacingOccurrences(of: ".", with: "-"))
            }
        }

        /// Minimal glob: `*` matches any run of characters, everything else is literal.
        static func glob(_ pattern: String, matches input: String) -> Bool {
            let parts = pattern.components(separatedBy: "*")
            if parts.count == 1 { return input == pattern }

            var cursor = input.startIndex
            for (i, part) in parts.enumerated() {
                if part.isEmpty { continue }
                if i == 0 {
                    guard input.hasPrefix(part) else { return false }
                    cursor = input.index(cursor, offsetBy: part.count)
                    continue
                }
                if i == parts.count - 1 && !pattern.hasSuffix("*") {
                    guard input.hasSuffix(part),
                          input.distance(from: cursor, to: input.endIndex) >= part.count else { return false }
                    continue
                }
                guard let found = input.range(of: part, range: cursor..<input.endIndex) else { return false }
                cursor = found.upperBound
            }
            return true
        }
    }

    var kind: Kind
    var scope: Scope
    /// `nil` means "this rule expresses no opinion on the wire shape" - resolution then falls through to
    /// the next fallback layer (design §4.2 stage B).
    var wireFormat: ThinkingWireFormat?
    /// Phase 2.
    var reasoningEcho: ReasoningEchoPolicy?
    /// Human-readable identifier, surfaced in the resolution trace.
    var label: String
    /// Stable identity.
    var id: String

    /// True when the user may edit or delete this rule.
    var isEditable: Bool { kind == .custom }

    init(
        kind: Kind,
        scope: Scope,
        wireFormat: ThinkingWireFormat?,
        reasoningEcho: ReasoningEchoPolicy? = nil,
        label: String,
        id: String? = nil
    ) {
        self.kind = kind
        self.scope = scope
        self.wireFormat = wireFormat
        self.reasoningEcho = reasoningEcho
        self.label = label
        self.id = id ?? (kind == .custom
            ? UUID().uuidString
            : "builtin:\(label):\(scope.persistedKind):\(scope.persistedPattern ?? "*")")
    }
}

/// How captured reasoning is echoed back on assistant history turns.
struct ReasoningEchoPolicy: Equatable {
    /// `reasoning_content` / `reasoning` / `reasoning_text` - the three spellings observed in the wild,
    /// sometimes three different ones on a single gateway (Psyche#171).
    var fieldName: String
    var timing: Timing

    enum Timing: Equatable {
        /// Some gateways validate unconditionally once thinking is active (nous).
        case everyTurn
        /// DeepSeek's documented requirement: only tool-call turns must echo.
        case afterToolUseOnly
        /// Mistral: never, in any situation.
        case never
    }
}
