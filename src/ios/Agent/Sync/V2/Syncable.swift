import Foundation

/// Scope describes how a Syncable type's records relate to other types.
enum SyncScope<T> {
    /// One singleton record per app.
    case global
    /// One record per object, no parent.
    case perObject(KeyPath<T, String>)
    /// Child of another type.
    case perParent(parentType: String, _ parentIdKeyPath: KeyPath<T, String>)
}

/// Asset upload threshold.
enum AssetPolicy {
    case never
    case ifLargerThan(Int)
}

/// Conflict resolution policy.
enum ConflictPolicy<T> {
    /// Compare a Date keypath; whichever side has the later timestamp wins the entire record.
    case lastWriteWinsByField(KeyPath<T, Date>)

    /// Trust whatever the server returned (CloudKit etag is authoritative).
    case lastWriteWinsByServerEtag

    /// Always accept the incoming record without comparison.
    case alwaysAccept

    /// Custom merge function.
    case custom((_ local: T, _ remote: T) -> T)
}

/// Field type tag for FieldDescriptor.
enum FieldKind {
    case string
    case int
    case double
    case bool
    case date
    case data
    case json(AssetPolicy = .never)
    case asset
}

/// Describes one synced field on a Syncable type.
struct FieldDescriptor<T> {
    let cloudKey: String
    let kind: FieldKind
    let isOptional: Bool
    /// Extract the field's portable value from a model instance.
    let extract: (T) -> PortableFieldValue
    /// Assign a portable value back into a mutable model copy.
    let apply: (inout T, PortableFieldValue) -> Bool

    // MARK: - Convenience builders for common kinds.

    static func string(
        _ key: String,
        _ kp: WritableKeyPath<T, String>,
        optional: Bool = false
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .string,
            isOptional: optional,
            extract: { .string($0[keyPath: kp]) },
            apply: { model, value in
                if case .string(let s) = value { model[keyPath: kp] = s; return true }
                return false
            }
        )
    }

    static func optionalString(
        _ key: String,
        _ kp: WritableKeyPath<T, String?>
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .string,
            isOptional: true,
            extract: {
                if let v = $0[keyPath: kp] { return .string(v) }
                return .null
            },
            apply: { model, value in
                switch value {
                case .null:           model[keyPath: kp] = nil; return true
                case .string(let s):  model[keyPath: kp] = s;   return true
                default:              return false
                }
            }
        )
    }

    static func int(
        _ key: String,
        _ kp: WritableKeyPath<T, Int>
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .int,
            isOptional: false,
            extract: { .int($0[keyPath: kp]) },
            apply: { model, value in
                if case .int(let i) = value { model[keyPath: kp] = i; return true }
                return false
            }
        )
    }

    static func optionalInt(
        _ key: String,
        _ kp: WritableKeyPath<T, Int?>
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .int,
            isOptional: true,
            extract: {
                if let v = $0[keyPath: kp] { return .int(v) }
                return .null
            },
            apply: { model, value in
                switch value {
                case .null:        model[keyPath: kp] = nil; return true
                case .int(let i):  model[keyPath: kp] = i;   return true
                default:           return false
                }
            }
        )
    }

    static func date(
        _ key: String,
        _ kp: WritableKeyPath<T, Date>
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .date,
            isOptional: false,
            extract: { .date($0[keyPath: kp]) },
            apply: { model, value in
                if case .date(let d) = value { model[keyPath: kp] = d; return true }
                return false
            }
        )
    }

    static func optionalDate(
        _ key: String,
        _ kp: WritableKeyPath<T, Date?>
    ) -> FieldDescriptor<T> {
        FieldDescriptor(
            cloudKey: key,
            kind: .date,
            isOptional: true,
            extract: {
                if let v = $0[keyPath: kp] { return .date(v) }
                return .null
            },
            apply: { model, value in
                switch value {
                case .null:        model[keyPath: kp] = nil; return true
                case .date(let d): model[keyPath: kp] = d;   return true
                default:           return false
                }
            }
        )
    }
}

/// Metadata that describes how to sync one Syncable type.
struct SyncTypeMetadata<T: Syncable> {
    let recordType: String
    let idKeyPath: KeyPath<T, String>
    let scope: SyncScope<T>
    let fields: [FieldDescriptor<T>]
    let conflictPolicy: ConflictPolicy<T>
    /// Bumped manually each time `fields` gains a new entry.
    let version: Int
    /// Optional: if non-nil, written into PortableRecord.minimumCompatibleVersion on every outbound record
    /// of this type.
    let minimumCompatibleVersion: Int?

    /// Optional cleanup hook called when a record of this type is locally deleted (lets the type's owner
    /// clean up filesystem assets, caches, etc. that aren't covered by the SQLite delete).
    let cleanupOnDelete: ((T) -> Void)?

    init(
        recordType: String,
        idKeyPath: KeyPath<T, String>,
        scope: SyncScope<T>,
        fields: [FieldDescriptor<T>],
        conflictPolicy: ConflictPolicy<T>,
        version: Int = 1,
        minimumCompatibleVersion: Int? = nil,
        cleanupOnDelete: ((T) -> Void)? = nil
    ) {
        self.recordType = recordType
        self.idKeyPath = idKeyPath
        self.scope = scope
        self.fields = fields
        self.conflictPolicy = conflictPolicy
        self.version = version
        self.minimumCompatibleVersion = minimumCompatibleVersion
        self.cleanupOnDelete = cleanupOnDelete
    }

    /// The id of a given model instance.
    func id(of value: T) -> String { value[keyPath: idKeyPath] }

    /// If `scope` is per-parent, return the parent's id; nil for global / perObject.
    func parentId(of value: T) -> (parentType: String, parentId: String)? {
        if case .perParent(let parentType, let kp) = scope {
            return (parentType, value[keyPath: kp])
        }
        return nil
    }
}

/// Application types adopt this to declare themselves as syncable.
protocol Syncable {
    static var syncMetadata: SyncTypeMetadata<Self> { get }
}
