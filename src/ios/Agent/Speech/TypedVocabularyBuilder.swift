import Foundation
import SQLite3

private let logger = AppLogger(category: "VoiceCorrection")

/// Builds `typed_vocabulary` from what the user has actually typed (design §3.3, §12.3).
///
/// Why typed messages and not the draft box: a sent message is an *implicit confirmation*
/// that the text is what the user meant. Drafts get rewritten and abandoned; harvesting
/// them would learn words the user rejected.
///
/// This exists to solve cold start. `confusion_dictionary` only knows what the user has
/// already corrected by hand — useless on day one. But their typed history already
/// contains the proper nouns an ASR will mangle ("CppJieba", a colleague's name, a project
/// codename), and those are exactly the terms worth feeding the corrector.
///
/// Runs OFF the interaction path (§12.3): background QoS, throttled, incremental.
actor TypedVocabularyBuilder {

    static let shared = TypedVocabularyBuilder()

    private static let cursorKey = "vocab_last_built_at"
    private static let lastBuildKey = "vocab_last_build_time"

    /// Don't rebuild on every message — batch up (§12.3-2).
    private let minNewMessages = 20
    private let minInterval: TimeInterval = 3600

    private var isBuilding = false

    /// Throttled entry point: call freely (e.g. after each send); it decides whether to
    /// actually run.
    func buildIfNeeded(force: Bool = false) async {
        guard !isBuilding else { return }
        guard let db = VoiceCorrectionDB.shared else { return }

        let lastBuild = Double(await db.metaValue(Self.lastBuildKey) ?? "0") ?? 0
        let sinceLast = Date().timeIntervalSince1970 - lastBuild
        if !force && sinceLast < minInterval {
            return
        }
        await build(force: force)
    }

    /// Full incremental build. Only messages newer than the stored cursor are scanned, so
    /// this stays O(new) rather than O(all history) (§12.3-1).
    func build(force: Bool = false) async {
        // [T-voice-correction-collection-consent] typed_vocabulary is derived
        // from the user's own messages — same opt-in gate as the other
        // learning tables (applies to debug-RPC forced builds too).
        guard VoiceCorrectionCollectionConsent.collectionEnabled else {
            logger.info("[VocabBuild] skipped — collection consent off")
            return
        }
        guard !isBuilding else { return }
        guard let db = VoiceCorrectionDB.shared else { return }
        isBuilding = true
        defer { isBuilding = false }

        let started = Date()
        let cursor = force ? 0 : (Double(await db.metaValue(Self.cursorKey) ?? "0") ?? 0)
        guard let messages = await Self.fetchUserMessages(since: cursor) else {
            logger.error("[VoiceCorrection][VocabBuild] message read incomplete, keeping cursor")
            return
        }
        guard !messages.isEmpty else {
            logger.info("[VoiceCorrection][VocabBuild] no new messages since cursor=\(cursor)")
            return
        }

        var stats = BuildStats()
        var newest = cursor

        for message in messages {
            newest = max(newest, message.timestamp)
            let day = VoiceCorrectionDB.dayKey(from: message.timestamp)
            for (term, occurrences, posTag) in VocabularyFilter.candidates(in: message.text) {
                stats.candidates += 1
                let decision = VocabularyFilter.evaluate(term: term, posTag: posTag)
                switch decision {
                case .rejected(let reason):
                    stats.reject(reason)
                case .accepted:
                    stats.accepted += 1
                    guard let key = PhoneticNormalizerRegistry.normalizer(for: "zh")?.normalize(term),
                          !key.isEmpty else { continue }
                    await db.upsertVocabulary(term: term,
                                              phoneticKey: key,
                                              locale: "zh",
                                              posTag: posTag,
                                              backgroundRank: BackgroundWordFrequency.shared.rank(of: term),
                                              occurrences: occurrences,
                                              day: day)
                }
            }
        }

        await db.setMetaValue(Self.cursorKey, String(newest))
        await db.setMetaValue(Self.lastBuildKey, String(Date().timeIntervalSince1970))

        let ms = Int(Date().timeIntervalSince(started) * 1000)
        logger.info("[VoiceCorrection][VocabBuild] completed messages=\(messages.count) candidates=\(stats.candidates) accepted=\(stats.accepted) rejected_stopword=\(stats.stopword) rejected_len=\(stats.tooShort) rejected_score=\(stats.lowScore) durationMs=\(ms)")
    }

    // MARK: - Message source

    struct SourceMessage: Sendable {
        let text: String
        let timestamp: Double
    }

    /// User messages newer than `since`, with attachment markup stripped.
    ///
    /// Only `.text` parts are harvested. A message's other parts (mediaRef, toolUse) are
    /// metadata, not something the user typed — harvesting them would fill the vocabulary
    /// with filenames and tool identifiers. The `<user-attached-files>` strip mirrors
    /// `AIChatViewModel.fallbackTitle`'s rule, which the design (§6) says to reuse rather
    /// than reinvent.
    static func fetchUserMessages(since: Double) async -> [SourceMessage]? {
        guard let ids = await ChatStore.shared.vocabularySessionIDs(since: since) else { return nil }
        var result: [SourceMessage] = []
        // Release the store between sessions. A failed read must not advance the
        // global cursor past a session whose messages were not read.
        for id in ids {
            guard let batch = await ChatStore.shared.vocabularyMessages(sessionID: id, since: since)
            else { return nil }
            result.append(contentsOf: batch)
        }
        return result
    }

    static func stripAttachmentMarkup(_ raw: String) -> String {
        var t = raw
        if let start = t.range(of: "<user-attached-files>"),
           let end = t.range(of: "</user-attached-files>", range: start.upperBound..<t.endIndex) {
            t.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Stats

    private struct BuildStats {
        var candidates = 0
        var accepted = 0
        var stopword = 0
        var tooShort = 0
        var lowScore = 0
        mutating func reject(_ reason: String) {
            if reason.hasPrefix("stopword") { stopword += 1 }
            else if reason.hasPrefix("too_short") || reason.hasPrefix("too_long") || reason.hasPrefix("no_lexical") { tooShort += 1 }
            else { lowScore += 1 }
        }
    }
}

private extension ChatStore {
    // Child "user" messages are model-generated briefs. Filter them before
    // materializing text and recheck the parent when the per-session read runs.
    func vocabularySessionIDs(since: Double) -> [String]? {
        let sql = """
            SELECT s.id FROM sessions s
            WHERE s.parent_session_id IS NULL AND EXISTS (
                SELECT 1 FROM messages m
                WHERE m.session_id = s.id AND m.role = 'user' AND m.created_at > ?
            )
            ORDER BY s.updated_at DESC
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_double(stmt, 1, since) == SQLITE_OK else { return nil }
        var ids: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: ids.append(Self.colText(stmt, 0))
            case SQLITE_DONE: return ids
            default: return nil
            }
        }
    }

    func vocabularyMessages(sessionID: String, since: Double) -> [TypedVocabularyBuilder.SourceMessage]? {
        let sql = """
            SELECT m.created_at, m.parts_json
            FROM messages m JOIN sessions s ON s.id = m.session_id
            WHERE m.session_id = ? AND s.parent_session_id IS NULL
              AND m.role = 'user' AND m.created_at > ?
            ORDER BY m.sort_order, m.created_at, m.id
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, sessionID, -1, Self.sqliteTransient) == SQLITE_OK,
              sqlite3_bind_double(stmt, 2, since) == SQLITE_OK else { return nil }
        let decoder = JSONDecoder()
        var result: [TypedVocabularyBuilder.SourceMessage] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                guard let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 1, using: decoder)
                else { continue }
                var text = ""
                for case .text(let value) in parts { text += value }
                let cleaned = TypedVocabularyBuilder.stripAttachmentMarkup(text)
                guard !cleaned.isEmpty else { continue }
                result.append(.init(text: cleaned, timestamp: sqlite3_column_double(stmt, 0)))
            case SQLITE_DONE: return result
            default: return nil
            }
        }
    }
}
