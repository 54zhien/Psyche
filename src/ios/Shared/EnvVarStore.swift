import Foundation
import Security
import os.log

private let logger = AppLogger(category: "EnvVarStore")

// MARK: - EnvVarEntry

struct EnvVarEntry: Identifiable, Codable {
    let id: String
    var key: String
    var createdAt: Date
    /// Optional human-readable description of what this variable is for.
    var note: String

    init(id: String = UUID().uuidString, key: String, createdAt: Date = Date(), note: String = "") {
        self.id = id
        self.key = key
        self.createdAt = createdAt
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.key = try c.decode(String.self, forKey: .key)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.note = (try? c.decode(String.self, forKey: .note)) ?? ""
    }
}

// BEGIN EnvVarStateBook
/// Which variables are switched off, by entry id.
struct EnvVarStateBook: Codable, Equatable {
    struct Record: Codable, Equatable {
        var enabled: Bool
        /// The state's own clock - independent of the value / note clock.
        var updatedAt: Date
        /// Name at the time of the change; diagnostics only.
        var key: String
    }

    private(set) var records: [String: Record] = [:]

    func isEnabled(_ id: String) -> Bool { records[id]?.enabled ?? true }
    func record(_ id: String) -> Record? { records[id] }

    /// A change made on this device.
    @discardableResult
    mutating func setEnabled(_ enabled: Bool, id: String, key: String, now: Date) -> Record {
        let floor = records[id].map { $0.updatedAt.addingTimeInterval(0.001) } ?? .distantPast
        let record = Record(enabled: enabled, updatedAt: max(now, floor), key: key)
        records[id] = record
        return record
    }

    /// A state that arrived from another device.
    @discardableResult
    mutating func applyRemote(id: String, key: String, enabled: Bool?, updatedAt: Date?) -> Bool {
        guard let enabled, let updatedAt else { return false }
        if let local = records[id], local.updatedAt >= updatedAt { return false }
        records[id] = Record(enabled: enabled, updatedAt: updatedAt, key: key)
        return true
    }

    /// The variable itself was deleted.
    mutating func remove(_ id: String) { records[id] = nil }

    mutating func rename(_ id: String, to key: String) { records[id]?.key = key }
}

/// One line of a backup's data/env_vars.json.
struct EnvVarBackupEntry: Codable, Equatable {
    var id: String
    var key: String
    var createdAt: Date
    var note: String
    var enabled: Bool

    init(id: String, key: String, createdAt: Date, note: String, enabled: Bool) {
        self.id = id; self.key = key; self.createdAt = createdAt; self.note = note; self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
}
// END EnvVarStateBook

// MARK: - EnvVarStore

@MainActor
final class EnvVarStore: ObservableObject {
    static let shared = EnvVarStore()

    @Published private(set) var entries: [EnvVarEntry] = []
    /// Enabled / disabled state, see EnvVarStateBook.
    @Published private(set) var stateBook = EnvVarStateBook()

    private let fileURL: URL
    nonisolated private static let keychainService = "com.psyche.app.envvar"

    /// env-vars-state.json, beside env-vars.json.
    nonisolated static var stateFileURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PsycheChat/env-vars-state.json")
    }

    nonisolated static func loadStateBook() -> EnvVarStateBook {
        guard let data = try? Data(contentsOf: stateFileURL),
              let book = try? JSONDecoder().decode(EnvVarStateBook.self, from: data) else {
            return EnvVarStateBook()
        }
        return book
    }

    private func saveStateBook() {
        do {
            let data = try JSONEncoder().encode(stateBook)
            try data.write(to: Self.stateFileURL, options: .atomic)
        } catch {
            logger.error("Failed to save env var state: \(error)")
        }
    }

    init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let baseURL = libraryURL.appendingPathComponent("PsycheChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        self.fileURL = baseURL.appendingPathComponent("env-vars.json")
        self.entries = Self.loadEntries(from: fileURL)
        self.stateBook = Self.loadStateBook()
        scheduleLegacyRecordCleanupIfNeeded()
    }

    // MARK: - Legacy whole-file record cleanup

    private static let legacyCleanupKey = "cloudSync.envVar.legacyV2RecordDeleted"

    /// One-time job that removes the old EnvVarV2 whole-file record from this device's cloud zone after the
    /// first per-variable EnvVarItem push round.
    private func scheduleLegacyRecordCleanupIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.legacyCleanupKey) else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self else { return }
            await MainActor.run {
                self.markAllEntriesDirty()
                Task { await ChatStore.shared.markDirty(
                    recordType: "EnvVar",
                    recordId: "env-vars",
                    operation: "delete"
                ) }
                UserDefaults.standard.set(true, forKey: Self.legacyCleanupKey)
                logger.info("[EnvVarStore] legacy EnvVarV2 cleanup scheduled (\(self.entries.count) entries re-emitted as EnvVarItem)")
            }
        }
    }

    // MARK: - Persistence (key list)

    private static func loadEntries(from url: URL) -> [EnvVarEntry] {
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([EnvVarEntry].self, from: data) else {
            return []
        }
        return entries
    }

    /// Reload entries from disk (e.g. after iCloud sync merges new data).
    func reloadFromDisk() {
        entries = Self.loadEntries(from: fileURL)
        stateBook = Self.loadStateBook()
        EnvVarRedactor.invalidateCache()
    }

    private func saveEntries() {
        do {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save env var entries: \(error)")
        }
        EnvVarRedactor.invalidateCache()
    }

    /// Mark a single variable's per-key sync record as dirty.
    fileprivate func markEntryDirty(entryId: String, operation: String = "upsert") {
        Task { await ChatStore.shared.markDirty(
            recordType: "EnvVarItem",
            recordId: entryId,
            operation: operation
        ) }
    }

    /// Queue the variable's EnvVarStateItem record.
    fileprivate func markStateDirty(entryId: String, operation: String = "upsert") {
        Task { await ChatStore.shared.markDirty(
            recordType: "EnvVarStateItem",
            recordId: entryId,
            operation: operation
        ) }
    }

    /// Re-emit per-key markDirty for every current entry.
    func markAllEntriesDirty() {
        for entry in entries {
            markEntryDirty(entryId: entry.id, operation: "upsert")
            if stateBook.record(entry.id) != nil {
                markStateDirty(entryId: entry.id, operation: "upsert")
            }
        }
    }

    // MARK: - Keychain (values)

    /// Persist a value under `key` in the synchronizable Keychain.
    @discardableResult
    nonisolated private static func saveValue(_ value: String, forKey key: String) -> Bool {
        let syncMatch: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: true,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        func dropLegacyNonSyncItem() {
            var legacy = syncMatch
            legacy[kSecAttrSynchronizable as String] = false
            SecItemDelete(legacy as CFDictionary)
        }

        var status = SecItemUpdate(syncMatch as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = syncMatch
            addQuery.merge(attrs) { _, new in new }
            status = SecItemAdd(addQuery as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(syncMatch as CFDictionary, attrs as CFDictionary)
            }
        }

        if status == errSecSuccess {
            dropLegacyNonSyncItem()
            EnvVarRedactor.invalidateCache()
            return true
        }
        logger.error("Keychain save failed for \(key): OSStatus \(status) — prior value left intact")
        return false
    }

    /// One fresh `result` per SecItemCopyMatching.
    nonisolated private static func loadValue(forKey key: String) -> String? {
        func copyData(_ query: [String: Any]) -> Data? {
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
            return result as? Data
        }
        let syncQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let data = copyData(syncQuery) { return String(data: data, encoding: .utf8) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        guard let data = copyData(query) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private static func deleteValue(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var syncQuery = query
        syncQuery[kSecAttrSynchronizable as String] = true
        SecItemDelete(syncQuery as CFDictionary)
        EnvVarRedactor.invalidateCache()
    }

    /// Non-isolated read for use from CloudSyncEngine (background thread).
    nonisolated static func loadValueSync(forKey key: String) -> String? {
        loadValue(forKey: key)
    }

    /// Non-isolated write for use from CloudSyncEngine (background thread).
    nonisolated static func saveValueSync(_ value: String, forKey key: String) {
        saveValue(value, forKey: key)
    }

    // MARK: - Validation

    /// Valid env var name: starts with a letter, contains only letters, digits, and underscores.
    static let keyRegex = /^[A-Za-z][A-Za-z0-9_]*$/

    static func isValidKey(_ key: String) -> Bool {
        key.wholeMatch(of: keyRegex) != nil
    }

    // MARK: - Value Sanitization

    /// Strip invisible/control characters that iOS paste can introduce (e.g. \u{9b} CSI).
    private static func sanitizeValue(_ value: String, forKey key: String) -> String {
        if isShortcutKey(key) { return sanitizeShortcutValue(value) }
        return String(value.unicodeScalars.filter { scalar in
            (scalar.value >= 0x20 && scalar.value <= 0x7E) || scalar.value == 0x09
        })
    }

    // MARK: - Shortcut-stored variables [T-shortcut-envvar]

    /// Every variable the "Save Environment Variable to Psyche" Shortcuts action writes is named
    /// `PSYCHE_SHORTCUT_OPT_<SUFFIX>`.
    nonisolated static let shortcutKeyPrefix = "PSYCHE_SHORTCUT_OPT_"

    /// Largest value the action accepts, in UTF-8 bytes.
    nonisolated static let shortcutValueMaxBytes = 32 * 1024

    /// Longest suffix accepted, in characters.
    nonisolated static let shortcutSuffixMaxLength = 64

    nonisolated static func isShortcutKey(_ key: String) -> Bool {
        key.hasPrefix(shortcutKeyPrefix)
    }

    // Kept byte-identical with PsycheTests/Standalone/ShortcutEnvVarTests.swift.
    // BEGIN shortcutEnvVar
    /// The variable name for a user-typed suffix, or nil when the suffix is unusable.
    nonisolated static func shortcutKey(forSuffix raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        s = String(s.map { " -.".contains($0) ? "_" : $0 })
        if s.hasPrefix(shortcutKeyPrefix) { s.removeFirst(shortcutKeyPrefix.count) }
        guard !s.isEmpty, s.count <= shortcutSuffixMaxLength,
              s.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" })
        else { return nil }
        return shortcutKeyPrefix + s
    }

    /// Text captured by a Shortcut, made safe for an environment variable without losing content: CRLF / CR
    /// become LF, and control characters other than LF and tab are dropped (NUL would end the C string the
    /// shell receives).
    nonisolated static func sanitizeShortcutValue(_ value: String) -> String {
        let unified = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(unified.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || scalar.properties.generalCategory != .control
        })
    }
    // END shortcutEnvVar

    enum ShortcutSaveError: LocalizedError {
        case invalidSuffix
        case emptyText
        case tooLarge(bytes: Int)
        case storageFailed

        var errorDescription: String? {
            switch self {
            case .invalidSuffix:
                return AppLocalized("The name suffix may use only letters, digits and underscores (1–64 characters), e.g. SMS_CODE.")
            case .emptyText:
                return AppLocalized("There is no text to save.")
            case .tooLarge(let bytes):
                return String(format: AppLocalized("The text is too long to save (%lld KB). The limit is 32 KB."),
                              Int64((bytes + 1023) / 1024))
            case .storageFailed:
                return AppLocalized("Psyche could not save the variable to the Keychain. Try again after unlocking your device.")
            }
        }
    }

    /// Create or update `PSYCHE_SHORTCUT_OPT_<suffix>` with `text`.
    @discardableResult
    func saveFromShortcut(suffix: String, text: String) throws -> (key: String, created: Bool) {
        guard let key = Self.shortcutKey(forSuffix: suffix) else { throw ShortcutSaveError.invalidSuffix }
        let value = Self.sanitizeShortcutValue(text)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShortcutSaveError.emptyText }
        let bytes = value.utf8.count
        guard bytes <= Self.shortcutValueMaxBytes else { throw ShortcutSaveError.tooLarge(bytes: bytes) }
        guard Self.saveValue(value, forKey: key) else { throw ShortcutSaveError.storageFailed }
        if let idx = entries.firstIndex(where: { $0.key == key }) {
            saveEntries()
            markEntryDirty(entryId: entries[idx].id, operation: "upsert")
            logger.info("[ShortcutEnvVar] updated \(key) (\(bytes) bytes)")
            return (key, false)
        }
        let entry = EnvVarEntry(key: key, note: AppLocalized("Saved by the Shortcuts action “Save Environment Variable to Psyche”."))
        entries.append(entry)
        saveEntries()
        markEntryDirty(entryId: entry.id, operation: "upsert")
        logger.info("[ShortcutEnvVar] created \(key) (\(bytes) bytes)")
        return (key, true)
    }

    // MARK: - Public API

    func add(key: String, value: String, note: String = "") {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmedKey.isEmpty, Self.isValidKey(trimmedKey) else { return }

        guard !entries.contains(where: { $0.key == trimmedKey }) else {
            logger.warning("Duplicate env var key: \(trimmedKey)")
            return
        }

        let cleanValue = Self.sanitizeValue(value, forKey: trimmedKey)
        guard Self.saveValue(cleanValue, forKey: trimmedKey) else {
            logger.error("Add env var aborted — Keychain write failed for \(trimmedKey)")
            return
        }
        let entry = EnvVarEntry(key: trimmedKey, note: note)
        entries.append(entry)
        saveEntries()
        markEntryDirty(entryId: entry.id, operation: "upsert")
        logger.info("Added env var: \(trimmedKey)")
    }

    /// Update an entry.
    func update(id: String, key: String, value: String, note: String? = nil) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }

        let oldKey = entries[idx].key
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmedKey.isEmpty, Self.isValidKey(trimmedKey) else { return }

        if oldKey != trimmedKey {
            guard !entries.contains(where: { $0.key == trimmedKey && $0.id != id }) else {
                logger.warning("Cannot rename to duplicate key: \(trimmedKey)")
                return
            }
            Self.deleteValue(forKey: oldKey)
        }

        let cleanValue = Self.sanitizeValue(value, forKey: trimmedKey)
        guard Self.saveValue(cleanValue, forKey: trimmedKey) else {
            logger.error("Update env var aborted — Keychain write failed for \(trimmedKey)")
            return
        }
        entries[idx].key = trimmedKey
        if let note { entries[idx].note = note }
        if oldKey != trimmedKey, stateBook.record(id) != nil {
            stateBook.rename(id, to: trimmedKey)
            saveStateBook()
        }
        saveEntries()
        markEntryDirty(entryId: entries[idx].id, operation: "upsert")
        logger.info("Updated env var: \(trimmedKey)")
    }

    /// Update only the human-readable note without touching the Keychain-stored value.
    func updateNote(id: String, note: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].note = note
        saveEntries()
        markEntryDirty(entryId: id, operation: "upsert")
    }

    func delete(id: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let key = entries[idx].key
        entries.remove(at: idx)
        Self.deleteValue(forKey: key)
        saveEntries()
        markEntryDirty(entryId: id, operation: "delete")
        if stateBook.record(id) != nil {
            stateBook.remove(id)
            saveStateBook()
            markStateDirty(entryId: id, operation: "delete")
        }
        logger.info("Deleted env var: \(key)")
    }

    // MARK: - Enabled / disabled [T-envvar-disable]

    func isEnabled(id: String) -> Bool { stateBook.isEnabled(id) }

    func stateRecord(id: String) -> EnvVarStateBook.Record? { stateBook.record(id) }

    /// Switch a variable on or off.
    func setEnabled(id: String, _ enabled: Bool) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        guard stateBook.isEnabled(id) != enabled else { return }
        stateBook.setEnabled(enabled, id: id, key: entry.key, now: Date())
        saveStateBook()
        markStateDirty(entryId: id, operation: "upsert")
        logger.info("Env var \(entry.key) \(enabled ? "enabled" : "disabled")")
    }

    /// Apply an inbound EnvVarStateItem.
    @discardableResult
    func applyRemoteState(id: String, key: String, enabled: Bool?, updatedAt: Date?) -> Bool {
        guard stateBook.applyRemote(id: id, key: key, enabled: enabled, updatedAt: updatedAt) else { return false }
        saveStateBook()
        logger.info("[EnvVarStore] applyRemoteState id=\(id.prefix(8)) key=\(key) enabled=\(enabled.map(String.init) ?? "nil")")
        return true
    }

    /// A peer deleted the state record.
    func applyRemoteStateDeletion(id: String) {
        guard !entries.contains(where: { $0.id == id }), stateBook.record(id) != nil else { return }
        stateBook.remove(id)
        saveStateBook()
    }

    /// Names held by more than one entry (created on two devices before they synced).
    var duplicateKeys: Set<String> {
        var seen: Set<String> = [], dupes: Set<String> = []
        for e in entries where !seen.insert(e.key).inserted { dupes.insert(e.key) }
        return dupes
    }

    /// For `$$NAME` references: false only when the name exists and every entry holding it is disabled.
    nonisolated static func isKeyEnabledSync(_ key: String) -> Bool {
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PsycheChat/env-vars.json")
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([EnvVarEntry].self, from: data) else { return true }
        let holders = entries.filter { $0.key == key }
        guard !holders.isEmpty else { return true }
        let book = loadStateBook()
        return holders.contains { book.isEnabled($0.id) }
    }

    func value(forKey key: String) -> String? {
        Self.loadValue(forKey: key)
    }

    func entry(id: String) -> EnvVarEntry? {
        entries.first(where: { $0.id == id })
    }

    // MARK: - Sync inbound (per-variable)

    /// Apply an inbound EnvVarItem.
    func applyRemoteItem(
        id: String, key: String, value: String, note: String,
        createdAt: Date, updatedAt: Date
    ) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            let existing = entries[idx]
            let keyChanged = existing.key != key
            entries[idx].key = key
            entries[idx].note = note
            if existing.createdAt > createdAt { entries[idx].createdAt = createdAt }
            if !value.isEmpty {
                if keyChanged {
                    Self.deleteValue(forKey: existing.key)
                }
                Self.saveValue(value, forKey: key)
            } else if keyChanged {
                if let oldVal = Self.loadValue(forKey: existing.key) {
                    Self.saveValue(oldVal, forKey: key)
                    Self.deleteValue(forKey: existing.key)
                }
            }
            saveEntries()
            logger.info("[EnvVarStore] applyRemoteItem UPDATE id=\(id.prefix(8)) key=\(key)")
        } else {
            let entry = EnvVarEntry(id: id, key: key, createdAt: createdAt, note: note)
            entries.append(entry)
            if !value.isEmpty {
                Self.saveValue(value, forKey: key)
            }
            saveEntries()
            logger.info("[EnvVarStore] applyRemoteItem INSERT id=\(id.prefix(8)) key=\(key)")
        }
        _ = updatedAt
    }

    /// Hard-delete a per-variable entry locally without re-queueing the delete back into the sync layer.
    func applyRemoteDeletion(id: String) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let key = entries[idx].key
        entries.remove(at: idx)
        Self.deleteValue(forKey: key)
        saveEntries()
        if stateBook.record(id) != nil {
            stateBook.remove(id)
            saveStateBook()
        }
        logger.info("[EnvVarStore] applyRemoteDeletion id=\(id.prefix(8)) key=\(key)")
    }

    /// Returns all env vars as a dictionary for injection into shell execution.
    nonisolated static func allAsDict() -> [String: String] {
        var dict: [String: String] = [:]
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let fileURL = libraryURL.appendingPathComponent("PsycheChat/env-vars.json")
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([EnvVarEntry].self, from: data) else {
            return dict
        }
        let book = Self.loadStateBook()
        for entry in entries where book.isEnabled(entry.id) {
            if let val = Self.loadValue(forKey: entry.key) {
                dict[entry.key] = val
            }
        }
        return dict
    }
}
