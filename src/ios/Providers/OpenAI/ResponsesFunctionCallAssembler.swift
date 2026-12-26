import Foundation
import CryptoKit
import os.log

// MARK: - Responses API function-call assembly

// BEGIN ResponsesFunctionCallAssembler
/// [T-ios-responses-empty-args] Builds each Responses API `function_call`
/// from its stream events.
///
/// The stream used to take a call's arguments ONLY from the
/// `function_call_arguments.delta` events keyed by `item_id`. An upstream that
/// never streams deltas (some relays and compatible endpoints send the full
/// arguments only on `output_item.done`), or whose deltas name a different
/// `item_id`, left the buffer empty, and the call went out as `{}` — which the
/// tool preflight then blocks with `chunkCount=0`.
///
/// Arguments are now picked, first non-empty wins:
///   1. `arguments` on the `output_item.done` item (authoritative full value),
///   2. `arguments` on `function_call_arguments.done`,
///   3. the concatenated deltas.
/// Each item completes at most once; calls still open at `response.completed`
/// are flushed from the response's `output` array. Pure value type (Foundation
/// only) so a standalone test compiles this exact block.
struct ResponsesFunctionCallAssembler {
    struct Completed: Equatable {
        let itemId: String
        let callId: String
        let name: String
        let json: String
        /// "item", "argumentsDone" or "deltas" — where `json` came from.
        let source: String
        /// False when no `output_item.added` announced this call, so the caller
        /// still owes the UI its block start.
        let announced: Bool
    }

    private struct Pending {
        let callId: String
        let name: String
        let announced: Bool
        var deltas = ""
        var argumentsDone: String?
    }

    private var pending: [String: Pending] = [:]
    private var order: [String] = []
    private var itemIdByOutputIndex: [Int: String] = [:]
    private var completedIds: Set<String> = []
    private var rerouteNoted: Set<String> = []
    private var notes: [String] = []

    /// Diagnostics gathered since the last call, for the caller to log.
    mutating func takeNotes() -> [String] {
        defer { notes.removeAll() }
        return notes
    }

    mutating func added(itemId: String, callId: String, name: String, outputIndex: Int?) {
        guard pending[itemId] == nil, !completedIds.contains(itemId) else { return }
        pending[itemId] = Pending(callId: callId, name: name, announced: true)
        order.append(itemId)
        if let outputIndex { itemIdByOutputIndex[outputIndex] = itemId }
    }

    /// The open call an event refers to: its own `item_id`, else the call at
    /// its `output_index`, else the only open call.
    private func resolve(itemId: String?, outputIndex: Int?) -> String? {
        if let itemId, pending[itemId] != nil { return itemId }
        if let outputIndex, let id = itemIdByOutputIndex[outputIndex], pending[id] != nil { return id }
        if pending.count == 1 { return pending.keys.first }
        return nil
    }

    /// The resolved ids may differ from the event when a gateway sends only
    /// an output index. Keep the assembled value local to the provider.
    mutating func delta(itemId: String?, outputIndex: Int?, delta: String)
        -> (name: String, accumulated: String, callId: String, itemId: String)? {
        guard let id = resolve(itemId: itemId, outputIndex: outputIndex) else {
            notes.append("arguments delta for unknown item_id=\(itemId ?? "nil") output_index=\(outputIndex.map(String.init) ?? "nil") dropped (\(delta.utf8.count) bytes)")
            return nil
        }
        if id != itemId, rerouteNoted.insert(itemId ?? "nil").inserted {
            notes.append("arguments delta item_id=\(itemId ?? "nil") matches no call; routed to \(id)")
        }
        pending[id]?.deltas.append(delta)
        guard let entry = pending[id] else { return nil }
        return (entry.name, entry.deltas, entry.callId, id)
    }

    mutating func argumentsDone(itemId: String?, outputIndex: Int?, arguments: String?) {
        guard let arguments else { return }
        guard let id = resolve(itemId: itemId, outputIndex: outputIndex) else {
            if let itemId, completedIds.contains(itemId) { return }
            notes.append("function_call_arguments.done for unknown item_id=\(itemId ?? "nil") ignored (\(arguments.utf8.count) bytes)")
            return
        }
        pending[id]?.argumentsDone = arguments
    }

    /// `output_item.done` for a function_call. `callId` / `name` from the item
    /// let a call whose `output_item.added` never arrived still be delivered.
    mutating func itemDone(itemId: String, callId: String?, name: String?, arguments: String?) -> Completed? {
        guard !completedIds.contains(itemId) else {
            notes.append("duplicate output_item.done for \(itemId) ignored")
            return nil
        }
        var entry = pending.removeValue(forKey: itemId)
        if entry == nil {
            guard let callId, !callId.isEmpty, let name, !name.isEmpty else {
                notes.append("output_item.done for unannounced item \(itemId) without call_id/name dropped")
                return nil
            }
            notes.append("output_item.done for unannounced item \(itemId); delivering it anyway")
            entry = Pending(callId: callId, name: name, announced: false)
        }
        order.removeAll { $0 == itemId }
        completedIds.insert(itemId)
        return finish(itemId: itemId, entry!, itemArguments: arguments)
    }

    /// `response.completed`: deliver calls whose `output_item.done` never came,
    /// in announcement order. `outputArguments` maps item id → `arguments` from
    /// the response's `output` array.
    mutating func flush(outputArguments: [String: String]) -> [Completed] {
        let ids = order
        order.removeAll()
        return ids.compactMap { id in
            guard let entry = pending.removeValue(forKey: id) else { return nil }
            completedIds.insert(id)
            notes.append("call \(id) had no output_item.done; completed at response.completed")
            return finish(itemId: id, entry, itemArguments: outputArguments[id])
        }
    }

    private mutating func finish(itemId: String, _ entry: Pending, itemArguments: String?) -> Completed {
        func nonEmpty(_ s: String?) -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        let json: String, source: String
        if let a = nonEmpty(itemArguments) { (json, source) = (a, "item") }
        else if let a = nonEmpty(entry.argumentsDone) { (json, source) = (a, "argumentsDone") }
        else { (json, source) = (entry.deltas, "deltas") }
        // Only worth a line when the deltas alone would have produced a different call.
        if source != "deltas", json != entry.deltas {
            notes.append("call \(itemId) name=\(entry.name) arguments from \(source) (\(json.utf8.count) bytes); streamed deltas had \(entry.deltas.utf8.count) bytes")
        }
        return Completed(itemId: itemId, callId: entry.callId, name: entry.name, json: json,
                         source: source, announced: entry.announced)
    }
}
// END ResponsesFunctionCallAssembler

