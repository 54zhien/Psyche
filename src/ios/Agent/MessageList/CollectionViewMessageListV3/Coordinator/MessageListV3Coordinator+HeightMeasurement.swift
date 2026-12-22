//
//  MessageListV3Coordinator+HeightMeasurement.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Accurate Height Measurement

        /// Measure the rendered height of an NSAttributedString using TextKit's full layout engine
        /// (NSLayoutManager + NSTextContainer).
        static func measureAttributedStringHeight(_ attrStr: NSAttributedString, width: CGFloat) -> CGFloat {
            guard attrStr.length <= 8000 else {
                let storage = NSTextStorage(attributedString: attrStr)
                let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                let lm = NSLayoutManager()
                lm.addTextContainer(container)
                storage.addLayoutManager(lm)
                lm.ensureLayout(for: container)
                return ceil(lm.usedRect(for: container).height) + 8
            }
            measureTextView.attributedText = attrStr
            let size = measureTextView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude))
            return ceil(size.height)
        }

        /// Shared offscreen measurement text view (main-thread only).
        private static let measureTextView = SelectableMarkdownTextView()

        /// Accurate height for a USER message cell, measured with the same font / wrap width / paddings as
        /// `ChatMessageRow.userRow` renders.
        static func measureUserBubbleHeight(for message: ChatMessage, cvWidth: CGFloat,
                                            cache: inout [String: CGFloat]) -> CGFloat? {
            if message.agentCallback != nil { return AgentCallbackCellView.rowHeight }
            if message.botHandoffEnvelope != nil {
                return BotHandoffCardMetrics.rowHeight(expanded: message.isBotHandoffExpanded)
            }
            let text = SystemReminderStripper.userBubbleText(message.content)

            let attachCount = message.attachments.isEmpty
                ? message.inputAttachments.count : message.attachments.count

            let fontSize = FontSettings.shared.scaledMessage(16.5)
            let withdrawButtonWidth: CGFloat = message.isQueued ? (22 /*icon*/ + 6 /*HStack spacing*/) : 0
            let bubblePadding = 2 * UserMessageBubbleMetrics.horizontalPadding
            let usableTextWidth = max(cvWidth - 32 /*cell*/ - 60 /*Spacer*/ - bubblePadding - withdrawButtonWidth, 80)

            let attachH = UserAttachmentTileMetrics.blockHeight(
                count: attachCount,
                availableWidth: cvWidth - 32 /*cell*/ - 60 /*Spacer*/
            )

            guard !text.isEmpty else {
                return attachCount > 0 ? attachH : nil
            }

            let key = "\(text.count)|\(Int(usableTextWidth))|\(Int(fontSize))|\(attachCount)|\(text.hashValue)"
            if let cached = cache[key] {
                return cached
            }

            let font = UIFont.systemFont(ofSize: fontSize)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let bounds = attr.boundingRect(
                with: CGSize(width: usableTextWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            let textH = ceil(bounds.height)
            let rowChrome: CGFloat = 7
            let total = textH + 2 * UserMessageBubbleMetrics.verticalPadding + rowChrome + attachH + 1
            cache[key] = total
            #if DEBUG
            AppLogger(category: "BottomGapDiag").info(
                "[BottomGapDiag][user-bubble-estimate] chars=\(text.count) "
                + "textH=\(String(format: "%.1f", textH)) attachH=\(String(format: "%.1f", attachH)) "
                + "total=\(String(format: "%.1f", total)) "
                + "w=\(String(format: "%.0f", usableTextWidth))")
            #endif
            return total
        }
}
