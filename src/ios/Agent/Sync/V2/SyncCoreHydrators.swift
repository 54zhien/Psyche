import Foundation

/// Per-type "how do I rebuild this from local SQLite?".
@MainActor
final class SyncCoreHydrators {
    static let shared = SyncCoreHydrators()
    private init() {}

    /// "Given recordType + id, return a PortableRecord ready to push (or nil if the local row no longer
    /// exists).".
    typealias Builder = (_ id: String) async -> PortableRecord?

    /// "Given a remote PortableRecord, merge it into local SQLite using this type's conflict resolution.".
    typealias Merger = (_ record: PortableRecord) async -> Void

    /// "Given a record id, propagate its remote deletion locally - but honour soft-delete / tombstone rules
    /// per §3.3.".
    typealias DeletionApplier = (_ id: String) async -> Void

    private var builders: [String: Builder] = [:]
    private var mergers: [String: Merger] = [:]
    private var deleters: [String: DeletionApplier] = [:]

    func register(
        recordType: String,
        builder: Builder?,
        merger: Merger?,
        deletionApplier: DeletionApplier? = nil
    ) {
        if let b = builder { builders[recordType] = b }
        if let m = merger { mergers[recordType] = m }
        if let d = deletionApplier { deleters[recordType] = d }
    }

    func buildPortable(recordType: String, id: String) async -> PortableRecord? {
        guard let b = builders[recordType] else {
            return nil
        }
        return await b(id)
    }

    /// True when this recordType has a builder closure registered.
    func hasBuilder(recordType: String) -> Bool {
        builders[recordType] != nil
    }

    func mergeRemote(_ record: PortableRecord) async {
        guard UploadPolicy.allowsRecordType(record.id.type) else {
            return
        }
        guard let m = mergers[record.id.type] else { return }
        await m(record)
    }

    func applyRemoteDeletion(_ id: SyncRecordID) async {
        guard UploadPolicy.allowsRecordType(id.type) else { return }
        if let d = deleters[id.type] {
            await d(id.id)
            return
        }
    }

    var registeredRecordTypes: [String] {
        Array(Set(builders.keys).union(mergers.keys).union(deleters.keys)).sorted()
    }
}
