import Foundation

@MainActor
protocol ConfigCollection {
    /// First segment of every member's path, e.g. "models" or "groups".
    var basePath: String { get }
    var displayName: String { get }
    var description: String { get }

    var addable: Bool { get }
    var removable: Bool { get }
    /// Risk applied to add/remove operations (children declare their own
    /// per-field risk). Defaults to `.sensitive` because creating or
    /// destroying structured records is more impactful than tweaking a
    /// scalar.
    var risk: ConfigRisk { get }

    func childIds() -> [String]

    /// All field instances exposed for one child id. Empty if id missing.
    /// Each returned field's `path` MUST start with "<basePath>.<id>.".
    func fields(for id: String) -> [ConfigField]

    /// Schema for the JSON object accepted by `add`. Drives `--help`
    /// output and pre-write validation. `.json` allows the collection
    /// to do its own parsing.
    var addPayloadSchema: ConfigValueSchema { get }

    /// Create a new child. Returns the new id; the bridge appends an
    /// audit row `<basePath>.<newId>` with old="" and new=payload.
    func add(_ payload: ConfigValue) throws -> String

    /// Remove a child. Throws if id missing or not removable (e.g.
    /// API-reported model entries can't be deleted, only hidden).
    func remove(id: String) throws

    // MARK: [T-config-readable] Human-readable descriptions — no defaults, so
    // a new collection does not compile until it says how it reads.

    /// Localization key naming a child's field in a sentence, with the
    /// child's name as %1$@ and the field label as %2$@, e.g.
    /// "Group “%1$@” – %2$@".
    var readableSubjectFormat: String { get }

    /// The child's user-facing name (group name, provider label, …), or nil
    /// when `id` is not a child. Called before the write, so a removed child
    /// is still named.
    func entityLabel(id: String) -> String?

    /// Sentences describing an `add`. The payload is already secret-masked.
    func readableForAdd(_ payload: RedactedConfigValue) -> [ReadableLine]

    /// Sentences describing a `remove`, rendered BEFORE the removal.
    func readableForRemove(id: String) -> [ReadableLine]
}

extension ConfigCollection {
    var addable: Bool { true }
    var removable: Bool { true }
    var risk: ConfigRisk { .sensitive }
}
