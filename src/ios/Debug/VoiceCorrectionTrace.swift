#if DEBUG
import Foundation

private let logger = AppLogger(category: "VoiceCorrection")

/// DEBUG-only capture of what each REAL correction run actually fed the model.
actor VoiceCorrectionTrace {

    static let shared = VoiceCorrectionTrace()

    /// Ring capacity. 40 runs is several days of real voice usage at the observed rate (~1-4
    /// corrections/day) while staying trivially small in memory.
    private let maxEntries = 40
    /// Per-field clamp for the bulky text fields.
    private static let maxPromptChars = 8000

    private var entries: [Entry] = []
    /// Monotonic run id so a caller can poll for "anything new since N".
    private var nextID = 1

    // MARK: - Entry

    struct ScoredTerm: Sendable {
        let term: String
        let score: Int
        /// Occurrences within the scanned window (digest terms), else nil.
        let count: Int?
        /// word-list rank, nil when the term is OOV (which is itself signal).
        let backgroundRank: Int?
    }

    struct CandidateInfo: Sendable {
        let token: String
        let phoneticKey: String
        let term: String
        let source: String
        let confidence: Double
        /// source weight × confidence - the value `fuse()` actually ranked by.
        let fusedScore: Double
        let evidence: String
    }

    struct MessageExcerpt: Sendable {
        let role: String
        /// 0 = newest.
        let newestIndex: Int
        let kind: String
        let text: String
        let chars: Int
    }

    struct Entry: Sendable {
        let id: Int
        let at: Date
        let trigger: String
        let locale: String
        let transcript: String

        let segmentedTokens: [String]
        let phoneticKeys: [String]
        let candidates: [CandidateInfo]
        let retrievalMs: Int
        let retrievalCacheHit: Bool

        let scannedMessageCount: Int
        let digestTerms: [ScoredTerm]
        let digestChars: Int
        let excerpts: [MessageExcerpt]
        let excerptChars: Int
        let contextBuildMs: Int

        let viewportLines: [String]
        let latestReply: String?
        let viewport: ViewportContextBuilder.Report?

        let promptVocabTerms: [String]
        let promptConfusionLines: [String]
        let blockChars: [String: Int]
        let prompt: String

        var corrected: String?
        var changed: Bool?
        var appliedPairs: [[String: String]]?
        var rejectedReason: String?
        var modelGroup: String?
        var totalMs: Int?
    }

    // MARK: - Recording

    /// Open a run.
    func begin(trigger: String,
               locale: String,
               transcript: String,
               segmentedTokens: [String],
               phoneticKeys: [String],
               candidates: [CandidateInfo],
               retrievalMs: Int,
               retrievalCacheHit: Bool,
               scannedMessageCount: Int,
               digestTerms: [ScoredTerm],
               digestChars: Int,
               excerpts: [MessageExcerpt],
               excerptChars: Int,
               contextBuildMs: Int,
               viewportLines: [String] = [],
               latestReply: String? = nil,
               viewport: ViewportContextBuilder.Report? = nil,
               promptVocabTerms: [String],
               promptConfusionLines: [String],
               blockChars: [String: Int],
               prompt: String) -> Int {
        let id = nextID
        nextID += 1
        entries.append(Entry(
            id: id, at: Date(), trigger: trigger, locale: locale, transcript: transcript,
            segmentedTokens: segmentedTokens, phoneticKeys: phoneticKeys,
            candidates: candidates, retrievalMs: retrievalMs, retrievalCacheHit: retrievalCacheHit,
            scannedMessageCount: scannedMessageCount, digestTerms: digestTerms,
            digestChars: digestChars, excerpts: excerpts, excerptChars: excerptChars,
            contextBuildMs: contextBuildMs,
            viewportLines: viewportLines, latestReply: latestReply, viewport: viewport,
            promptVocabTerms: promptVocabTerms, promptConfusionLines: promptConfusionLines,
            blockChars: blockChars, prompt: String(prompt.prefix(Self.maxPromptChars)),
            corrected: nil, changed: nil, appliedPairs: nil,
            rejectedReason: nil, modelGroup: nil, totalMs: nil))
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        return id
    }

    /// Close the run opened by `begin`.
    func finish(id: Int,
                corrected: String,
                changed: Bool,
                appliedPairs: [(from: String, to: String)],
                rejectedReason: String?,
                modelGroup: String,
                totalMs: Int) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].corrected = corrected
        entries[idx].changed = changed
        entries[idx].appliedPairs = appliedPairs.map { ["from": $0.from, "to": $0.to] }
        entries[idx].rejectedReason = rejectedReason
        entries[idx].modelGroup = modelGroup
        entries[idx].totalMs = totalMs
    }

    // MARK: - Reading

    func recent(limit: Int, sinceID: Int?) -> [Entry] {
        var out = entries
        if let since = sinceID { out = out.filter { $0.id > since } }
        return Array(out.suffix(limit))
    }

    func clear() {
        entries.removeAll()
        manualEdits.removeAll()
        logger.info("[VoiceCorrection][Trace] cleared")
    }

    func count() -> Int { entries.count }

    // MARK: - Manual edits (the misses)

    /// One span the user fixed BY HAND after the AI had its turn.
    struct ManualEdit: Sendable {
        let id: Int
        let at: Date
        let source: String
        let locale: String
        let before: String
        let after: String
        let from: String
        let to: String
        let fromPhoneticKey: String
        let toPhoneticKey: String
        /// True when CorrectionAdmission let it through to confusion_dictionary.
        let admitted: Bool
        /// Admission verdict tag - "homophone", "rewrite_too_far", … Why it was kept/dropped.
        let reason: String
        /// Length of the sentence the span sits in - the locality signal admission uses.
        let sentenceLen: Int
        /// Did a correction run precede this edit on the same text?
        let precedingRunID: Int?
    }

    private var manualEdits: [ManualEdit] = []
    private var nextEditID = 1
    private let maxManualEdits = 120

    func recordManualEdit(source: String,
                          locale: String,
                          before: String,
                          after: String,
                          from: String,
                          to: String,
                          fromPhoneticKey: String,
                          toPhoneticKey: String,
                          admitted: Bool,
                          reason: String,
                          sentenceLen: Int) {
        let precedingRunID = entries.last(where: {
            $0.transcript == before.trimmingCharacters(in: .whitespacesAndNewlines)
                || $0.corrected == before.trimmingCharacters(in: .whitespacesAndNewlines)
        })?.id

        manualEdits.append(ManualEdit(
            id: nextEditID, at: Date(), source: source, locale: locale,
            before: before, after: after, from: from, to: to,
            fromPhoneticKey: fromPhoneticKey, toPhoneticKey: toPhoneticKey,
            admitted: admitted, reason: reason, sentenceLen: sentenceLen,
            precedingRunID: precedingRunID))
        nextEditID += 1
        if manualEdits.count > maxManualEdits {
            manualEdits.removeFirst(manualEdits.count - maxManualEdits)
        }
    }

    func recentManualEdits(limit: Int, admittedOnly: Bool?) -> [ManualEdit] {
        var out = manualEdits
        if let flag = admittedOnly { out = out.filter { $0.admitted == flag } }
        return Array(out.suffix(limit))
    }
}
#endif
