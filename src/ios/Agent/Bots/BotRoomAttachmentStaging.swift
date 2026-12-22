//
//  BotRoomAttachmentStaging.swift
//  Psyche
//

import Foundation

enum BotRoomAttachmentStaging {
    /// Copies `attachments` into the session's guest-visible attachments directory and returns
    /// `attachment.id → guest path`.
    static func stage(
        _ attachments: [BotRoomAttachment],
        sessionId: String
    ) async -> [String: String] {
        let unique = deduplicated(attachments)
        guard !unique.isEmpty else { return [:] }

        let sessionDir = AIChatViewModel.psycheAttachmentsPersistentDir(for: sessionId)
        let guestPrefix = AIChatViewModel.psycheAttachmentsLinuxDir

        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var staged: [String: String] = [:]
            for attachment in unique {
                let source = BotRoomAttachmentStorage.fileURL(for: attachment)
                guard fm.fileExists(atPath: source.path) else { continue }
                let name = stagedFileName(for: attachment)
                let destination = sessionDir.appendingPathComponent(name, isDirectory: false)
                if !fm.fileExists(atPath: destination.path) {
                    do {
                        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
                        try fm.copyItem(at: source, to: destination)
                    } catch {
                        continue
                    }
                }
                staged[attachment.id] = "\(guestPrefix)/\(name)"
            }
            return staged
        }.value
    }

    /// Deterministic, filesystem-safe staged name: the attachment id (which is unique and immutable) plus
    /// the original extension so media tools can sniff the format.
    private static func stagedFileName(for attachment: BotRoomAttachment) -> String {
        let rawID = attachment.id.unicodeScalars.map { scalar -> String in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                return String(scalar)
            }
            return "_"
        }.joined()
        let trimmedID = String(rawID.prefix(80))
        let base = trimmedID.isEmpty ? "attachment" : trimmedID

        let ext = (attachment.fileName as NSString).pathExtension.lowercased()
        let safeExt: String
        if !ext.isEmpty,
           ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
            safeExt = ".\(ext)"
        } else {
            safeExt = ""
        }
        return base + safeExt
    }

    private static func deduplicated(_ attachments: [BotRoomAttachment]) -> [BotRoomAttachment] {
        var seen = Set<String>()
        var result: [BotRoomAttachment] = []
        result.reserveCapacity(attachments.count)
        for attachment in attachments where seen.insert(attachment.id).inserted {
            result.append(attachment)
        }
        return result
    }
}
