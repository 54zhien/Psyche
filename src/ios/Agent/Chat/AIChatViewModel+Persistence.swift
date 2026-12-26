import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Session Persistence

extension AIChatViewModel {

    /// [T-ios-longsession-coldload #278] How many trailing assistant messages
    /// Phase 2b pre-renders during a cold session load.
    ///
    /// Sized against a SECOND cost, not just cold-load time. A block without a
    /// `cachedAttributedString` is laid out from the coarse char-count estimate
    /// (`estimateTextBlockHeight`, documented ±13–52pt off) and corrected to its
    /// real TextKit height when it is first measured. During a drag or glide
    /// `MessageListLayout.invalidationContext` deliberately applies NO
    /// `contentOffsetAdjustment` (it would break momentum), so that correction
    /// shifts visible content — the "settle jitter" of
    /// [T-ios-scroll-decel-height-drift]. At ~3 blocks per screen and the
    /// typical ±30pt error that is ~90pt, roughly four lines jumping under the
    /// finger.
    ///
    /// 80 ≈ 27 screenfuls of scroll-back before a reader can reach un-pre-rendered
    /// history, while still costing ~3.4× less than the old render-everything
    /// behaviour on the 547-message session from #278. Past the tail the
    /// exposure is bounded anyway: it is FIRST-PASS only, because
    /// [T-ios-scroll-decel-height-drift] memoises each block's real height by
    /// content key and re-seeds precalc from it on every later re-entry.
    ///
    /// Deliberately NOT solved by prewarming ahead of the scroll: UIKit's own
    /// cell prefetch is disabled here on purpose (`isPrefetchingEnabled = false`,
    /// CollectionViewMessageListV3) because pre-sizing off-screen cells cost
    /// ~44ms each and produced the 2–3 frame stutter users perceive right before
    /// a big cell scrolls in. Re-adding that work under another name would trade
    /// this jitter for the stutter that was already removed.
    ///
    /// A session with this many assistant messages or fewer behaves EXACTLY as
    /// before — the tail is the whole list, so the loop body is unchanged. Only
    /// genuinely long sessions take the new path.
    static let coldLoadPrecacheTailMessages = 80

    /// T-baseline-hash-drift: shared hasher used by reloadMessagesFromDB's
    /// reorder detector AND by send/drain paths that refresh the baseline
    /// without going through reloadMessagesFromDB. Without one shared
    /// implementation, the two writers can disagree and the reorder
    /// detector trips on every iCloud fetch after a send.
    nonisolated static func computeOrderHash(of messages: [RawMessage]) -> Int {
        var hasher = Hasher()
        for m in messages {
            hasher.combine(m.id)
            hasher.combine(m.sortOrder)
        }
        return hasher.finalize()
    }

    /// Re-read the reload baselines (max sort_order, row count, order hash)
    /// from the store after this view model has written its own rows, so the
    /// next reloadMessagesFromDB does not mistake them for another writer's.
    /// The send / queue-drain epilogues do the same inline.
    func refreshDbBaselineFromStore() async {
        guard let sid = sessionId,
              let baseline = await ChatStore.shared.messageOrderBaseline(sessionId: sid),
              sessionId == sid else { return }
        lastKnownDbSortOrder = baseline.last ?? lastKnownDbSortOrder
        lastKnownDbCount = baseline.count
        lastKnownDbOrderHash = baseline.hash
    }

    func reloadMessagesFromDB(reason: String = "unspecified") async {
        guard let sessionId else {
            logger.info("[ReloadTrace] skip reason=\(reason) sid=nil")
            return
        }
        // [T-ios-cancel-reload-overwrite] If we skip because the loop is busy,
        // RE-ARM the deferred flag so the reload isn't lost. This matters for the
        // resume() path: tapping Resume sets canResume=false (whose didSet drains
        // pendingSyncReloadOnIdle and dispatches a reload) and then synchronously
        // sets isProcessing=true; by the time the dispatched reload runs, this
        // guard would skip it — and without re-arming, the deferred iCloud-sync
        // reload would be stranded forever. The next isProcessing→false drain
        // (line ~198) replays it. Mirrors the post-await guard below.
        guard !isProcessing, !isCompacting, !isTruncatingForRetry else {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] skip+rearm reason=\(reason) sid=\(sessionId.prefix(8)) isProcessing=\(self.isProcessing) isCompacting=\(self.isCompacting) isTruncatingForRetry=\(self.isTruncatingForRetry)")
            return
        }
        // [T-ios-defer-icloud-sync-after-stop] During the post-stop grace window
        // (60s after the loop stops, or until the user leaves / backgrounds),
        // hold the pull-driven reload too. Re-arm so the hold release replays it.
        // Manual/explicit reloads (force-pull, session open) pass through —
        // they're user intent, not background sync, and use distinct reasons.
        if isSyncHeld, reason == "cloudSyncDidFetchChanges" || reason == "deferredSyncReloadOnIdle" {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] HOLD reason=\(reason) sid=\(sessionId.prefix(8)) — post-stop sync hold active; reload deferred until release")
            return
        }
        // [T-ios-cancel-reload-overwrite] A reload rebuilds `messages` wholesale
        // from the DB. Right after a Stop, handleUserCancelledCleanup has just
        // preserved the candidate's blocks IN MEMORY — including a cancelled
        // streaming tool block that was never persisted (committedBlockCount <
        // blocks.count). If a deferred iCloud-sync reload fires here (cancel sets
        // isProcessing=false, which drains pendingSyncReloadOnIdle), it overwrites
        // that in-memory candidate with the DB's shorter version and the kept
        // content vanishes from screen (field repro 2026-05-31 18:56, the
        // "read two iOS worker session screens" tool bubble). When the session holds
        // unpersisted interrupted content (canResume && a candidate whose
        // blocks exceed committedBlockCount), defer this reload; the next safe
        // idle (after Resume / normal completion persists everything) replays it.
        if canResume,
           let candidate = messages.last(where: { $0.role == .assistant }),
           candidate.blocks.count > committedBlockCount {
            pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] DEFER reason=\(reason) sid=\(sessionId.prefix(8)) — canResume with unpersisted candidate (blocks=\(candidate.blocks.count) > committed=\(self.committedBlockCount)); not overwriting in-memory interrupted content")
            return
        }
        // The reload decision only depends on row identity and ordering.
        // Leave parts, tool JSON and reasoning in the database until a reload.
        guard let baseline = await ChatStore.shared.messageOrderBaseline(sessionId: sessionId),
              self.sessionId == sessionId else { return }
        // [T-stream-empty-banner-trace race fix] Re-check after the
        // baseline query: a `send()` invocation
        // queued just behind us on the main thread can have flipped
        // `isProcessing` to true and appended a placeholder assistant
        // message while we were waiting on disk I/O. If we proceed
        // here and trigger `loadSession()` below, that placeholder
        // gets wiped by the wholesale `messages = loadedUIMessages`
        // reassignment — the symptom is the user seeing their just-
        // sent message bubble + a top error banner with no assistant
        // bubble (because the catch path can't find a trailing
        // assistant to attach the error to, so it falls back to
        // `vm.errorMessage`). Punt to the idle-drain path which will
        // pick this up after `isProcessing` returns to false.
        if isProcessing || isCompacting || isTruncatingForRetry {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] DEFER-AFTER-AWAIT reason=\(reason) sid=\(sessionId.prefix(8)) isProcessing=\(self.isProcessing) isCompacting=\(self.isCompacting) — race detected after baseline query, will reload on idle")
            return
        }
        let lastDbSortOrder = baseline.last ?? 0
        let dbCount = baseline.count
        // Reload when new messages exist beyond our baseline. The second condition
        // handles synced sessions that were initially empty (lastKnownDbSortOrder == 0)
        // — messages arriving via iCloud should trigger a reload in that case too.
        // Also reload when messages were removed (e.g. retry deletion propagated from
        // another device) — detected by DB count being less than the known baseline.
        let hasNewMessages = lastDbSortOrder > lastKnownDbSortOrder
        let wasEmptyNowHasMessages = lastKnownDbSortOrder == 0 && dbCount > 0 && messages.count <= 1
        let hasRemovedMessages = dbCount < lastKnownDbCount
        // Detect a silent sort_order rewrite by another sync path (e.g.
        // iCloud HEAL when LWW skipped the message but sort_order
        // disagreed with server). Without this, the view model's
        // in-memory ChatMessage array stays in the old order forever
        // because lastDbSortOrder is unchanged. Hash the sequence of
        // (id, sortOrder) pairs and compare against the last seen.
        let hash = baseline.hash
        let hasReorderedMessages = hash != lastKnownDbOrderHash && lastKnownDbOrderHash != 0
        if hasNewMessages || wasEmptyNowHasMessages || hasRemovedMessages || hasReorderedMessages {
            let branch: String
            if hasRemovedMessages { branch = "hasRemovedMessages" }
            else if hasReorderedMessages { branch = "hasReorderedMessages" }
            else if wasEmptyNowHasMessages { branch = "wasEmptyNowHasMessages" }
            else { branch = "hasNewMessages" }
            logger.info("[ReloadTrace] LOAD reason=\(reason) branch=\(branch) sid=\(sessionId.prefix(8)) dbCount=\(dbCount) knownCount=\(self.lastKnownDbCount) lastDB=\(lastDbSortOrder) lastKnown=\(self.lastKnownDbSortOrder) uiMsgs=\(self.messages.count) hashDiff=\(hash != self.lastKnownDbOrderHash)")
            // Only a completed restore can publish the new baseline.
            await loadSession()
        } else {
            logger.info("[ReloadTrace] SKIP-LOAD reason=\(reason) sid=\(sessionId.prefix(8)) dbCount=\(dbCount) lastDB=\(lastDbSortOrder) hashSame=\(hash == self.lastKnownDbOrderHash)")
            // Update baseline without reloading
            lastKnownDbSortOrder = max(lastKnownDbSortOrder, lastDbSortOrder)
            lastKnownDbCount = dbCount
            lastKnownDbOrderHash = hash
            // [T-ios-paused-badge-desync] SKIP-LOAD skips loadSession(), which
            // is the only place that evaluates the interrupted-loop tail and
            // sets canResume. If reconcileInterruptedSessions (foreground
            // reconcile) set a .paused badge while this cached VM's canResume
            // is still false, the detail page shows no "Interrupted" banner
            // even though the list shows ⏸. Re-run the lightweight check here.
            recheckCanResumeFromHistory()
        }
    }
}
