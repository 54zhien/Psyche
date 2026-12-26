"""Compile the real home controls without the device-only iSH binaries."""
from pathlib import Path
import shutil
import sys

ios = Path("src/ios")
views = ios / "Views"
out = Path(sys.argv[1])
app = out / "App"
app.mkdir(parents=True, exist_ok=True)
tests = out / "Tests"
tests.mkdir(exist_ok=True)
shutil.copy(ios / "PsycheUITests/HomeInteractionTests.swift", tests)
for part in ["ContentView/HomeDockHost", "ContentView/HomeDockSurfaces",
             "ContentView/HomeRoster", "ContentView/HomeBotRows", "ContentView/HomeStarStrip",
             "ContentView/HomeTemple", "ContentView/HomeGold",
             "DesignSystem/PsycheSettingsComponents", "DesignSystem/PsycheTokens", "DesignSystem/PsycheTypography",
             "Chat/AIChatView/Support/ViewWillDisappearHook", "Chat/AIChatView/Sheets/TokenUsageSheet",
             "ContentView/RoomReplyIndicator", "ContentView/RoomMemberPicker", "ContentView/BotPeerSummary",
             "ContentView/RoomConversationStarters", "DesignSystem/SessionMenuSurfaces",
             "ContentView/RoomMention", "ContentView/RoomMentionField", "DesignSystem/ChatScrollIndicator",
             "ContentView/Sheets/BotThinkingControl", "ContentView/Sheets/ThinkingFlow", "DesignSystem/PsycheChatBubble",
             "DesignSystem/ConversationSendMotion", "DesignSystem/ConversationEdgeFade", "ContentView/RoomScrollPosition", "ContentView/RoomTranscript",
             "DesignSystem/PsycheColors", "DesignSystem/PsycheMotion", "DesignSystem/PsycheIconMetrics",
             "DesignSystem/PsycheIcons", "DesignSystem/PsycheKeylineIcons"]:
    shutil.copy(views / (part + ".swift"), app)

shutil.copy(views / "ContentView/HomeTemple.metal", app)
for name in ["BotModels", "BotRoomModels", "BotRoomEngine", "BotPeerRoster", "BloubAvatar", "BloubFlatCore", "BloubMotionView", "BloubPortrait", "BloubStyle", "OlympusMotion"]:
    shutil.copy(ios / "Agent/Bots" / (name + ".swift"), app)
for source_file in sorted((views / "Chat/Markdown/IntelligentUI").glob("*.swift")):
    shutil.copy(source_file, app)
shutil.copyfile(Path(__file__).with_name("IntelligentUIFixture.swift.in"), app / "IntelligentUIFixture.swift")
shutil.copyfile(Path(__file__).with_name("RoomMarkdownAdapter.swift.in"), app / "RoomMarkdownAdapter.swift")
types = (ios / "Providers/LLMTypes.swift").read_text(encoding="utf-8")
levels = types[types.index("enum ThinkingLevel:"):types.index("extension LLMModel {", types.index("enum ThinkingLevel:"))]
chat = Path(__file__).with_name("ChatControls.swift.in").read_text(encoding="utf-8")
send = (views / "Chat/AIChatView/AIChatView+Send.swift").read_text(encoding="utf-8")
dots = (views / "Chat/AIChatView/Overlays/SessionLoadingCard.swift").read_text(encoding="utf-8")
composer = (views / "Chat/AIChatView/Composer/ComposerSurface.swift").read_text(encoding="utf-8")
chat += "\n" + composer[composer.index("enum PsycheComposerGeometry"):composer.index("    @MainActor\n    static func outerInsets")] + "}\n"
chat += composer[composer.index("struct ComposerInputRowLayout:"):composer.index("struct FloatingCircleButtonSurface:")]
browser = (views / "Rootfs/FileBrowserView.swift").read_text(encoding="utf-8")
chat += "\n" + browser[browser.index("struct FileBrowserBreadcrumb:"):browser.index("struct FileBrowserLoadError:")]
chat += "\n" + dots[dots.index("struct LoadingDotsView:"):dots.index("/// Calm skeleton")]
chat = chat.replace("// SEND ACTION", send[send.index("func performSend("):send.rindex("}")])
(app / "ChatControls.swift").write_text(chat + "\n" + levels, encoding="utf-8", newline="\n")
shutil.copytree(ios / "Assets.xcassets", app / "Assets.xcassets", dirs_exist_ok=True)

home = (views / "ContentView/HomeBotListView.swift").read_text(encoding="utf-8")
surfaces = (views / "DesignSystem/PsycheSurfaces.swift").read_text(encoding="utf-8")


def section(start, end):
    first = home.index(start)
    return home[first:home.index(end, first)]


source = Path(__file__).with_name("Fixture.swift.in").read_text(encoding="utf-8")
source = source.replace("// METRICS", section("enum HomeDockMetrics", "extension ContentView"))
source = source.replace("// OVERLAYS", section(".overlay(alignment: .top)", ".task(id: botRoomStore.revision)"))
source = source.replace("// SETTINGS", section("private var homeProfileButton", "private func presentNewBot").rstrip().removesuffix("@ViewBuilder"))
source = source.replace("// PRESENT", section("func presentSettings()", "private func botTimestamp"))
layout = (views / "ContentView/ContentView+Layout.swift").read_text(encoding="utf-8")
source += layout[layout.index("enum HomeNavRoute"):layout.index("private let shareLog")]

# Keep the production dock, list, history view and status/filter algorithms.
# Substitute only the live data feeds and persistence in this test host.
source += section("private struct HomeBotListScrollBody", "    @ObservedObject private var activityTracker")
source += section("    @Environment(\\.accessibilityReduceMotion) private var reduceMotion", "    @State private var routineRevision")
source += """
    private var statusSnapshot: HomeStatusSnapshot {
        HomeStatusSnapshot(activeSessionIds: ["active"], bots: botStore.bots)
    }
"""
source += section("    var body: some View {\n        let searchQuery", "        .onReceive(NotificationCenter")
source += "\n    }\n"
source += section("    private var noBotsEmptyCard", "    // MARK: - Persistence Banner")
source += "    func persistenceWarningBanner(_ text: String) -> some View { Text(verbatim: text) }\n}\n"
status = (views / "ContentView/HomeStatusResolver.swift").read_text(encoding="utf-8")
source += status[:status.index("    @MainActor")] + status[status.index("    // MARK: - Classification"):]
search = (ios / "Agent/Chat/ChatStore+Search.swift").read_text(encoding="utf-8")
source += search[search.index("enum SearchKeywords"):search.index("// END searchKeywords")]
source = source.replace("// HISTORY HIT", search[search.index("struct HomeHit:"):search.index("    /// The home screen displays")])
formatting = (views / "ContentView/HomeMessageFormatting.swift").read_text(encoding="utf-8")
source += formatting[formatting.index("enum HomeMessageFormatting"):formatting.index("    static func relativeDateImpl")] + "}\n"

# Exercise the actual group settings sheet, including its shared card layout.
room = (views / "ContentView/BotRoomChatView.swift").read_text(encoding="utf-8")
source += room[room.index("struct BotRoomSettingsSheet:"):]
cards = (views / "DesignSystem/PsycheSettingsNovaComponents.swift").read_text(encoding="utf-8")
source += cards[:cards.index("struct PsycheSettingsScrollPage")]
source += cards[cards.index("struct PsycheSettingsCardGroup"):cards.index("struct PsycheSettingsNovaNavRow")]
settings = (views / "Settings/SettingsSheet.swift").read_text(encoding="utf-8")
source += "\nextension View {\n"
for name in ("settingsNovaHeading", "settingsNovaFooter", "settingsNovaControlRow", "settingsNovaCardRow"):
    start = settings.index("    func " + name + "(")
    source += settings[start:settings.index("\n    }", start)] + "\n    }\n"
source += "}\n"
source += settings[settings.index("struct SettingsNovaDisclosure"):settings.index("struct SettingsNovaRowMenu")]
network = (ios / "Shared/NetworkMonitor.swift").read_text(encoding="utf-8")
source += network[:network.index("// END ContainerDnsSettings")]
rootfs = (views / "Rootfs/RootfsManagementView.swift").read_text(encoding="utf-8")
source += rootfs[rootfs.index("struct ContainerNetworkSection"):rootfs.index("    private func apply()")]
source += """
    private func apply() {}
    private func refreshInUse() { inUse = ["198.18.0.4"] }
}
"""
source += home[home.index("private struct HomeBottomSearchDock"):]
source += "\n" + surfaces[surfaces.index("struct PsychePressableButtonStyle"):surfaces.index("struct PsycheListIconBadge")]
source += "\n" + surfaces[surfaces.index("struct PsycheProgressBar"):]
(app / "Fixture.swift").write_text(source, encoding="utf-8", newline="\n")
shutil.copy(Path(__file__).with_name("project.yml"), out)
