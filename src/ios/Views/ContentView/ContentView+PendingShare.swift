//
//  ContentView+PendingShare.swift
//  Psyche
//

import SwiftUI

private let shareLog = AppLogger(category: "Share")

extension ContentView {
    // MARK: - Share Extension Handling

    var foregroundShareSessionId: String? {
        guard UIApplication.shared.applicationState != .background else { return nil }
        guard !navigationPath.isEmpty, let route = currentStackSessionId, Self.remoteSessionRoute(route) == nil else { return nil }
        return route
    }

    func processPendingShare() {
        shareLog.info("[Share] processPendingShare called")

        QuickActionWorkflow.shared.resetIfStale(olderThan: 10, reason: "incoming share takeover")

        guard let pending = SharedContainerStore.loadPendingShare() else {
            if shareCoordinator.pendingShareBuffer != nil {
                shareLog.info("[Share] processPendingShare: record already consumed, buffer staged (duplicate raise) — no-op")
            } else {
                shareLog.warning("[Share] loadPendingShare returned nil — no data from extension")
            }
            shareCoordinator.hasPendingShare = false
            return
        }

        shareLog.info("[Share] Loaded \(pending.items.count) items into buffer — launch flow unchanged")
        for (i, item) in pending.items.enumerated() {
            shareLog.info("[Share]   item[\(i)] kind=\(item.kind.rawValue) value=\(String(item.value.prefix(100)))")
        }

        SharedContainerStore.clearPendingShare()
        shareCoordinator.hasPendingShare = false
        shareCoordinator.storeBuffer(pending)
    }
}
