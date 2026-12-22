#if DEBUG
import Foundation

/// Remote driver for `psyche-config`.
enum DebugRPCConfig {

    private static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let v = value else { throw DebugRPCErr(-32602, "Missing required param: \(name)") }
        return v
    }

    /// `config.get` - read one registered path.
    static func get(params: [String: Any]) async throws -> [String: Any] {
        let path = try need(params["path"] as? String, "path")
        let filter = params["filter"] as? String
        let page = params["page"] as? Int ?? 0
        let pageSize = params["pageSize"] as? Int ?? 0
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let raw = ConfigOffloadBridge.readField(
                    path: path, filter: filter, page: page, pageSize: pageSize)
                cont.resume(returning: (raw as? [String: Any]) ?? ["ok": false, "error": "bridge_returned_non_dictionary"])
            }
        }
    }

    /// `config.set` - write one or more paths through the real write batch.
    static func set(params: [String: Any]) async throws -> [String: Any] {
        var items: [NSDictionary] = []
        if let raw = params["items"] as? [[String: Any]] {
            for it in raw {
                let p = try need(it["path"] as? String, "items[].path")
                let v = (it["value_json"] as? String) ?? "null"
                items.append(["path": p, "value_json": v] as NSDictionary)
            }
        } else {
            let p = try need(params["path"] as? String, "path")
            let v = (params["value_json"] as? String) ?? "null"
            items.append(["path": p, "value_json": v] as NSDictionary)
        }
        guard !items.isEmpty else { throw DebugRPCErr(-32602, "No items to write") }

        let caption = params["caption"] as? String ?? "debug rpc config.set"
        let actor = params["actor"] as? String ?? "agent"
        let sessionId = params["sessionId"] as? String
        let skip = params["skipConfirmation"] as? Bool ?? false

        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let raw = ConfigOffloadBridge.writeFieldsForDebug(
                    items: items, caption: caption, actorRaw: actor,
                    sessionId: sessionId, skipConfirmation: skip)
                cont.resume(returning: (raw as? [String: Any]) ?? ["ok": false, "error": "bridge_returned_non_dictionary"])
            }
        }
    }

    /// `config.topics` - every registered topic, i.e. `psyche-config --help`'s index.
    static func topics(params: [String: Any]) async throws -> [String: Any] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: ["topics": ConfigOffloadBridge.allTopics()])
            }
        }
    }

    /// `config.topicHelp` - the field schema for one topic, as `psyche-config <topic> --help` prints it.
    static func topicHelp(params: [String: Any]) async throws -> [String: Any] {
        let topic = try need(params["topic"] as? String, "topic")
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let fields = ConfigOffloadBridge.fieldsForTopic(topic)
                cont.resume(returning: [
                    "topic": topic,
                    "fields": fields.compactMap { $0 as? [String: Any] },
                ])
            }
        }
    }

    /// `config.audit` - the audit trail, so a test can prove a write was recorded (and with which
    /// actor/status) rather than merely that it returned ok.
    static func audit(params: [String: Any]) async throws -> [String: Any] {
        let limit = params["limit"] as? Int ?? 20
        let scope = params["scope"] as? String
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let raw = ConfigOffloadBridge.auditList(limit: limit, scope: scope)
                cont.resume(returning: (raw as? [String: Any]) ?? ["ok": false, "error": "bridge_returned_non_dictionary"])
            }
        }
    }
}
#endif
