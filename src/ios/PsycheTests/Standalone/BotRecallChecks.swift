//
//  BotRecallChecks.swift
//  Standalone checks for BotRecallTool.swift and the shared summary note.
//
//  xcrun swiftc src/ios/Agent/Bots/BotSummaryCache.swift \
//    src/ios/Agent/Bots/BotRecallTool.swift \
//    src/ios/PsycheTests/Standalone/BotRecallChecks.swift \
//    -o /tmp/psyche-bot-recall-checks
//

import Foundation

@main
enum BotRecallChecks {
    nonisolated(unsafe) static var failures = 0

    static let upstreamSummaryNoteStart =
        "[The earlier part of this conversation was summarized to make room in the model's context window. Work from this summary: an earlier tool result it covers is not put back whole. For one detail from one, call recall_earlier_results with a search for that detail.]"

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func sampleMessages() -> [BotRecallMessage] {
        [
            .user("Please look things up."),
            .assistant(toolCalls: [
                BotRecallToolCall(
                    id: "call_1",
                    name: "web_search",
                    arguments: "{\"q\":\"swift concurrency\"}"
                ),
                BotRecallToolCall(
                    id: "call_2",
                    name: "read_file",
                    arguments: "{\"path\":\"notes.txt\"}"
                )
            ]),
            .tool(callId: "call_1", name: "web_search", content: "Swift concurrency uses structured tasks. Zebra."),
            .tool(callId: "call_2", content: "File notes: alpha beta gamma."),
            .assistant(toolCalls: [
                BotRecallToolCall(id: "call_recall", name: BotRecallTool.name)
            ]),
            .tool(
                callId: "call_recall",
                name: BotRecallTool.name,
                content: "Result of web_search (call_id \"call_1\"): ..."
            )
        ]
    }

    static func main() {
        checkSummaryNote()
        checkMetadata()
        checkLookup()
        checkSearch()
        checkLimits()
        checkSearchHelper()
        checkHandler()

        if failures > 0 {
            print("\(failures) BotRecallChecks failure(s).")
            exit(1)
        }
        print("BotRecallChecks passed.")
    }

    static func checkSummaryNote() {
        expect(
            BotContextSummary.summaryNoteStart == upstreamSummaryNoteStart,
            "summaryNoteStart matches the exact upstream sentence"
        )
        expect(
            BotContextSummary.summaryNoteStart.contains("recall_earlier_results"),
            "summaryNoteStart points at the recall tool"
        )
        let note = BotContextSummary.summaryNote("  earlier body  ")
        expect(BotContextSummary.isSummaryNote(note), "summaryNote roundtrips through isSummaryNote")
        expect(
            note.hasPrefix(upstreamSummaryNoteStart + "\n\n"),
            "summary note begins with the exact upstream sentence"
        )
        expect(note.hasSuffix("earlier body"), "summaryNote trims the body")
        expect(
            BotContextSummary.isSummaryNote(BotContextSummary.summaryNoteStart + "\nbody"),
            "bare summary marker is recognized"
        )
        expect(!BotContextSummary.isSummaryNote("plain text"), "plain text is not a summary note")
        expect(!BotContextSummary.isSummaryNote(nil), "nil is not a summary note")
    }

    static func checkMetadata() {
        let definition = BotRecallTool.definition
        expect(definition.name == "recall_earlier_results", "tool name is recall_earlier_results")
        expect(definition.parameters.map(\.name) == ["call_id", "words"], "tool parameters are call_id and words")
        expect(definition.requiredParameterNames.isEmpty, "tool parameters are optional")
        expect(
            definition.description.contains("call_id")
                && definition.description.lowercased().contains("earlier tool results"),
            "tool description mentions call_id and earlier tool results"
        )
        expect((definition.parameterSchema["type"] as? String) == "object", "tool schema is an object")
        let properties = definition.parameterSchema["properties"] as? [String: Any]
        expect(properties?["call_id"] != nil && properties?["words"] != nil, "tool schema lists both parameters")
    }

    static func checkLookup() {
        let messages = sampleMessages()
        let exact = BotRecallTool.recall(messages: messages, callId: "call_1")
        expect(
            exact == "Result of web_search (call_id \"call_1\"):\nSwift concurrency uses structured tasks. Zebra.",
            "call_id lookup returns the whole earlier result"
        )
        let fallback = BotRecallTool.recall(messages: messages, callId: "call_2")
        expect(
            fallback == "Result of read_file (call_id \"call_2\"):\nFile notes: alpha beta gamma.",
            "tool name falls back to the assistant's tool call record"
        )
        let bare = [BotRecallMessage.tool(callId: "solo", name: nil, content: "bare result")]
        expect(
            BotRecallTool.recall(messages: bare, callId: "solo")
                == "Result of a tool (call_id \"solo\"):\nbare result",
            "missing tool name formats as a tool"
        )
        expect(
            BotRecallTool.recall(messages: messages, callId: "missing")
                == "No earlier result in this conversation has call_id \"missing\".",
            "missing call_id message"
        )
        expect(
            BotRecallTool.recall(messages: messages, callId: "   ") == BotRecallTool.emptyQueryMessage,
            "blank call_id asks for a query"
        )
        expect(
            BotRecallTool.recall(messages: messages, callId: "call_recall")
                == "No earlier result in this conversation has call_id \"call_recall\".",
            "recall's own result is excluded from call_id lookup"
        )
    }

    static func checkSearch() {
        let messages = sampleMessages()
        let byWord = BotRecallTool.recall(messages: messages, words: "zebra")
        expect(
            byWord.hasPrefix("Result of web_search (call_id \"call_1\"):"),
            "words match a result's text"
        )
        expect(byWord.contains("Zebra."), "word match returns the full result")
        let byArgs = BotRecallTool.recall(messages: messages, words: "notes.txt")
        expect(
            byArgs.hasPrefix("Result of read_file (call_id \"call_2\"):"),
            "words match the tool arguments"
        )
        let mixedCase = BotRecallTool.recall(messages: messages, words: "SWIFT Concurrency")
        expect(
            mixedCase.hasPrefix("Result of web_search (call_id \"call_1\"):"),
            "multi-token search is case-insensitive"
        )
        let allTokens = BotRecallTool.recall(messages: messages, words: "swift zebra")
        expect(allTokens.hasPrefix("Result of web_search"), "all tokens in one result match")
        let splitTokens = BotRecallTool.recall(messages: messages, words: "swift alpha")
        expect(
            splitTokens == "No earlier result in this conversation contains all of: swift alpha.",
            "tokens split across different results do not match"
        )
        expect(
            BotRecallTool.recall(messages: messages, words: "   ") == BotRecallTool.emptyQueryMessage,
            "blank words asks for a query"
        )
        let recallSelf = BotRecallTool.recall(messages: messages, words: "call_id")
        expect(
            recallSelf == "No earlier result in this conversation contains all of: call_id.",
            "recall's own result is excluded from word search"
        )

        let many = (1...5).map { index in
            BotRecallMessage.tool(callId: "c\(index)", name: "search", content: "alpha item \(index)")
        }
        let limited = BotRecallTool.recall(messages: many, words: "alpha")
        expect(limited.contains("call_id \"c5\""), "newest match is included")
        expect(limited.contains("call_id \"c4\""), "second newest match is included")
        expect(limited.contains("call_id \"c3\""), "third newest match is included")
        expect(!limited.contains("call_id \"c2\""), "fourth newest match is omitted")
        expect(!limited.contains("call_id \"c1\""), "oldest match is omitted")
        if let range5 = limited.range(of: "call_id \"c5\""),
           let range4 = limited.range(of: "call_id \"c4\""),
           let range3 = limited.range(of: "call_id \"c3\"") {
            expect(
                range5.lowerBound < range4.lowerBound && range4.lowerBound < range3.lowerBound,
                "matches are ordered newest first"
            )
        } else {
            expect(false, "expected newest-first match blocks are missing")
        }
    }

    static func checkLimits() {
        let longResult = String(repeating: "a", count: 25_000)
        let messages = [BotRecallMessage.tool(callId: "long", name: "reader", content: longResult)]
        let byId = BotRecallTool.recall(messages: messages, callId: "long")
        let formatted = "Result of reader (call_id \"long\"):\n" + longResult
        let expected = String(formatted.prefix(20_000)) + BotRecallTool.cutSuffix
        expect(byId == expected, "call_id result is cut at 20,000 characters")
        expect(
            byId.hasSuffix("[Cut here: what was recalled ran past 20,000 characters.]"),
            "recall cut suffix is present"
        )
        expect(
            byId.utf16.count == 20_000 + BotRecallTool.cutSuffix.utf16.count,
            "cut output length is exactly 20,000 plus the suffix"
        )
        expect(
            !byId.contains(String(repeating: "a", count: 20_001)),
            "no text beyond the limit is returned"
        )

        let heading = "Result of reader (call_id \"exact\"):\n"
        let exactText = String(repeating: "b", count: 20_000 - heading.utf16.count)
        let exactMessages = [BotRecallMessage.tool(callId: "exact", name: "reader", content: exactText)]
        let exactOutput = BotRecallTool.recall(messages: exactMessages, callId: "exact")
        expect(exactOutput == heading + exactText, "exactly 20,000 characters are not cut")
        expect(!exactOutput.contains("[Cut here"), "no cut marker at exactly 20,000 characters")

        let big = (1...2).map { index in
            BotRecallMessage.tool(
                callId: "big\(index)",
                name: "search",
                content: "needle " + String(repeating: "x", count: 15_000)
            )
        }
        let searchCut = BotRecallTool.recall(messages: big, words: "needle")
        expect(searchCut.hasSuffix(BotRecallTool.cutSuffix), "joined word-search output is cut")
    }

    static func checkSearchHelper() {
        let records = BotRecallTool.records(from: sampleMessages())
        expect(records.count == 2, "records exclude recall's own result")
        expect(records.map(\.callId) == ["call_1", "call_2"], "records preserve message order")

        let matches = BotRecallTool.matches(records: records, words: "zebra", limit: 3)
        expect(matches.count == 1, "matches count")
        expect(matches.first?.callId == "call_1", "match call id")
        expect((matches.first?.score ?? 0) > 0, "match score is positive")
        expect(matches.first?.snippet.contains("Zebra") == true, "snippet contains the hit")

        let capped = BotRecallTool.matches(records: records, words: "swift", limit: 1)
        expect(capped.count == 1, "match limit is respected")
        expect(BotRecallTool.matches(records: records, words: "   ").isEmpty, "empty query has no matches")
        expect(BotRecallTool.matches(records: records, words: "zebra", limit: 0).isEmpty, "zero limit has no matches")

        let ranked = BotRecallTool.matches(
            records: [
                BotRecallRecord(
                    callId: "low",
                    toolName: "t",
                    arguments: "",
                    text: "needle once",
                    messageIndex: 0
                ),
                BotRecallRecord(
                    callId: "high",
                    toolName: "t",
                    arguments: "",
                    text: "needle needle needle",
                    messageIndex: 1
                )
            ],
            words: "needle",
            limit: 3
        )
        expect(ranked.map(\.callId) == ["high", "low"], "more occurrences rank first")
    }

    static func checkHandler() {
        let messages = sampleMessages()
        let handler = BotRecallToolHandler(messages: messages)
        expect(
            handler.handle(callId: "call_1") == BotRecallTool.recall(messages: messages, callId: "call_1"),
            "handler call_id lookup"
        )
        expect(
            handler.handle(words: "zebra") == BotRecallTool.recall(messages: messages, words: "zebra"),
            "handler words lookup"
        )
        expect(handler.handle() == BotRecallTool.emptyQueryMessage, "handler empty query")
        expect(
            handler.handle(arguments: ["call_id": "call_2"])
                == BotRecallTool.recall(messages: messages, callId: "call_2"),
            "handler dictionary arguments"
        )
        expect(
            handler.handle(argumentsJSON: "{\"words\":\"notes.txt\"}")
                == BotRecallTool.recall(messages: messages, words: "notes.txt"),
            "handler JSON arguments"
        )
        expect(
            handler.handle(argumentsJSON: "not json") == BotRecallTool.emptyQueryMessage,
            "handler invalid JSON asks for a query"
        )
        expect(
            handler.handle(arguments: ["call_id": "call_1", "words": "zebra"])
                == BotRecallTool.recall(messages: messages, callId: "call_1"),
            "call_id takes precedence over words"
        )
        expect(
            BotRecallTool.recall(
                messages: messages,
                argumentsJSON: "{\"call_id\":\"  \",\"words\":\"zebra\"}"
            ).hasPrefix("Result of web_search"),
            "blank call_id falls back to words"
        )
    }
}
