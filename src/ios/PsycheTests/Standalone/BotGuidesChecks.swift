//
//  BotGuidesChecks.swift
//  PsycheTests - standalone checks for the Bot read_guide tool
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotGuides.swift \
//      src/ios/PsycheTests/Standalone/BotGuidesChecks.swift \
//      -o /tmp/psyche-bot-guides-checks
//
//  Foundation only on purpose, like the other Bot standalone checks.
//

import Foundation

@main
enum BotGuidesChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        expect(BotGuides.toolName == "read_guide", "tool name")
        expect(BotGuides.topics == ["computer", "artifacts", "documents", "html"], "guide topics")

        for topic in BotGuides.topics {
            let result = BotGuides.readGuide(topic: topic)
            expect(!result.isError, "known topic \(topic) is not an error")
            expect(result.text.count > 200, "known topic \(topic) has guide text")
            expect(result.text.contains("read_guide") == false, "guide \(topic) does not tell the model to re-read itself")
            expect(BotGuides.description.contains("- \(topic):"), "description lists \(topic)")
        }

        let unknown = BotGuides.readGuide(topic: "missing")
        expect(unknown.isError, "unknown topic is an error")
        expect(unknown.text.contains("There is no guide called \"missing\"."), "unknown topic names the topic")
        expect(unknown.text.contains("computer, artifacts, documents, html"), "unknown topic lists valid topics")

        let withComputer = BotGuides.readGuide(topic: "artifacts", computer: true)
        let withoutComputer = BotGuides.readGuide(topic: "artifacts", computer: false)
        expect(!withComputer.isError && !withoutComputer.isError, "artifacts guide available in both modes")
        expect(withComputer.text != withoutComputer.text, "artifacts guide adapts to computer mode")
        expect(withComputer.text.contains("on your computer"), "computer mode describes building on the computer")
        expect(withoutComputer.text.contains("in your workspace"), "non-computer mode describes building in the workspace")

        if failures > 0 {
            print("\(failures) Bot guides check(s) failed.")
            exit(1)
        }
        print("Bot guides checks passed.")
    }
}
