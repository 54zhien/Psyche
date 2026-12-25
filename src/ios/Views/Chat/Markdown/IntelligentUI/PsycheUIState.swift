import Foundation
import CryptoKit

struct PsycheUIState: Codable, Equatable, Sendable {
    var checked: Set<Int> = []
    var expanded: Set<Int> = []
    var values: [Double] = []
    var selection: Int?
    var mode = 0
    var answer: Int?

    func validated(for card: PsycheUICard) -> Self {
        var safe = self
        safe.checked = checked.intersection(card.items.indices)
        safe.expanded = expanded.intersection(card.items.indices)
        if let selection, !card.items.indices.contains(selection) { safe.selection = nil }
        if let answer, card.quiz?.choices.indices.contains(answer) != true { safe.answer = nil }
        if !(0...5).contains(mode) { safe.mode = 0 }
        if values.count != card.parameters.count ||
            !zip(card.parameters, values).allSatisfy({ $1.isFinite && ($0.min...$0.max).contains($1) }) {
            safe.values = []
        }
        return safe
    }
}

/// Only numeric interactions and indices are local. Neither the original
/// response nor edits to it are ever written to the chat or provider store.
@MainActor
final class PsycheUIStateStore {
    static let shared = PsycheUIStateStore()
    private static let storageKey = "psyche.intelligentUI.interactions.v1"
    private let defaults: UserDefaults
    private let limit: Int
    private struct Entry: Codable {
        var key: String
        var state: PsycheUIState
    }
    private var recent: [Entry]
    private var flushTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, limit: Int = 256) {
        self.defaults = defaults
        self.limit = max(1, limit)
        if let data = defaults.data(forKey: Self.storageKey), data.count <= 512 * 1024,
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            recent = Array(saved.suffix(self.limit))
        } else {
            recent = []
        }
    }

    nonisolated static func identity(scope: String, index: Int, payload: String) -> String {
        let key = "\(scope.utf8.count):\(scope):\(index):\(payload)"
        return Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }

    func value(for key: String, card: PsycheUICard) -> PsycheUIState {
        recent.last(where: { $0.key == key })?.state.validated(for: card) ?? PsycheUIState()
    }

    func update(_ state: PsycheUIState, for key: String) {
        recent.removeAll { $0.key == key }
        if state != PsycheUIState() { recent.append(Entry(key: key, state: state)) }
        if recent.count > limit { recent.removeFirst(recent.count - limit) }
        // Do not serialize the full state cache on every frame of a slider drag.
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.flush()
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        if recent.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(recent) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
