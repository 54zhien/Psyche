#if DEBUG
import Foundation

/// `debug.voiceCorrection.
@MainActor
enum VoiceCorrectionDebugRPC {

    /// Local required-param helper.
    private static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let v = value else { throw DebugRPCErr(-32602, "Missing required param: \(name)") }
        return v
    }

    // MARK: (a) Data viewing

    static func confusionList(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let orderBy = (params["orderBy"] as? String) ?? "confidence"
        let limit = (params["limit"] as? Int) ?? 50
        let locale = params["locale"] as? String
        let rows = await db.allConfusion(orderBy: orderBy, locale: locale, limit: limit)
        return [
            "count": rows.count,
            "rows": rows.map(confusionDict),
        ]
    }

    static func vocabularyList(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let orderBy = (params["orderBy"] as? String) ?? "frequency"
        let limit = (params["limit"] as? Int) ?? 50
        let rows = await db.allVocabulary(orderBy: orderBy, limit: limit)
        return [
            "count": rows.count,
            "rows": rows.map(vocabDict),
        ]
    }

    /// Cross-table history for one term, plus the phonetic key it hashes to - the fastest way to answer
    /// "why didn't this get corrected?".
    static func lookup(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let term = try require(params["term"] as? String, "term")
        let locale = (params["locale"] as? String) ?? "zh"
        let key = PhoneticNormalizerRegistry.normalizer(for: locale)?.normalize(term) ?? ""
        let confusion = await db.lookupConfusion(phoneticKeys: [key], locale: locale, minConfidence: 0, limit: 50)
        let vocab = await db.lookupVocabulary(phoneticKeys: [key], locale: locale, limit: 50)
        return [
            "term": term,
            "phoneticKey": key,
            "confusionMatches": confusion.map(confusionDict),
            "vocabularyMatches": vocab.map(vocabDict),
        ]
    }

    /// DB overview: row counts, schema version, file path/size.
    static func stats(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let path = await db.dbPath()
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        return [
            "dbPath": path,
            "dbSizeBytes": size ?? 0,
            "userVersion": await db.userVersion(),
            "schemaVersion": VoiceCorrectionDB.schemaVersion,
            "confusionRows": await db.rowCount(table: "confusion_dictionary"),
            "vocabularyRows": await db.rowCount(table: "typed_vocabulary"),
            "correctionEvents": await db.rowCount(table: "correction_events"),
        ]
    }

    // MARK: (b) Replay / tuning — the highest-value pair (design §10.2b)

    /// Retrieval + fusion + prompt assembly, WITHOUT calling the model.
    static func dryRunCorrection(params: [String: Any]) async throws -> [String: Any] {
        let transcript = try require(params["transcript"] as? String, "transcript")
        let locale = (params["locale"] as? String) ?? "zh"
        let context = contextFromParams(params)

        let started = Date()
        let result = await VoiceCorrectionEngine.shared.dryRun(transcript: transcript,
                                                               locale: locale, context: context)
        let ms = Int(Date().timeIntervalSince(started) * 1000)

        let normalizer = PhoneticNormalizerRegistry.normalizer(for: locale)
        var byToken: [[String: Any]] = []
        for token in result.tokens where token.count >= 2 {
            let key = normalizer?.normalize(token) ?? ""
            let matches = result.candidates.filter { $0.phoneticKey == key }
            guard !matches.isEmpty else { continue }
            byToken.append([
                "token": token,
                "phoneticKey": key,
                "matches": matches.map {
                    ["term": $0.term, "source": $0.sourceIdentifier,
                     "confidence": $0.confidence, "evidence": $0.evidence]
                },
            ])
        }

        return [
            "segmentedTokens": result.tokens,
            "candidateCount": result.candidates.count,
            "candidates": byToken,
            "assembledPrompt": result.prompt,
            "retrievalMs": ms,
            "retrievalBudgetMs": VoiceCorrectionConfig.retrievalBudgetMs,
        ]
    }

    /// Full correction INCLUDING the model call. `persistEvent: false` - a debug run must never write
    /// capture data, or the implementation'd be training the system on our own test strings (design §10.3).
    static func runCorrection(params: [String: Any]) async throws -> [String: Any] {
        let transcript = try require(params["transcript"] as? String, "transcript")
        let locale = (params["locale"] as? String) ?? "zh"
        let context = contextFromParams(params)

        let s = await VoiceCorrectionEngine.shared.correct(transcript: transcript,
                                                           locale: locale,
                                                           context: context,
                                                           persistEvent: false,
                                                           trigger: "debug")
        return [
            "original": s.original,
            "corrected": s.corrected,
            "diffApplied": s.hasChange,
            "diffSummary": s.diffSummary,
            "modelGroupUsed": s.modelGroupUsed,
            "durationMs": s.durationMs,
            "rejectedReason": s.rejectedReason ?? NSNull(),
        ]
    }

    /// Two ways to supply context, in priority order:.
    private static func contextFromParams(_ params: [String: Any]) -> ConversationContext {
        if let raw = params["messages"] as? [[String: Any]], !raw.isEmpty {
            let source: [CorrectionSourceMessage] = raw.compactMap { m in
                guard let text = m["text"] as? String, !text.isEmpty else { return nil }
                let role: CorrectionSourceMessage.Role =
                    (m["role"] as? String) == "assistant" ? .assistant : .user
                return CorrectionSourceMessage(
                    role: role, text: TypedVocabularyBuilder.stripAttachmentMarkup(text))
            }
            return CorrectionContextBuilder.build(messages: source)
        }
        return ConversationContext(
            lastUserMessage: (params["lastUserMessage"] as? String).map {
                ConversationContextTruncator.truncate($0).text
            },
            lastAgentReply: (params["lastAgentReply"] as? String).map {
                ConversationContextTruncator.truncate($0).text
            })
    }

    /// Run the typed_vocabulary intake rules over arbitrary text and show, per candidate, exactly why it
    /// was kept or dropped - WITHOUT writing anything.
    static func simulateVocabularyFilter(params: [String: Any]) async throws -> [String: Any] {
        let text = try require(params["text"] as? String, "text")
        var rows: [[String: Any]] = []
        for (term, occurrences, posTag) in VocabularyFilter.candidates(in: text) {
            let rank = BackgroundWordFrequency.shared.rank(of: term)
            switch VocabularyFilter.evaluate(term: term, posTag: posTag) {
            case .rejected(let reason):
                rows.append(["term": term, "rejected": true, "reason": reason,
                             "posTag": posTag ?? NSNull(), "occurrences": occurrences])
            case .accepted(let score, let b):
                rows.append([
                    "term": term, "rejected": false, "score": score,
                    "posTag": posTag ?? NSNull(), "occurrences": occurrences,
                    "backgroundRank": rank ?? NSNull(),
                    "breakdown": ["backgroundRank": b.backgroundRank, "posTag": b.posTag,
                                  "hasLatinOrDigit": b.hasLatinOrDigit, "lengthOk": b.lengthOk],
                ])
            }
        }
        return ["count": rows.count, "candidates": rows,
                "backgroundListVersion": BackgroundWordFrequency.shared.version]
    }

    /// Force a full typed_vocabulary rebuild now (normally throttled + incremental).
    static func rebuildVocabulary(params: [String: Any]) async throws -> [String: Any] {
        let force = (params["force"] as? Bool) ?? true
        let started = Date()
        await TypedVocabularyBuilder.shared.build(force: force)
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "db unavailable") }
        return [
            "ok": true,
            "durationMs": Int(Date().timeIntervalSince(started) * 1000),
            "vocabularyRows": await db.rowCount(table: "typed_vocabulary"),
        ]
    }

    // MARK: (d) Effect metrics (design §10.2d)

    /// Acceptance rate over the window.
    static func metrics(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "db unavailable") }
        let sinceDays = (params["sinceDays"] as? Int) ?? 30
        let counts = await db.correctionEventCounts(sinceDays: sinceDays)
        let accepted = counts["accepted"] ?? 0
        let reverted = counts["reverted"] ?? 0
        let suggested = counts["suggested"] ?? 0
        let decided = accepted + reverted
        return [
            "sinceDays": sinceDays,
            "suggestedCount": suggested,
            "acceptedCount": accepted,
            "revertedCount": reverted,
            "acceptanceRate": decided > 0 ? Double(accepted) / Double(decided) : 0,
            "topConfusionPairs": (await db.allConfusion(orderBy: "confidence", locale: nil, limit: 10))
                .map { ["original": $0.variants.first ?? $0.phoneticKey, "corrected": $0.correctedTerm,
                        "frequency": $0.frequency, "confidence": $0.confidence] },
        ]
    }

    /// Aggregate shape of typed_vocabulary - the health check for the table that fills the prompt's largest
    /// evidence block.
    static func vocabularyStats(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "db unavailable") }
        let sample = (params["sample"] as? Int) ?? 5000
        let rows = await db.allVocabulary(orderBy: "frequency", limit: sample)

        var histogram: [String: Int] = [:]
        for r in rows {
            let bucket: String
            switch r.frequency {
            case ...1: bucket = "1"
            case 2...3: bucket = "2-3"
            case 4...10: bucket = "4-10"
            case 11...50: bucket = "11-50"
            case 51...200: bucket = "51-200"
            default: bucket = "200+"
            }
            histogram[bucket, default: 0] += 1
        }

        func isHexLike(_ t: String) -> Bool {
            t.count >= 4 && t.allSatisfy { $0.isHexDigit } && t.contains { $0.isNumber }
        }
        func isURLEncoded(_ t: String) -> Bool {
            let lower = t.lowercased()
            return t.count <= 12 && (lower.hasPrefix("2f") || lower.hasPrefix("3a")
                || lower.hasPrefix("3d") || lower.hasPrefix("3f") || lower.hasPrefix("5d"))
        }
        let pathish: Set<String> = ["image", "images", "var", "attachments", "uploads",
                                    "attached", "jpg", "jpeg", "png", "photo", "tmp",
                                    "documents", "library", "file", "files"]
        func classify(_ t: String) -> String? {
            if isHexLike(t) { return "hexLike" }
            if isURLEncoded(t) { return "urlEncoded" }
            if pathish.contains(t.lowercased()) { return "pathFragment" }
            return nil
        }

        var classCounts: [String: Int] = [:]
        var examples: [String: [String]] = [:]
        for r in rows {
            guard let cls = classify(r.term) else { continue }
            classCounts[cls, default: 0] += 1
            if examples[cls, default: []].count < 12 { examples[cls, default: []].append(r.term) }
        }

        let singleOccurrence = rows.filter { $0.frequency <= 1 }.count
        let oov = rows.filter { $0.backgroundRank == nil }.count
        return [
            "totalRows": await db.rowCount(table: "typed_vocabulary"),
            "sampled": rows.count,
            "frequencyHistogram": histogram,
            "singleOccurrence": singleOccurrence,
            "outOfBackgroundVocabulary": oov,
            "noiseClasses": classCounts,
            "noiseExamples": examples,
            "backgroundListVersion": BackgroundWordFrequency.shared.version,
        ]
    }

    // MARK: (e) Run trace [T-voice-correction-debug-capture]

    /// Every REAL correction run, with the full evidence chain that produced it.
    static func traceList(params: [String: Any]) async throws -> [String: Any] {
        let limit = (params["limit"] as? Int) ?? 10
        let sinceID = params["sinceID"] as? Int
        let includePrompt = (params["includePrompt"] as? Bool) ?? false
        let entries = await VoiceCorrectionTrace.shared.recent(limit: limit, sinceID: sinceID)
        return [
            "count": entries.count,
            "totalRetained": await VoiceCorrectionTrace.shared.count(),
            "runs": entries.map { traceDict($0, includePrompt: includePrompt) },
        ]
    }

    /// Spans the user fixed BY HAND - i.e. the cases the corrector missed.
    static func traceManualEdits(params: [String: Any]) async throws -> [String: Any] {
        let limit = (params["limit"] as? Int) ?? 30
        let admittedOnly = params["admittedOnly"] as? Bool
        let edits = await VoiceCorrectionTrace.shared.recentManualEdits(limit: limit,
                                                                        admittedOnly: admittedOnly)
        return [
            "count": edits.count,
            "edits": edits.map { e in
                [
                    "id": e.id, "at": e.at.timeIntervalSince1970, "source": e.source,
                    "locale": e.locale, "from": e.from, "to": e.to,
                    "fromPhoneticKey": e.fromPhoneticKey, "toPhoneticKey": e.toPhoneticKey,
                    "phoneticKeyMatch": e.fromPhoneticKey == e.toPhoneticKey,
                    "admitted": e.admitted, "reason": e.reason,
                    "sentenceLen": e.sentenceLen,
                    "before": e.before, "after": e.after,
                    "precedingRunID": e.precedingRunID ?? NSNull(),
                ] as [String: Any]
            },
        ]
    }

    static func traceClear(params: [String: Any]) async throws -> [String: Any] {
        await VoiceCorrectionTrace.shared.clear()
        return ["ok": true]
    }

    private static func traceDict(_ e: VoiceCorrectionTrace.Entry,
                                  includePrompt: Bool) -> [String: Any] {
        var out: [String: Any] = [
            "id": e.id,
            "at": e.at.timeIntervalSince1970,
            "trigger": e.trigger,
            "locale": e.locale,
            "transcript": e.transcript,
            "segmentedTokens": e.segmentedTokens,
            "phoneticKeys": e.phoneticKeys,
            "retrieval": [
                "ms": e.retrievalMs, "cacheHit": e.retrievalCacheHit,
                "candidateCount": e.candidates.count,
                "candidates": e.candidates.map {
                    ["token": $0.token, "phoneticKey": $0.phoneticKey, "term": $0.term,
                     "source": $0.source, "confidence": $0.confidence,
                     "fusedScore": $0.fusedScore, "evidence": $0.evidence] as [String: Any]
                },
            ] as [String: Any],
            "contextMining": [
                "scannedMessages": e.scannedMessageCount,
                "buildMs": e.contextBuildMs,
                "digestChars": e.digestChars,
                "digestTerms": e.digestTerms.map {
                    ["term": $0.term, "score": $0.score,
                     "count": $0.count ?? NSNull(),
                     "backgroundRank": $0.backgroundRank ?? NSNull()] as [String: Any]
                },
                "excerptChars": e.excerptChars,
                "excerpts": e.excerpts.map {
                    ["role": $0.role, "newestIndex": $0.newestIndex, "kind": $0.kind,
                     "chars": $0.chars, "text": $0.text] as [String: Any]
                },
            ] as [String: Any],
            "viewportContext": viewportDict(lines: e.viewportLines, latestReply: e.latestReply,
                                            report: e.viewport),
            "promptEvidence": [
                "vocabTerms": e.promptVocabTerms,
                "confusionLines": e.promptConfusionLines,
                "blockChars": e.blockChars,
            ] as [String: Any],
            "verdict": [
                "corrected": e.corrected ?? NSNull(),
                "changed": e.changed ?? NSNull(),
                "appliedPairs": e.appliedPairs ?? [],
                "rejectedReason": e.rejectedReason ?? NSNull(),
                "modelGroup": e.modelGroup ?? NSNull(),
                "totalMs": e.totalMs ?? NSNull(),
            ] as [String: Any],
        ]
        if includePrompt { out["prompt"] = e.prompt }
        return out
    }

    /// Shared by `traceList` and `viewportContext`.
    static func viewportDict(lines: [String], latestReply: String?,
                             report: ViewportContextBuilder.Report?) -> [String: Any] {
        guard let r = report else {
            return ["available": false, "lines": lines, "latestReply": latestReply ?? NSNull()]
        }
        return [
            "available": r.viewportHeight > 0,
            "centerY": r.centerY, "viewportHeight": r.viewportHeight,
            "window": [r.windowMinY, r.windowMaxY],
            "candidateRows": r.candidateRows,
            "selectedRows": r.rows.map {
                ["kind": $0.kind, "messageId": $0.messageId, "blockId": $0.blockId ?? NSNull(),
                 "distance": $0.distance, "chars": $0.chars, "cut": $0.cut] as [String: Any]
            },
            "viewportChars": r.viewportChars,
            "viewportBudget": CorrectionContextBudget.viewportBlock,
            "lines": lines,
            "latestReply": latestReply ?? NSNull(),
            "latestReplyDedup": r.latestReplyDedup,
            "latestReplyBlocksDropped": r.latestReplyBlocksDropped,
            "latestReplyChars": r.latestReplyChars,
            "latestReplyBudget": CorrectionContextBudget.latestReplyBlock,
            "latestReplyTruncated": r.latestReplyTruncated,
        ]
    }

    /// Build the on-screen context for a session exactly as a correction would right now, without running
    /// one - so what the extractor picks can be checked against what is on the screen while scrolling
    /// around.
    @MainActor
    static func viewportContext(params: [String: Any]) async throws -> [String: Any] {
        let sid = try require(params["sessionId"] as? String, "sessionId")
        guard let vm = ViewModelCache.shared.get(for: sid) else {
            throw DebugRPCErr(-32602, "session \(sid) is not loaded — open it first (debug.openSession)")
        }
        let snapshot = vm.captureViewportSnapshot?()
        let ctx = voiceCorrectionContext(from: vm.messages, viewport: snapshot)
        var out = viewportDict(lines: ctx.viewportLines, latestReply: ctx.latestReply,
                               report: ctx.mining.viewport)
        out["listOnScreen"] = snapshot != nil
        out["snapshotRows"] = snapshot?.items.count ?? 0
        out["recentExcerpts"] = ctx.recentExcerpts
        if (params["includePrompt"] as? Bool) == true {
            let transcript = (params["transcript"] as? String) ?? "（示例转录）"
            let profile = CorrectionLanguageProfile.resolve(
                locale: (params["locale"] as? String) ?? "zh", transcript: transcript)
            out["languageProfile"] = profile.rawValue
            out["systemPrompt"] = LLMCorrectionStrategy.systemPrompt(for: profile)
            out["prompt"] = LLMCorrectionStrategy.buildPrompt(
                transcript: transcript, candidates: [], context: ctx, profile: profile)
        }
        return out
    }

    // MARK: (c) Admin / test-scaffolding (DESTRUCTIVE — see registry descriptions)

    /// Insert a confusion row without going through a real speak→edit cycle, so a correction scenario can
    /// be staged in one call (design §10.2c).
    static func injectConfusionRecord(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let original = try require(params["original"] as? String, "original")
        let corrected = try require(params["corrected"] as? String, "corrected")
        let locale = (params["locale"] as? String) ?? "zh"
        guard let normalizer = PhoneticNormalizerRegistry.normalizer(for: locale) else {
            throw DebugRPCErr(-32602, "no phonetic normalizer for locale \(locale)")
        }
        let key = normalizer.normalize(original)
        await db.upsertConfusion(phoneticKey: key,
                                 originalVariant: original,
                                 correctedTerm: corrected,
                                 locale: locale,
                                 contextSample: "(debug-injected)",
                                 asrProvider: "debug")
        return ["ok": true, "phoneticKey": key, "original": original, "corrected": corrected]
    }

    /// Drive the FULL recordEdit pipeline (diff → phonetic admission → consent gate → upsert with source
    /// tag) so the text-input capture path can be verified end-to-end on device.
    static func recordManualEdit(params: [String: Any]) async throws -> [String: Any] {
        let before = try require(params["before"] as? String, "before")
        let after = try require(params["after"] as? String, "after")
        let locale = (params["locale"] as? String) ?? "zh"
        let source = (params["source"] as? String) ?? "text_input"
        await VoiceCorrectionRecorder.shared.recordEdit(before: before, after: after,
                                                        locale: locale, source: source)
        return ["ok": true, "before": before, "after": after, "source": source,
                "consentEnabled": VoiceCorrectionCollectionConsent.collectionEnabled]
    }

    static func clearTable(params: [String: Any]) async throws -> [String: Any] {
        guard let db = VoiceCorrectionDB.shared else { throw DebugRPCErr(-32603, "voice-correction.db unavailable") }
        let table = try require(params["table"] as? String, "table")
        guard (params["confirm"] as? Bool) == true else {
            throw DebugRPCErr(-32602, "refusing to clear \(table) without confirm:true")
        }
        let ok = await db.clearTable(table)
        return ["ok": ok, "table": table]
    }

    // MARK: - Encoding

    private static func confusionDict(_ r: ConfusionRow) -> [String: Any] {
        [
            "id": r.id,
            "originalPhoneticKey": r.phoneticKey,
            "originalVariants": r.variants,
            "correctedTerm": r.correctedTerm,
            "locale": r.locale,
            "frequency": r.frequency,
            "negativeFeedbackCount": r.negativeFeedbackCount,
            "confidence": r.confidence,
            "lastSeen": r.lastSeen,
            "source": r.source,
        ]
    }

    private static func vocabDict(_ r: VocabularyRow) -> [String: Any] {
        [
            "id": r.id,
            "term": r.term,
            "phoneticKey": r.phoneticKey,
            "locale": r.locale,
            "posTag": r.posTag ?? NSNull(),
            "frequency": r.frequency,
            "distinctDays": r.distinctDays,
            "backgroundRank": r.backgroundRank ?? NSNull(),
            "lastSeen": r.lastSeen,
            "source": r.source,
        ]
    }
}
#endif
