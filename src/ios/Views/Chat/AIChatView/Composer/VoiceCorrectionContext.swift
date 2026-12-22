//
//  VoiceCorrectionContext.swift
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

/// [voice-correction §6] Build the conversation context for a correction: the last user message and the
/// agent reply that followed it.
func voiceCorrectionContext(from messages: [ChatMessage], viewport: ViewportSnapshot? = nil) -> ConversationContext {
    let source = messages
        .filter { $0.role == .user || $0.role == .assistant }
        .map { msg -> CorrectionSourceMessage in
            var text = msg.content
            if msg.role == .assistant, !msg.blocks.isEmpty {
                let blockText = msg.blocks
                    .filter { $0.kind == .text }
                    .map(\.content)
                    .joined(separator: "\n")
                if !blockText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = blockText
                }
            }
            return CorrectionSourceMessage(role: msg.role == .user ? .user : .assistant,
                                           text: TypedVocabularyBuilder.stripAttachmentMarkup(text))
        }
    var context = CorrectionContextBuilder.build(messages: source)

    let latest = messages.last { msg in
        msg.role == .assistant && msg.blocks.contains {
            $0.kind == .text && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
    let latestReply = latest.map { msg in
        LatestReplySource(messageId: msg.id.uuidString,
                          blocks: msg.blocks.filter { $0.kind == .text }
                              .map { .init(id: $0.id.uuidString, text: $0.content) })
    }
    let onScreen = ViewportContextBuilder.build(snapshot: viewport, latestReply: latestReply)
    context.viewportLines = onScreen.lines
    context.latestReply = onScreen.latestReply
    context.mining.viewport = onScreen.report
    return context
}
