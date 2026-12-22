import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Session Persistence

extension AIChatViewModel {

    /// Phase 2b pre-renders during a cold session load.
    static let coldLoadPrecacheTailMessages = 80

    /// T-baseline-hash-drift: shared hasher used by reloadMessagesFromDB's reorder detector AND by
    /// send/drain paths that refresh the baseline without going through reloadMessagesFromDB.
    static func computeOrderHash(of messages: [RawMessage]) -> Int {
        var hasher = Hasher()
        for m in messages {
            hasher.combine(m.id)
            hasher.combine(m.sortOrder)
        }
        return hasher.finalize()
    }

    /// Re-read the reload baselines (max sort_order, row count, order hash) from the store after this view
    /// model has written its own rows, so the next reloadMessagesFromDB does not mistake them for another
    /// writer's.
    func refreshDbBaselineFromStore() async {
        guard let sid = sessionId else { return }
        let dbMessages = await ChatStore.shared.loadMessages(sessionId: sid)
        lastKnownDbSortOrder = dbMessages.last?.sortOrder ?? lastKnownDbSortOrder
        lastKnownDbCount = dbMessages.count
        lastKnownDbOrderHash = Self.computeOrderHash(of: dbMessages)
    }

    func reloadMessagesFromDB(reason: String = "unspecified") async {
        guard let sessionId else {
            logger.info("[ReloadTrace] skip reason=\(reason) sid=nil")
            return
        }
        guard !isProcessing, !isCompacting, !isTruncatingForRetry else {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] skip+rearm reason=\(reason) sid=\(sessionId.prefix(8)) isProcessing=\(self.isProcessing) isCompacting=\(self.isCompacting) isTruncatingForRetry=\(self.isTruncatingForRetry)")
            return
        }
        if isSyncHeld, reason == "cloudSyncDidFetchChanges" || reason == "deferredSyncReloadOnIdle" {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] HOLD reason=\(reason) sid=\(sessionId.prefix(8)) — post-stop sync hold active; reload deferred until release")
            return
        }
        if canResume,
           let candidate = messages.last(where: { $0.role == .assistant }),
           candidate.blocks.count > committedBlockCount {
            pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] DEFER reason=\(reason) sid=\(sessionId.prefix(8)) — canResume with unpersisted candidate (blocks=\(candidate.blocks.count) > committed=\(self.committedBlockCount)); not overwriting in-memory interrupted content")
            return
        }
        let dbMessages = await ChatStore.shared.loadMessages(sessionId: sessionId)
        if isProcessing || isCompacting {
            self.pendingSyncReloadOnIdle = true
            logger.info("[ReloadTrace] DEFER-AFTER-AWAIT reason=\(reason) sid=\(sessionId.prefix(8)) isProcessing=\(self.isProcessing) isCompacting=\(self.isCompacting) — race detected after loadMessages await, will reload on idle")
            return
        }
        let lastDbSortOrder = dbMessages.last?.sortOrder ?? 0
        let dbCount = dbMessages.count
        let hasNewMessages = lastDbSortOrder > lastKnownDbSortOrder
        let wasEmptyNowHasMessages = lastKnownDbSortOrder == 0 && !dbMessages.isEmpty && messages.count <= 1
        let hasRemovedMessages = dbCount < lastKnownDbCount
        let hash = Self.computeOrderHash(of: dbMessages)
        let hasReorderedMessages = hash != lastKnownDbOrderHash && lastKnownDbOrderHash != 0
        if hasNewMessages || wasEmptyNowHasMessages || hasRemovedMessages || hasReorderedMessages {
            let branch: String
            if hasRemovedMessages { branch = "hasRemovedMessages" }
            else if hasReorderedMessages { branch = "hasReorderedMessages" }
            else if wasEmptyNowHasMessages { branch = "wasEmptyNowHasMessages" }
            else { branch = "hasNewMessages" }
            logger.info("[ReloadTrace] LOAD reason=\(reason) branch=\(branch) sid=\(sessionId.prefix(8)) dbCount=\(dbCount) knownCount=\(self.lastKnownDbCount) lastDB=\(lastDbSortOrder) lastKnown=\(self.lastKnownDbSortOrder) uiMsgs=\(self.messages.count) hashDiff=\(hash != self.lastKnownDbOrderHash)")
            lastKnownDbSortOrder = lastDbSortOrder
            lastKnownDbCount = dbCount
            lastKnownDbOrderHash = hash
            await loadSession()
        } else {
            logger.info("[ReloadTrace] SKIP-LOAD reason=\(reason) sid=\(sessionId.prefix(8)) dbCount=\(dbCount) lastDB=\(lastDbSortOrder) hashSame=\(hash == self.lastKnownDbOrderHash)")
            lastKnownDbSortOrder = max(lastKnownDbSortOrder, lastDbSortOrder)
            lastKnownDbCount = dbCount
            lastKnownDbOrderHash = hash
            recheckCanResumeFromHistory()
        }
    }
}
