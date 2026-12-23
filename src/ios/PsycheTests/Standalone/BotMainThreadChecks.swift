//
//  BotMainThreadChecks.swift
//  PsycheTests - standalone WP-6B BotMainThread checks
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotMainThread.swift \
//      src/ios/PsycheTests/Standalone/BotMainThreadChecks.swift \
//      -o /tmp/psyche-bot-main-thread-checks
//
//  Foundation only on purpose: BotMainThread.swift must stay typecheckable
//  on its own without UIKit, SwiftUI, XCTest, or Psyche runtime types.
//

import Foundation

@main
enum BotMainThreadChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        checkDefaultBotHelpers()

        if failures > 0 {
            print("\(failures) BotMainThread check(s) failed.")
            exit(1)
        }
        print("BotMainThread checks passed.")
    }

    // MARK: - Fixtures

    private static func checkDefaultBotHelpers() {
        let mainIntro = BotMainThread.defaultBotIntroText(name: "Psyche", isMain: true)
        expect(mainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."), "main intro names Main Bot")
        expect(mainIntro.contains("chat with me continuously in this thread"), "main intro mentions continuous thread")

        let regularIntro = BotMainThread.defaultBotIntroText(name: "Kiwi", isMain: false)
        expect(regularIntro == "Hi! I'm Kiwi, your personal Bot in Psyche. Everything we do here stays in my own workspace and memory.", "regular bot intro matches exact copy")

        let blankMainIntro = BotMainThread.defaultBotIntroText(name: "  \n ", isMain: true)
        expect(blankMainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."), "blank main name falls back to Psyche")

        let refusal = BotMainThread.defaultBotRefusal(name: "Psyche")
        expect(refusal == "Psyche is the permanent Main Bot and cannot be deleted.", "defaultBotRefusal matches expected wording")
    }

}
