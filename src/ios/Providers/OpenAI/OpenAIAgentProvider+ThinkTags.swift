import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - <think> Tag Extraction

    /// [T-ios-think-prefix-live-stream] Streaming parser for models that embed
    /// reasoning as a `<think>…</think>` PREFIX of the `content` field
    /// (MiniMax M-series, Qwen, some DeepSeek proxies) instead of using the
    /// `reasoning_content` field. Rules:
    ///
    ///  - Only a `<think>` at the very START of the turn's content (leading
    ///    whitespace tolerated and dropped) enters thinking mode. A `<think>`
    ///    appearing mid-text stays in the visible body verbatim — the old
    ///    extractor stripped it anywhere, which could eat legitimate body
    ///    text that merely quotes the tag.
    ///  - Thinking text is returned incrementally so the caller can yield
    ///    live `.thinkingDelta`s (the old extractor withheld ALL reasoning
    ///    until end-of-turn, so think-prefix models never showed a live
    ///    thinking bubble).
    ///  - After `</think>` the remainder is the reply body with whitespace
    ///    trimmed at both ends: leading (MiniMax always emits "\n\n" after
    ///    the closing tag — the source of every stored MiniMax message
    ///    starting with "\n") and trailing (a think-only turn's body
    ///    collapses to nothing instead of persisting as a whitespace-only
    ///    text block — the "blank gap between tool cards" bug). Interior
    ///    whitespace is untouched; a trailing-whitespace run is withheld
    ///    until the next non-whitespace chunk proves it interior.
    ///  - Turns that do NOT start with `<think>` pass through verbatim —
    ///    no trimming, matching the previous behavior for plain models.
    struct ThinkPrefixStreamParser {
        private enum Mode { case undecided, thinking, body }
        private var mode: Mode = .undecided
        private var buf = ""
        /// True when this turn opened with a think prefix — enables body trim.
        private var hadThinkPrefix = false
        /// Leading-body trim armed from `</think>` until the first
        /// non-whitespace body character.
        private var trimLeadingBody = false

        private static let openTag = "<think>"
        private static let closeTag = "</think>"

        /// Feed one streamed content chunk. Returns text to emit now.
        mutating func consume(_ chunk: String) -> (thinking: String, visible: String) {
            buf += chunk
            var thinking = ""
            var visible = ""

            loop: while !buf.isEmpty {
                switch mode {
                case .undecided:
                    // Decide against the buffer with leading whitespace skipped.
                    let t = buf.drop(while: { $0.isWhitespace })
                    if t.isEmpty { break loop }          // whitespace so far — wait
                    if t.count < Self.openTag.count {
                        if Self.openTag.hasPrefix(String(t)) { break loop }  // may still become <think>
                    } else if t.hasPrefix(Self.openTag) {
                        // Think turn: drop the pre-tag whitespace + the tag itself.
                        hadThinkPrefix = true
                        trimLeadingBody = true
                        mode = .thinking
                        buf = String(t.dropFirst(Self.openTag.count))
                        continue loop
                    }
                    // Plain turn: everything buffered (incl. leading
                    // whitespace) is body, verbatim from here on.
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
                    // No close tag yet — emit all but the last 8 chars, which
                    // could be a partial "</think>" spanning chunks.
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
                    // Withhold any trailing-whitespace run: emitted next chunk
                    // if interior, dropped at end-of-turn if truly trailing.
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
        /// Idempotent — a second call returns empty strings.
        mutating func finishTurn() -> (thinking: String, visible: String) {
            defer { buf = "" }
            switch mode {
            case .undecided:
                // Never resolved (short turn, possibly a partial "<thin"):
                // it's plain body text, verbatim.
                mode = .body
                return ("", buf)
            case .thinking:
                // Unclosed think — remainder is reasoning, not body.
                return (buf, "")
            case .body:
                // hadThinkPrefix: buf holds a withheld trailing-whitespace
                // run → drop it (trailing trim). Plain turns never hold.
                return ("", hadThinkPrefix ? "" : buf)
            }
        }

        /// Resolve a still-undecided buffer when a tool_call delta arrives —
        /// content preceding a tool call can no longer become a think prefix
        /// mid-way, and the ViewModel's pre-tool flush must see it now, not
        /// at finish_reason (seconds later, after tool args stream in).
        /// Thinking/body modes need no action here: `consume` already emitted
        /// everything except cross-chunk tag tails / withheld whitespace,
        /// both of which must stay buffered until `finishTurn`.
        mutating func resolveAtToolBoundary() -> (thinking: String, visible: String) {
            guard mode == .undecided, !buf.isEmpty else { return ("", "") }
            mode = .body
            defer { buf = "" }
            return ("", buf)
        }
    }
}
