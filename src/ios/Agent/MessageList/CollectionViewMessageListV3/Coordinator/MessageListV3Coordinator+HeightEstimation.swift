//
//  MessageListV3Coordinator+HeightEstimation.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Height Estimation

        /// The owning message id for a list item (used to detect the actively streaming message so its cells
        /// are excluded from the height memo).
        static func messageId(of item: MessageListItem) -> UUID? {
            switch item {
            case .wholeMessage(let id): return id
            case .assistantHeader(let id): return id
            case .assistantFooter(let id): return id
            case .assistantBlock(let mid, _): return mid
            case .toolGroup(let mid, _): return mid
            }
        }

        /// The message the running turn writes into: the last one that is not a queued candidate bubble.
        static func liveTailMessage(in messages: [ChatMessage]) -> ChatMessage? {
            LiveTail.index(in: messages, isQueuedCandidate: { $0.isQueued }).map { messages[$0] }
        }

        /// Ids of every assistant message whose content can still GROW right now - not just the newest one.
        static func liveAssistantMessageIds(messages: [ChatMessage], isProcessing: Bool) -> Set<UUID> {
            guard isProcessing else { return [] }
            var ids: Set<UUID> = []
            let tail = liveTailMessage(in: messages)
            if let tail, tail.role == .assistant {
                ids.insert(tail.id)
            }
            for msg in messages where msg.role == .assistant && msg.id != tail?.id {
                let hasLiveTool = msg.blocks.contains { blk in
                    switch blk.toolStatus {
                    case .running, .streaming: return true
                    default: return false
                    }
                }
                if hasLiveTool { ids.insert(msg.id) }
            }
            return ids
        }

        /// Stable per-content key for the measured-height memo, keyed by item identity AND a cheap content
        /// fingerprint (content length / attachment count).
        #if DEBUG
        /// Stable content-hash identity for a cell.
        static func stableCellTag(for item: MessageListItem, messages: [ChatMessage], messageIndex: [UUID: Int]) -> String {
            func digest(_ s: String) -> String {
                var h: UInt32 = 5381
                for b in s.prefix(96).utf8 { h = (h &* 33) &+ UInt32(b) }
                return String(h, radix: 36)
            }
            func msg(_ id: UUID) -> ChatMessage? {
                guard let i = messageIndex[id], i < messages.count else { return nil }
                return messages[i]
            }
            switch item {
            case .wholeMessage(let id):
                let c = msg(id)?.content ?? ""
                return "w#\(digest(c))#\(c.count)"
            case .assistantHeader(let id):
                let c = msg(id)?.blocks.first?.content ?? ""
                return "h#\(digest(c))"
            case .assistantFooter(let id):
                let c = msg(id)?.blocks.first?.content ?? ""
                return "f#\(digest(c))"
            case .assistantBlock(let mid, let bid):
                guard let b = msg(mid)?.blocks.first(where: { $0.id == bid }) else { return "b#?" }
                let c = b.content
                return "b#\(digest(c))#\(c.count)#\(b.kind)"
            case .toolGroup(let mid, let first):
                let c = msg(mid)?.blocks.first(where: { $0.id == first })?.content ?? ""
                return "g#\(digest(c))"
            }
        }
        #endif

        static func contentKey(for item: MessageListItem, messages: [ChatMessage], messageIndex: [UUID: Int]) -> String {
            func msg(_ id: UUID) -> ChatMessage? {
                guard let i = messageIndex[id], i < messages.count else { return nil }
                return messages[i]
            }
            switch item {
            case .wholeMessage(let id):
                let n = msg(id)?.content.count ?? 0
                let a = msg(id)?.attachments.count ?? 0
                let q = msg(id)?.isQueued == true ? ":q" : ""
                return "w:\(id.uuidString):\(n):\(a)\(q)"
            case .assistantHeader(let id):
                return "h:\(id.uuidString)"
            case .assistantFooter(let id):
                return "f:\(id.uuidString)"
            case .assistantBlock(let mid, let bid):
                let block = msg(mid)?.blocks.first(where: { $0.id == bid })
                let n = block?.content.count ?? 0
                return "b:\(mid.uuidString):\(bid.uuidString):\(n)"
            case .toolGroup(let mid, let first):
                return "g:\(mid.uuidString):\(first.uuidString)"
            }
        }

        /// `contentKey(for:)` plus the state a `.toolGroup` row's height and rendering depend on but its
        /// identity does not: member counts and whether it is expanded.
        func itemContentKey(for item: MessageListItem, messages: [ChatMessage]) -> String {
            if case .wholeMessage(let id) = item,
               let i = messageIndex[id], i < messages.count,
               messages[i].botHandoffEnvelope != nil {
                let base = Self.contentKey(for: item, messages: messages, messageIndex: messageIndex)
                return base + (messages[i].isBotHandoffExpanded ? ":h1" : ":h0")
            }
            guard case .toolGroup(let mid, let first) = item else {
                return Self.contentKey(for: item, messages: messages, messageIndex: messageIndex)
            }
            let run = toolFoldRunByFirstBlock[first]
            let expanded = run.map { expandedToolGroups.contains($0.key) } ?? false
            let g = run?.group
            return "g:\(mid.uuidString):\(first.uuidString):\(g?.toolCount ?? 0):\(g?.failedCount ?? 0):\(g?.cancelledCount ?? 0):\(run?.memberIds.count ?? 0):\(expanded ? 1 : 0)"
        }

        func stableHeightKey(for item: MessageListItem, messages: [ChatMessage]) -> String? {
            func msg(_ id: UUID) -> ChatMessage? {
                guard let i = messageIndex[id], i < messages.count else { return nil }
                return messages[i]
            }
            let signature: Int
            let build: () -> String
            switch item {
            case .wholeMessage(let id):
                guard let m = msg(id), m.role == .user else { return nil }
                let content = m.content, attachments = m.attachments.count
                let queued = m.isQueued
                let handoffExpanded = m.botHandoffEnvelope != nil && m.isBotHandoffExpanded
                signature = ((content.utf8.count &* 31 &+ attachments) &* 2 &+ (queued ? 1 : 0)) &* 2 &+ (handoffExpanded ? 1 : 0)
                build = { "w|\(queued ? "q|" : "")\(handoffExpanded ? "h|" : "")\(attachments)|\(content.utf8.count)|\(content.hashValue)" }
            case .assistantBlock(let mid, let bid):
                guard let b = msg(mid)?.blocks.first(where: { $0.id == bid }) else { return nil }
                let expanded: Bool
                switch b.kind {
                case .text: expanded = false
                case .thinking: expanded = b.isThinkingExpanded
                default: return nil
                }
                let content = b.content, kind = b.kind == .text ? "t" : "k"
                signature = content.utf8.count &* 2 &+ (expanded ? 1 : 0)
                build = { "b|\(kind)|\(expanded ? 1 : 0)|\(content.utf8.count)|\(content.hashValue)" }
            default:
                return nil
            }
            if let cached = stableHeightKeyCache[item], cached.signature == signature { return cached.key }
            let key = build()
            stableHeightKeyCache[item] = (signature, key)
            return key
        }

        static func estimateItemHeight(_ item: MessageListItem, messages: [ChatMessage], width: CGFloat) -> CGFloat {
            let scale = FontSettings.shared.scaledMessage(16)
            let lineHeight = scale * 1.4

            switch item {
            case .wholeMessage(let msgId):
                guard let msg = messages.first(where: { $0.id == msgId }) else { return 44 }
                switch msg.role {
                case .compactDivider: return 44
                case .systemInfo: return 36
                case .user:
                    var throwaway: [String: CGFloat] = [:]
                    if let h = Self.measureUserBubbleHeight(for: msg, cvWidth: width, cache: &throwaway) {
                        return h
                    }
                    let attachCount = msg.attachments.isEmpty
                        ? msg.inputAttachments.count : msg.attachments.count
                    let imgH = UserAttachmentTileMetrics.blockHeight(
                        count: attachCount,
                        availableWidth: width - 32 /*cell*/ - 60 /*Spacer*/
                    )
                    return imgH + 44
                case .assistant: return 200
                }
            case .assistantHeader:
                return AssistantHeaderMetrics.formulaHeight()
            case .assistantBlock(let msgId, let blockId):
                guard let msg = messages.first(where: { $0.id == msgId }),
                      let block = msg.blocks.first(where: { $0.id == blockId }) else { return 44 }
                switch block.kind {
                case .text:
                    if let attrStr = block.cachedAttributedString {
                        let textWidth = max(width - 32, 100)
                        let textH = SelectableMarkdownView.ctFramesetterHeight(for: attrStr, width: textWidth)
                        return textH + 12
                    }
                    return Self.estimateTextBlockHeight(block.content, width: width, scale: scale, lineHeight: lineHeight)
                case .thinking:
                    let headerH: CGFloat = 40
                    guard block.isThinkingExpanded, !block.content.isEmpty else {
                        return headerH
                    }
                    let innerWidth = max(width - 24, 100)
                    let innerLineHeight: CGFloat = 13 * 1.4 + 3
                    let lines = block.content.split(separator: "\n", omittingEmptySubsequences: false)
                    var textH: CGFloat = 0
                    let cpl = max(1, innerWidth / 7)
                    for line in lines {
                        let wrapped = max(1, ceil(CGFloat(line.count) / cpl))
                        textH += wrapped * innerLineHeight
                    }
                    let contentH = min(textH + 10, 300)
                    let total = headerH + contentH
                    return total
                case .readImageTool: return 36
                case .delegateTool:
                    return HelperBlockInfo.isControlOnly(block) ? 36 : 58
                case .userAskTool:
                    return block.content.isEmpty ? 260 : 64
                case .info:
                    let lineCount = max(1, block.content.components(separatedBy: "\n").count)
                    return CGFloat(20 + lineCount * 16)
                default: return 36
                }
            case .assistantFooter:
                return 4
            case .toolGroup:
                return ToolGroupRowView.rowHeight
            }
        }

        static func estimateTextBlockHeight(_ content: String, width: CGFloat, scale: CGFloat, lineHeight: CGFloat) -> CGFloat {
            guard !content.isEmpty else { return 0 }
            let base = FontSettings.shared.scaledMessage(16.5)
            let textWidth = max(width - 32, 100)
            let metrics = Self.estimateLineMetrics(base)
            let estimate = MarkdownHeightEstimate(
                textWidth: textWidth, baseFontSize: base,
                latinLineHeight: metrics.latin, wideLineHeight: metrics.wide,
                imageHeight: { Self.estimateMarkdownImageHeight(line: $0, containerWidth: textWidth) })
            return estimate.height(of: content)
        }

        /// Line heights at the renderer's base size: the system font, and the CJK fallback (PingFang) that sets
        /// the height of any line with wide glyphs.
        private static var lineMetricsCache: [CGFloat: (latin: CGFloat, wide: CGFloat)] = [:]
        static func estimateLineMetrics(_ size: CGFloat) -> (latin: CGFloat, wide: CGFloat) {
            if let cached = lineMetricsCache[size] { return cached }
            let latin = UIFont.systemFont(ofSize: size).lineHeight
            let wide = max(latin, UIFont(name: "PingFangSC-Regular", size: size)?.lineHeight ?? size * 1.4)
            let metrics = (latin: latin, wide: wide)
            lineMetricsCache[size] = metrics
            return metrics
        }

        /// Estimate height for a Markdown image line by checking the image cache.
        private static func estimateMarkdownImageHeight(line: String, containerWidth: CGFloat) -> CGFloat {
            let maxImageWidth: CGFloat = 400
            guard let openParen = line.range(of: "]("),
                  let closeParen = line.range(of: ")", range: openParen.upperBound..<line.endIndex) else {
                return 200
            }
            let src = String(line[openParen.upperBound..<closeParen.lowerBound])
            if let cached = NativeMediaImageCache.shared.image(for: src) {
                let imgWidth = min(min(containerWidth, cached.size.width), maxImageWidth)
                let aspect = cached.size.height / max(cached.size.width, 1)
                let maxH = UIScreen.main.bounds.height / 2
                return min(imgWidth * aspect, maxH) + 6
            }
            return 200
        }
}
