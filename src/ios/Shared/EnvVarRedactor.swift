import Foundation

/// Masks env-var values that leaked into shell tool output before they reach the model.
enum EnvVarRedactor {
    static let minMatchLen = 5

    /// English-only system reminder appended to a tool result when at least one redaction occurred.
    static let systemReminder = "<system-reminder>Privacy mode is ON: one or more environment variable values were detected in this output and have been masked. Prefer running commands that consume secrets via environment variable references (e.g. `curl -H \"Authorization: Bearer $API_KEY\" ...`) rather than echoing them. If the user needs to inspect raw values, ask them to disable Privacy Mode at Settings → Environment Variables.</system-reminder>"

    static func mask(_ value: String) -> String {
        let n = value.count
        if n < 8 {
            return String(repeating: "*", count: n)
        }
        let head = value.prefix(2)
        let tail = value.suffix(2)
        return "\(head)\(String(repeating: "*", count: n - 4))\(tail)"
    }

    /// Redacts `output` against the given env-var values.
    static func redact(_ output: String, against values: [String]) -> (String, Int) {
        let candidates = Set(values
            .filter { $0.count >= minMatchLen })
            .sorted { $0.count > $1.count }
        guard !candidates.isEmpty else { return (output, 0) }

        var current = output
        var hits = 0
        for v in candidates {
            if current.contains(v) {
                current = current.replacingOccurrences(of: v, with: mask(v))
                hits += 1
            }
        }
        return (current, hits)
    }

    /// Convenience wrapper - pulls values from disk + keychain (so it can run from any thread without a
    /// main-actor hop) and returns the possibly reminder-suffixed output plus the hit count.
    static func redactIfEnabled(_ output: String) -> (String, Int) {
        guard EnvVarPrivacyStore.isEnabled() else { return (output, 0) }
        let values = loadAllValues()
        let (masked, hits) = redact(output, against: values)
        if hits == 0 { return (masked, 0) }
        return (masked + "\n\n" + systemReminder, hits)
    }

    /// Cached values + the lock that guards them.
    nonisolated(unsafe) private static var cachedValues: [String]?
    private static let cacheLock = NSLock()
    /// Bumped by every `invalidateCache()`.
    nonisolated(unsafe) private static var cacheGeneration: UInt64 = 0

    /// Drop the cached values.
    static func invalidateCache() {
        cacheLock.withLock {
            cachedValues = nil
            cacheGeneration &+= 1
        }
    }

    /// Read every env-var value directly off disk + keychain.
    private static func loadAllValues() -> [String] {
        cacheLock.lock()
        if let cachedValues {
            cacheLock.unlock()
            return cachedValues
        }
        let generationAtStart = cacheGeneration
        cacheLock.unlock()

        let loaded = loadAllValuesUncached()

        cacheLock.withLock {
            if cacheGeneration == generationAtStart { cachedValues = loaded }
        }
        return loaded
    }

    private static func loadAllValuesUncached() -> [String] {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let fileURL = libraryURL.appendingPathComponent("PsycheChat/env-vars.json")
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([EnvVarEntry].self, from: data) else {
            return []
        }
        var out: [String] = []
        out.reserveCapacity(entries.count)
        for entry in entries {
            if EnvVarStore.isShortcutKey(entry.key) { continue }
            if let v = EnvVarStore.loadValueSync(forKey: entry.key), !v.isEmpty {
                out.append(v)
            }
        }
        return out
    }
}
