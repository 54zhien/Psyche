import Foundation

/// A dynamically-keyed group of fields, e.g. one ModelEntry per uuid, one ProviderInstance per id, one
/// ModelGroup per id.
@MainActor
protocol ConfigCollection {
    /// First segment of every member's path, e.g. "models" or "groups".
    var basePath: String { get }
    var displayName: String { get }
    var description: String { get }

    var addable: Bool { get }
    var removable: Bool { get }
    /// Risk applied to add/remove operations (children declare their own per-field risk).
    var risk: ConfigRisk { get }

    /// Currently-existing child ids.
    func childIds() -> [String]

    /// All field instances exposed for one child id.
    func fields(for id: String) -> [ConfigField]

    /// Schema for the JSON object accepted by `add`.
    var addPayloadSchema: ConfigValueSchema { get }

    /// Create a new child.
    func add(_ payload: ConfigValue) throws -> String

    /// Remove a child.
    func remove(id: String) throws

    // MARK: [T-config-readable] Human-readable descriptions — no defaults, so

    /// Localization key naming a child's field in a sentence, with the child's name as %1$@ and the field
    /// label as %2$@, e.g.
    var readableSubjectFormat: String { get }

    /// The child's user-facing name (group name, provider label, …), or nil when `id` is not a child.
    func entityLabel(id: String) -> String?

    /// Sentences describing an `add`.
    func readableForAdd(_ payload: RedactedConfigValue) -> [ReadableLine]

    /// Sentences describing a `remove`, rendered BEFORE the removal.
    func readableForRemove(id: String) -> [ReadableLine]
}

extension ConfigCollection {
    var addable: Bool { true }
    var removable: Bool { true }
    var risk: ConfigRisk { .sensitive }
}
