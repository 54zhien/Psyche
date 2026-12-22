//
//  AIChatView+ShareInjection.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

private let psycheLogger = AppLogger(category: "PsycheURL")

extension AIChatView {
    // MARK: - Share Injection

    /// A shared/opened JSON file detected as a Provider export, pending the user's import-vs-attach choice.
    struct PendingProviderImport: Identifiable {
        let id = UUID()
        /// The raw JSON string, fed directly to `importInstanceJSON`.
        let json: String
        /// A temp copy of the file for the "add as attachment" branch (the shared original is cleaned up right
        /// after ingestion).
        let fileURL: URL
    }

    /// Returns the file's JSON string iff it is a Provider export - i.e. its top-level object carries
    /// `providerType` (a valid `ProviderType`), `credentialType` (String), and `models` (array).
    static func providerExportJSON(at url: URL) -> String? {
        guard url.pathExtension.lowercased() == "json",
              let data = try? Data(contentsOf: url),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providerTypeRaw = dict["providerType"] as? String,
              ProviderType(rawValue: providerTypeRaw) != nil,
              dict["credentialType"] is String,
              dict["models"] is [Any] else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func injectPendingShareIfNeeded() {
        guard shareCoordinator.bufferTargets(sessionId, draftId: draftId) else {
            psycheLogger.info("[Share] injectPendingShareIfNeeded — buffer is addressed to another session (mine: sessionId=\(sessionId ?? "nil") draftId=\(draftId ?? "nil")); leaving it")
            return
        }
        guard let pending = shareCoordinator.consumeBuffer() else {
            psycheLogger.info("[Share] injectPendingShareIfNeeded — no buffer or expired")
            return
        }
        psycheLogger.info("[Share] Injecting \(pending.items.count) items into chat")

        for (i, item) in pending.items.enumerated() {
            switch item.kind {
            case .inlineText:
                psycheLogger.info("[Share] item[\(i)] inlineText: \(String(item.value.prefix(100)))")
                guard ShareItemRules.shouldInject(item.value, into: vm.inputText) else {
                    psycheLogger.info("[Share] item[\(i)] already in the composer — skipped")
                    continue
                }
                if !vm.inputText.isEmpty { vm.inputText += "\n" }
                let text = item.value
                if text.hasPrefix("http://") || text.hasPrefix("https://") {
                    vm.inputText += text + " "
                } else {
                    vm.inputText += text
                }
            case .attachment:
                guard let dir = SharedContainerStore.sharedFileDirectory else {
                    psycheLogger.error("[Share] item[\(i)] sharedFileDirectory is nil!")
                    continue
                }
                let fileURL = dir.appendingPathComponent(item.value)
                let exists = FileManager.default.fileExists(atPath: fileURL.path)
                psycheLogger.info("[Share] item[\(i)] attachment: \(item.value) exists=\(exists) path=\(fileURL.path)")
                guard exists else { continue }
                if pendingProviderImport == nil, let json = Self.providerExportJSON(at: fileURL) {
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("provider-share-\(UUID().uuidString).json")
                    try? FileManager.default.copyItem(at: fileURL, to: tempURL)
                    pendingProviderImport = PendingProviderImport(json: json, fileURL: tempURL)
                    psycheLogger.info("[Share] item[\(i)] detected Provider export JSON — prompting import vs attachment")
                    continue
                }
                vm.addFileAttachment(from: fileURL)
                psycheLogger.info("[Share] item[\(i)] addFileAttachment done, attachments count=\(self.vm.attachments.count)")
            }
        }

        SharedContainerStore.cleanSharedFiles()

        psycheLogger.info("[Share] Injection complete. inputText='\(String(self.vm.inputText.prefix(100)))' attachments=\(self.vm.attachments.count)")

        hasInjectedShareContent = true

        if !vm.inputText.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard self.canRunDelayedComposerFocus("share") else { return }
                inputFocused = true
            }
        }
    }

    // MARK: - Pending Transfer Injection

    func injectPendingTransferIfNeeded() {
        guard let transfer = ViewModelCache.pendingTransfer else { return }

        let isTarget = transfer.targetId == vm.sessionId || transfer.targetId == draftId
        guard isTarget else {
            if transfer.isStale {
                ViewModelCache.discardPendingTransfer(reason: "stale, target \(transfer.targetId) never appeared")
            }
            return
        }
        guard !transfer.isStale else {
            ViewModelCache.discardPendingTransfer(reason: "target \(transfer.targetId) appeared too late")
            return
        }

        ViewModelCache.pendingTransfer = nil
        psycheLogger.info("[MoveTo] Injecting transfer: text='\(String(transfer.inputText.prefix(50)))' attachments=\(transfer.attachments.count) existing=\(vm.attachments.count)")
        if !vm.attachments.isEmpty {
            psycheLogger.info("[MoveTo] Clearing \(vm.attachments.count) stale attachments from target session")
            for a in vm.attachments { try? FileManager.default.removeItem(at: a.cacheURL) }
            vm.attachments.removeAll()
        }
        if !transfer.inputText.isEmpty {
            if !vm.inputText.isEmpty { vm.inputText += "\n" }
            vm.inputText += transfer.inputText
        }
        vm.attachments = transfer.attachments
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard self.canRunDelayedComposerFocus("transfer") else { return }
            inputFocused = true
        }
    }

    /// Guard for every DELAYED composer focus: the page must still be visible AND not committed to leaving
    /// (see PageLeaveLatch).
    func canRunDelayedComposerFocus(_ source: String) -> Bool {
        guard pageLeaveLatch.allowsDelayedFocus(isVisible: isChatViewVisible) else {
            if pageLeaveLatch.isLeaving {
                AppLogger(category: "InputBarLayout").info("delayed composer focus (\(source)) skipped — the page is leaving")
            }
            return false
        }
        return true
    }
}
