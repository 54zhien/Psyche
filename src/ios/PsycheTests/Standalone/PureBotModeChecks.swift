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

    static func fileExists(_ relativePath: String) -> Bool {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(relativePath)
        return fm.fileExists(atPath: url.path)
    }

    static func main() {
        let sessionList = readRepoFile("src/ios/Views/ContentView/ContentView+SessionList.swift")
        let appearance = readRepoFile("src/ios/Views/Settings/AppearanceSettingsView.swift")
        let contentView = readRepoFile("src/ios/Views/ContentView/ContentView.swift")
        let layout = readRepoFile("src/ios/Views/ContentView/ContentView+Layout.swift")
        let homeBotList = readRepoFile("src/ios/Views/ContentView/HomeBotListView.swift")
        let persistence = ["AIChatViewModel+Persistence.swift", "AIChatViewModel+Persistence+LoadSession.swift", "AIChatViewModel+Persistence+HistoryRecovery.swift", "AIChatViewModel+Persistence+SessionSetup.swift", "AIChatViewModel+Persistence+MessageEncoding.swift", "AIChatViewModel+Persistence+PersonaReminder.swift", "AIChatViewModel+Persistence+EffectiveHistory.swift", "AIChatViewModel+Persistence+ImageParts.swift"].map { readRepoFile("src/ios/Agent/Chat/" + $0) }.joined(separator: "\n")
        let chatStoreBots = readRepoFile("src/ios/Agent/Chat/ChatStore+Bots.swift")
        let botStore = readRepoFile("src/ios/Agent/Bots/BotStore.swift")
        let trailingMenu = readRepoFile("src/ios/Views/Chat/AIChatView/AIChatView+TrailingMenu.swift")
        let navBarModifiers = readRepoFile("src/ios/Views/Chat/AIChatView/Toolbar/NavBarModifiers.swift")
        let settingsNova = readRepoFile("src/ios/Views/DesignSystem/PsycheSettingsNovaComponents.swift")
        let settingsSheet = readRepoFile("src/ios/Views/Settings/SettingsSheet.swift")
        let edgeFade = readRepoFile("src/ios/Views/DesignSystem/PsycheEdgeFade.swift")
        let psycheIcons = readRepoFile("src/ios/Views/DesignSystem/PsycheIcons.swift")
        let msgInfra = readRepoFile("src/ios/Agent/MessageList/MessageListInfrastructure.swift")
        let msgSetup = readRepoFile("src/ios/Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+Setup.swift")

        expect(!sessionList.contains("Legacy Chats"), "ContentView+SessionList has no Legacy Chats section")
        expect(!sessionList.contains("legacyChatsToggleRow"), "ContentView+SessionList has no legacyChatsToggleRow")
        expect(!sessionList.contains("novaPinnedSections"), "ContentView+SessionList has no orphan novaPinnedSections")

        expect(!fileExists("src/ios/Views/ContentView/ContentView+FAB.swift"), "ContentView+FAB.swift has been deleted")
        expect(!fileExists("src/ios/Views/ContentView/ContentView+SidebarGrouping.swift"), "ContentView+SidebarGrouping.swift has been deleted")
        expect(homeBotList.contains("\"New Bot\""), "HomeBotListView primary dock button is New Bot")

        expect(!appearance.contains("Launch Session"), "AppearanceSettingsView has no Launch Session picker")
        expect(!appearance.contains("Auto-Grouping"), "AppearanceSettingsView has no legacy folder Auto-Grouping")

        expect(!contentView.contains("showLegacyChats"), "ContentView has no showLegacyChats state")
        expect(!contentView.contains("@AppStorage(\"launchScreen\")"), "ContentView has no launchScreen storage")
        expect(contentView.contains("botStore.bootstrapIfNeeded()"), "ContentView calls botStore.bootstrapIfNeeded() on launch")
        expect(!contentView.contains("openMainBotLaunchSession()"), "ContentView does not auto-open Main Bot on cold launch")

        expect(!fileExists("src/ios/Views/DesignSystem/PsycheSidebarDrawer.swift"), "PsycheSidebarDrawer.swift has been deleted")
        expect(!fileExists("src/ios/Views/ContentView/NovaDrawerView.swift"), "NovaDrawerView.swift has been deleted")
        expect(!fileExists("src/ios/Views/ContentView/NovaExploreView.swift"), "NovaExploreView.swift has been deleted")
        expect(!layout.contains("NavigationSplitView"), "ContentView+Layout has no NavigationSplitView")
        expect(!layout.contains("PsycheSidebarDrawer"), "ContentView+Layout has no PsycheSidebarDrawer")

        expect(fileExists("src/ios/Views/ContentView/HomeBotListView.swift"), "HomeBotListView.swift exists")
        expect(!homeBotList.contains(".navigationTitle(\"Psyche\")"), "HomeBotListView has no Psyche navigationTitle")
        expect(homeBotList.contains("ScrollView {"), "HomeBotListView uses ScrollView")
        expect(!homeBotList.contains("List {"), "HomeBotListView does not use List")
        expect(homeBotList.contains("PsycheIconView(systemName: \"gearshape\", size: PsycheIconMetrics.action)"), "HomeBotListView uses the shared gearshape glyph for top-left settings button")
        expect(!homeBotList.contains("SoulIconView"), "HomeBotListView does not use SoulIconView in top-left settings button")
        expect(homeBotList.contains("PsycheDisplayGeometry.concentricEdgeInset"), "HomeBotListView uses PsycheDisplayGeometry.concentricEdgeInset")
        expect(!homeBotList.contains("navigationBar.isUserInteractionEnabled = false"),
               "Home must not disable the system navigation bar")
        expect(!homeBotList.contains("HomeNavigationBarPassthrough"),
               "No navigation hierarchy traversal for home taps")

        expect(edgeFade.contains("superview.insertSubview(topHost, aboveSubview: scrollView)"), "PsycheEdgeFade inserts topHost into scrollView.superview")
        expect(edgeFade.contains("struct PsycheBottomScrollEdgeHost: ViewModifier") &&
               edgeFade.contains(".scrollEdgeEffectStyle(.soft, for: .bottom)"),
               "Shared bottom host uses the native soft edge")

        expect(psycheIcons.contains("PsycheKeylineIcons.assetName") && !psycheIcons.contains("Image(systemName:"),
               "App icons and labels stay in the Keyline catalog")
        expect(psycheIcons.contains("struct PsycheFileTypeIconView"), "PsycheIcons keeps PsycheFileTypeIconView")

        expect(!settingsSheet.contains("Customize Psyche"), "SettingsSheet has no Customize Psyche section")
        expect(!settingsSheet.contains("SoulSettingsView()"), "SettingsSheet does not reference SoulSettingsView()")
        expect(!settingsSheet.contains("t.me/"), "SettingsSheet has no t.me/ feedback links")
        expect(settingsSheet.contains("Global Shared Memory"), "SettingsSheet uses Global Shared Memory label")

        expect(fileExists("src/ios/Views/ContentView/BotRoomChatView.swift"), "BotRoomChatView.swift exists")
        expect(fileExists("src/ios/Views/Chat/AIChatView/Overlays/BotHandoffBanner.swift"), "BotHandoffBanner.swift exists")
        expect(layout.contains("BotRoomChatView"), "ContentView+Layout uses BotRoomChatView")
        expect(!layout.contains("BotRoomPlaceholderView"), "ContentView+Layout has no BotRoomPlaceholderView")
        let botRoomChat = readRepoFile("src/ios/Views/ContentView/BotRoomChatView.swift")
        expect(botRoomChat.contains("roomHeader.background { ChatHeaderFade() }"),
               "Room controls and top fade move with the conversation page")
        expect(botRoomChat.contains("ViewWillDisappearHook(") && botRoomChat.contains(".toolbar(.hidden, for: .navigationBar)"),
               "The in-page room header keeps interactive back navigation")
        expect(!botRoomChat.contains(".scrollEdgeEffectStyle(.hard"), "BotRoomChatView has no .scrollEdgeEffectStyle(.hard")

        expect(!navBarModifiers.contains(".scrollEdgeEffectStyle(.hard"), "NavBarModifiers has no .scrollEdgeEffectStyle(.hard")
        expect(!settingsNova.contains(".scrollEdgeEffectStyle(.hard"), "PsycheSettingsNovaComponents has no .scrollEdgeEffectStyle(.hard")
        expect(!msgInfra.contains("topEdgeEffect.style = .hard"), "MessageListInfrastructure has no topEdgeEffect.style = .hard")
        expect(!msgSetup.contains("topEdgeEffect.style = .hard"), "MessageListV3Coordinator+Setup has no topEdgeEffect.style = .hard")

        expect(persistence.contains("botId: resolvedBotId"), "ensureSessionReturningId always binds a botId")
        expect(chatStoreBots.contains("func legacyOrphanSessionIDs") && chatStoreBots.contains("func adoptOrphanSessionsIntoMainBot"), "ChatStore identifies and adopts legacy sessions")
        expect(!chatStoreBots.contains(", -1, nil)"), "ChatStore+Bots does not use SQLITE_STATIC (nil destructor)")
        expect(botStore.contains("migrateLegacyOrphanSessions") && botStore.contains("adoptOrphanSessionsIntoMainBot"), "BotStore migrates only identified legacy sessions")
        expect(trailingMenu.contains("ChatTrailingMenuButton(") && !trailingMenu.contains("onNewChat:"), "Chat actions do not expose a parallel conversation")

        if failures > 0 {
            print("\(failures) PureBotMode check(s) failed.")
            exit(1)
        }
        print("PureBotMode checks passed.")
    }
}
