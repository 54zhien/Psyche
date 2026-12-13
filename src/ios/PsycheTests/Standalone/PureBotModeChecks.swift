//
//  PureBotModeChecks.swift
//  PsycheTests - standalone Pure Bot Mode structural invariants check
//
//  Runs with:
//    xcrun swiftc src/ios/PsycheTests/Standalone/PureBotModeChecks.swift \
//      -o "$RUNNER_TEMP/psyche-pure-bot-mode-checks"
//

import Foundation

@main
enum PureBotModeChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func readRepoFile(_ relativePath: String) -> String {
        let fm = FileManager.default
        let cwd = fm.currentDirectoryPath
        let url = URL(fileURLWithPath: cwd).appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            expect(false, "Could not read \(relativePath) from \(cwd)")
            return ""
        }
        return text
    }

    static func main() {
        let sessionList = readRepoFile("src/ios/Views/ContentView/ContentView+SessionList.swift")
        let fab = readRepoFile("src/ios/Views/ContentView/ContentView+FAB.swift")
        let appearance = readRepoFile("src/ios/Views/Settings/AppearanceSettingsView.swift")
        let contentView = readRepoFile("src/ios/Views/ContentView/ContentView.swift")
        let persistence = readRepoFile("src/ios/Agent/Chat/AIChatViewModel+Persistence.swift")
        let chatStoreBots = readRepoFile("src/ios/Agent/Chat/ChatStore+Bots.swift")
        let botStore = readRepoFile("src/ios/Agent/Bots/BotStore.swift")
        let trailingMenu = readRepoFile("src/ios/Views/Chat/AIChatView/AIChatView+TrailingMenu.swift")

        expect(!sessionList.contains("Legacy Chats"), "ContentView+SessionList has no Legacy Chats section")
        expect(!sessionList.contains("legacyChatsToggleRow"), "ContentView+SessionList has no legacyChatsToggleRow")
        expect(!sessionList.contains("novaPinnedSections"), "ContentView+SessionList has no orphan novaPinnedSections")

        expect(!fab.contains("New Chat with Group"), "ContentView+FAB has no New Chat with Group dialog")
        expect(fab.contains("\"New Bot\""), "ContentView+FAB primary FAB is New Bot")

        expect(!appearance.contains("Launch Session"), "AppearanceSettingsView has no Launch Session picker")
        expect(!appearance.contains("Auto-Grouping"), "AppearanceSettingsView has no legacy folder Auto-Grouping")

        expect(!contentView.contains("showLegacyChats"), "ContentView has no showLegacyChats state")
        expect(!contentView.contains("@AppStorage(\"launchScreen\")"), "ContentView has no launchScreen storage")
        expect(contentView.contains("openMainBotLaunchSession()"), "ContentView cold launch opens Main Bot")

        expect(persistence.contains("botId: resolvedBotId"), "ensureSessionReturningId always binds a botId")
        expect(chatStoreBots.contains("func adoptOrphanSessionsIntoMainBot"), "ChatStore+Bots defines adoptOrphanSessionsIntoMainBot")
        expect(botStore.contains("adoptOrphanSessionsIntoMainBot"), "BotStore adopts orphan sessions on bootstrap")
        expect(trailingMenu.contains("isBotSession: true"), "AIChatView trailing menu always runs in Bot mode")

        if failures > 0 {
            print("\(failures) PureBotMode check(s) failed.")
            exit(1)
        }
        print("PureBotMode checks passed.")
    }
}
