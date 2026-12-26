import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// Stable app identifiers. The lookup key is shared by SwiftUI and UIKit.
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
    case composerSend = "psyche_composer_send"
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
    case groupChat = "psyche_group_chat"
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
    case navEnvironment = "psyche_nav_environment"
    case navCloudSync = "psyche_nav_cloud_sync"
    case navBackup = "psyche_nav_backup"
    case navStorage = "psyche_nav_storage"
    case navFeedback = "psyche_nav_feedback"
    case navOpenBrowser = "psyche_nav_open_browser"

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
        case .mcp: return "mcp"
        case .mcpFilled: return "mcp"
        case .layers: return "square.3.layers.3d"
        case .globe: return "globe"
        case .globeFilled: return "globe.americas.fill"
        case .wrench: return "wrench"
        case .bot: return "bot"
        case .sparkles: return "sparkles"
        case .sparklesFilled: return "sparkles"
        case .brain: return "brain"
        case .brainOutline: return "brain"
        case .thinking: return "thinking"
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
        case .composerSend: return "composer.send"
        case .arrowUp: return "arrow.up"
        case .stop: return "stop"
        case .stopFilled: return "stop.fill"
        case .ellipsis: return "ellipsis"
        case .copy: return "doc.on.doc"
        case .copyFilled: return "doc.on.doc.fill"
        case .refresh: return "arrow.clockwise"
        case .sync: return "arrow.triangle.2.circlepath"
        case .syncCcw: return "arrow.trianglehead.2.counterclockwise"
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
        case .groupChat: return "group.chat"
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
        case .navMcp: return "mcp"
        case .navBrowser: return "safari"
        case .navTools: return "wrench.and.screwdriver"
        case .navSubAgents: return "sparkles.rectangle.stack"
        case .navSoul: return "bot.soul"
        case .navMemory: return "brain.head.profile"
        case .navProviders: return "server.rack"
        case .navUsage: return "chart.line.uptrend.xyaxis"
        case .navAlarms: return "alarm"
        case .navCustomize: return "slider.custom"
        case .navAppearance: return "paintbrush"
        case .navEnvironment: return "terminal.environment"
        case .navCloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .navBackup: return "externaldrive.badge.timemachine"
        case .navStorage: return "externaldrive"
        case .navFeedback: return "envelope"
        case .navOpenBrowser: return "safari.open"
        }
    }

    #if canImport(UIKit)
    static func uiImage(for systemName: String, pointSize: CGFloat) -> UIImage? {
        PsycheKeylineIcons.uiImage(forSystemName: systemName, pointSize: PsycheIconMetrics.side(pointSize))
    }

    func uiImage(pointSize: CGFloat = PsycheIconMetrics.menu) -> UIImage? {
        Self.uiImage(for: systemName, pointSize: pointSize)
    }
    #endif
}

#if canImport(UIKit)
/// The flat preview inside the app follows its appearance.
struct PsycheAppIconPreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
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

    init(_ systemName: String, size: CGFloat = PsycheIconMetrics.inline, relativeTo style: Font.TextStyle = .body) {
        self.systemName = systemName
        _size = ScaledMetric(wrappedValue: PsycheIconMetrics.side(size), relativeTo: style)
    }

    var body: some View {
        PsycheIconView(systemName: systemName, scaledSize: size)
    }
}

struct PsycheIconView: View {
    private let assetName: String
    private let size: CGFloat

    init(_ icon: PsycheIcon, size: CGFloat? = nil) {
        self.init(systemName: icon.systemName, size: size)
    }

    init(systemName: String, size: CGFloat? = nil) {
        let side = size.map(PsycheIconMetrics.side) ?? PsycheIconMetrics.defaultSide(for: systemName)
        self.init(systemName: systemName, scaledSize: side)
    }

    fileprivate init(systemName: String, scaledSize: CGFloat) {
        self.assetName = PsycheKeylineIcons.assetName(forSystemName: systemName)
        self.size = scaledSize
    }

    var body: some View {
        PsycheKeylineIconView(assetName: assetName, size: size)
    }
}

struct PsycheLabel<Title: View>: View {
    private let systemName: String
    private let iconSize: CGFloat?
    @ViewBuilder private let title: () -> Title
    @ScaledMetric(relativeTo: .body) private var defaultIconSize: CGFloat = PsycheIconMetrics.menu

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, icon: PsycheIcon, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(titleKey) }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(String(title)) }
    }

    init(_ titleKey: LocalizedStringKey, systemName: String, iconSize: CGFloat? = nil) where Title == Text {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = { Text(titleKey) }
    }

    init(icon: PsycheIcon, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.systemName = icon.systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = title
    }

    init(systemName: String, iconSize: CGFloat? = nil, @ViewBuilder title: @escaping () -> Title) {
        self.systemName = systemName
        self.iconSize = iconSize.map(PsycheIconMetrics.side)
        self.title = title
    }

    var body: some View {
        SwiftUI.Label {
            title()
        } icon: {
            PsycheIconView(systemName: systemName, scaledSize: iconSize ?? defaultIconSize)
        }
    }
}

#endif

/// File types have both a tintable template and an original-color counterpart.
enum PsycheFileTypeIcon: String, CaseIterable {
    case folder = "keyline_folder"
    case pdf = "keyline_file_pdf"
    case word = "keyline_file_doc"
    case doc = "keyline_file_text"
    case excel = "keyline_file_xls"
    case sheet = "keyline_file_spreadsheet"
    case ppt = "keyline_file_ppt"
    case slide = "keyline_file_key"
    case photo = "keyline_file_image"
    case code = "keyline_file_code"
    case archive = "keyline_file_zip"
    case audio = "keyline_file_audio"
    case video = "keyline_file_video"
    case generic = "keyline_file"

    var colorAssetName: String { rawValue + "_color" }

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
        case "swift", "m", "mm", "py", "js", "ts", "jsx", "tsx", "c", "cpp", "cc", "h", "hpp",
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

#if canImport(UIKit)
struct PsycheFileTypeIconView: View {
    let icon: PsycheFileTypeIcon
    let size: CGFloat

    init(_ icon: PsycheFileTypeIcon, scaledSize: CGFloat) {
        self.icon = icon
        self.size = scaledSize
    }

    init(_ icon: PsycheFileTypeIcon, size: CGFloat = PsycheIconMetrics.file) {
        self.init(icon, scaledSize: PsycheIconMetrics.side(size))
    }

    init(fileName: String, isDirectory: Bool = false, size: CGFloat = PsycheIconMetrics.file) {
        self.init(.forFileName(fileName, isDirectory: isDirectory), size: size)
    }

    init(fileExtension: String, size: CGFloat = PsycheIconMetrics.file) {
        self.init(.forExtension(fileExtension), size: size)
    }

    var body: some View {
        PsycheKeylineIconView(assetName: icon.colorAssetName, size: size, renderingMode: .original)
    }
}
#endif
