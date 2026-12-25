import Foundation

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    func effectiveAgentHistory() -> [AgentMessage] {
        let sliced = effectiveAgentHistoryUncounted()
        return Self.effectiveHistoryFilters(sliced, agentHistoryCount: agentHistory.count, markerId: cachedLatestMarker?.id)
    }

    /// [T-ctx-builder] The request-side filters of effectiveAgentHistory(),
    /// moved verbatim into a static so RequestContextBuilder runs the same
    /// code: legacy bridge rows dropped, then the orphan tool-part pass (last).
    /// No behaviour change.
    static func effectiveHistoryFilters(_ sliced: [AgentMessage], agentHistoryCount: Int, markerId: String?) -> [AgentMessage] {
        let withoutBridges = Self.droppingLegacyBridgeRows(sliced)
        if withoutBridges.count != sliced.count {
            logger.info("[Bridge] dropped \(sliced.count - withoutBridges.count) legacy bridge row(s) from the request")
        }
        let result = Self.dropOrphanedToolParts(withoutBridges, logger: logger)
        // One-line breadcrumb on every inference call so a "summary-only"
        // regression is visible in logs without scraping agent traces.
        logger.info("[Compact] effectiveAgentHistory: returning \(result.count) msg(s) from agentHistory.count=\(agentHistoryCount) markerId=\(markerId?.prefix(8) ?? "nil")")
        return result
    }

    /// [T-bridge-to-reminder] Bridge texts never go out again: the model
    /// learned to write that line itself. Two shapes reach here from the
    /// database:
    ///   * assistant rows that are only a bridge — what builds before this
    ///     change wrote between a tool_result and a queued user message;
    ///   * a bridge text part inside a longer assistant reply — an echo the
    ///     model already produced and that was saved (sid AA40533E).
    /// The first is dropped, the second loses that one text part (and the row
    /// goes if nothing is left). Dropping a bridge row leaves user(tool_result)
    /// followed by user(queued), which every provider already accepts (the
    /// persona reminder appends a user row after a tool_result the same way;
    /// Anthropic merges the two with tool_result first). Only text parts are
    /// removed, so no tool_use / tool_result pairing changes.
    static func droppingLegacyBridgeRows(_ history: [AgentMessage]) -> [AgentMessage] {
        func isBridgePart(_ part: AgentContentPart) -> Bool {
            if case .text(let s) = part { return RawMessage.isInternalBridgeText(s) }
            return false
        }
        guard history.contains(where: { $0.role == .assistant && $0.parts.contains(where: isBridgePart) })
        else { return history }
        return history.compactMap { msg in
            guard msg.role == .assistant, msg.parts.contains(where: isBridgePart) else { return msg }
            var kept = msg
            kept.parts.removeAll(where: isBridgePart)
            return kept.parts.isEmpty ? nil : kept
        }
    }

    /// [T-ios-compact-orphan-toolcall] Last line of defence before a history
    /// slice becomes a provider request: every `toolResult`
    /// (function_call_output) must have a matching `toolUse` (function_call)
    /// somewhere in the same slice, and vice versa. An unmatched pair is a hard
    /// 400 on OpenAI-compatible APIs —
    ///     No tool call found for function call output with call_id …
    /// — and, because the slice is recomputed deterministically, it repeats on
    /// every retry and every fallback model, wedging the conversation until the
    /// user clears the session.
    ///
    /// Any orphan reaching here is a bug upstream (the walk-back boundary and
    /// the preAnchor prune are both supposed to preserve pairing), so this
    /// logs loudly rather than silently papering over it. Recovery mirrors the
    /// long-standing pass `runAgentLoop` runs over the FULL `agentHistory`
    /// (AIChatViewModel ~4556) — that one cannot help here because compaction
    /// slices the history *after* it runs, which is precisely how this orphan
    /// is born:
    ///
    ///   * orphaned function_call_output → drop it. Its call is gone from the
    ///     slice, and nothing can reconstruct it.
    ///   * orphaned function_call → synthesise an error tool_result rather than
    ///     deleting the call. Deleting would silently discard the assistant's
    ///     own reasoning; the placeholder keeps the turn intact and tells the
    ///     model that round failed. Same wording/shape as the existing pass.
    ///
    /// Messages emptied by the drop are removed, since a parts-less message is
    /// itself invalid on several providers.
    /// [T-responses-tool-id-normalize] The identity two tool parts are PAIRED by.
    ///
    /// The OpenAI Responses path carries a COMBINED id, `"<call_id>|<fc_id>"`
    /// (`OpenAIAgentProvider.combineResponsesAPIIds`), because the API needs
    /// both the `call_id` that links a `function_call_output` back to its call
    /// and the `fc_` item id. On the wire it splits that apart and matches on
    /// the `call_id` half alone.
    ///
    /// This function used to compare the RAW ids, so the two layers were using
    /// different notions of equality: a history that mixed a combined
    /// `call_x|fc_y` with a bare `call_x` — a cross-provider fallback, a model
    /// switch, history rehydrated from the DB, or a relay that rewrote ids —
    /// looked PAIRED here and came apart at the wire, producing
    ///     No tool call found for function call output with call_id …
    /// with nothing downstream to catch it.
    ///
    /// Taking the part before "|" aligns this layer with the wire. For every
    /// other provider (Anthropic, Gemini, Chat Completions) the ids contain no
    /// "|", so this is the identity function and their behaviour is unchanged.
    ///
    /// Note this is used for COMPARISON only — parts keep their original ids,
    /// and a synthesized tool result is built with the raw id so it still
    /// matches the call it answers.
    static func pairingKey(_ id: String) -> String {
        guard let pipe = id.firstIndex(of: "|") else { return id }
        return String(id[id.startIndex..<pipe])
    }

    static func dropOrphanedToolParts(_ history: [AgentMessage], logger: AppLogger) -> [AgentMessage] {
        var toolUseIds: Set<String> = []
        var toolResultIds: Set<String> = []
        for msg in history {
            for part in msg.parts {
                switch part {
                case .toolUse(let id, _, _, _): toolUseIds.insert(Self.pairingKey(id))
                case .toolResult(let id, _, _, _, _, _, _, _, _): toolResultIds.insert(Self.pairingKey(id))
                default: break
                }
            }
        }
        let orphanedResults = toolResultIds.subtracting(toolUseIds)
        var orphanedUses = toolUseIds.subtracting(toolResultIds)

        // [T-ios-compact-orphan-toolcall] IN-FLIGHT EXEMPTION. The tool_uses in
        // the FINAL assistant message are not orphans when the loop is still
        // between "model asked for tools" and "results appended" — agentHistory
        // legitimately looks unpaired for the whole of that window
        // (AIChatViewModel appends the assistant turn ~5263 and its tool results
        // only ~5569). `keepAliveHistory = effectiveAgentHistory()` snapshots
        // inside exactly that gap, so without this exemption a cache-warmup
        // request would carry fabricated "Tool execution was interrupted"
        // results for tools that were about to run normally — poisoning the
        // cached prefix and, worse, telling the model its tools had failed.
        // Trailing unanswered calls need no repair anyway: a request ending on
        // an assistant tool_use is exactly what the API expects mid-round.
        if let last = history.last, last.role == .assistant {
            for part in last.parts {
                if case .toolUse(let id, _, _, _) = part { orphanedUses.remove(Self.pairingKey(id)) }
            }
        }

        guard !orphanedResults.isEmpty || !orphanedUses.isEmpty else { return history }

        logger.warning("[CompactDiag] orphan tool parts in OUTGOING history — repairing. orphanedOutputs=\(orphanedResults.count) [\(orphanedResults.sorted().prefix(3).joined(separator: ","))] orphanedCalls=\(orphanedUses.count) [\(orphanedUses.sorted().prefix(3).joined(separator: ","))] historyCount=\(history.count)")

        var cleaned: [AgentMessage] = []
        cleaned.reserveCapacity(history.count)
        for var msg in history {
            let kept = msg.parts.filter { part in
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    return !orphanedResults.contains(Self.pairingKey(id))
                }
                return true
            }
            if kept.isEmpty { continue }
            msg.parts = kept
            cleaned.append(msg)

            // Follow an assistant turn holding orphaned calls with the
            // placeholder results it never got, so the pair is complete.
            guard msg.role == .assistant else { continue }
            let unanswered = kept.compactMap { part -> (String, String)? in
                if case .toolUse(let id, let name, _, _) = part, orphanedUses.contains(Self.pairingKey(id)) {
                    return (id, name)
                }
                return nil
            }
            if !unanswered.isEmpty {
                cleaned.append(AgentMessage(
                    role: .user,
                    parts: unanswered.map { id, name in
                        AgentContentPart.toolResult(
                            id: id, name: name,
                            content: "Tool execution was interrupted by an unexpected error.",
                            isError: true
                        )
                    }
                ))
            }
        }
        return cleaned
    }

    /// [T-ctx-trim-ladder] The compaction slice with the frozen trim plan
    /// applied. Measurement and requests both read this, so they always see
    /// the same bytes.
    func effectiveAgentHistoryUncounted() -> [AgentMessage] {
        if let turn = isolatedBotTurn, turn.isAssignment {
            // A peer sees its own brief and tool results only. In particular
            // never fall back to the private chat or a historical compact summary.
            guard let anchor = turn.prompt.historyAnchorId,
                  let index = agentHistory.lastIndex(where: { $0.anchorId == anchor }) else { return [] }
            return Array(agentHistory[index...])
        }
        return applyFrozenTrim(compactedAgentHistory())
    }

    /// The compaction slice + summary, before any trim: what the trim planner
    /// plans on.
    func compactedAgentHistory() -> [AgentMessage] {
        var drop = warmUpDropByMarker
        let result = Self.effectiveHistory(agentHistory, marker: cachedLatestMarker,
                                           warmUpDrop: &drop, helpers: effectiveHistoryHelpers())
        if drop != warmUpDropByMarker { warmUpDropByMarker = drop }
        return result
    }

    /// [T-ctx-builder] The three history helpers effectiveHistory needs, bound
    /// to this view model (they read `agentHistory` and the model's context
    /// settings). Tests pass their own. Used synchronously and never stored on
    /// the view model, so capturing self strongly makes no cycle.
    func effectiveHistoryHelpers() -> EffectiveHistoryHelpers {
        EffectiveHistoryHelpers(
            walkBack: { self.walkBackUserTurnsBounded(anchorIdx: $0, maxUserTextTurns: $1, maxMessages: $2) },
            nthFromLastUserText: { self.indexOfNthFromLastUserText($0) },
            trimWarmUp: { self.trimWarmUpToFit($0, rest: $1, summaryText: $2) }
        )
    }

    struct EffectiveHistoryHelpers {
        let walkBack: (_ anchorIdx: Int, _ maxUserTextTurns: Int, _ maxMessages: Int) -> WalkBackResult
        let nthFromLastUserText: (_ n: Int) -> Int?
        let trimWarmUp: (_ warmUp: [AgentMessage], _ rest: [AgentMessage], _ summaryText: String) -> (kept: [AgentMessage], decided: Bool)
    }

    /// [T-ctx-builder] Moved verbatim from effectiveAgentHistoryUncounted():
    /// the compaction slice + summary injection, with the view model's state
    /// passed in (history, marker, warm-up cache, helpers). No behaviour change.
    static func effectiveHistory(_ history: [AgentMessage], marker: CompactMarker?,
                                 warmUpDrop warmUpDropByMarker: inout [String: Int],
                                 helpers: EffectiveHistoryHelpers) -> [AgentMessage] {
        // The view model's helpers, under the names the body has always called.
        func walkBackUserTurnsBounded(anchorIdx: Int, maxUserTextTurns: Int, maxMessages: Int) -> WalkBackResult {
            helpers.walkBack(anchorIdx, maxUserTextTurns, maxMessages)
        }
        func indexOfNthFromLastUserText(_ n: Int) -> Int? { helpers.nthFromLastUserText(n) }
        func trimWarmUpToFit(_ warmUp: [AgentMessage], rest: [AgentMessage], summaryText: String) -> (kept: [AgentMessage], decided: Bool) {
            helpers.trimWarmUp(warmUp, rest, summaryText)
        }
        guard let marker = marker else { return history }

        // ─── v2 markers (id-only model) ────────────────────────────────
        //
        // Marker semantics:
        //   anchorMessageId (= lastCompactedMessageId in DB) = "this marker
        //   covers everything from session start (or the previous marker's
        //   anchor + 1) up to and including this message. summary is the
        //   compressed form of that range."
        //
        // What we send to the model, in chronological order:
        //   1. Last `compactKeepRecentUserTurns` user-text turns BEFORE the
        //      anchor (inclusive of anchor) — gives the model a few real
        //      messages of warm-up context immediately preceding the summary.
        //   2. The summary itself, injected as a `<context-summary>` text
        //      part PREPENDED to the first user message AFTER the anchor.
        //      This keeps strict role alternation (user → assistant → ...)
        //      intact without inserting a synthetic standalone user turn.
        //   3. All messages strictly after the anchor (with the first user
        //      already mutated above).
        //
        // Effect on the wire:
        //   [m_priorN..m_anchor]        (real history, last N turns)
        //   [first_post_anchor_user with summary as part-0]
        //   [m_post_anchor_rest]
        //   [the new user input the caller is about to append]
        if marker.version >= 2 {
            guard let anchorId = marker.lastCompactedMessageId,
                  let anchorIdx = history.lastIndex(where: { $0.dbMessageId == anchorId }) else {
                // Anchor unresolvable → degrade safely. Don't emit a
                // standalone summary message (creates the empty-context loop
                // when paired with hot tools). Fall back to full history;
                // the user can `revertCompact` if the marker is corrupt.
                logger.warning("[Compact] effectiveAgentHistory v2: anchorId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") not in agentHistory(count=\(history.count)) — degrading to full history (no summary)")
                return history
            }

            // Step 1: walk back from anchor collecting user-text turns. Stop
            // when EITHER we've collected N user-text turns OR including the
            // next turn would push preAnchor over 100 messages. Decisions
            // happen only at user-message boundaries so we never split a
            // user/assistant/tool round in half (which would orphan a
            // tool_use with no matching tool_result).
            //
            // priorIdx is always set to a `user` message — that's what the
            // API requires for the first message in a request.
            let preAnchorCap = 100
            let walkBack = walkBackUserTurnsBounded(
                anchorIdx: anchorIdx,
                maxUserTextTurns: Self.compactKeepRecentUserTurns,
                maxMessages: preAnchorCap
            )
            let priorIdxResolved: Int? = walkBack.priorIdx
            let priorIdx = walkBack.priorIdx ?? (anchorIdx + 1)  // empty preAnchor sentinel
            if walkBack.stopReason != "userTextTargetMet" {
                logger.verbose("[CompactDiag] eAH v2 walkBack stopped: reason=\(walkBack.stopReason) priorIdx=\(priorIdx) userTextTurnsFound=\(walkBack.userTextTurnsFound) preAnchorMsgs=\(walkBack.messageCount)")
            }

            let summaryText = Self.compactSummaryWrappedText(marker.summary)

            // Step 2 & 3: inject summary into the first POST-anchor user
            //             message (or, if there isn't one, append a
            //             standalone user message — safe because no later
            //             user follows it).
            //
            // PRE-ANCHOR PRUNE (tool-heavy session fix):
            // The walk-back-3-user-text strategy pulls in everything between
            // the 3rd-last and last user-text turn — in a heavy tool-call
            // session that can be 200+ messages of tool_result / tool_use,
            // tens of thousands of tokens that the summary already covers.
            // Drop any tool_result > 1000 chars in the preAnchor slice and
            // strip the matching tool_use part (same id) from the assistant
            // message so the model never sees a dangling tool_use/result.
            //
            // [T-ctx-pin-request] One round longer than the cap (a single
            // "continue" driving 100+ tool messages) used to keep NO warm-up at
            // all, so the user's own request survived only as the summary's
            // paraphrase of it. Keep that one message verbatim instead: the
            // last thing the user really asked before the anchor.
            let pinnedRequestIdx: Int? = (priorIdxResolved == nil && walkBack.stopReason == "messageCapWouldExceed")
                ? Self.lastRealUserTextIndex(in: history, upToIncluding: anchorIdx) : nil
            let preAnchorRaw: [AgentMessage]
            if let pinnedRequestIdx {
                preAnchorRaw = [history[pinnedRequestIdx]]
                logger.verbose("[CompactDiag] eAH v2 round over the \(preAnchorCap)-message cap: keeping the user's request at \(pinnedRequestIdx) verbatim")
            } else {
                preAnchorRaw = (priorIdx <= anchorIdx) ? Array(history[priorIdx...anchorIdx]) : []
            }
            var droppedToolIds: Set<String> = []
            var droppedCount = 0
            for msg in preAnchorRaw {
                for part in msg.parts {
                    if case .toolResult(let id, _, let content, _, _, _, _, _, _) = part,
                       content.count > 1000 {
                        droppedToolIds.insert(id)
                        droppedCount += 1
                    }
                }
            }
            var preAnchorPruned: [AgentMessage] = []
            preAnchorPruned.reserveCapacity(preAnchorRaw.count)
            for var msg in preAnchorRaw {
                // Filter parts: drop the large toolResult AND its paired toolUse.
                let kept = msg.parts.filter { part in
                    switch part {
                    case .toolUse(let id, _, _, _):
                        return !droppedToolIds.contains(id)
                    case .toolResult(let id, _, _, _, _, _, _, _, _):
                        return !droppedToolIds.contains(id)
                    default:
                        return true
                    }
                }
                if kept.isEmpty { continue }  // skip empty shells
                msg.parts = kept
                preAnchorPruned.append(msg)
            }
            if droppedCount > 0 {
                logger.verbose("[CompactDiag] eAH v2 preAnchor prune: dropped \(droppedCount) toolResult(>1kc) + paired toolUse, \(preAnchorRaw.count - preAnchorPruned.count) messages emptied; pruned slice=\(preAnchorPruned.count)")
            }

            // ROLE ALIGNMENT: the API requires the first message to be `user`.
            // After clamp (100-cap may land on assistant) and after prune
            // (the head user may have been emptied), peel any leading non-user
            // messages so preAnchor starts on a user turn. If everything got
            // peeled, preAnchor is empty — that's fine; summary will be
            // injected into the first postAnchor user instead.
            while let first = preAnchorPruned.first, first.role != .user {
                preAnchorPruned.removeFirst()
            }

            let postAnchor = (anchorIdx + 1) < history.count
                ? Array(history[(anchorIdx + 1)...])
                : []

            // [T-ctx-warmup-fit] The warm-up turns are optional context — the
            // summary already covers them. When keeping all of them would leave
            // the request over the compact line, drop them oldest-first instead
            // of producing a compaction that cannot help (the loop would then
            // stop as "full" with the summary unused).
            //
            // Decided ONCE per marker, then reused: re-deciding every request
            // slid the warm-up window forward one turn per message (measured on
            // device — each turn dropped the oldest warm-up turn to stay just
            // under the line), which changed the request prefix every turn and
            // defeated prompt caching. Fixed per marker, the prefix is stable,
            // the request grows normally, and compaction fires at the line.
            if pinnedRequestIdx != nil {
                // The pinned request is not optional warm-up: it is never
                // dropped to fit (the trim ladder brings the rest down).
            } else if let drop = warmUpDropByMarker[marker.id] {
                preAnchorPruned = Array(preAnchorPruned.dropFirst(min(drop, preAnchorPruned.count)))
            } else {
                let fitted = trimWarmUpToFit(preAnchorPruned, rest: postAnchor, summaryText: summaryText)
                // [T-ctx-warmup-trim-undecided] Cache only a real decision; an
                // undecided pass is retried on the next request.
                if fitted.decided {
                    warmUpDropByMarker[marker.id] = preAnchorPruned.count - fitted.kept.count
                }
                preAnchorPruned = fitted.kept
            }

            var result: [AgentMessage] = []
            result.append(contentsOf: preAnchorPruned)

            // DIAG: explain how the slice was sized — uses post-prune /
            // post-alignment counts so the log reflects what actually reaches
            // the model, not the raw walk-back range.
            let preAnchorCountSent = preAnchorPruned.count
            let postAnchorCount = postAnchor.count
            let priorIdxSource = priorIdxResolved == nil ? "fallback=0(<\(Self.compactKeepRecentUserTurns) user-text turns before anchor)" : "userTextWalkBack(N=\(Self.compactKeepRecentUserTurns))"
            let preAnchorRawCount = max(0, anchorIdx - priorIdx + 1)
            logger.verbose("[CompactDiag] eAH v2 slice: priorIdx=\(priorIdx) anchorIdx=\(anchorIdx) agentHistory.count=\(history.count) → preAnchorRaw=\(preAnchorRawCount) preAnchorSent=\(preAnchorCountSent) postAnchor=\(postAnchorCount) summaryChars=\(marker.summary.count) priorIdxSource=\(priorIdxSource) markerId=\(marker.id.prefix(8))")
            // Show the post-prune / post-alignment preAnchor absolute indices,
            // not the raw walk-back range. This way "what is actually sent"
            // matches what the log shows.
            let preAnchorTags = preAnchorPruned.map { msg -> String in
                let dbId = msg.dbMessageId?.prefix(8) ?? "----"
                return "\(msg.role.rawValue)/db=\(dbId)"
            }
            let postAnchorTags = postAnchor.enumerated().map { (off, m) -> String in
                "\(anchorIdx + 1 + off):\(m.role.rawValue)"
            }
            logger.verbose("[CompactDiag] eAH v2 layout: preAnchorSent=[\(preAnchorTags.joined(separator: ","))] | SUMMARY injected into first postAnchor user | postAnchorAbsIdx=[\(postAnchorTags.joined(separator: ","))]")

            if let firstUserOffset = postAnchor.firstIndex(where: { $0.role == .user }) {
                // Splice: copy prefix as-is, mutate the first user, copy rest.
                if firstUserOffset > 0 {
                    result.append(contentsOf: postAnchor[0..<firstUserOffset])
                }
                var injected = postAnchor[firstUserOffset]
                // [T-404-summary-after-tool-results] When that first user
                // message is a tool-result carrier (the anchor was an
                // assistant tool call), the summary goes AFTER its tool
                // results: at parts[0] it serialized between function_call
                // and function_call_output on Responses (400 through relays,
                // issue #404), before functionResponse on Gemini, and was
                // dropped outright by Chat Completions. A plain user message
                // keeps the summary in front - same bytes as before.
                if let lastToolResult = injected.parts.lastIndex(where: {
                    if case .toolResult = $0 { return true }; return false
                }) {
                    injected.parts.insert(.text(summaryText), at: lastToolResult + 1)
                } else {
                    injected.parts.insert(.text(summaryText), at: 0)
                }
                result.append(injected)
                if firstUserOffset + 1 < postAnchor.count {
                    result.append(contentsOf: postAnchor[(firstUserOffset + 1)...])
                }
            } else {
                // No user message after anchor — append everything, then a
                // standalone summary user turn at the end. The new user input
                // about to be added by the caller will follow it as the last
                // user, but two user turns at the tail will be merged by the
                // existing mergeConsecutiveSameRole pass downstream. (Rare:
                // only happens when compact ran but no new user prompt exists
                // yet.)
                result.append(contentsOf: postAnchor)
                result.append(AgentMessage(role: .user, parts: [.text(summaryText)]))
            }

            return result
        }

        // ─── v1 (legacy) markers ───────────────────────────────────────
        // Resolve boundary with same priority as Phase 2.5 restore.
        if let fkmId = marker.firstKeptMessageId ?? marker.boundaryMessageId,
           let keepStart = history.firstIndex(where: { $0.dbMessageId == fkmId }) {
            let summaryMsg = Self.summaryAsAgentMessage(marker.summary)
            var result: [AgentMessage] = [summaryMsg]
            result.append(contentsOf: history[keepStart...])
            return result
        }
        // compactAll marker (nil firstKeptMessageId): summary + (anchor user
        // turns kept by compact) + (any post-compact new messages). The kept
        // tail is bounded by lastCompactedMessageId — everything strictly AFTER
        // it in agentHistory is "kept anchor + new messages".
        //
        // ⚠️ Defensive lcm resolution: lastCompactedMessageId can fail to map
        // back into agentHistory in real sessions:
        //   - The compacted boundary message may have been appended without its
        //     DB id written back yet (persistAgentMessage races the next agent
        //     iteration), so the marker was written with `nil` lcmId.
        //   - View-model rebuild from DB (Phase 2.5 restore) reorders or drops
        //     transient agentHistory entries, leaving the lcm dbMessageId
        //     unfindable on the next inference call.
        // Both used to silently degrade to `[summaryMsg]` (a single message
        // with no tool_use_id context); the model would then hot-loop calling
        // memory_get to "recover state" — see the M-Team session bug. Recompute
        // the anchor from the tail when lcm resolution fails so the model still
        // has the recent conversation as context.
        if marker.firstKeptMessageId == nil && marker.boundaryMessageId == nil {
            let summaryMsg = Self.summaryAsAgentMessage(marker.summary)
            var result: [AgentMessage] = [summaryMsg]

            // Normal path: lcmId resolves in agentHistory. Append everything
            // strictly after it = (anchor user turns kept by compact) + (new
            // messages added since compact).
            if let lcmId = marker.lastCompactedMessageId,
               let lcmIdx = history.lastIndex(where: { $0.dbMessageId == lcmId }) {
                if lcmIdx + 1 < history.count {
                    result.append(contentsOf: history[(lcmIdx + 1)...])
                }
                return result
            }

            // Degraded path: lcmId is nil OR not in agentHistory. Recompute
            // anchor by walking back N user-text turns — same rule compactBefore
            // uses to *write* the kept tail, so behavior matches the user's
            // mental model ("compact left the last N turns alone").

            // Diagnostic dump: which msg ids actually exist in agentHistory
            // around the boundary, vs what the marker expects to find. Prints
            // last 5 entries' dbMessageId + role + a short content preview so
            // we can spot whether the lcm is just the wrong id, or whether
            // entries near the boundary lost their dbMessageId entirely.
            let withDbId = history.filter { $0.dbMessageId != nil }.count
            let tailSlice = history.suffix(5).enumerated().map { (offset, m) -> String in
                let absoluteIdx = history.count - 5 + offset
                let preview: String = m.parts.first.map { part -> String in
                    switch part {
                    case .text(let t):                 return "text(\(t.prefix(40)))"
                    case .toolUse(_, let name, _, _):     return "tool_use(\(name))"
                    case .toolResult(let id, _, _, _, _, _, _, _, _): return "tool_result(id=\(id.prefix(8)))"
                    case .imageData:                   return "imageData"
                    }
                } ?? "(empty)"
                return "[\(absoluteIdx)] role=\(m.role) dbId=\(m.dbMessageId?.prefix(8) ?? "nil") \(preview)"
            }.joined(separator: " | ")
            logger.warning("[Compact] effectiveAgentHistory DIAG: marker.id=\(marker.id.prefix(8)) marker.lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") agentHistory.count=\(history.count) entriesWithDbId=\(withDbId) tail5=\(tailSlice)")

            if let nthIdx = indexOfNthFromLastUserText(Self.compactKeepRecentUserTurns) {
                result.append(contentsOf: history[nthIdx...])
                logger.warning("[Compact] effectiveAgentHistory: lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil") not in agentHistory(count=\(history.count)); falling back to last \(Self.compactKeepRecentUserTurns) user turns (anchorIdx=\(nthIdx), kept=\(history.count - nthIdx))")
            } else {
                // Not even N user-text turns available — append full history
                // rather than risk the empty-context loop.
                result.append(contentsOf: history)
                logger.warning("[Compact] effectiveAgentHistory: lcmId unresolved AND <\(Self.compactKeepRecentUserTurns) user turns in agentHistory(count=\(history.count)); falling back to full history")
            }
            return result
        }
        // Stale / legacy marker with only sortOrder info. agentHistory entries
        // don't carry sort_order directly, so give up on marker filtering and
        // return full history.
        logger.warning("[Compact] effectiveAgentHistory: marker id=\(marker.id.prefix(8)) unresolvable in agentHistory — returning full history")
        return history
    }

    /// Persist an agent message to DB. Returns the assigned DB row id on success,
    /// or nil if buildRawMessage fails (e.g. no sessionId yet).
    ///
    /// Callers should write the returned id back to `agentHistory[i].dbMessageId`
    /// so compact logic can later resolve boundaries by id.
    @discardableResult
    func persistAgentMessage(_ msg: AgentMessage, tokenUsage: TokenUsage? = nil, snapshots: [String: (toolName: String, snapshot: ToolSnapshot)] = [:], thoughtSignatures: [String: String] = [:], reasoningContent: String? = nil, streamInterruptCount: Int = 0, modelEntryId: String? = nil, pastedParts: [String: [ContentPart]] = [:], replacingTail: [String] = []) async -> String? {
        let sid = self.sessionId ?? "nil"
        logger.info("[Persist] enter sid=\(sid.prefix(8)) role=\(msg.role.rawValue) parts=\(msg.parts.count)")
        guard let raw = await buildRawMessage(msg, tokenUsage: tokenUsage, snapshots: snapshots, thoughtSignatures: thoughtSignatures, reasoningContent: reasoningContent, streamInterruptCount: streamInterruptCount, modelEntryId: modelEntryId, pastedParts: pastedParts) else {
            logger.warning("[Persist] buildRawMessage returned nil sid=\(sid.prefix(8)) role=\(msg.role.rawValue) — NOT WRITTEN")
            return nil
        }
        logger.info("[Persist] built raw.sid=\(raw.sessionId.prefix(8)) raw.id=\(raw.id.prefix(8)) role=\(raw.role.rawValue)")
        guard await ChatStore.shared.appendMessage(raw, replacingTail: replacingTail) else {
            logger.error("[Persist] Message transaction failed")
            return nil
        }
        // Post-write DB sanity check: query count + max(sort_order) for this session
        let stats = await ChatStore.shared.sessionWriteStats(sessionId: raw.sessionId)
        logger.info("[Persist] post-write sid=\(raw.sessionId.prefix(8)) dbCount=\(stats.count) dbMaxSortOrder=\(stats.maxSortOrder)")
        // Bump baseline so iCloud sync doesn't mistake our own persisted messages for remote ones.
        // The count is capped at what the store now holds: past ChatStore's prune
        // threshold the same append deletes the oldest row(s), so a plain += 1
        // runs ahead of the real count and the next reload takes the
        // "hasRemovedMessages" branch - a full rebuild of the chat (~450 ms on a
        // 2048-row session) for messages this view model wrote itself.
        lastKnownDbSortOrder += 1
        lastKnownDbCount = min(lastKnownDbCount + 1, stats.count)
        return raw.id
    }

    /// [T-error-persist-ios] Persist (or clear, when `error == nil`) the device-local
    /// error string for the CURRENT assistant turn, so the indicator survives session
    /// reload / app restart. The error lives on the UI ChatMessage, but the DB row is
    /// keyed by the last assistant agentHistory entry's `dbMessageId` (the same id the
    /// persist path wrote). No-op until that turn has been persisted (dbMessageId set)
    /// — the row doesn't exist yet, and the eventual INSERT carries error_info itself
    /// only if set on RawMessage; for the common "set error after persist" ordering
    /// this UPDATE is what writes it. iCloud is untouched (error_info is device-local).
    ///
    /// [T-ios-error-banner-lost] When no assistant row has been persisted yet,
    /// this used to give up and return — which is exactly the case that loses
    /// the error. A request that fails EARLY (bad API key, refused connection,
    /// provider 4xx before any content) never reaches the point where the
    /// assistant turn is written, so there was no row to hang error_info on and
    /// the banner existed only in memory. Switching sessions or backgrounding
    /// the app destroys the per-session @StateObject view model, and with it the
    /// only copy of the error: the user comes back to a chat that looks like
    /// nothing happened.
    ///
    /// So when the assistant row is missing, write a minimal one now, purely to
    /// carry the error. It is a real assistant row with empty content, which is
    /// what the reload path already renders errors from (a user row cannot show
    /// one — `ChatMessageRow` only draws `inlineError` for the assistant), and
    /// it matches the in-memory shape the send path already uses for the
    /// context-exhausted case (`ChatMessage(role: .assistant, content: "")` with
    /// `.error` set).
    func persistErrorInfo(_ error: String?) async {
        // [T-error-persist-current-turn] GH#263. An error belongs to the turn
        // that failed. When this turn has no persisted assistant row yet (it
        // died before any output), the last persisted row is the PREVIOUS
        // turn's good reply, and stamping the error there pins the banner
        // under an answer that succeeded. Writes are therefore limited to this
        // turn's rows. Clears (`nil`) keep targeting the last row: clearing a
        // superseded error from an earlier turn is exactly what
        // `clearSupersededErrors` needs.
        //
        // [T-error-persist-turn2-carrier] Not stamping the previous reply
        // must not mean dropping the error: an early failure on turn 2+ has
        // exactly the same "only copy is in memory" problem the carrier row
        // below exists for on turn 1. So such a turn skips the last-row
        // UPDATE and falls through to the carrier path instead of returning.
        var thisTurnHasRow = true
        if error != nil {
            let turnStart = Self.currentTurnStartIndex(in: agentHistory)
            thisTurnHasRow = agentHistory.indices.contains {
                $0 >= turnStart && agentHistory[$0].role == .assistant && agentHistory[$0].dbMessageId != nil
            }
        }
        if thisTurnHasRow,
           let dbId = agentHistory.last(where: { $0.role == .assistant && $0.dbMessageId != nil })?.dbMessageId {
            let ok = await ChatStore.shared.updateMessageErrorInfo(messageId: dbId, errorInfo: error)
            logger.info("[ErrorPersist] wrote error_info to msg=\(dbId.prefix(8)) cleared=\(error == nil) ok=\(ok)")
            return
        }

        // Clearing is a no-op when there is nothing persisted: an absent row
        // already means "no error", and creating one to record its absence
        // would put an empty assistant bubble in the transcript.
        guard let error else {
            logger.info("[ErrorPersist] skip clear — no persisted assistant row")
            return
        }

        // Only for a real session. A draft has no session id yet, so there is
        // nothing to reload into and nothing to lose.
        guard sessionId != nil else {
            logger.info("[ErrorPersist] skip — no sessionId (draft)")
            return
        }

        let carrier = AgentMessage(role: .assistant, parts: [])
        guard let newId = await persistAgentMessage(carrier) else {
            logger.warning("[ErrorPersist] failed to persist error-carrier assistant row")
            return
        }
        // Record the id so a later clear (retry succeeding) can find this row
        // instead of orphaning it — the same link `retry()` walks.
        var stamped = carrier
        stamped.dbMessageId = newId
        agentHistory.append(stamped)

        let ok = await ChatStore.shared.updateMessageErrorInfo(messageId: newId, errorInfo: error)
        logger.info("[ErrorPersist] created carrier row msg=\(newId.prefix(8)) for early failure ok=\(ok)")
    }

}
