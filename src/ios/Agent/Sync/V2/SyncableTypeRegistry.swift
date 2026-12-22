import Foundation

/// Type-erased view of a SyncTypeMetadata<T>.
struct AnySyncableTypeMetadata {
    let recordType: String
    let scope: AnySyncScope
    let version: Int
    let minimumCompatibleVersion: Int?

    /// Cloud keys this type knows about.
    let knownCloudKeys: Set<String>

    /// True when this type's metadata declared a custom `cleanupOnDelete`.
    let hasCleanupHook: Bool

    /// Field descriptors as opaque tuples - the transport uses `extractFields(from:)` rather than peeking
    /// inside.
    let fieldKinds: [(cloudKey: String, kind: FieldKind, isOptional: Bool)]

    /// Build a PortableRecord from a Syncable model instance.
    let buildPortable: (_ model: Any) -> PortableRecord?

    /// Apply a remote PortableRecord onto a fresh model instance produced by `makeBlank` and return it.
    let applyPortableToBlank: ((PortableRecord) -> Any?)?

    /// Apply a remote PortableRecord onto an existing local model copy.
    let applyPortableToExisting: (_ existing: Any, _ remote: PortableRecord) -> Any?

    /// Resolve a conflict between two model instances.
    let resolveConflict: (_ local: Any, _ remote: Any) -> Any?

    /// Untyped scope description so transports can switch on scope without re-introducing the generic.
    enum AnySyncScope {
        case global
        case perObject
        case perParent(parentType: String)
    }
}

/// Singleton registry of every Syncable type the app supports.
final class SyncableTypeRegistry: @unchecked Sendable {
    static let shared = SyncableTypeRegistry()
    private init() {}

    private let lock = NSLock()
    private var byRecordType: [String: AnySyncableTypeMetadata] = [:]

    /// Register a Syncable type.
    func register<T: Syncable>(_ type: T.Type) {
        let m = T.syncMetadata
        let erased = Self.erase(m)
        lock.lock(); defer { lock.unlock() }
        if let existing = byRecordType[m.recordType] {
            assert(existing.version == erased.version, "[SyncableTypeRegistry] type \(m.recordType) re-registered with different version (\(existing.version) vs \(erased.version))")
            return
        }
        byRecordType[m.recordType] = erased
    }

    /// Look up a registered type by its wire `recordType` name.
    func metadata(for recordType: String) -> AnySyncableTypeMetadata? {
        lock.lock(); defer { lock.unlock() }
        return byRecordType[recordType]
    }

    /// All registered record types.
    var allRecordTypes: [String] {
        lock.lock(); defer { lock.unlock() }
        return Array(byRecordType.keys).sorted()
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return byRecordType.count
    }

    // MARK: - Erasure

    private static func erase<T: Syncable>(_ m: SyncTypeMetadata<T>) -> AnySyncableTypeMetadata {
        let scope: AnySyncableTypeMetadata.AnySyncScope = {
            switch m.scope {
            case .global: return .global
            case .perObject: return .perObject
            case .perParent(let pType, _): return .perParent(parentType: pType)
            }
        }()

        let knownKeys = Set(m.fields.map(\.cloudKey))
        let kinds = m.fields.map { ($0.cloudKey, $0.kind, $0.isOptional) }

        let buildPortable: (Any) -> PortableRecord? = { anyModel in
            guard let model = anyModel as? T else { return nil }
            var fields: [String: PortableFieldValue] = [:]
            for f in m.fields {
                fields[f.cloudKey] = f.extract(model)
            }
            let updatedAt: Date = {
                if case .lastWriteWinsByField(let kp) = m.conflictPolicy {
                    return model[keyPath: kp]
                }
                return Date()
            }()
            let recordId = m.id(of: model)
            return PortableRecord(
                id: SyncRecordID(type: m.recordType, id: recordId),
                fields: fields,
                assets: [:],
                schemaVersion: m.version,
                minimumCompatibleVersion: m.minimumCompatibleVersion,
                unknownFields: [:],
                updatedAt: updatedAt
            )
        }

        let applyPortableToExisting: (Any, PortableRecord) -> Any? = { existing, remote in
            guard var model = existing as? T else { return nil }
            for f in m.fields {
                if let value = remote.fields[f.cloudKey] {
                    _ = f.apply(&model, value)
                }
            }
            return model
        }

        let applyPortableToBlank: ((PortableRecord) -> Any?)? = nil

        let resolveConflict: (Any, Any) -> Any? = { local, remote in
            guard let lModel = local as? T, let rModel = remote as? T else { return nil }
            switch m.conflictPolicy {
            case .lastWriteWinsByField(let kp):
                return lModel[keyPath: kp] >= rModel[keyPath: kp] ? lModel : rModel
            case .lastWriteWinsByServerEtag:
                return rModel
            case .alwaysAccept:
                return rModel
            case .custom(let merge):
                return merge(lModel, rModel)
            }
        }

        return AnySyncableTypeMetadata(
            recordType: m.recordType,
            scope: scope,
            version: m.version,
            minimumCompatibleVersion: m.minimumCompatibleVersion,
            knownCloudKeys: knownKeys,
            hasCleanupHook: m.cleanupOnDelete != nil,
            fieldKinds: kinds,
            buildPortable: buildPortable,
            applyPortableToBlank: applyPortableToBlank,
            applyPortableToExisting: applyPortableToExisting,
            resolveConflict: resolveConflict
        )
    }
}
