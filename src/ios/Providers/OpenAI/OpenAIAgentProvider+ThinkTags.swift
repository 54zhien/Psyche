import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - <think> Tag Extraction

    /// Streaming parser for models that embed reasoning as a `<think>…</think>` PREFIX of the `content`
    /// field (MiniMax M-series, Qwen, some DeepSeek proxies) instead of using the `reasoning_content`
    /// field.
    struct ThinkPrefixStreamParser {
        private enum Mode { case undecided, thinking, body }
        private var mode: Mode = .undecided
        private var buf = ""
        /// True when this turn opened with a think prefix - enables body trim.
        private var hadThinkPrefix = false
        /// Leading-body trim armed from `</think>` until the first non-whitespace body character.
        private var trimLeadingBody = false

        private static let openTag = "<think>"
        private static let closeTag = "</think>"

        /// Feed one streamed content chunk.
        mutating func consume(_ chunk: String) -> (thinking: String, visible: String) {
            buf += chunk
            var thinking = ""
            var visible = ""

            loop: while !buf.isEmpty {
                switch mode {
                case .undecided:
                    let t = buf.drop(while: { $0.isWhitespace })
                    if t.isEmpty { break loop }
                    if t.count < Self.openTag.count {
                        if Self.openTag.hasPrefix(String(t)) { break loop }
                    } else if t.hasPrefix(Self.openTag) {
                        hadThinkPrefix = true
                        trimLeadingBody = true
                        mode = .thinking
                        buf = String(t.dropFirst(Self.openTag.count))
                        continue loop
                    }
                    mode = .body
                    visible += buf
                    buf = ""

                case .thinking:
                    if let close = buf.range(of: Self.closeTag) {
                        thinking += String(buf[..<close.lowerBound])
                        buf = String(buf[close.upperBound...])
                        mode = .body
                        continue loop
                    }
                    if buf.count > 8 {
                        thinking += String(buf.dropLast(8))
                        buf = String(buf.suffix(8))
                    }
                    break loop

                case .body:
                    if !hadThinkPrefix {
                        visible += buf
                        buf = ""
                        break loop
                    }
                    if trimLeadingBody {
                        buf = String(buf.drop(while: { $0.isWhitespace }))
                        if buf.isEmpty { break loop }
                        trimLeadingBody = false
                    }
                    if let lastNonWS = buf.lastIndex(where: { !$0.isWhitespace }) {
                        let emitEnd = buf.index(after: lastNonWS)
                        visible += String(buf[..<emitEnd])
                        buf = String(buf[emitEnd...])
                    }
                    break loop
                }
            }
            return (thinking, visible)
        }

        /// Flush at a hard end-of-content boundary ([DONE] / finish_reason).
        mutating func finishTurn() -> (thinking: String, visible: String) {
            defer { buf = "" }
            switch mode {
            case .undecided:
                mode = .body
                return ("", buf)
            case .thinking:
                return (buf, "")
            case .body:
                return ("", hadThinkPrefix ? "" : buf)
            }
        }

        /// Resolve a still-undecided buffer when a tool_call delta arrives - content preceding a tool call can
        /// no longer become a think prefix mid-way, and the ViewModel's pre-tool flush must see it now.
        mutating func resolveAtToolBoundary() -> (thinking: String, visible: String) {
            guard mode == .undecided, !buf.isEmpty else { return ("", "") }
            mode = .body
            defer { buf = "" }
            return ("", buf)
        }
    }
}
