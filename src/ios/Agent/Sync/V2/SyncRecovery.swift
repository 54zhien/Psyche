import CloudKit
import Foundation
import SQLite3

/// Large messages have one versioned payload. The record still carries the
/// conversation, ordering, attribution and conflict fields for queries.
struct PsycheMessagePayload: Codable {
    let messageId: String
    let sessionId: String
    let parts: String
    let reasoning: String?
    let usage: String?

    static let key = "messageBodyAsset"
    static let sizeKey = "messageBodyAsset_size"
    static let contentKeys = ["partsJson", "reasoningContent", "tokenUsageJson"]

    static func requiresAsset(_ record: PortableRecord, threshold: Int) -> Bool {
        inlineSize(record) > threshold
    }

    static func inlineSize(_ record: PortableRecord) -> Int {
        guard record.id.type == "MessageV2" else { return 0 }
        return contentKeys.reduce(0) { sum, key in
            if case .string(let value)? = record.fields[key] { return sum + value.utf8.count }
            return sum
        }
    }

    enum Problem: LocalizedError {
        case incomplete
        var errorDescription: String? { AppLocalized("A cloud message could not be decoded.") }
    }

    static func stage(_ record: PortableRecord, at directory: URL) throws -> PortableAsset {
        func string(_ key: String) -> String? {
            guard case .string(let text)? = record.fields[key] else { return nil }
            return text
        }
        guard let parts = string("partsJson"), let session = string("sessionId"),
              record.id.id == string("messageId") else { throw Problem.incomplete }
        let payload = Self(messageId: record.id.id, sessionId: session, parts: parts,
                           reasoning: string("reasoningContent"), usage: string("tokenUsageJson"))
        let data = try JSONEncoder().encode(payload)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return PortableAsset(key: key, fileURL: url, size: data.count, mimeType: "application/json")
    }

    /// The transport mapped the file while CloudKit owned it. Do the JSON
    /// work off the UI thread. Never interpret a missing attachment as [].
    static func expanded(_ record: PortableRecord) async throws -> PortableRecord {
        guard record.id.type == "MessageV2" else { return record }
        guard record.fields["messageId"] == .string(record.id.id),
              case .string(let session)? = record.fields["sessionId"], !session.isEmpty,
              case .string(let role)? = record.fields["role"], !role.isEmpty,
              case .date(_)? = record.fields["createdAt"] else { throw Problem.incomplete }
        return try await Task.detached(priority: .utility) {
            var fields = record.fields
            if case .string(_)? = fields["partsJson"] {
                // A shortened message supersedes a previously uploaded asset.
            } else {
                guard case .data(let data)? = fields[key],
                      case .int(let size)? = fields[sizeKey], size > 0, size == data.count else {
                    throw Problem.incomplete
                }
                let body = try JSONDecoder().decode(Self.self, from: data)
                guard record.id.id == body.messageId, session == body.sessionId else { throw Problem.incomplete }
                fields["partsJson"] = .string(body.parts)
                fields["reasoningContent"] = body.reasoning.map(PortableFieldValue.string) ?? .null
                fields["tokenUsageJson"] = body.usage.map(PortableFieldValue.string) ?? .null
            }
            guard case .string(let parts)? = fields["partsJson"],
                  (try? JSONDecoder().decode([ContentPart].self, from: Data(parts.utf8))) != nil
            else { throw Problem.incomplete }
            fields.removeValue(forKey: key)
            fields.removeValue(forKey: sizeKey)
            return PortableRecord(id: record.id, fields: fields, assets: record.assets,
                                  schemaVersion: record.schemaVersion,
                                  minimumCompatibleVersion: record.minimumCompatibleVersion,
                                  unknownFields: record.unknownFields, updatedAt: record.updatedAt)
        }.value
    }
}

struct PsycheSyncIssue: Identifiable {
    let record: SyncRecordID
    let direction: String
    let operation: String
    let reason: String
    let failedAt: Date
    var id: String { direction + ":" + record.description }
}

extension ChatStore {
    /// Only quarantine the exact operation that failed. A newer edit must
    /// keep its place. Leave the dirty row alone if persisting the issue fails.
    func parkRejectedUpload(_ id: SyncRecordID, operation: String, sentAt: Double, reason: String) {
        let sql = """
        INSERT OR REPLACE INTO sync_transfer_issues
        SELECT record_type,record_id,'upload',operation,?,? FROM sync_dirty_records
        WHERE record_type=? AND record_id=? AND operation=? AND created_at<=?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: String(reason.prefix(240)))
        sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
        bindText(stmt, index: 3, value: id.type)
        bindText(stmt, index: 4, value: id.id)
        bindText(stmt, index: 5, value: operation)
        sqlite3_bind_double(stmt, 6, sentAt)
        guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return }
        clearDirtyRecord(recordName: id.description, ifOperation: operation, ifCreatedAtAtMost: sentAt)
    }

    func noteMissingMessageBody(_ id: SyncRecordID, deferred: Bool = false) {
        var stmt: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO sync_transfer_issues VALUES (?,?,'download','fetch',?,?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id.type)
        bindText(stmt, index: 2, value: id.id)
        bindText(stmt, index: 3, value: deferred ? "deferred" : "invalid")
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func clearTransferIssue(_ id: SyncRecordID, direction: String) {
        var stmt: OpaquePointer?
        let sql = "DELETE FROM sync_transfer_issues WHERE record_type=? AND record_id=? AND direction=?"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id.type)
        bindText(stmt, index: 2, value: id.id)
        bindText(stmt, index: 3, value: direction)
        sqlite3_step(stmt)
    }

    func transferIssues() -> [PsycheSyncIssue] {
        var stmt: OpaquePointer?
        let sql = """
        SELECT record_type,record_id,direction,operation,reason,failed_at
        FROM sync_transfer_issues ORDER BY failed_at DESC
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var result: [PsycheSyncIssue] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            func text(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
            result.append(PsycheSyncIssue(record: SyncRecordID(type: text(0), id: text(1)),
                                          direction: text(2), operation: text(3), reason: text(4),
                                          failedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))))
        }
        return result
    }

    func requeueRejectedUpload(_ issue: PsycheSyncIssue) -> Bool {
        // A new local operation removes the issue via the DB trigger. Never
        // replay a stale delete from an already open Settings screen.
        let id = issue.record
        guard issue.direction == "upload", !syncZoneName.isEmpty,
              UploadPolicy.allowsRecordType(id.type),
              transferIssues().contains(where: { $0.id == issue.id && $0.failedAt == issue.failedAt })
        else { return false }
        markDirty(recordType: id.type, recordId: id.id, operation: issue.operation)
        return !transferIssues().contains(where: { $0.id == issue.id })
    }
}

@available(iOS 17.0, *)
extension SyncCore {
    func retryTransfer(_ issue: PsycheSyncIssue) async throws {
        guard isRunning else { throw SyncTransportError.notStarted }
        if issue.direction == "upload" {
            let pending = await ChatStore.shared.transferIssues()
            if issue.operation != "delete",
               pending.contains(where: { $0.record == issue.record && $0.direction == "download" }) {
                throw NSError(domain: "Psyche.Sync", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: AppLocalized("Retry the download before uploading this message.")
                ])
            }
            guard await ChatStore.shared.requeueRejectedUpload(issue) else {
                throw NSError(domain: "Psyche.Sync", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: AppLocalized("Check the upload settings and try again.")
                ])
            }
            scheduleSend(delay: 0.1)
            return
        }
        let id = issue.record
        guard UploadPolicy.allowsRecordType(id.type) else {
            throw NSError(domain: "Psyche.Sync", code: 1, userInfo: [
                NSLocalizedDescriptionKey: AppLocalized("Check the upload settings and try again.")
            ])
        }
        guard id.type == "MessageV2", ICloudSharedZoneTransport.isValidCKRecordName(id.description),
              let cloud = transports.compactMap({ $0 as? ICloudSharedZoneTransport }).first
        else { throw SyncTransportError.notStarted }
        let recordID = CKRecord.ID(recordName: id.description, zoneID: .init(zoneName: ICloudSharedZoneTransport.sharedZoneName))
        let ck = try await cloud.container.privateCloudDatabase.record(for: recordID)
        guard isRunning, let portable = cloud.toPortable(ck, registry: SyncableTypeRegistry.shared),
              portable.id == id, (portable.minimumCompatibleVersion ?? 1) <= SyncedMessage.syncMetadata.version
        else { throw PsycheMessagePayload.Problem.incomplete }
        let ready = try await PsycheMessagePayload.expanded(portable)
        await applyPortables([ready], transportName: cloud.name)
        let outstanding = await ChatStore.shared.transferIssues()
        if outstanding.contains(where: { $0.id == issue.id }) {
            throw NSError(domain: "Psyche.Sync", code: 2, userInfo: [
                NSLocalizedDescriptionKey: AppLocalized("Wait for the chat to sync and finish running, then retry.")
            ])
        }
    }
}
