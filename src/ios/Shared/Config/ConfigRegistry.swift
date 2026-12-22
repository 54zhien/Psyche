import Foundation

/// Single source of truth for every configurable setting in the app.
@MainActor
final class ConfigRegistry {
    static let shared = ConfigRegistry()

    private var fields: [String: ConfigField] = [:]
    private var collections: [String: ConfigCollection] = [:]
    private var didRegisterBuiltins = false

    /// Idempotent.
    func registerBuiltinsIfNeeded() {
        guard !didRegisterBuiltins else { return }
        didRegisterBuiltins = true
        Self.registerBuiltins(into: self)
        ConfigReadableRenderer.validateRegistry(self)
    }

    func register(_ field: ConfigField) {
        fields[field.path] = field
    }

    func register(_ collection: ConfigCollection) {
        collections[collection.basePath] = collection
    }

    /// Look up a field by path.
    func resolveField(path: String) -> ConfigField? {
        if let f = fields[path] { return f }
        guard let (base, id, leaf) = Self.splitCollectionPath(path),
              let coll = collections[base] else { return nil }
        return coll.fields(for: id).first { Self.leaf(of: $0.path) == leaf }
    }

    /// Psyche#390.
    nonisolated static func splitCollectionPath(_ path: String) -> (base: String, id: String, leaf: String)? {
        guard let first = path.firstIndex(of: "."),
              let last = path.lastIndex(of: "."),
              first < last else { return nil }
        let base = String(path[..<first])
        let id = String(path[path.index(after: first)..<last])
        let leaf = String(path[path.index(after: last)...])
        guard !base.isEmpty, !id.isEmpty, !leaf.isEmpty else { return nil }
        return (base, id, leaf)
    }

    /// The part of a field path after its last dot.
    nonisolated static func leaf(of path: String) -> String {
        guard let last = path.lastIndex(of: ".") else { return path }
        return String(path[path.index(after: last)...])
    }

    /// Psyche#390.
    func explainUnknownPath(_ path: String) -> String {
        let base = path.firstIndex(of: ".").map { String(path[..<$0]) } ?? path
        let topicKnown = collections[base] != nil
            || fields.values.contains { $0.access != .hidden && ($0.path == base || $0.path.hasPrefix(base + ".")) }
        guard !base.isEmpty, topicKnown else {
            return "No topic '\(base)'. Run `psyche-config list-topics`."
        }
        guard let coll = collections[base],
              let dot = path.firstIndex(of: ".") else {
            return "No registered field at '\(path)'."
        }
        let rest = String(path[path.index(after: dot)...])
        func leaves(_ id: String) -> [String] {
            coll.fields(for: id).filter { $0.access != .hidden }.map { Self.leaf(of: $0.path) }
        }
        let entryLeaves = leaves(rest)
        if !entryLeaves.isEmpty {
            return "'\(path)' names an entry, not a field. Append a field, e.g. \(base).\(rest).\(entryLeaves[0]). Fields: \(entryLeaves.joined(separator: ", "))."
        }
        if let (_, id, leaf) = Self.splitCollectionPath(path) {
            let idLeaves = leaves(id)
            if !idLeaves.isEmpty {
                return "Unknown field '\(leaf)' for \(base) entry '\(id)'. Fields: \(idLeaves.joined(separator: ", "))."
            }
            return Self.noEntryReason(base: base, id: id)
        }
        return Self.noEntryReason(base: base, id: rest)
    }

    nonisolated private static func noEntryReason(base: String, id: String) -> String {
        "No entry '\(id)' under '\(base)'. Run `psyche-config get \(base)` and use an entry_id verbatim — ids may contain dots and slashes, no escaping needed: \(base).<entry_id>.<field>."
    }

    func collection(basePath: String) -> ConfigCollection? {
        collections[basePath]
    }

    /// Every registered field, hidden ones included, plus one representative child's fields per collection.
    func allFieldsForValidation() -> [ConfigField] {
        var out = Array(fields.values)
        for c in collections.values {
            if let first = c.childIds().first { out.append(contentsOf: c.fields(for: first)) }
        }
        return out.sorted { $0.path < $1.path }
    }

    func allCollections() -> [ConfigCollection] {
        collections.values.sorted { $0.basePath < $1.basePath }
    }

    /// All registered top-level field paths (excluding hidden), used by `psyche-config list-all` and the
    /// `--help` topic enumerator.
    func allVisibleFieldPaths() -> [String] {
        fields.values
            .filter { $0.access != .hidden }
            .map { $0.path }
            .sorted()
    }

    /// Topic names = unique first segments of every visible path / collection base path.
    func topics() -> [String] {
        var set = Set<String>()
        for f in fields.values where f.access != .hidden {
            if let head = f.path.split(separator: ".").first {
                set.insert(String(head))
            }
        }
        for c in collections.values {
            set.insert(c.basePath)
        }
        return set.sorted()
    }

    /// All visible fields whose path equals `<topic>` (the bare topic name - e.g. an aggregate `providers`
    /// read-only summary) or starts with `<topic>.
    func fields(forTopic topic: String) -> [ConfigField] {
        var out: [ConfigField] = fields.values.filter {
            $0.access != .hidden
            && ($0.path == topic || $0.path.hasPrefix("\(topic)."))
        }
        if let coll = collections[topic],
           let firstChildId = coll.childIds().first {
            out.append(contentsOf: coll.fields(for: firstChildId)
                .filter { $0.access != .hidden })
        }
        return out.sorted { $0.path < $1.path }
    }
}
