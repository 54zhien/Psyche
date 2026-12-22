import SwiftUI
import UIKit

/// Weight variant selected for monochrome `PsycheIcon` assets (Option B explicit compensation).
enum PsycheIconWeight {
    case regular
    case bold
}

/// Self-drawn vector SVG icon catalog compiled into `Assets.xcassets/PsycheIcons/`.
/// Every icon provides dedicated Regular (`1.65pt`) and Bold (`2.25pt` with geometric
/// decompression) template SVG representations (`preserves-vector-representation: true`)
/// so icons scale crisply at any size and adapt to Dynamic Type Bold Text & Light/Dark tinting.
enum PsycheIcon: String, CaseIterable {
    case drawer = "psyche_drawer"
    case home = "psyche_home"
    case homeFilled = "psyche_home_filled"
    case more = "psyche_more"
    case moreFilled = "psyche_more_filled"
    case folder = "psyche_folder"
    case folderFilled = "psyche_folder_filled"
    case folderPlus = "psyche_folder_plus"
    case folderGear = "psyche_folder_gear"
    case plusRectangleOnFolder = "psyche_plus_rectangle_on_folder"
    case terminal = "psyche_terminal"
    case terminalFilled = "psyche_terminal_filled"
    case terminalCircle = "psyche_terminal_circle"
    case skills = "psyche_skills"
    case skillsFilled = "psyche_skills_filled"
    case mcp = "psyche_mcp"
    case mcpFilled = "psyche_mcp_filled"
    case layers = "psyche_layers"
    case globe = "psyche_globe"
    case globeFilled = "psyche_globe_filled"
    case wrench = "psyche_wrench"
    case bot = "psyche_bot"
    case sparkles = "psyche_sparkles"
    case sparklesFilled = "psyche_sparkles_filled"
    case brain = "psyche_brain"
    case brainOutline = "psyche_brain_outline"
    case thinking = "psyche_thinking"
    case cpu = "psyche_cpu"
    case cpuFilled = "psyche_cpu_filled"
    case chart = "psyche_chart"
    case alarm = "psyche_alarm"
    case settings = "psyche_settings"
    case settingsFilled = "psyche_settings_filled"
    case sliders = "psyche_sliders"
    case compose = "psyche_compose"
    case search = "psyche_search"
    case close = "psyche_close"
    case info = "psyche_info"
    case plus = "psyche_plus"
    case mic = "psyche_mic"
    case micFilled = "psyche_mic_filled"
    case micSlashFilled = "psyche_mic_slash_filled"
    case micAndSignalMeter = "psyche_mic_and_signal_meter"
    case arrowUp = "psyche_arrow_up"
    case stop = "psyche_stop"
    case stopFilled = "psyche_stop_filled"
    case ellipsis = "psyche_ellipsis"
    case copy = "psyche_copy"
    case copyFilled = "psyche_copy_filled"
    case refresh = "psyche_refresh"
    case sync = "psyche_sync"
    case syncCcw = "psyche_sync_ccw"
    case speaker = "psyche_speaker"
    case speakerFilled = "psyche_speaker_filled"
    case branch = "psyche_branch"
    case share = "psyche_share"
    case trash = "psyche_trash"
    case pin = "psyche_pin"
    case pinFilled = "psyche_pin_filled"
    case cloud = "psyche_cloud"
    case cloudFilled = "psyche_cloud_filled"
    case storage = "psyche_storage"
    case externalDriveConnected = "psyche_external_drive_connected"
    case cylinderSplit = "psyche_cylinder_split"
    case serverRack = "psyche_server_rack"
    case network = "psyche_network"
    case wifiExclamation = "psyche_wifi_exclamation"
    case wifiSlash = "psyche_wifi_slash"
    case moon = "psyche_moon"
    case moonFilled = "psyche_moon_filled"
    case moonStars = "psyche_moon_stars"
    case shieldCheck = "psyche_shield_check"
    case lockShield = "psyche_lock_shield"
    case lockShieldFilled = "psyche_lock_shield_filled"
    case exclamationShieldFilled = "psyche_exclamation_shield_filled"
    case shieldLefthalfFilled = "psyche_shield_lefthalf_filled"
    case doc = "psyche_doc"
    case docFilled = "psyche_doc_filled"
    case docGear = "psyche_doc_gear"
    case docRichtext = "psyche_doc_richtext"
    case docTextImage = "psyche_doc_text_image"
    case docZipper = "psyche_doc_zipper"
    case noteText = "psyche_note_text"
    case arrowDownDoc = "psyche_arrow_down_doc"
    case chatBubbles = "psyche_chat_bubbles"
    case chatBubblesFilled = "psyche_chat_bubbles_filled"
    case bubbleLeft = "psyche_bubble_left"
    case bubbleLeftFilled = "psyche_bubble_left_filled"
    case arrowUpMessage = "psyche_arrow_up_message"
    case chevronRight = "psyche_chevron_right"
    case chevronDown = "psyche_chevron_down"
    case chevronUp = "psyche_chevron_up"
    case chevronLeft = "psyche_chevron_left"
    case chevronUpDown = "psyche_chevron_up_down"
    case waveform = "psyche_waveform"
    case waveformSlash = "psyche_waveform_slash"
    case check = "psyche_check"
    case checkCircle = "psyche_check_circle"
    case checkCircleFilled = "psyche_check_circle_filled"
    case checkmarkSeal = "psyche_checkmark_seal"
    case checkmarkSealFilled = "psyche_checkmark_seal_filled"
    case checkboxUnchecked = "psyche_checkbox_unchecked"
    case checkboxCheckedFilled = "psyche_checkbox_checked_filled"
    case circle = "psyche_circle"
    case circleDashed = "psyche_circle_dashed"
    case circleFilled = "psyche_circle_filled"
    case radioSelected = "psyche_radio_selected"
    case circleHexagongrid = "psyche_circle_hexagongrid"
    case diamond = "psyche_diamond"
    case ant = "psyche_ant"
    case appleLogo = "psyche_apple_logo"
    case warning = "psyche_warning"
    case warningCircle = "psyche_warning_circle"
    case warningCircleFilled = "psyche_warning_circle_filled"
    case warningFilled = "psyche_warning_filled"
    case exclamationOctagon = "psyche_exclamation_octagon"
    case xmarkOctagonFilled = "psyche_xmark_octagon_filled"
    case xmarkBin = "psyche_xmark_bin"
    case pencil = "psyche_pencil"
    case pencilSlash = "psyche_pencil_slash"
    case eye = "psyche_eye"
    case eyeSlash = "psyche_eye_slash"
    case externalLink = "psyche_external_link"
    case undo = "psyche_undo"
    case arrowRight = "psyche_arrow_right"
    case arrowRightCircle = "psyche_arrow_right_circle"
    case arrowUpLeft = "psyche_arrow_up_left"
    case arrowUpRight = "psyche_arrow_up_right"
    case arrowDownToLine = "psyche_arrow_down_to_line"
    case arrowDownToLineCompact = "psyche_arrow_down_to_line_compact"
    case arrowRightToLine = "psyche_arrow_right_to_line"
    case arrowLeftRightSquare = "psyche_arrow_left_right_square"
    case arrowTurnDownLeft = "psyche_arrow_turn_down_left"
    case arrowTurnRightDown = "psyche_arrow_turn_right_down"
    case arrowUpArrowDown = "psyche_arrow_up_arrow_down"
    case arrowUpArrowDownCircle = "psyche_arrow_up_arrow_down_circle"
    case arrowTriangleSwap = "psyche_arrow_triangle_swap"
    case arrowUpForwardApp = "psyche_arrow_up_forward_app"
    case arrowshapeTurnUpLeftFilled = "psyche_arrowshape_turn_up_left_filled"
    case arrowClockwiseCircle = "psyche_arrow_clockwise_circle"
    case quote = "psyche_quote"
    case ellipsisCircle = "psyche_ellipsis_circle"
    case phone = "psyche_phone"
    case ipad = "psyche_ipad"
    case laptop = "psyche_laptop"
    case printer = "psyche_printer"
    case minusCircle = "psyche_minus_circle"
    case minusCircleFilled = "psyche_minus_circle_filled"
    case plusCircleFilled = "psyche_plus_circle_filled"
    case keyboard = "psyche_keyboard"
    case keyboardHide = "psyche_keyboard_hide"
    case returnKey = "psyche_return_key"
    case escapeKey = "psyche_escape_key"
    case controlKey = "psyche_control_key"
    case ejectKey = "psyche_eject_key"
    case code = "psyche_code"
    case camera = "psyche_camera"
    case cameraFilled = "psyche_camera_filled"
    case photo = "psyche_photo"
    case photos = "psyche_photos"
    case speakerMuted = "psyche_speaker_muted"
    case speakerMutedFilled = "psyche_speaker_muted_filled"
    case speakerQuiet = "psyche_speaker_quiet"
    case musicNote = "psyche_music_note"
    case closeCircleFilled = "psyche_close_circle_filled"
    case xCircle = "psyche_x_circle"
    case deleteLeftFilled = "psyche_delete_left_filled"
    case nosign = "psyche_nosign"
    case slashCircle = "psyche_slash_circle"
    case pause = "psyche_pause"
    case pauseFilled = "psyche_pause_filled"
    case pauseCircle = "psyche_pause_circle"
    case pauseCircleFilled = "psyche_pause_circle_filled"
    case play = "psyche_play"
    case playFilled = "psyche_play_filled"
    case playCircle = "psyche_play_circle"
    case playCircleFilled = "psyche_play_circle_filled"
    case stopCircle = "psyche_stop_circle"
    case stopCircleFilled = "psyche_stop_circle_filled"
    case forwardEnd = "psyche_forward_end"
    case forwardEndFilled = "psyche_forward_end_filled"
    case backwardEndFilled = "psyche_backward_end_filled"
    case gobackward10 = "psyche_gobackward_10"
    case goforward10 = "psyche_goforward_10"
    case hourglass = "psyche_hourglass"
    case clock = "psyche_clock"
    case clockBadgeWarning = "psyche_clock_badge_warning"
    case timer = "psyche_timer"
    case bell = "psyche_bell"
    case bellFilled = "psyche_bell_filled"
    case infoCircleFilled = "psyche_info_circle_filled"
    case lightbulb = "psyche_lightbulb"
    case lightbulbFilled = "psyche_lightbulb_filled"
    case lightbulbMax = "psyche_lightbulb_max"
    case sun = "psyche_sun"
    case sunFilled = "psyche_sun_filled"
    case speedometer = "psyche_speedometer"
    case tachometer = "psyche_tachometer"
    case download = "psyche_download"
    case upload = "psyche_upload"
    case trayAndArrowDown = "psyche_tray_and_arrow_down"
    case expand = "psyche_expand"
    case collapse = "psyche_collapse"
    case closeCircle = "psyche_close_circle"
    case film = "psyche_film"
    case archiveBox = "psyche_archive_box"
    case archiveBoxFilled = "psyche_archive_box_filled"
    case cycle = "psyche_cycle"
    case restore = "psyche_restore"
    case arrowDownCircle = "psyche_arrow_down_circle"
    case arrowDownCircleFilled = "psyche_arrow_down_circle_filled"
    case arrowUpCircleFilled = "psyche_arrow_up_circle_filled"
    case routeSplit = "psyche_route_split"
    case viewport = "psyche_viewport"
    case rectangle = "psyche_rectangle"
    case rectangleCompressVertical = "psyche_rectangle_compress_vertical"
    case rectangleExpandVertical = "psyche_rectangle_expand_vertical"
    case rectangleInsetTopleftFilled = "psyche_rectangle_inset_topleft_filled"
    case rectangleTopthirdInsetFilled = "psyche_rectangle_topthird_inset_filled"
    case rectangleStackBadgePlus = "psyche_rectangle_stack_badge_plus"
    case bolt = "psyche_bolt"
    case boltFilled = "psyche_bolt_filled"
    case boltCircle = "psyche_bolt_circle"
    case boltCheck = "psyche_bolt_check"
    case cloudAlert = "psyche_cloud_alert"
    case cloudCheck = "psyche_cloud_check"
    case cloudCheckFilled = "psyche_cloud_check_filled"
    case cloudUpload = "psyche_cloud_upload"
    case cloudDownload = "psyche_cloud_download"
    case cloudSync = "psyche_cloud_sync"
    case docUpload = "psyche_doc_upload"
    case indentList = "psyche_indent_list"
    case listBullet = "psyche_list_bullet"
    case listBulletCircle = "psyche_list_bullet_circle"
    case listBulletRectangle = "psyche_list_bullet_rectangle"
    case textCursor = "psyche_text_cursor"
    case textInsert = "psyche_text_insert"
    case tablecells = "psyche_tablecells"
    case tablecellsBadgeEllipsis = "psyche_tablecells_badge_ellipsis"
    case braces = "psyche_braces"
    case monitor = "psyche_monitor"
    case pencilLine = "psyche_pencil_line"
    case link = "psyche_link"
    case key = "psyche_key"
    case memoryChip = "psyche_memory_chip"
    case lock = "psyche_lock"
    case lockFilled = "psyche_lock_filled"
    case lockSlash = "psyche_lock_slash"
    case hand = "psyche_hand"
    case handFilled = "psyche_hand_filled"
    case handCircle = "psyche_hand_circle"
    case handPointUpLeft = "psyche_hand_point_up_left"
    case handPointUpLeftFilled = "psyche_hand_point_up_left_filled"
    case paperplane = "psyche_paperplane"
    case chatAdd = "psyche_chat_add"
    case chatWarning = "psyche_chat_warning"
    case chatQuestion = "psyche_chat_question"
    case chatQuestionFilled = "psyche_chat_question_filled"
    case questionCircle = "psyche_question_circle"
    case dictation = "psyche_dictation"
    case group = "psyche_group"
    case groupFilled = "psyche_group_filled"
    case groupCircleFilled = "psyche_group_circle_filled"
    case pieChart = "psyche_pie_chart"
    case pieChartFilled = "psyche_pie_chart_filled"
    case brush = "psyche_brush"
    case brushFilled = "psyche_brush_filled"
    case numberCircle = "psyche_number_circle"
    case translate = "psyche_translate"
    case heart = "psyche_heart"
    case heartFilled = "psyche_heart_filled"
    case banknote = "psyche_banknote"
    case banknoteFilled = "psyche_banknote_filled"
    case map = "psyche_map"
    case mapFilled = "psyche_map_filled"
    case book = "psyche_book"
    case bookFilled = "psyche_book_filled"
    case palette = "psyche_palette"
    case paletteFilled = "psyche_palette_filled"
    case calendarCheck = "psyche_calendar_check"
    case calendarBadgeClock = "psyche_calendar_badge_clock"
    case calendarBadgeMinus = "psyche_calendar_badge_minus"
    case unlock = "psyche_unlock"
    case pinOff = "psyche_pin_off"
    case paperclip = "psyche_paperclip"
    case textAlignLeft = "psyche_text_align_left"
    case plusCircle = "psyche_plus_circle"
    case alertMark = "psyche_alert_mark"
    case arrowDown = "psyche_arrow_down"
    case speakerPlain = "psyche_speaker_plain"
    case trashFilled = "psyche_trash_filled"
    case trashSlash = "psyche_trash_slash"
    case command = "psyche_command"
    case pictureInPicture = "psyche_picture_in_picture"
    case textBubble = "psyche_text_bubble"
    case shippingBox = "psyche_shipping_box"
    case shippingBoxFilled = "psyche_shipping_box_filled"
    case folderShared = "psyche_folder_shared"
    case horizontalRange = "psyche_horizontal_range"
    case arrowUpToLine = "psyche_arrow_up_to_line"
    case arrowUpCircle = "psyche_arrow_up_circle"
    case percent = "psyche_percent"
    case atSign = "psyche_at_sign"
    case scope = "psyche_scope"
    case repeatCycle = "psyche_repeat_cycle"
    case person = "psyche_person"
    case personFilled = "psyche_person_filled"
    case personCropCircleFilled = "psyche_person_crop_circle_filled"
    case star = "psyche_star"
    case starFilled = "psyche_star_filled"
    case calendar = "psyche_calendar"
    case accountVerified = "psyche_account_verified"
    case mountains = "psyche_mountains"
    case cube = "psyche_cube"
    case folderMinus = "psyche_folder_minus"
    case keyOutline = "psyche_key_outline"
    case videoCamera = "psyche_video_camera"
    case photoGenerate = "psyche_photo_generate"
    case videoGenerate = "psyche_video_generate"
    case barChart = "psyche_bar_chart"
    case keyOff = "psyche_key_off"

    case navFiles = "psyche_nav_files"
    case navTerminal = "psyche_nav_terminal"
    case navSkills = "psyche_nav_skills"
    case navMcp = "psyche_nav_mcp"
    case navBrowser = "psyche_nav_browser"
    case navTools = "psyche_nav_tools"
    case navSubAgents = "psyche_nav_sub_agents"
    case navSoul = "psyche_nav_soul"
    case navMemory = "psyche_nav_memory"
    case navProviders = "psyche_nav_providers"
    case navUsage = "psyche_nav_usage"
    case navAlarms = "psyche_nav_alarms"
    case navCustomize = "psyche_nav_customize"
    case navAppearance = "psyche_nav_appearance"
    case navModelGroups = "psyche_nav_model_groups"
    case navEnvironment = "psyche_nav_environment"
    case navCloudSync = "psyche_nav_cloud_sync"
    case navBackup = "psyche_nav_backup"
    case navStorage = "psyche_nav_storage"
    case navFeedback = "psyche_nav_feedback"
    case navOpenBrowser = "psyche_nav_open_browser"

    /// Official Apple SF Symbol name for every icon case.
    var systemName: String {
        switch self {
        case .drawer: return "sidebar.left"
        case .home: return "house"
        case .homeFilled: return "house.fill"
        case .more: return "square.grid.2x2"
        case .moreFilled: return "square.grid.2x2.fill"
        case .folder: return "folder"
        case .folderFilled: return "folder.fill"
        case .folderPlus: return "folder.badge.plus"
        case .folderGear: return "folder.badge.gearshape"
        case .plusRectangleOnFolder: return "plus.rectangle.on.folder"
        case .terminal: return "terminal"
        case .terminalFilled: return "terminal.fill"
        case .terminalCircle: return "terminal"
        case .skills: return "puzzlepiece.extension"
        case .skillsFilled: return "puzzlepiece.extension.fill"
        case .mcp: return "square.stack.3d.up"
        case .mcpFilled: return "square.stack.3d.up.fill"
        case .layers: return "square.3.layers.3d"
        case .globe: return "globe"
        case .globeFilled: return "globe.americas.fill"
        case .wrench: return "wrench"
        case .bot: return "sparkles"
        case .sparkles: return "sparkles"
        case .sparklesFilled: return "sparkles"
        case .brain: return "brain"
        case .brainOutline: return "brain"
        case .thinking: return "brain"
        case .cpu: return "cpu"
        case .cpuFilled: return "cpu.fill"
        case .chart: return "chart.line.uptrend.xyaxis"
        case .alarm: return "alarm"
        case .settings: return "gearshape"
        case .settingsFilled: return "gearshape.fill"
        case .sliders: return "slider.horizontal.3"
        case .compose: return "square.and.pencil"
        case .search: return "magnifyingglass"
        case .close: return "xmark"
        case .info: return "info.circle"
        case .plus: return "plus"
        case .mic: return "mic"
        case .micFilled: return "mic.fill"
        case .micSlashFilled: return "mic.slash.fill"
        case .micAndSignalMeter: return "mic.and.signal.meter"
        case .arrowUp: return "arrow.up"
        case .stop: return "stop"
        case .stopFilled: return "stop.fill"
        case .ellipsis: return "ellipsis"
        case .copy: return "doc.on.doc"
        case .copyFilled: return "doc.on.doc.fill"
        case .refresh: return "arrow.clockwise"
        case .sync: return "arrow.triangle.2.circlepath"
        case .syncCcw: return "arrow.triangle.2.circlepath"
        case .speaker: return "speaker.wave.3"
        case .speakerFilled: return "speaker.wave.2.fill"
        case .branch: return "arrow.branch"
        case .share: return "square.and.arrow.up"
        case .trash: return "trash"
        case .pin: return "pin"
        case .pinFilled: return "pin.fill"
        case .cloud: return "icloud"
        case .cloudFilled: return "icloud.fill"
        case .storage: return "externaldrive"
        case .externalDriveConnected: return "externaldrive.connected.to.line.below"
        case .cylinderSplit: return "cylinder.split.1x2"
        case .serverRack: return "server.rack"
        case .network: return "network"
        case .wifiExclamation: return "wifi.exclamationmark"
        case .wifiSlash: return "wifi.slash"
        case .moon: return "moon"
        case .moonFilled: return "moon.fill"
        case .moonStars: return "moon.stars"
        case .shieldCheck: return "checkmark.shield"
        case .lockShield: return "lock.shield"
        case .lockShieldFilled: return "lock.shield.fill"
        case .exclamationShieldFilled: return "exclamationmark.shield.fill"
        case .shieldLefthalfFilled: return "shield.lefthalf.filled"
        case .doc: return "doc.text"
        case .docFilled: return "doc.text.fill"
        case .docGear: return "doc.badge.gearshape"
        case .docRichtext: return "doc.richtext"
        case .docTextImage: return "doc.text.image"
        case .docZipper: return "doc.zipper"
        case .noteText: return "note.text"
        case .arrowDownDoc: return "arrow.down.doc"
        case .chatBubbles: return "bubble.left.and.bubble.right"
        case .chatBubblesFilled: return "bubble.left.and.bubble.right.fill"
        case .bubbleLeft: return "bubble.left"
        case .bubbleLeftFilled: return "bubble.left.fill"
        case .arrowUpMessage: return "arrow.up.message"
        case .chevronRight: return "chevron.right"
        case .chevronDown: return "chevron.down"
        case .chevronUp: return "chevron.up"
        case .chevronLeft: return "chevron.left"
        case .chevronUpDown: return "chevron.up.chevron.down"
        case .waveform: return "waveform"
        case .waveformSlash: return "waveform.slash"
        case .check: return "checkmark"
        case .checkCircle: return "checkmark.circle"
        case .checkCircleFilled: return "checkmark.circle.fill"
        case .checkmarkSeal: return "checkmark.seal"
        case .checkmarkSealFilled: return "checkmark.seal.fill"
        case .checkboxUnchecked: return "square"
        case .checkboxCheckedFilled: return "checkmark.square.fill"
        case .circle: return "circle"
        case .circleDashed: return "circle.dashed"
        case .circleFilled: return "circle.fill"
        case .radioSelected: return "largecircle.fill.circle"
        case .circleHexagongrid: return "circle.hexagongrid"
        case .diamond: return "diamond"
        case .ant: return "ant"
        case .appleLogo: return "apple.logo"
        case .warning: return "exclamationmark.triangle"
        case .warningCircle: return "exclamationmark.circle"
        case .warningCircleFilled: return "exclamationmark.circle.fill"
        case .warningFilled: return "exclamationmark.triangle.fill"
        case .exclamationOctagon: return "exclamationmark.octagon"
        case .xmarkOctagonFilled: return "xmark.octagon.fill"
        case .xmarkBin: return "xmark.bin"
        case .pencil: return "pencil"
        case .pencilSlash: return "pencil.slash"
        case .eye: return "eye"
        case .eyeSlash: return "eye.slash"
        case .externalLink: return "arrow.up.right.square"
        case .undo: return "arrow.uturn.backward"
        case .arrowRight: return "arrow.right"
        case .arrowRightCircle: return "arrow.right.circle"
        case .arrowUpLeft: return "arrow.up.left"
        case .arrowUpRight: return "arrow.up.right"
        case .arrowDownToLine: return "arrow.down.to.line"
        case .arrowDownToLineCompact: return "arrow.down.to.line.compact"
        case .arrowRightToLine: return "arrow.right.to.line"
        case .arrowLeftRightSquare: return "arrow.left.and.right.square"
        case .arrowTurnDownLeft: return "arrow.turn.down.left"
        case .arrowTurnRightDown: return "arrow.turn.right.down"
        case .arrowUpArrowDown: return "arrow.up.arrow.down"
        case .arrowUpArrowDownCircle: return "arrow.up.arrow.down.circle"
        case .arrowTriangleSwap: return "arrow.triangle.swap"
        case .arrowUpForwardApp: return "arrow.up.forward.app"
        case .arrowshapeTurnUpLeftFilled: return "arrowshape.turn.up.left.fill"
        case .arrowClockwiseCircle: return "arrow.clockwise.circle"
        case .quote: return "text.quote"
        case .ellipsisCircle: return "ellipsis.circle"
        case .phone: return "iphone"
        case .ipad: return "ipad"
        case .laptop: return "laptopcomputer"
        case .printer: return "printer"
        case .minusCircle: return "minus.circle"
        case .minusCircleFilled: return "minus.circle.fill"
        case .plusCircleFilled: return "plus.circle.fill"
        case .keyboard: return "keyboard"
        case .keyboardHide: return "keyboard.chevron.compact.down"
        case .returnKey: return "return"
        case .escapeKey: return "escape"
        case .controlKey: return "control"
        case .ejectKey: return "eject"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .camera: return "camera"
        case .cameraFilled: return "camera.fill"
        case .photo: return "photo"
        case .photos: return "photo.on.rectangle"
        case .speakerMuted: return "speaker.slash"
        case .speakerMutedFilled: return "speaker.slash.fill"
        case .speakerQuiet: return "speaker.wave.1"
        case .musicNote: return "music.note"
        case .closeCircleFilled: return "xmark.circle.fill"
        case .xCircle: return "x.circle"
        case .deleteLeftFilled: return "delete.left.fill"
        case .nosign: return "nosign"
        case .slashCircle: return "slash.circle"
        case .pause: return "pause"
        case .pauseFilled: return "pause.fill"
        case .pauseCircle: return "pause.circle"
        case .pauseCircleFilled: return "pause.circle.fill"
        case .play: return "play"
        case .playFilled: return "play.fill"
        case .playCircle: return "play.circle"
        case .playCircleFilled: return "play.circle.fill"
        case .stopCircle: return "stop.circle"
        case .stopCircleFilled: return "stop.circle.fill"
        case .forwardEnd: return "forward.end"
        case .forwardEndFilled: return "forward.end.fill"
        case .backwardEndFilled: return "backward.end.fill"
        case .gobackward10: return "gobackward.10"
        case .goforward10: return "goforward.10"
        case .hourglass: return "hourglass"
        case .clock: return "clock"
        case .clockBadgeWarning: return "clock.badge.exclamationmark"
        case .timer: return "timer"
        case .bell: return "bell"
        case .bellFilled: return "bell.fill"
        case .infoCircleFilled: return "info.circle.fill"
        case .lightbulb: return "lightbulb"
        case .lightbulbFilled: return "lightbulb.fill"
        case .lightbulbMax: return "lightbulb.max"
        case .sun: return "sun.max"
        case .sunFilled: return "sun.max.fill"
        case .speedometer: return "speedometer"
        case .tachometer: return "gauge.with.dots.needle.33percent"
        case .download: return "square.and.arrow.down"
        case .upload: return "tray.and.arrow.up"
        case .trayAndArrowDown: return "tray.and.arrow.down"
        case .expand: return "arrow.up.left.and.arrow.down.right"
        case .collapse: return "arrow.down.right.and.arrow.up.left"
        case .closeCircle: return "xmark.circle"
        case .film: return "film"
        case .archiveBox: return "archivebox"
        case .archiveBoxFilled: return "archivebox.fill"
        case .cycle: return "arrow.2.squarepath"
        case .restore: return "arrow.counterclockwise"
        case .arrowDownCircle: return "arrow.down.circle"
        case .arrowDownCircleFilled: return "arrow.down.circle.fill"
        case .arrowUpCircleFilled: return "arrow.up.circle.fill"
        case .routeSplit: return "arrow.triangle.branch"
        case .viewport: return "aspectratio"
        case .rectangle: return "rectangle"
        case .rectangleCompressVertical: return "rectangle.compress.vertical"
        case .rectangleExpandVertical: return "rectangle.expand.vertical"
        case .rectangleInsetTopleftFilled: return "rectangle.inset.topleft.filled"
        case .rectangleTopthirdInsetFilled: return "rectangle.topthird.inset.filled"
        case .rectangleStackBadgePlus: return "rectangle.stack.badge.plus"
        case .bolt: return "bolt"
        case .boltFilled: return "bolt.fill"
        case .boltCircle: return "bolt.horizontal.circle"
        case .boltCheck: return "bolt.badge.checkmark"
        case .cloudAlert: return "exclamationmark.icloud"
        case .cloudCheck: return "checkmark.icloud"
        case .cloudCheckFilled: return "checkmark.icloud.fill"
        case .cloudUpload: return "icloud.and.arrow.up"
        case .cloudDownload: return "icloud.and.arrow.down"
        case .cloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .docUpload: return "doc.badge.arrow.up"
        case .indentList: return "list.bullet.indent"
        case .listBullet: return "list.bullet"
        case .listBulletCircle: return "list.bullet.circle"
        case .listBulletRectangle: return "list.bullet.rectangle"
        case .textCursor: return "text.cursor"
        case .textInsert: return "text.insert"
        case .tablecells: return "tablecells"
        case .tablecellsBadgeEllipsis: return "tablecells.badge.ellipsis"
        case .braces: return "curlybraces"
        case .monitor: return "desktopcomputer"
        case .pencilLine: return "pencil.line"
        case .link: return "link"
        case .key: return "key.fill"
        case .memoryChip: return "memorychip"
        case .lock: return "lock"
        case .lockFilled: return "lock.fill"
        case .lockSlash: return "lock.slash"
        case .hand: return "hand.raised"
        case .handFilled: return "hand.raised.fill"
        case .handCircle: return "hand.raised.circle"
        case .handPointUpLeft: return "hand.point.up.left"
        case .handPointUpLeftFilled: return "hand.point.up.left.fill"
        case .paperplane: return "paperplane"
        case .chatAdd: return "plus.bubble"
        case .chatWarning: return "exclamationmark.bubble"
        case .chatQuestion: return "questionmark.bubble"
        case .chatQuestionFilled: return "questionmark.bubble.fill"
        case .questionCircle: return "questionmark.circle"
        case .dictation: return "waveform.and.mic"
        case .group: return "person.2"
        case .groupFilled: return "person.2.fill"
        case .groupCircleFilled: return "person.2.circle.fill"
        case .pieChart: return "chart.pie"
        case .pieChartFilled: return "chart.pie.fill"
        case .brush: return "paintbrush"
        case .brushFilled: return "paintbrush.pointed.fill"
        case .numberCircle: return "number.circle.fill"
        case .translate: return "character.bubble"
        case .heart: return "heart"
        case .heartFilled: return "heart.fill"
        case .banknote: return "banknote"
        case .banknoteFilled: return "banknote.fill"
        case .map: return "map"
        case .mapFilled: return "map.fill"
        case .book: return "book"
        case .bookFilled: return "book.closed.fill"
        case .palette: return "paintpalette"
        case .paletteFilled: return "paintpalette.fill"
        case .calendarCheck: return "calendar.badge.checkmark"
        case .calendarBadgeClock: return "calendar.badge.clock"
        case .calendarBadgeMinus: return "calendar.badge.minus"
        case .unlock: return "lock.open"
        case .pinOff: return "pin.slash"
        case .paperclip: return "paperclip"
        case .textAlignLeft: return "text.alignleft"
        case .plusCircle: return "plus.circle"
        case .alertMark: return "exclamationmark"
        case .arrowDown: return "arrow.down"
        case .speakerPlain: return "speaker"
        case .trashFilled: return "trash.fill"
        case .trashSlash: return "trash.slash"
        case .command: return "command"
        case .pictureInPicture: return "pip"
        case .textBubble: return "text.bubble"
        case .shippingBox: return "shippingbox"
        case .shippingBoxFilled: return "shippingbox.fill"
        case .folderShared: return "folder.badge.person.crop"
        case .horizontalRange: return "arrow.left.and.right"
        case .arrowUpToLine: return "arrow.up.to.line"
        case .arrowUpCircle: return "arrow.up.circle"
        case .percent: return "percent"
        case .atSign: return "at"
        case .scope: return "scope"
        case .repeatCycle: return "repeat"
        case .person: return "person"
        case .personFilled: return "person.fill"
        case .personCropCircleFilled: return "person.crop.circle.fill"
        case .star: return "star"
        case .starFilled: return "star.fill"
        case .calendar: return "calendar"
        case .accountVerified: return "person.badge.shield.checkmark"
        case .mountains: return "mountain.2"
        case .cube: return "cube"
        case .folderMinus: return "folder.badge.minus"
        case .keyOutline: return "key"
        case .videoCamera: return "video"
        case .photoGenerate: return "photo.badge.plus"
        case .videoGenerate: return "video.badge.plus"
        case .barChart: return "chart.bar"
        case .keyOff: return "key.slash"
        case .navFiles: return "folder"
        case .navTerminal: return "terminal"
        case .navSkills: return "puzzlepiece.extension"
        case .navMcp: return "square.stack.3d.up"
        case .navBrowser: return "safari"
        case .navTools: return "wrench.and.screwdriver"
        case .navSubAgents: return "sparkles.rectangle.stack"
        case .navSoul: return "sparkles"
        case .navMemory: return "brain.head.profile"
        case .navProviders: return "server.rack"
        case .navUsage: return "chart.line.uptrend.xyaxis"
        case .navAlarms: return "alarm"
        case .navCustomize: return "sparkles"
        case .navAppearance: return "paintbrush"
        case .navModelGroups: return "square.stack.3d.up"
        case .navEnvironment: return "terminal"
        case .navCloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .navBackup: return "externaldrive.badge.timemachine"
        case .navStorage: return "externaldrive"
        case .navFeedback: return "envelope"
        case .navOpenBrowser: return "safari"
        }
    }

    /// Global UIKit weight resolved from `UIAccessibility.isBoldTextEnabled`.
    static var systemIconWeight: PsycheIconWeight {
        UIAccessibility.isBoldTextEnabled ? .bold : .regular
    }

    /// Maps an existing SF Symbol (or legacy icon asset name) to its matching self-drawn vector SVG asset.
    static func fromSystemName(_ systemName: String) -> PsycheIcon? {
        switch systemName {
        // Legacy named images
        case "ThinkingIcon": return .thinking
        case "TerminalCircle": return .terminalCircle
        // Core nav & containers
        case "house": return .home
        case "house.fill": return .homeFilled
        case "square.grid.2x2": return .more
        case "square.grid.2x2.fill": return .moreFilled
        case "folder": return .folder
        case "folder.fill": return .folderFilled
        case "externaldrive.badge.plus", "folder.badge.plus": return .folderPlus
        case "folder.badge.minus": return .folderMinus
        case "folder.badge.gearshape": return .folderGear
        case "folder.badge.person.crop": return .folderShared
        case "plus.rectangle.on.folder": return .plusRectangleOnFolder
        case "terminal", "apple.terminal": return .terminal
        case "terminal.fill": return .terminalFilled
        case "puzzlepiece.extension", "puzzlepiece": return .skills
        case "puzzlepiece.extension.fill", "puzzlepiece.fill": return .skillsFilled
        case "square.stack.3d.up": return .mcp
        case "square.stack.3d.up.fill": return .mcpFilled
        case "square.3.layers.3d": return .layers
        case "safari", "safari.fill", "globe.badge.chevron.backward": return .navBrowser
        case "globe": return .globe
        case "globe.americas.fill": return .globeFilled
        case "wrench.and.screwdriver", "wrench.and.screwdriver.fill": return .navTools
        case "wrench": return .wrench
        case "sparkles.rectangle.stack", "sparkles.rectangle.stack.fill": return .navSubAgents
        case "sparkles": return .sparkles
        case "sparkles.fill": return .sparklesFilled
        case "brain": return .brainOutline
        case "brain.head.profile", "brain.head.profile.fill": return .navMemory
        case "cpu": return .cpu
        case "cpu.fill": return .cpuFilled
        case "memorychip", "memorychip.fill": return .memoryChip
        case "chart.line.uptrend.xyaxis": return .navUsage
        case "chart.bar": return .barChart
        case "chart.pie": return .pieChart
        case "chart.pie.fill": return .pieChartFilled
        case "alarm", "alarm.fill": return .navAlarms
        case "gearshape", "gear": return .settings
        case "gearshape.fill": return .settingsFilled
        case "slider.horizontal.3": return .sliders
        case "square.and.pencil": return .compose
        case "magnifyingglass": return .search
        case "xmark": return .close
        case "info.circle": return .info
        case "info.circle.fill": return .infoCircleFilled
        case "plus": return .plus
        case "plus.circle": return .plusCircle
        case "plus.circle.fill": return .plusCircleFilled
        case "minus.circle": return .minusCircle
        case "minus.circle.fill": return .minusCircleFilled
        case "mic": return .mic
        case "mic.fill": return .micFilled
        case "mic.slash", "mic.slash.fill": return .micSlashFilled
        case "mic.and.signal.meter", "mic.and.signal.meter.fill": return .micAndSignalMeter
        // Arrows, chevrons, sync & navigation
        case "arrow.up": return .arrowUp
        case "arrow.down": return .arrowDown
        case "arrow.right": return .arrowRight
        case "arrow.up.left": return .arrowUpLeft
        case "arrow.up.right": return .arrowUpRight
        case "arrow.right.circle": return .arrowRightCircle
        case "arrow.up.circle": return .arrowUpCircle
        case "arrow.up.circle.fill": return .arrowUpCircleFilled
        case "arrow.down.circle": return .arrowDownCircle
        case "arrow.down.circle.fill": return .arrowDownCircleFilled
        case "arrow.up.to.line": return .arrowUpToLine
        case "arrow.down.to.line": return .arrowDownToLine
        case "arrow.down.to.line.compact": return .arrowDownToLineCompact
        case "arrow.right.to.line": return .arrowRightToLine
        case "arrow.left.and.right": return .horizontalRange
        case "arrow.left.and.right.square": return .arrowLeftRightSquare
        case "arrow.turn.down.left": return .arrowTurnDownLeft
        case "arrow.turn.right.down": return .arrowTurnRightDown
        case "arrow.up.arrow.down": return .arrowUpArrowDown
        case "arrow.up.arrow.down.circle": return .arrowUpArrowDownCircle
        case "arrow.triangle.swap": return .arrowTriangleSwap
        case "arrow.up.forward.app": return .arrowUpForwardApp
        case "arrow.up.message": return .arrowUpMessage
        case "arrowshape.turn.up.left.fill": return .arrowshapeTurnUpLeftFilled
        case "arrow.up.right.square": return .externalLink
        case "arrow.uturn.backward", "arrow.uturn.backward.circle.fill": return .undo
        case "arrow.clockwise": return .refresh
        case "arrow.counterclockwise": return .restore
        case "arrow.clockwise.circle", "arrow.triangle.2.circlepath.circle.fill": return .arrowClockwiseCircle
        case "arrow.triangle.2.circlepath", "clock.arrow.circlepath": return .sync
        case "arrow.trianglehead.2.counterclockwise": return .syncCcw
        case "arrow.2.squarepath": return .cycle
        case "repeat": return .repeatCycle
        case "arrow.up.left.and.arrow.down.right": return .expand
        case "arrow.down.right.and.arrow.up.left": return .collapse
        case "arrow.branch": return .branch
        case "arrow.triangle.branch": return .routeSplit
        case "chevron.forward", "chevron.right", "chevron.compact.right": return .chevronRight
        case "chevron.backward", "chevron.left": return .chevronLeft
        case "chevron.down": return .chevronDown
        case "chevron.up": return .chevronUp
        case "chevron.up.chevron.down": return .chevronUpDown
        // Media, audio & playback
        case "stop": return .stop
        case "stop.fill": return .stopFilled
        case "stop.circle": return .stopCircle
        case "stop.circle.fill": return .stopCircleFilled
        case "play": return .play
        case "play.fill": return .playFilled
        case "play.circle": return .playCircle
        case "play.circle.fill": return .playCircleFilled
        case "pause": return .pause
        case "pause.fill": return .pauseFilled
        case "pause.circle": return .pauseCircle
        case "pause.circle.fill": return .pauseCircleFilled
        case "forward.end": return .forwardEnd
        case "forward.end.fill": return .forwardEndFilled
        case "backward.end.fill": return .backwardEndFilled
        case "gobackward.10": return .gobackward10
        case "goforward.10": return .goforward10
        case "speaker.wave.3": return .speaker
        case "speaker.wave.2", "speaker.wave.1", "speaker.wave.1.fill": return .speakerQuiet
        case "speaker.wave.2.fill": return .speakerFilled
        case "speaker.fill", "speaker": return .speakerPlain
        case "speaker.slash": return .speakerMuted
        case "speaker.slash.fill": return .speakerMutedFilled
        case "music.note": return .musicNote
        case "waveform": return .waveform
        case "waveform.slash": return .waveformSlash
        case "waveform.and.mic", "waveform.badge.mic": return .dictation
        // Actions, selection & editing
        case "ellipsis": return .ellipsis
        case "ellipsis.circle": return .ellipsisCircle
        case "doc.on.doc", "doc.on.clipboard", "document.on.clipboard": return .copy
        case "doc.on.doc.fill": return .copyFilled
        case "square.and.arrow.up": return .share
        case "square.and.arrow.down": return .download
        case "tray.and.arrow.up": return .upload
        case "tray.and.arrow.down": return .trayAndArrowDown
        case "trash": return .trash
        case "trash.fill": return .trashFilled
        case "trash.slash": return .trashSlash
        case "pin": return .pin
        case "pin.fill": return .pinFilled
        case "pin.slash": return .pinOff
        case "checkmark": return .check
        case "checkmark.circle": return .checkCircle
        case "checkmark.circle.fill": return .checkCircleFilled
        case "checkmark.seal": return .checkmarkSeal
        case "checkmark.seal.fill": return .checkmarkSealFilled
        case "square": return .checkboxUnchecked
        case "checkmark.square.fill": return .checkboxCheckedFilled
        case "circle": return .circle
        case "circle.dashed": return .circleDashed
        case "circle.fill": return .circleFilled
        case "largecircle.fill.circle": return .radioSelected
        case "circle.hexagongrid", "circle.hexagongrid.fill": return .circleHexagongrid
        case "diamond": return .diamond
        case "ant": return .ant
        case "apple.logo": return .appleLogo
        case "xmark.circle": return .closeCircle
        case "xmark.circle.fill": return .closeCircleFilled
        case "x.circle": return .xCircle
        case "delete.left.fill": return .deleteLeftFilled
        case "nosign": return .nosign
        case "slash.circle": return .slashCircle
        case "pencil": return .pencil
        case "pencil.line": return .pencilLine
        case "pencil.slash": return .pencilSlash
        case "eye": return .eye
        case "eye.slash": return .eyeSlash
        case "link": return .link
        case "paperclip": return .paperclip
        case "paperplane": return .paperplane
        // Security & status
        case "lock": return .lock
        case "lock.fill": return .lockFilled
        case "lock.slash": return .lockSlash
        case "lock.open", "lock.open.fill": return .unlock
        case "lock.shield": return .lockShield
        case "lock.shield.fill": return .lockShieldFilled
        case "checkmark.shield", "checkmark.shield.fill": return .shieldCheck
        case "exclamationmark.shield.fill": return .exclamationShieldFilled
        case "shield.lefthalf.filled": return .shieldLefthalfFilled
        case "key": return .keyOutline
        case "key.fill": return .key
        case "key.slash": return .keyOff
        case "exclamationmark": return .alertMark
        case "exclamationmark.triangle": return .warning
        case "exclamationmark.triangle.fill": return .warningFilled
        case "exclamationmark.circle": return .warningCircle
        case "exclamationmark.circle.fill": return .warningCircleFilled
        case "exclamationmark.octagon": return .exclamationOctagon
        case "xmark.octagon.fill": return .xmarkOctagonFilled
        case "xmark.bin": return .xmarkBin
        case "questionmark.circle": return .questionCircle
        // Cloud, storage, network & devices
        case "icloud", "cloud": return .cloud
        case "icloud.fill": return .cloudFilled
        case "exclamationmark.icloud": return .cloudAlert
        case "checkmark.icloud": return .cloudCheck
        case "checkmark.icloud.fill": return .cloudCheckFilled
        case "icloud.and.arrow.up": return .cloudUpload
        case "icloud.and.arrow.down": return .cloudDownload
        case "arrow.triangle.2.circlepath.icloud": return .cloudSync
        case "externaldrive", "externaldrive.fill", "externaldrive.badge.timemachine", "externaldrive.badge.questionmark": return .storage
        case "externaldrive.connected.to.line.below": return .externalDriveConnected
        case "cylinder.split.1x2", "cylinder.split.1x2.fill": return .cylinderSplit
        case "server.rack": return .serverRack
        case "network": return .network
        case "wifi.exclamationmark": return .wifiExclamation
        case "wifi.slash": return .wifiSlash
        case "iphone": return .phone
        case "ipad": return .ipad
        case "laptopcomputer": return .laptop
        case "desktopcomputer": return .monitor
        case "printer": return .printer
        case "pip": return .pictureInPicture
        case "aspectratio": return .viewport
        case "rectangle": return .rectangle
        case "rectangle.compress.vertical": return .rectangleCompressVertical
        case "rectangle.expand.vertical": return .rectangleExpandVertical
        case "rectangle.inset.topleft.filled": return .rectangleInsetTopleftFilled
        case "rectangle.topthird.inset.filled": return .rectangleTopthirdInsetFilled
        case "rectangle.stack.badge.plus": return .rectangleStackBadgePlus
        case "keyboard": return .keyboard
        case "keyboard.chevron.compact.down": return .keyboardHide
        case "return": return .returnKey
        case "escape": return .escapeKey
        case "control": return .controlKey
        case "eject": return .ejectKey
        case "command": return .command
        // Documents, chat & formatting
        case "doc.text", "doc", "doc.plaintext": return .doc
        case "doc.text.fill", "doc.fill": return .docFilled
        case "doc.badge.arrow.up", "arrow.up.doc": return .docUpload
        case "arrow.down.doc", "arrow.down.doc.fill": return .arrowDownDoc
        case "doc.badge.gearshape": return .docGear
        case "doc.richtext": return .docRichtext
        case "doc.text.image": return .docTextImage
        case "doc.zipper": return .docZipper
        case "note.text": return .noteText
        case "bubble.left": return .bubbleLeft
        case "bubble.left.fill": return .bubbleLeftFilled
        case "bubble.left.and.bubble.right", "bubble.left.and.text.bubble.right": return .chatBubbles
        case "bubble.left.and.bubble.right.fill": return .chatBubblesFilled
        case "plus.bubble": return .chatAdd
        case "exclamationmark.bubble": return .chatWarning
        case "questionmark.bubble": return .chatQuestion
        case "questionmark.bubble.fill": return .chatQuestionFilled
        case "text.bubble": return .textBubble
        case "text.quote": return .quote
        case "text.alignleft": return .textAlignLeft
        case "text.cursor": return .textCursor
        case "text.insert": return .textInsert
        case "list.bullet.indent": return .indentList
        case "list.bullet": return .listBullet
        case "list.bullet.circle": return .listBulletCircle
        case "list.bullet.rectangle": return .listBulletRectangle
        case "tablecells": return .tablecells
        case "tablecells.badge.ellipsis": return .tablecellsBadgeEllipsis
        case "chevron.left.forwardslash.chevron.right": return .code
        case "curlybraces": return .braces
        case "archivebox": return .archiveBox
        case "archivebox.fill": return .archiveBoxFilled
        case "shippingbox": return .shippingBox
        case "shippingbox.fill": return .shippingBoxFilled
        // Media capture & creative
        case "camera": return .camera
        case "camera.fill": return .cameraFilled
        case "photo": return .photo
        case "photo.on.rectangle": return .photos
        case "photo.badge.plus": return .photoGenerate
        case "film": return .film
        case "video": return .videoCamera
        case "video.badge.plus": return .videoGenerate
        case "mountain.2": return .mountains
        case "cube": return .cube
        // Power, weather, time, people & categories
        case "bolt", "bolt.horizontal": return .bolt
        case "bolt.fill", "bolt.horizontal.fill": return .boltFilled
        case "bolt.horizontal.circle": return .boltCircle
        case "bolt.badge.checkmark": return .boltCheck
        case "speedometer": return .speedometer
        case "gauge.with.dots.needle.33percent", "tachometer": return .tachometer
        case "lightbulb": return .lightbulb
        case "lightbulb.fill": return .lightbulbFilled
        case "lightbulb.max": return .lightbulbMax
        case "sun.max": return .sun
        case "sun.max.fill": return .sunFilled
        case "moon": return .moon
        case "moon.fill": return .moonFilled
        case "moon.stars": return .moonStars
        case "hourglass": return .hourglass
        case "clock": return .clock
        case "clock.badge.exclamationmark": return .clockBadgeWarning
        case "timer": return .timer
        case "bell": return .bell
        case "bell.fill": return .bellFilled
        case "calendar": return .calendar
        case "calendar.badge.checkmark": return .calendarCheck
        case "calendar.badge.clock": return .calendarBadgeClock
        case "calendar.badge.minus": return .calendarBadgeMinus
        case "person": return .person
        case "person.fill": return .personFilled
        case "person.crop.circle.fill": return .personCropCircleFilled
        case "person.2": return .group
        case "person.2.fill": return .groupFilled
        case "person.2.circle.fill": return .groupCircleFilled
        case "person.badge.shield.checkmark": return .accountVerified
        case "hand.raised": return .hand
        case "hand.raised.fill": return .handFilled
        case "hand.raised.circle": return .handCircle
        case "hand.point.up.left": return .handPointUpLeft
        case "hand.point.up.left.fill": return .handPointUpLeftFilled
        case "paintbrush": return .brush
        case "paintbrush.pointed.fill": return .brushFilled
        case "paintpalette": return .palette
        case "paintpalette.fill": return .paletteFilled
        case "number.circle.fill": return .numberCircle
        case "character.bubble": return .translate
        case "heart": return .heart
        case "heart.fill": return .heartFilled
        case "banknote": return .banknote
        case "banknote.fill": return .banknoteFilled
        case "map": return .map
        case "map.fill": return .mapFilled
        case "book", "book.closed": return .book
        case "book.closed.fill": return .bookFilled
        case "star": return .star
        case "star.fill": return .starFilled
        case "percent": return .percent
        case "at": return .atSign
        case "scope": return .scope
        default: return nil
        }
    }

    /// Returns a template-rendered `UIImage` scaled cleanly for UIKit surfaces (menus, nav bar items),
    /// automatically selecting Regular or Bold weight unless overridden.
    static func uiImage(
        for systemName: String,
        pointSize: CGFloat,
        weight: PsycheIconWeight = PsycheIcon.systemIconWeight
    ) -> UIImage? {
        let canonical = fromSystemName(systemName)?.systemName ?? systemName
        return PsycheKeylineIcons.uiImage(forSystemName: canonical, pointSize: pointSize)
            ?? UIImage(systemName: canonical, withConfiguration: UIImage.SymbolConfiguration(
                pointSize: pointSize,
                weight: weight == .bold ? .bold : .regular
            ))
    }

    func uiImage(
        pointSize: CGFloat = 20,
        weight: PsycheIconWeight = PsycheIcon.systemIconWeight
    ) -> UIImage? {
        PsycheIcon.uiImage(for: systemName, pointSize: pointSize, weight: weight)
    }
}

/// The flat preview inside the app follows its appearance or the explicit icon choice.
struct PsycheAppIconPreview: View {
    @AppStorage("appIconMode") private var mode = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if mode == 2 || (mode != 1 && colorScheme == .dark) {
            Image("PsycheSereneIconDark")
                .resizable()
                .scaledToFit()
                .background(Color.black)
                .clipped()
        } else if let light = UIImage(named: "AppIcon60x60") {
            Image(uiImage: light).resizable().scaledToFit()
        } else {
            Image("PsycheSereneIconLight").resizable().scaledToFit()
        }
    }
}

/// A catalog glyph next to Dynamic Type text, sized with the same text style.
struct PsycheInlineIcon: View {
    let systemName: String
    @ScaledMetric private var size: CGFloat

    init(_ systemName: String, size: CGFloat = 17, relativeTo style: Font.TextStyle = .body) {
        self.systemName = systemName
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    var body: some View {
        PsycheIconView(systemName: systemName, size: size)
    }
}

/// Renders a native SF Symbol icon at an exact square point size,
/// automatically adapting to Dynamic Type Bold Text when active.
struct PsycheIconView: View {
    private let icon: PsycheIcon?
    private let fallbackSystemName: String?
    private let size: CGFloat
    private let fallbackWeight: Font.Weight
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(_ icon: PsycheIcon, size: CGFloat = 20) {
        self.icon = icon
        self.fallbackSystemName = nil
        self.size = size
        self.fallbackWeight = .regular
    }

    init(systemName: String, size: CGFloat = 20, fallbackWeight: Font.Weight = .regular) {
        self.icon = PsycheIcon.fromSystemName(systemName)
        self.fallbackSystemName = systemName
        self.size = size
        self.fallbackWeight = fallbackWeight
    }

    private var resolvedSystemName: String {
        icon?.systemName ?? fallbackSystemName ?? "questionmark.circle"
    }

    var body: some View {
        if let assetName = PsycheKeylineIcons.assetName(forSystemName: resolvedSystemName) {
            PsycheKeylineIconView(assetName: assetName, size: size)
        } else {
            Image(systemName: resolvedSystemName)
                .font(.system(size: size * 0.92, weight: legibilityWeight == .bold ? .bold : fallbackWeight))
                .frame(width: size, height: size)
        }
    }
}

/// Drop-in replacement for `SwiftUI.Label(..., systemImage:)` using native SF Symbols
/// with automatic Regular / Bold compensation inside menus, buttons, and toolbars.
struct PsycheLabel<Title: View>: View {
    private let icon: PsycheIcon?
    private let fallbackSystemName: String?
    private let iconSize: CGFloat?
    @ViewBuilder private let title: () -> Title
    @Environment(\.legibilityWeight) private var legibilityWeight
    @ScaledMetric(relativeTo: .body) private var defaultIconSize: CGFloat = 18

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.icon = icon
        self.fallbackSystemName = nil
        self.iconSize = iconSize
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.icon = icon
        self.fallbackSystemName = nil
        self.iconSize = iconSize
        self.title = { Text(titleKey) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.icon = PsycheIcon.fromSystemName(systemName)
        self.fallbackSystemName = systemName
        self.iconSize = iconSize
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.icon = PsycheIcon.fromSystemName(systemName)
        self.fallbackSystemName = systemName
        self.iconSize = iconSize
        self.title = { Text(titleKey) }
    }

    init(icon: PsycheIcon, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.icon = icon
        self.fallbackSystemName = nil
        self.iconSize = iconSize
        self.title = title
    }

    init(systemName: String, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.icon = PsycheIcon.fromSystemName(systemName)
        self.fallbackSystemName = systemName
        self.iconSize = iconSize
        self.title = title
    }

    private var resolvedSystemName: String {
        icon?.systemName ?? fallbackSystemName ?? "questionmark.circle"
    }

    var body: some View {
        SwiftUI.Label {
            title()
        } icon: {
            if let assetName = PsycheKeylineIcons.assetName(forSystemName: resolvedSystemName) {
                PsycheKeylineIconView(assetName: assetName, size: iconSize ?? defaultIconSize)
            } else if let iconSize {
                Image(systemName: resolvedSystemName)
                    .font(.system(size: iconSize * 0.92, weight: legibilityWeight == .bold ? .bold : .regular))
            } else {
                Image(systemName: resolvedSystemName)
            }
        }
    }
}

/// Colorful file-type vector icons (`Assets.xcassets/PsycheIcons/psyche_file_*.imageset`)
/// matching the attachment & file-browser icon taxonomy.
enum PsycheFileTypeIcon: String, CaseIterable {
    case folder = "psyche_mc_files"
    case pdf = "psyche_file_pdf"
    case word = "psyche_file_word"
    case doc = "psyche_file_doc"
    case excel = "psyche_file_excel"
    case sheet = "psyche_file_sheet"
    case ppt = "psyche_file_ppt"
    case slide = "psyche_file_slide"
    case photo = "psyche_file_photo"
    case code = "psyche_file_code"
    case archive = "psyche_file_archive"
    case audio = "psyche_file_audio"
    case video = "psyche_file_video"
    case generic = "psyche_file_generic"

    static func forExtension(_ ext: String) -> PsycheFileTypeIcon {
        switch ext.lowercased() {
        case "pdf":
            return .pdf
        case "doc", "docx":
            return .word
        case "pages", "rtf", "rtfd", "txt", "md", "markdown", "log":
            return .doc
        case "xls", "xlsx":
            return .excel
        case "csv", "tsv", "numbers":
            return .sheet
        case "ppt", "pptx":
            return .ppt
        case "key":
            return .slide
        case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "heic", "svg":
            return .photo
        case "swift", "py", "js", "ts", "jsx", "tsx", "c", "cpp", "cc", "h", "hpp",
             "rs", "go", "java", "kt", "rb", "php", "sh", "bash", "zsh",
             "html", "htm", "css", "scss", "sql", "json", "yaml", "yml", "toml", "xml", "plist":
            return .code
        case "zip", "tar", "gz", "bz2", "xz", "7z", "rar":
            return .archive
        case "mp3", "m4a", "wav", "aac", "ogg", "flac":
            return .audio
        case "mp4", "mov", "m4v", "avi", "mkv", "webm":
            return .video
        default:
            return .generic
        }
    }

    static func forFileName(_ fileName: String, isDirectory: Bool = false) -> PsycheFileTypeIcon {
        if isDirectory { return .folder }
        return forExtension((fileName as NSString).pathExtension)
    }
}

/// Renders a colorful file-type vector SVG at an exact point size.
struct PsycheFileTypeIconView: View {
    let icon: PsycheFileTypeIcon
    let size: CGFloat

    init(_ icon: PsycheFileTypeIcon, size: CGFloat = 24) {
        self.icon = icon
        self.size = size
    }

    init(fileName: String, isDirectory: Bool = false, size: CGFloat = 24) {
        self.icon = PsycheFileTypeIcon.forFileName(fileName, isDirectory: isDirectory)
        self.size = size
    }

    init(fileExtension: String, size: CGFloat = 24) {
        self.icon = PsycheFileTypeIcon.forExtension(fileExtension)
        self.size = size
    }

    var body: some View {
        Image(icon.rawValue)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}
