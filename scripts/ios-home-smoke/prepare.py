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
             "ContentView/RoomMemberPicker", "ContentView/BotPeerSummary",
             "ContentView/Sheets/BotThinkingControl", "DesignSystem/PsycheChatBubble",
             "DesignSystem/PsycheColors", "DesignSystem/PsycheMotion", "DesignSystem/PsycheIconMetrics",
             "DesignSystem/PsycheIcons", "DesignSystem/PsycheKeylineIcons"]:
    shutil.copy(views / (part + ".swift"), app)

for name in ["BotModels", "BloubAvatar", "BloubFlatCore", "BloubMotionView", "BloubPortrait", "BloubStyle"]:
    shutil.copy(ios / "Agent/Bots" / (name + ".swift"), app)
types = (ios / "Providers/LLMTypes.swift").read_text()
levels = types[types.index("enum ThinkingLevel:"):types.index("extension LLMModel {", types.index("enum ThinkingLevel:"))]
chat = Path(__file__).with_name("ChatControls.swift.in").read_text()
(app / "ChatControls.swift").write_text(chat + "\n" + levels)
shutil.copytree(ios / "Assets.xcassets", app / "Assets.xcassets", dirs_exist_ok=True)

home = (views / "ContentView/HomeBotListView.swift").read_text()
surfaces = (views / "DesignSystem/PsycheSurfaces.swift").read_text()


def section(start, end):
    first = home.index(start)
    return home[first:home.index(end, first)]


source = Path(__file__).with_name("Fixture.swift.in").read_text()
source = source.replace("// METRICS", section("enum HomeDockMetrics", "extension ContentView"))
source = source.replace("// OVERLAYS", section(".overlay(alignment: .top)", ".task(id: botRoomStore.revision)"))
source = source.replace("// SETTINGS", section("private var homeProfileButton", "private func presentNewBot").rstrip().removesuffix("@ViewBuilder"))
source = source.replace("// PRESENT", section("func presentSettings()", "private func botTimestamp"))
layout = (views / "ContentView/ContentView+Layout.swift").read_text()
source += layout[layout.index("enum HomeNavRoute"):layout.index("enum HomeFilterKind")]
source += home[home.index("private struct HomeBottomSearchDock"):]
source += "\n" + surfaces[surfaces.index("struct PsycheLiquidGlassContainer"):]
(app / "Fixture.swift").write_text(source)
shutil.copy(Path(__file__).with_name("project.yml"), out)
