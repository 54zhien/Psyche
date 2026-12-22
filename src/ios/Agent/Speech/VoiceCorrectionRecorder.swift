import Foundation

private let logger = AppLogger(category: "VoiceCorrection")

/// Learns from the user manually fixing a transcript (design §5).
actor VoiceCorrectionRecorder {

    static let shared = VoiceCorrectionRecorder()


    /// Entry point from `VoiceInputViewModel.endEditing` (design §12.2: fire-and-forget, off the UI path -
    /// the user's "resume recording" must not wait on any of this).
    func recordEdit(before: String, after: String, locale: String = "zh",
                    asrProvider: String = "", source: String = "asr_transcript") async {
        let persist = VoiceCorrectionCollectionConsent.collectionEnabled
        #if !DEBUG
        guard persist else {
            logger.info("[VoiceCorrection][Record] skipped — collection consent off")
            return
        }
        #endif
        let beforeText = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterText = after.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !beforeText.isEmpty, !afterText.isEmpty, beforeText != afterText else { return }
        guard let normalizer = PhoneticNormalizerRegistry.normalizer(for: locale) else { return }
        let db = VoiceCorrectionDB.shared
        #if !DEBUG
        guard db != nil else { return }
        #endif

        let beforeSentences = SentenceSplitter.split(beforeText)
        let afterSentences = SentenceSplitter.split(afterText)

        var candidates: [(from: String, to: String, context: String)] = []
        var candidatesWithLen: [(from: String, to: String, context: String, sentenceLen: Int)] = []
        if beforeSentences.count == afterSentences.count {
            for (b, a) in zip(beforeSentences, afterSentences) where b != a {
                let sentenceLen = max(b.count, a.count)
                for pair in VoiceCorrectionDiff.tokenPairs(from: b, to: a) {
                    candidatesWithLen.append((pair.from, pair.to, b, sentenceLen))
                }
            }
        } else {
            let sentenceLen = max(beforeText.count, afterText.count)
            for pair in VoiceCorrectionDiff.tokenPairs(from: beforeText, to: afterText) {
                candidatesWithLen.append((pair.from, pair.to, beforeText, sentenceLen))
            }
        }

        var kept = 0
        var droppedRewrite = 0
        for candidate in candidatesWithLen {
            let fromKey = normalizer.normalize(candidate.from)
            let verdict = CorrectionAdmission.judge(from: candidate.from, to: candidate.to,
                                                    normalizer: normalizer,
                                                    sentenceLength: candidate.sentenceLen)
            #if DEBUG
            await VoiceCorrectionTrace.shared.recordManualEdit(
                source: source, locale: locale, before: beforeText, after: afterText,
                from: candidate.from, to: candidate.to,
                fromPhoneticKey: fromKey, toPhoneticKey: normalizer.normalize(candidate.to),
                admitted: verdict.isAdmitted && !fromKey.isEmpty,
                reason: fromKey.isEmpty ? "empty_phonetic_key" : verdict.reason,
                sentenceLen: candidate.sentenceLen)
            #endif
            guard verdict.isAdmitted, !fromKey.isEmpty else {
                droppedRewrite += 1
                logger.info("[VoiceCorrection][Record] dropped reason=\(verdict.reason) originalLen=\(candidate.from.count) correctedLen=\(candidate.to.count)")
                continue
            }

            let context = String(candidate.context.prefix(50))
            if persist, let db {
                await db.upsertConfusion(phoneticKey: fromKey,
                                         originalVariant: candidate.from,
                                         correctedTerm: candidate.to,
                                         locale: locale,
                                         contextSample: context,
                                         asrProvider: asrProvider,
                                         source: source)
            }
            kept += 1
        }

        logger.info("[VoiceCorrection][Record] source=\(source) persisted=\(persist) diff candidates=\(candidatesWithLen.count) admitted=\(kept)(asr_correction) dropped=\(droppedRewrite)(rewrite) beforeLen=\(beforeText.count) afterLen=\(afterText.count)")
    }

    /// The user rejected an AI suggestion (design §15.3.4).
    func recordSuggestionRejected(pairs: [(from: String, to: String)], locale: String = "zh") async {
        guard VoiceCorrectionCollectionConsent.collectionEnabled else { return }
        guard let normalizer = PhoneticNormalizerRegistry.normalizer(for: locale) else { return }
        guard let db = VoiceCorrectionDB.shared else { return }
        for pair in pairs {
            let key = normalizer.normalize(pair.from)
            guard !key.isEmpty else { continue }
            await db.recordNegativeFeedback(phoneticKey: key, correctedTerm: pair.to, locale: locale)
        }
        await db.recordCorrectionEvent(original: pairs.map(\.from).joined(separator: ","),
                                       corrected: pairs.map(\.to).joined(separator: ","),
                                       outcome: "reverted",
                                       sourceSummary: nil)
    }

    /// The user accepted an AI suggestion (design §15.3.4).
    func recordSuggestionAccepted(original: String, corrected: String, summary: String) async {
        guard VoiceCorrectionCollectionConsent.collectionEnabled else { return }
        guard let db = VoiceCorrectionDB.shared else { return }
        await db.recordCorrectionEvent(original: original, corrected: corrected,
                                       outcome: "accepted", sourceSummary: summary)
        logger.info("[VoiceCorrection][Feedback] accepted summaryLen=\(summary.count) (metrics only — NOT written back to confusion_dictionary)")
    }
}
