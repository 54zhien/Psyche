# Psyche App Icon System Specification

Unified 24x24 optical vector icon system (`342` monochrome dual-weight pairs, `12` multicolor Explore illustrations, `13` file-type badges, and `23` AgentWidget pairs = `709` exported SVG `<symbol>` entries).

## 1. Optical Grid & Keyline Shapes (24x24px Artboard)

All glyphs sit within a `2px–3px` optical live margin inside the `24x24px` (`[3.0..21.0]`) viewBox so optical weight matches across circular, square, landscape, and portrait silhouettes:

| Keyline | Dimensions (pt) | Live Margin | Applied Family Examples |
| --- | --- | --- | --- |
| **Circle** | Radius `9.0` (`d=18.0`) Reg `8.8` / Bold `9.0` | `3.0` | `circle`, `clock`, `info_circle`, `arrow_*_circle`, `person_crop_circle` |
| **Square** | `16.4 x 16.4` (`rx=4.0`) | `3.8` | `note_text`, `checkmark_square`, `app_badge`, `qr_code` |
| **Landscape Rect** | `18.0 x 14.0` (`rx=4.0`) | `3.0 / 5.0` | `drawer`, `photo`, `video`, `picture_in_picture`, `safari_card` |
| **Portrait Rect** | `14.4 x 18.0` (`rx=3.0`) | `4.8 / 3.0` | `doc_*`, `server_rack`, `calendar`, `iphone` |

## 2. Stroke Weights, Radii & Clearance Tokens

| Token Layer | Regular Mode | Bold Mode | Semantic Role |
| --- | --- | --- | --- |
| `sw` (Primary Contour) | `1.65pt` | `2.25pt` | Outer frames, single-contour silhouettes |
| `sw_detail` (Medium Contour) | `1.50pt` | `1.90pt` | Secondary forms, inner chevrons, medium badges |
| `sw_thin` (Sub-Detail) | `1.35pt` | `1.70pt` | Hairline creases, small inner accents, calendar rules |
| Stroke Caps / Joins | `round` / `round` | `round` / `round` | Zero sharp unrounded `L->L` corners (`>16°` count = `0`) |
| Corner Radii | `RX_OUTER=4.0`, `RX_CARD=3.0`, `RX_SUB=2.0`, `RX_MICRO=1.2` | Same | Concentric outer-to-inner radius alignment |
| Turn Radii | `R_TURN_LG=2.6`, `R_TURN=1.5`, `R_TURN_SM=1.2` | Same | Soft chevron, corner-cut, and elbow smoothing |
| Minimum Non-Touching Bold Clearance | `>= 1.45pt` (`gap = d_center - r_a - r_b`) | Same | Prevents ink plugging at 16px XS and Dynamic Type Bold |

## 3. Scale Matrix & Application Mapping

| Size Token | Rendered Size | Optical Weight Guidance | App Surface Mapping |
| --- | --- | --- | --- |
| **XS** | `16px` (`12–16px` inline) | Single primary silhouette, open apertures, `>= 1.45pt` Bold clear gap verified on contact sheets | Inline status chips, compact badges, trailing row chevrons, tool tags |
| **S** | `20px` | Balanced secondary UI weight (`sw_detail` accents clearly legible) | Toolbar items, secondary buttons, list item leading icons, Inspector rows |
| **M** | `24px` | Canonical native 1:1 design scale (`Regular` default, `Bold` for Accessibility Bold Text) | Primary navigation bar, tab bar (`.outline` idle / `.filled` selected), compose tray |
| **L** | `32px` | Feature badges, agent cards, Explore cards (`mc_*` gradients active) | Explore cards, empty-state headers, AgentWidget mid tiles |
| **XL** | `48px+` | Hero decorative headers (`preserves-vector-representation` scales cleanly) | Empty states, onboarding feature callouts, large sheet headers |

## 4. iOS & Web Delivery Artifacts

- **Xcode Asset Catalog (App)**: `src/ios/Assets.xcassets/PsycheIcons/*.imageset` — `preserves-vector-representation: true`, monochrome icons configured with `template-rendering-intent: template` (`Regular` `<name>.svg` + `Bold` `<name>_bold.svg`), multicolor & file-type icons configured with `light` / `dark` appearances.
- **Xcode Widget Catalog**: `src/ios/AgentWidget/AgentWidgetIcons.xcassets/*.imageset` — `23` pairs (`46` imagesets) compiled directly from the same generator.
- **Master Sheet (Figma / Vector Inspection)**: `branding/psyche-icons-sheet.svg` — organized artboard layout of all Regular & Bold glyphs.
- **SVG `<symbol>` Sprite Sheet**: `branding/psyche-icons-sprite.svg` — ready for docs/web embedding via `<svg><use href="#icon-..."/></svg>`.
- **Swift Bridge**: `src/ios/Views/DesignSystem/PsycheIcons.swift` (`PsycheIcon` enum, `368` cases checked with `0` unused cases; standalone `ThinkingIcon` = `psyche_thinking`, `TerminalCircle` = `psyche_terminal_circle`).

## 5. Accessibility & Usage Rules

1. **Touch Targets**: Interactive icon buttons MUST maintain a minimum `44 x 44pt` hit frame (`24px` icon centered inside at least `10px` padding on each side).
2. **Screen Readers / VoiceOver**: Standalone interactive icons MUST provide a localized `accessibilityLabel` (SwiftUI `Label` or `.accessibilityLabel(...)`). Decorative icons paired next to visible text labels MUST mark `.accessibilityHidden(true)` (`aria-hidden="true"` on web).
3. **Template Tinting & Contrast**: Never bake hard dark strokes for active/Dark Mode UI; render monochrome symbols as `template` / `currentColor` against semantic system labels ensuring >= `4.5:1` / `3:1` UI contrast in both Light and Dark themes.
4. **Selection State Discipline**: Use linear stroke outline variants (`outline`) for inactive states and `.filled` (`-filled`) variants strictly for active/selected tab, pin, shield, or toggle indicators.

## 6. Taxonomy Catalog (`icon-[category]-[name]-[variant]`)

| Category | Count | Scope |
| --- | ---: | --- |
| `navigation` | 69 | Dual-weight mono & asset entries |
| `action` | 72 | Dual-weight mono & asset entries |
| `content` | 81 | Dual-weight mono & asset entries |
| `communication` | 19 | Dual-weight mono & asset entries |
| `social` | 7 | Dual-weight mono & asset entries |
| `status` | 63 | Dual-weight mono & asset entries |
| `file` | 37 | Dual-weight mono & asset entries |
| `device` | 19 | Dual-weight mono & asset entries |

### `navigation` (69)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-navigation-arrow-clockwise-circle-outline` | `psyche_arrow_clockwise_circle` | `arrowClockwiseCircle` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-circle-filled` | `psyche_arrow_down_circle_filled` | `arrowDownCircleFilled` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-circle-outline` | `psyche_arrow_down_circle` | `arrowDownCircle` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-doc-outline` | `psyche_arrow_down_doc` | `arrowDownDoc` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-outline` | `psyche_arrow_down` | `arrowDown` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-to-line-compact-outline` | `psyche_arrow_down_to_line_compact` | `arrowDownToLineCompact` | mono (reg+bold) | — |
| `icon-navigation-arrow-down-to-line-outline` | `psyche_arrow_down_to_line` | `arrowDownToLine` | mono (reg+bold) | — |
| `icon-navigation-arrow-left-right-square-outline` | `psyche_arrow_left_right_square` | `arrowLeftRightSquare` | mono (reg+bold) | — |
| `icon-navigation-arrow-right-circle-outline` | `psyche_arrow_right_circle` | `arrowRightCircle` | mono (reg+bold) | — |
| `icon-navigation-arrow-right-outline` | `psyche_arrow_right` | `arrowRight` | mono (reg+bold) | — |
| `icon-navigation-arrow-right-to-line-outline` | `psyche_arrow_right_to_line` | `arrowRightToLine` | mono (reg+bold) | — |
| `icon-navigation-arrow-triangle-swap-outline` | `psyche_arrow_triangle_swap` | `arrowTriangleSwap` | mono (reg+bold) | — |
| `icon-navigation-arrow-turn-down-left-outline` | `psyche_arrow_turn_down_left` | `arrowTurnDownLeft` | mono (reg+bold) | — |
| `icon-navigation-arrow-turn-right-down-outline` | `psyche_arrow_turn_right_down` | `arrowTurnRightDown` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-arrow-down-circle-outline` | `psyche_arrow_up_arrow_down_circle` | `arrowUpArrowDownCircle` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-arrow-down-outline` | `psyche_arrow_up_arrow_down` | `arrowUpArrowDown` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-circle-filled` | `psyche_arrow_up_circle_filled` | `arrowUpCircleFilled` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-circle-outline` | `psyche_arrow_up_circle` | `arrowUpCircle` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-forward-app-outline` | `psyche_arrow_up_forward_app` | `arrowUpForwardApp` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-left-outline` | `psyche_arrow_up_left` | `arrowUpLeft` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-message-outline` | `psyche_arrow_up_message` | `arrowUpMessage` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-outline` | `psyche_arrow_up` | `arrowUp` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-right-outline` | `psyche_arrow_up_right` | `arrowUpRight` | mono (reg+bold) | — |
| `icon-navigation-arrow-up-to-line-outline` | `psyche_arrow_up_to_line` | `arrowUpToLine` | mono (reg+bold) | — |
| `icon-navigation-arrowshape-turn-up-left-filled` | `psyche_arrowshape_turn_up_left_filled` | `arrowshapeTurnUpLeftFilled` | mono (reg+bold) | — |
| `icon-navigation-branch-outline` | `psyche_branch` | `branch` | mono (reg+bold) | — |
| `icon-navigation-chevron-down-outline` | `psyche_chevron_down` | `chevronDown` | mono (reg+bold) | — |
| `icon-navigation-chevron-left-outline` | `psyche_chevron_left` | `chevronLeft` | mono (reg+bold) | — |
| `icon-navigation-chevron-right-outline` | `psyche_chevron_right` | `chevronRight` | mono (reg+bold) | — |
| `icon-navigation-chevron-up-down-outline` | `psyche_chevron_up_down` | `chevronUpDown` | mono (reg+bold) | — |
| `icon-navigation-chevron-up-outline` | `psyche_chevron_up` | `chevronUp` | mono (reg+bold) | — |
| `icon-navigation-collapse-outline` | `psyche_collapse` | `collapse` | mono (reg+bold) | — |
| `icon-navigation-drawer-outline` | `psyche_drawer` | `drawer` | mono (reg+bold) | — |
| `icon-navigation-expand-outline` | `psyche_expand` | `expand` | mono (reg+bold) | — |
| `icon-navigation-external-link-outline` | `psyche_external_link` | `externalLink` | mono (reg+bold) | — |
| `icon-navigation-home-filled` | `psyche_home_filled` | `homeFilled` | mono (reg+bold) | — |
| `icon-navigation-home-outline` | `psyche_home` | `home` | mono (reg+bold) | — |
| `icon-navigation-horizontal-range-outline` | `psyche_horizontal_range` | `horizontalRange` | mono (reg+bold) | — |
| `icon-navigation-list-bullet-circle-outline` | `psyche_list_bullet_circle` | `listBulletCircle` | mono (reg+bold) | Yes |
| `icon-navigation-list-bullet-outline` | `psyche_list_bullet` | `listBullet` | mono (reg+bold) | — |
| `icon-navigation-list-bullet-rectangle-outline` | `psyche_list_bullet_rectangle` | `listBulletRectangle` | mono (reg+bold) | — |
| `icon-navigation-map-filled` | `psyche_map_filled` | `mapFilled` | mono (reg+bold) | — |
| `icon-navigation-map-outline` | `psyche_map` | `map` | mono (reg+bold) | — |
| `icon-navigation-more-filled` | `psyche_more_filled` | `moreFilled` | mono (reg+bold) | — |
| `icon-navigation-more-outline` | `psyche_more` | `more` | mono (reg+bold) | — |
| `icon-navigation-nav-alarms-outline` | `psyche_nav_alarms` | `navAlarms` | mono (reg+bold) | — |
| `icon-navigation-nav-appearance-outline` | `psyche_nav_appearance` | `navAppearance` | mono (reg+bold) | — |
| `icon-navigation-nav-backup-outline` | `psyche_nav_backup` | `navBackup` | mono (reg+bold) | — |
| `icon-navigation-nav-browser-outline` | `psyche_nav_browser` | `navBrowser` | mono (reg+bold) | Yes |
| `icon-navigation-nav-cloud-sync-outline` | `psyche_nav_cloud_sync` | `navCloudSync` | mono (reg+bold) | — |
| `icon-navigation-nav-customize-outline` | `psyche_nav_customize` | `navCustomize` | mono (reg+bold) | — |
| `icon-navigation-nav-environment-outline` | `psyche_nav_environment` | `navEnvironment` | mono (reg+bold) | — |
| `icon-navigation-nav-feedback-outline` | `psyche_nav_feedback` | `navFeedback` | mono (reg+bold) | — |
| `icon-navigation-nav-files-outline` | `psyche_nav_files` | `navFiles` | mono (reg+bold) | — |
| `icon-navigation-nav-mcp-outline` | `psyche_nav_mcp` | `navMcp` | mono (reg+bold) | — |
| `icon-navigation-nav-memory-outline` | `psyche_nav_memory` | `navMemory` | mono (reg+bold) | Yes |
| `icon-navigation-nav-open-browser-outline` | `psyche_nav_open_browser` | `navOpenBrowser` | mono (reg+bold) | — |
| `icon-navigation-nav-providers-outline` | `psyche_nav_providers` | `navProviders` | mono (reg+bold) | — |
| `icon-navigation-nav-skills-outline` | `psyche_nav_skills` | `navSkills` | mono (reg+bold) | — |
| `icon-navigation-nav-soul-outline` | `psyche_nav_soul` | `navSoul` | mono (reg+bold) | — |
| `icon-navigation-nav-storage-outline` | `psyche_nav_storage` | `navStorage` | mono (reg+bold) | — |
| `icon-navigation-nav-sub-agents-outline` | `psyche_nav_sub_agents` | `navSubAgents` | mono (reg+bold) | — |
| `icon-navigation-nav-terminal-outline` | `psyche_nav_terminal` | `navTerminal` | mono (reg+bold) | Yes |
| `icon-navigation-nav-tools-outline` | `psyche_nav_tools` | `navTools` | mono (reg+bold) | — |
| `icon-navigation-nav-usage-outline` | `psyche_nav_usage` | `navUsage` | mono (reg+bold) | — |
| `icon-navigation-route-split-outline` | `psyche_route_split` | `routeSplit` | mono (reg+bold) | — |
| `icon-navigation-tablecells-badge-ellipsis-outline` | `psyche_tablecells_badge_ellipsis` | `tablecellsBadgeEllipsis` | mono (reg+bold) | — |
| `icon-navigation-tablecells-outline` | `psyche_tablecells` | `tablecells` | mono (reg+bold) | — |
| `icon-navigation-viewport-outline` | `psyche_viewport` | `viewport` | mono (reg+bold) | — |

### `action` (72)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-action-brush-filled` | `psyche_brush_filled` | `brushFilled` | mono (reg+bold) | — |
| `icon-action-brush-outline` | `psyche_brush` | `brush` | mono (reg+bold) | — |
| `icon-action-calendar-badge-minus-outline` | `psyche_calendar_badge_minus` | `calendarBadgeMinus` | mono (reg+bold) | — |
| `icon-action-checkmark-seal-filled` | `psyche_checkmark_seal_filled` | `checkmarkSealFilled` | mono (reg+bold) | — |
| `icon-action-checkmark-seal-outline` | `psyche_checkmark_seal` | `checkmarkSeal` | mono (reg+bold) | — |
| `icon-action-close-circle-filled` | `psyche_close_circle_filled` | `closeCircleFilled` | mono (reg+bold) | — |
| `icon-action-close-circle-outline` | `psyche_close_circle` | `closeCircle` | mono (reg+bold) | — |
| `icon-action-close-outline` | `psyche_close` | `close` | mono (reg+bold) | — |
| `icon-action-cloud-download-outline` | `psyche_cloud_download` | `cloudDownload` | mono (reg+bold) | — |
| `icon-action-cloud-sync-outline` | `psyche_cloud_sync` | `cloudSync` | mono (reg+bold) | — |
| `icon-action-cloud-upload-outline` | `psyche_cloud_upload` | `cloudUpload` | mono (reg+bold) | — |
| `icon-action-compose-outline` | `psyche_compose` | `compose` | mono (reg+bold) | — |
| `icon-action-copy-filled` | `psyche_copy_filled` | `copyFilled` | mono (reg+bold) | — |
| `icon-action-copy-outline` | `psyche_copy` | `copy` | mono (reg+bold) | — |
| `icon-action-cycle-outline` | `psyche_cycle` | `cycle` | mono (reg+bold) | — |
| `icon-action-delete-left-filled` | `psyche_delete_left_filled` | `deleteLeftFilled` | mono (reg+bold) | — |
| `icon-action-download-outline` | `psyche_download` | `download` | mono (reg+bold) | — |
| `icon-action-ellipsis-circle-outline` | `psyche_ellipsis_circle` | `ellipsisCircle` | mono (reg+bold) | Yes |
| `icon-action-ellipsis-outline` | `psyche_ellipsis` | `ellipsis` | mono (reg+bold) | — |
| `icon-action-hand-circle-outline` | `psyche_hand_circle` | `handCircle` | mono (reg+bold) | — |
| `icon-action-hand-filled` | `psyche_hand_filled` | `handFilled` | mono (reg+bold) | — |
| `icon-action-hand-outline` | `psyche_hand` | `hand` | mono (reg+bold) | — |
| `icon-action-link-outline` | `psyche_link` | `link` | mono (reg+bold) | — |
| `icon-action-mic-and-signal-meter-outline` | `psyche_mic_and_signal_meter` | `micAndSignalMeter` | mono (reg+bold) | — |
| `icon-action-mic-filled` | `psyche_mic_filled` | `micFilled` | mono (reg+bold) | — |
| `icon-action-mic-outline` | `psyche_mic` | `mic` | mono (reg+bold) | — |
| `icon-action-mic-slash-filled` | `psyche_mic_slash_filled` | `micSlashFilled` | mono (reg+bold) | — |
| `icon-action-minus-circle-filled` | `psyche_minus_circle_filled` | `minusCircleFilled` | mono (reg+bold) | — |
| `icon-action-minus-circle-outline` | `psyche_minus_circle` | `minusCircle` | mono (reg+bold) | — |
| `icon-action-paperplane-outline` | `psyche_paperplane` | `paperplane` | mono (reg+bold) | — |
| `icon-action-pause-circle-filled` | `psyche_pause_circle_filled` | `pauseCircleFilled` | mono (reg+bold) | — |
| `icon-action-pause-circle-outline` | `psyche_pause_circle` | `pauseCircle` | mono (reg+bold) | — |
| `icon-action-pause-filled` | `psyche_pause_filled` | `pauseFilled` | mono (reg+bold) | — |
| `icon-action-pause-outline` | `psyche_pause` | `pause` | mono (reg+bold) | — |
| `icon-action-pencil-line-outline` | `psyche_pencil_line` | `pencilLine` | mono (reg+bold) | Yes |
| `icon-action-pencil-outline` | `psyche_pencil` | `pencil` | mono (reg+bold) | — |
| `icon-action-pencil-slash` | `psyche_pencil_slash` | `pencilSlash` | mono (reg+bold) | — |
| `icon-action-pin-filled` | `psyche_pin_filled` | `pinFilled` | mono (reg+bold) | — |
| `icon-action-pin-off` | `psyche_pin_off` | `pinOff` | mono (reg+bold) | — |
| `icon-action-pin-outline` | `psyche_pin` | `pin` | mono (reg+bold) | — |
| `icon-action-play-circle-filled` | `psyche_play_circle_filled` | `playCircleFilled` | mono (reg+bold) | — |
| `icon-action-play-circle-outline` | `psyche_play_circle` | `playCircle` | mono (reg+bold) | — |
| `icon-action-play-filled` | `psyche_play_filled` | `playFilled` | mono (reg+bold) | — |
| `icon-action-play-outline` | `psyche_play` | `play` | mono (reg+bold) | — |
| `icon-action-plus-circle-filled` | `psyche_plus_circle_filled` | `plusCircleFilled` | mono (reg+bold) | — |
| `icon-action-plus-circle-outline` | `psyche_plus_circle` | `plusCircle` | mono (reg+bold) | — |
| `icon-action-plus-outline` | `psyche_plus` | `plus` | mono (reg+bold) | — |
| `icon-action-rectangle-stack-badge-plus-outline` | `psyche_rectangle_stack_badge_plus` | `rectangleStackBadgePlus` | mono (reg+bold) | — |
| `icon-action-refresh-outline` | `psyche_refresh` | `refresh` | mono (reg+bold) | — |
| `icon-action-repeat-cycle-outline` | `psyche_repeat_cycle` | `repeatCycle` | mono (reg+bold) | — |
| `icon-action-restore-outline` | `psyche_restore` | `restore` | mono (reg+bold) | — |
| `icon-action-search-outline` | `psyche_search` | `search` | mono (reg+bold) | — |
| `icon-action-share-outline` | `psyche_share` | `share` | mono (reg+bold) | — |
| `icon-action-shipping-box-filled` | `psyche_shipping_box_filled` | `shippingBoxFilled` | mono (reg+bold) | — |
| `icon-action-shipping-box-outline` | `psyche_shipping_box` | `shippingBox` | mono (reg+bold) | — |
| `icon-action-sliders-outline` | `psyche_sliders` | `sliders` | mono (reg+bold) | — |
| `icon-action-stop-circle-filled` | `psyche_stop_circle_filled` | `stopCircleFilled` | mono (reg+bold) | — |
| `icon-action-stop-circle-outline` | `psyche_stop_circle` | `stopCircle` | mono (reg+bold) | — |
| `icon-action-stop-filled` | `psyche_stop_filled` | `stopFilled` | mono (reg+bold) | — |
| `icon-action-stop-outline` | `psyche_stop` | `stop` | mono (reg+bold) | — |
| `icon-action-sync-ccw-outline` | `psyche_sync_ccw` | `syncCcw` | mono (reg+bold) | — |
| `icon-action-sync-outline` | `psyche_sync` | `sync` | mono (reg+bold) | — |
| `icon-action-translate-outline` | `psyche_translate` | `translate` | mono (reg+bold) | — |
| `icon-action-trash-filled` | `psyche_trash_filled` | `trashFilled` | mono (reg+bold) | — |
| `icon-action-trash-outline` | `psyche_trash` | `trash` | mono (reg+bold) | — |
| `icon-action-trash-slash` | `psyche_trash_slash` | `trashSlash` | mono (reg+bold) | — |
| `icon-action-tray-and-arrow-down-outline` | `psyche_tray_and_arrow_down` | `trayAndArrowDown` | mono (reg+bold) | — |
| `icon-action-undo-outline` | `psyche_undo` | `undo` | mono (reg+bold) | — |
| `icon-action-upload-outline` | `psyche_upload` | `upload` | mono (reg+bold) | — |
| `icon-action-x-circle-outline` | `psyche_x_circle` | `xCircle` | mono (reg+bold) | — |
| `icon-action-xmark-bin-outline` | `psyche_xmark_bin` | `xmarkBin` | mono (reg+bold) | — |
| `icon-action-xmark-octagon-filled` | `psyche_xmark_octagon_filled` | `xmarkOctagonFilled` | mono (reg+bold) | — |

### `content` (81)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-content-account-verified-outline` | `psyche_account_verified` | `accountVerified` | mono (reg+bold) | — |
| `icon-content-alert-mark-outline` | `psyche_alert_mark` | `alertMark` | mono (reg+bold) | — |
| `icon-content-ant-outline` | `psyche_ant` | `ant` | mono (reg+bold) | — |
| `icon-content-apple-logo-outline` | `psyche_apple_logo` | `appleLogo` | mono (reg+bold) | — |
| `icon-content-archive-box-filled` | `psyche_archive_box_filled` | `archiveBoxFilled` | mono (reg+bold) | — |
| `icon-content-archive-box-outline` | `psyche_archive_box` | `archiveBox` | mono (reg+bold) | — |
| `icon-content-backward-end-filled` | `psyche_backward_end_filled` | `backwardEndFilled` | mono (reg+bold) | — |
| `icon-content-banknote-filled` | `psyche_banknote_filled` | `banknoteFilled` | mono (reg+bold) | — |
| `icon-content-banknote-outline` | `psyche_banknote` | `banknote` | mono (reg+bold) | — |
| `icon-content-bot-outline` | `psyche_bot` | `bot` | mono (reg+bold) | — |
| `icon-content-braces-outline` | `psyche_braces` | `braces` | mono (reg+bold) | — |
| `icon-content-brain-outline` | `psyche_brain` | `brain` | mono (reg+bold) | — |
| `icon-content-brain-outline-outline` | `psyche_brain_outline` | `brainOutline` | mono (reg+bold) | — |
| `icon-content-bubble-left-filled` | `psyche_bubble_left_filled` | `bubbleLeftFilled` | mono (reg+bold) | Yes |
| `icon-content-bubble-left-outline` | `psyche_bubble_left` | `bubbleLeft` | mono (reg+bold) | Yes |
| `icon-content-calendar-check-outline` | `psyche_calendar_check` | `calendarCheck` | mono (reg+bold) | — |
| `icon-content-calendar-outline` | `psyche_calendar` | `calendar` | mono (reg+bold) | — |
| `icon-content-camera-filled` | `psyche_camera_filled` | `cameraFilled` | mono (reg+bold) | — |
| `icon-content-camera-outline` | `psyche_camera` | `camera` | mono (reg+bold) | — |
| `icon-content-check-circle-filled` | `psyche_check_circle_filled` | `checkCircleFilled` | mono (reg+bold) | Yes |
| `icon-content-check-circle-outline` | `psyche_check_circle` | `checkCircle` | mono (reg+bold) | — |
| `icon-content-check-outline` | `psyche_check` | `check` | mono (reg+bold) | — |
| `icon-content-checkbox-checked-filled` | `psyche_checkbox_checked_filled` | `checkboxCheckedFilled` | mono (reg+bold) | — |
| `icon-content-checkbox-unchecked-outline` | `psyche_checkbox_unchecked` | `checkboxUnchecked` | mono (reg+bold) | — |
| `icon-content-circle-filled` | `psyche_circle_filled` | `circleFilled` | mono (reg+bold) | — |
| `icon-content-circle-outline` | `psyche_circle` | `circle` | mono (reg+bold) | — |
| `icon-content-cloud-filled` | `psyche_cloud_filled` | `cloudFilled` | mono (reg+bold) | — |
| `icon-content-cloud-outline` | `psyche_cloud` | `cloud` | mono (reg+bold) | — |
| `icon-content-command-outline` | `psyche_command` | `command` | mono (reg+bold) | — |
| `icon-content-cube-outline` | `psyche_cube` | `cube` | mono (reg+bold) | — |
| `icon-content-diamond-outline` | `psyche_diamond` | `diamond` | mono (reg+bold) | — |
| `icon-content-dictation-outline` | `psyche_dictation` | `dictation` | mono (reg+bold) | — |
| `icon-content-film-outline` | `psyche_film` | `film` | mono (reg+bold) | — |
| `icon-content-forward-end-filled` | `psyche_forward_end_filled` | `forwardEndFilled` | mono (reg+bold) | — |
| `icon-content-forward-end-outline` | `psyche_forward_end` | `forwardEnd` | mono (reg+bold) | — |
| `icon-content-globe-filled` | `psyche_globe_filled` | `globeFilled` | mono (reg+bold) | — |
| `icon-content-globe-outline` | `psyche_globe` | `globe` | mono (reg+bold) | Yes |
| `icon-content-gobackward-10-outline` | `psyche_gobackward_10` | `gobackward10` | mono (reg+bold) | — |
| `icon-content-heart-filled` | `psyche_heart_filled` | `heartFilled` | mono (reg+bold) | — |
| `icon-content-heart-outline` | `psyche_heart` | `heart` | mono (reg+bold) | — |
| `icon-content-indent-list-outline` | `psyche_indent_list` | `indentList` | mono (reg+bold) | — |
| `icon-content-layers-outline` | `psyche_layers` | `layers` | mono (reg+bold) | — |
| `icon-content-mc-agents-color` | `psyche_mc_agents` | `subAgents` | color (light/dark) | — |
| `icon-content-mc-alarms-color` | `psyche_mc_alarms` | `alarms` | color (light/dark) | — |
| `icon-content-mc-browser-color` | `psyche_mc_browser` | `browser` | color (light/dark) | — |
| `icon-content-mc-files-color` | `psyche_mc_files` | `folder` | color (light/dark) | — |
| `icon-content-mc-mcp-color` | `psyche_mc_mcp` | `mcp` | color (light/dark) | — |
| `icon-content-mc-memory-color` | `psyche_mc_memory` | `memory` | color (light/dark) | — |
| `icon-content-mc-providers-color` | `psyche_mc_providers` | `providers` | color (light/dark) | — |
| `icon-content-mc-skills-color` | `psyche_mc_skills` | `skills` | color (light/dark) | — |
| `icon-content-mc-soul-color` | `psyche_mc_soul` | `soul` | color (light/dark) | — |
| `icon-content-mc-terminal-color` | `psyche_mc_terminal` | `terminal` | color (light/dark) | — |
| `icon-content-mc-tools-color` | `psyche_mc_tools` | `agentTools` | color (light/dark) | — |
| `icon-content-mc-usage-color` | `psyche_mc_usage` | `usage` | color (light/dark) | — |
| `icon-content-mcp-filled` | `psyche_mcp_filled` | `mcpFilled` | mono (reg+bold) | — |
| `icon-content-mcp-outline` | `psyche_mcp` | `mcp` | mono (reg+bold) | — |
| `icon-content-mountains-outline` | `psyche_mountains` | `mountains` | mono (reg+bold) | — |
| `icon-content-music-note-outline` | `psyche_music_note` | `musicNote` | mono (reg+bold) | — |
| `icon-content-number-circle-outline` | `psyche_number_circle` | `numberCircle` | mono (reg+bold) | — |
| `icon-content-palette-filled` | `psyche_palette_filled` | `paletteFilled` | mono (reg+bold) | — |
| `icon-content-palette-outline` | `psyche_palette` | `palette` | mono (reg+bold) | — |
| `icon-content-percent-outline` | `psyche_percent` | `percent` | mono (reg+bold) | — |
| `icon-content-photo-generate-outline` | `psyche_photo_generate` | `photoGenerate` | mono (reg+bold) | — |
| `icon-content-photo-outline` | `psyche_photo` | `photo` | mono (reg+bold) | Yes |
| `icon-content-photos-outline` | `psyche_photos` | `photos` | mono (reg+bold) | — |
| `icon-content-radio-selected-outline` | `psyche_radio_selected` | `radioSelected` | mono (reg+bold) | — |
| `icon-content-rectangle-compress-vertical-outline` | `psyche_rectangle_compress_vertical` | `rectangleCompressVertical` | mono (reg+bold) | — |
| `icon-content-rectangle-expand-vertical-outline` | `psyche_rectangle_expand_vertical` | `rectangleExpandVertical` | mono (reg+bold) | — |
| `icon-content-rectangle-inset-topleft-filled` | `psyche_rectangle_inset_topleft_filled` | `rectangleInsetTopleftFilled` | mono (reg+bold) | — |
| `icon-content-rectangle-outline` | `psyche_rectangle` | `rectangle` | mono (reg+bold) | — |
| `icon-content-rectangle-topthird-inset-filled` | `psyche_rectangle_topthird_inset_filled` | `rectangleTopthirdInsetFilled` | mono (reg+bold) | — |
| `icon-content-skills-filled` | `psyche_skills_filled` | `skillsFilled` | mono (reg+bold) | — |
| `icon-content-skills-outline` | `psyche_skills` | `skills` | mono (reg+bold) | — |
| `icon-content-slash-circle-outline` | `psyche_slash_circle` | `slashCircle` | mono (reg+bold) | — |
| `icon-content-sparkles-filled` | `psyche_sparkles_filled` | `sparklesFilled` | mono (reg+bold) | — |
| `icon-content-sparkles-outline` | `psyche_sparkles` | `sparkles` | mono (reg+bold) | Yes |
| `icon-content-star-filled` | `psyche_star_filled` | `starFilled` | mono (reg+bold) | — |
| `icon-content-star-outline` | `psyche_star` | `star` | mono (reg+bold) | — |
| `icon-content-thinking-outline` | `psyche_thinking` | `thinking` | mono (reg+bold) | — |
| `icon-content-video-camera-outline` | `psyche_video_camera` | `videoCamera` | mono (reg+bold) | — |
| `icon-content-video-generate-outline` | `psyche_video_generate` | `videoGenerate` | mono (reg+bold) | — |

### `communication` (19)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-communication-alarm-outline` | `psyche_alarm` | `alarm` | mono (reg+bold) | Yes |
| `icon-communication-at-sign-outline` | `psyche_at_sign` | `atSign` | mono (reg+bold) | — |
| `icon-communication-bell-filled` | `psyche_bell_filled` | `bellFilled` | mono (reg+bold) | — |
| `icon-communication-bell-outline` | `psyche_bell` | `bell` | mono (reg+bold) | — |
| `icon-communication-chat-add-outline` | `psyche_chat_add` | `chatAdd` | mono (reg+bold) | — |
| `icon-communication-chat-bubbles-filled` | `psyche_chat_bubbles_filled` | `chatBubblesFilled` | mono (reg+bold) | — |
| `icon-communication-chat-bubbles-outline` | `psyche_chat_bubbles` | `chatBubbles` | mono (reg+bold) | — |
| `icon-communication-chat-question-filled` | `psyche_chat_question_filled` | `chatQuestionFilled` | mono (reg+bold) | — |
| `icon-communication-chat-question-outline` | `psyche_chat_question` | `chatQuestion` | mono (reg+bold) | — |
| `icon-communication-chat-warning-outline` | `psyche_chat_warning` | `chatWarning` | mono (reg+bold) | — |
| `icon-communication-quote-outline` | `psyche_quote` | `quote` | mono (reg+bold) | — |
| `icon-communication-speaker-filled` | `psyche_speaker_filled` | `speakerFilled` | mono (reg+bold) | Yes |
| `icon-communication-speaker-muted-filled` | `psyche_speaker_muted_filled` | `speakerMutedFilled` | mono (reg+bold) | Yes |
| `icon-communication-speaker-muted-outline` | `psyche_speaker_muted` | `speakerMuted` | mono (reg+bold) | — |
| `icon-communication-speaker-outline` | `psyche_speaker` | `speaker` | mono (reg+bold) | — |
| `icon-communication-speaker-plain-outline` | `psyche_speaker_plain` | `speakerPlain` | mono (reg+bold) | — |
| `icon-communication-speaker-quiet-outline` | `psyche_speaker_quiet` | `speakerQuiet` | mono (reg+bold) | — |
| `icon-communication-waveform-outline` | `psyche_waveform` | `waveform` | mono (reg+bold) | — |
| `icon-communication-waveform-slash` | `psyche_waveform_slash` | `waveformSlash` | mono (reg+bold) | — |

### `social` (7)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-social-group-circle-filled` | `psyche_group_circle_filled` | `groupCircleFilled` | mono (reg+bold) | — |
| `icon-social-group-filled` | `psyche_group_filled` | `groupFilled` | mono (reg+bold) | — |
| `icon-social-group-outline` | `psyche_group` | `group` | mono (reg+bold) | — |
| `icon-social-nav-model-groups-outline` | `psyche_nav_model_groups` | `navModelGroups` | mono (reg+bold) | — |
| `icon-social-person-crop-circle-filled` | `psyche_person_crop_circle_filled` | `personCropCircleFilled` | mono (reg+bold) | — |
| `icon-social-person-filled` | `psyche_person_filled` | `personFilled` | mono (reg+bold) | — |
| `icon-social-person-outline` | `psyche_person` | `person` | mono (reg+bold) | — |

### `status` (63)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-status-bar-chart-outline` | `psyche_bar_chart` | `barChart` | mono (reg+bold) | — |
| `icon-status-bolt-check-outline` | `psyche_bolt_check` | `boltCheck` | mono (reg+bold) | — |
| `icon-status-bolt-circle-outline` | `psyche_bolt_circle` | `boltCircle` | mono (reg+bold) | — |
| `icon-status-bolt-filled` | `psyche_bolt_filled` | `boltFilled` | mono (reg+bold) | Yes |
| `icon-status-bolt-outline` | `psyche_bolt` | `bolt` | mono (reg+bold) | — |
| `icon-status-calendar-badge-clock-outline` | `psyche_calendar_badge_clock` | `calendarBadgeClock` | mono (reg+bold) | — |
| `icon-status-chart-outline` | `psyche_chart` | `chart` | mono (reg+bold) | — |
| `icon-status-circle-dashed-outline` | `psyche_circle_dashed` | `circleDashed` | mono (reg+bold) | Yes |
| `icon-status-circle-hexagongrid-outline` | `psyche_circle_hexagongrid` | `circleHexagongrid` | mono (reg+bold) | — |
| `icon-status-clock-badge-warning-outline` | `psyche_clock_badge_warning` | `clockBadgeWarning` | mono (reg+bold) | — |
| `icon-status-clock-outline` | `psyche_clock` | `clock` | mono (reg+bold) | Yes |
| `icon-status-cloud-alert-outline` | `psyche_cloud_alert` | `cloudAlert` | mono (reg+bold) | — |
| `icon-status-cloud-check-filled` | `psyche_cloud_check_filled` | `cloudCheckFilled` | mono (reg+bold) | — |
| `icon-status-cloud-check-outline` | `psyche_cloud_check` | `cloudCheck` | mono (reg+bold) | — |
| `icon-status-control-key-outline` | `psyche_control_key` | `controlKey` | mono (reg+bold) | — |
| `icon-status-eject-key-outline` | `psyche_eject_key` | `ejectKey` | mono (reg+bold) | — |
| `icon-status-escape-key-outline` | `psyche_escape_key` | `escapeKey` | mono (reg+bold) | — |
| `icon-status-exclamation-octagon-outline` | `psyche_exclamation_octagon` | `exclamationOctagon` | mono (reg+bold) | — |
| `icon-status-exclamation-shield-filled` | `psyche_exclamation_shield_filled` | `exclamationShieldFilled` | mono (reg+bold) | — |
| `icon-status-eye-outline` | `psyche_eye` | `eye` | mono (reg+bold) | — |
| `icon-status-eye-slash` | `psyche_eye_slash` | `eyeSlash` | mono (reg+bold) | — |
| `icon-status-goforward-10-outline` | `psyche_goforward_10` | `goforward10` | mono (reg+bold) | — |
| `icon-status-hand-point-up-left-filled` | `psyche_hand_point_up_left_filled` | `handPointUpLeftFilled` | mono (reg+bold) | — |
| `icon-status-hand-point-up-left-outline` | `psyche_hand_point_up_left` | `handPointUpLeft` | mono (reg+bold) | — |
| `icon-status-hourglass-outline` | `psyche_hourglass` | `hourglass` | mono (reg+bold) | Yes |
| `icon-status-info-circle-filled` | `psyche_info_circle_filled` | `infoCircleFilled` | mono (reg+bold) | — |
| `icon-status-info-outline` | `psyche_info` | `info` | mono (reg+bold) | — |
| `icon-status-key-off` | `psyche_key_off` | `keyOff` | mono (reg+bold) | — |
| `icon-status-key-outline` | `psyche_key` | `key` | mono (reg+bold) | — |
| `icon-status-key-outline-outline` | `psyche_key_outline` | `keyOutline` | mono (reg+bold) | — |
| `icon-status-keyboard-hide-outline` | `psyche_keyboard_hide` | `keyboardHide` | mono (reg+bold) | — |
| `icon-status-keyboard-outline` | `psyche_keyboard` | `keyboard` | mono (reg+bold) | — |
| `icon-status-lightbulb-filled` | `psyche_lightbulb_filled` | `lightbulbFilled` | mono (reg+bold) | — |
| `icon-status-lightbulb-max-outline` | `psyche_lightbulb_max` | `lightbulbMax` | mono (reg+bold) | Yes |
| `icon-status-lightbulb-outline` | `psyche_lightbulb` | `lightbulb` | mono (reg+bold) | — |
| `icon-status-lock-filled` | `psyche_lock_filled` | `lockFilled` | mono (reg+bold) | — |
| `icon-status-lock-outline` | `psyche_lock` | `lock` | mono (reg+bold) | — |
| `icon-status-lock-shield-filled` | `psyche_lock_shield_filled` | `lockShieldFilled` | mono (reg+bold) | — |
| `icon-status-lock-shield-outline` | `psyche_lock_shield` | `lockShield` | mono (reg+bold) | — |
| `icon-status-lock-slash` | `psyche_lock_slash` | `lockSlash` | mono (reg+bold) | — |
| `icon-status-moon-filled` | `psyche_moon_filled` | `moonFilled` | mono (reg+bold) | — |
| `icon-status-moon-outline` | `psyche_moon` | `moon` | mono (reg+bold) | — |
| `icon-status-moon-stars-outline` | `psyche_moon_stars` | `moonStars` | mono (reg+bold) | — |
| `icon-status-nosign-outline` | `psyche_nosign` | `nosign` | mono (reg+bold) | — |
| `icon-status-pie-chart-filled` | `psyche_pie_chart_filled` | `pieChartFilled` | mono (reg+bold) | — |
| `icon-status-pie-chart-outline` | `psyche_pie_chart` | `pieChart` | mono (reg+bold) | — |
| `icon-status-question-circle-outline` | `psyche_question_circle` | `questionCircle` | mono (reg+bold) | — |
| `icon-status-return-key-outline` | `psyche_return_key` | `returnKey` | mono (reg+bold) | — |
| `icon-status-scope-outline` | `psyche_scope` | `scope` | mono (reg+bold) | — |
| `icon-status-shield-check-outline` | `psyche_shield_check` | `shieldCheck` | mono (reg+bold) | — |
| `icon-status-shield-lefthalf-filled` | `psyche_shield_lefthalf_filled` | `shieldLefthalfFilled` | mono (reg+bold) | — |
| `icon-status-speedometer-outline` | `psyche_speedometer` | `speedometer` | mono (reg+bold) | — |
| `icon-status-sun-filled` | `psyche_sun_filled` | `sunFilled` | mono (reg+bold) | — |
| `icon-status-sun-outline` | `psyche_sun` | `sun` | mono (reg+bold) | — |
| `icon-status-tachometer-outline` | `psyche_tachometer` | `tachometer` | mono (reg+bold) | — |
| `icon-status-timer-outline` | `psyche_timer` | `timer` | mono (reg+bold) | — |
| `icon-status-unlock-outline` | `psyche_unlock` | `unlock` | mono (reg+bold) | — |
| `icon-status-warning-circle-filled` | `psyche_warning_circle_filled` | `warningCircleFilled` | mono (reg+bold) | — |
| `icon-status-warning-circle-outline` | `psyche_warning_circle` | `warningCircle` | mono (reg+bold) | — |
| `icon-status-warning-filled` | `psyche_warning_filled` | `warningFilled` | mono (reg+bold) | — |
| `icon-status-warning-outline` | `psyche_warning` | `warning` | mono (reg+bold) | — |
| `icon-status-wifi-exclamation-outline` | `psyche_wifi_exclamation` | `wifiExclamation` | mono (reg+bold) | — |
| `icon-status-wifi-slash` | `psyche_wifi_slash` | `wifiSlash` | mono (reg+bold) | — |

### `file` (37)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-file-archive-color` | `psyche_file_archive` | `archive` | color | — |
| `icon-file-audio-color` | `psyche_file_audio` | `audio` | color | — |
| `icon-file-book-filled` | `psyche_book_filled` | `bookFilled` | mono (reg+bold) | — |
| `icon-file-book-outline` | `psyche_book` | `book` | mono (reg+bold) | — |
| `icon-file-code-color` | `psyche_file_code` | `code` | color | — |
| `icon-file-code-outline` | `psyche_code` | `code` | mono (reg+bold) | Yes |
| `icon-file-doc-color` | `psyche_file_doc` | `doc` | color | — |
| `icon-file-doc-filled` | `psyche_doc_filled` | `docFilled` | mono (reg+bold) | Yes |
| `icon-file-doc-outline` | `psyche_doc` | `doc` | mono (reg+bold) | Yes |
| `icon-file-doc-richtext-outline` | `psyche_doc_richtext` | `docRichtext` | mono (reg+bold) | — |
| `icon-file-doc-text-image-outline` | `psyche_doc_text_image` | `docTextImage` | mono (reg+bold) | — |
| `icon-file-doc-upload-outline` | `psyche_doc_upload` | `docUpload` | mono (reg+bold) | — |
| `icon-file-doc-zipper-outline` | `psyche_doc_zipper` | `docZipper` | mono (reg+bold) | — |
| `icon-file-excel-color` | `psyche_file_excel` | `excel` | color | — |
| `icon-file-folder-filled` | `psyche_folder_filled` | `folderFilled` | mono (reg+bold) | — |
| `icon-file-folder-minus-outline` | `psyche_folder_minus` | `folderMinus` | mono (reg+bold) | — |
| `icon-file-folder-outline` | `psyche_folder` | `folder` | mono (reg+bold) | — |
| `icon-file-folder-plus-outline` | `psyche_folder_plus` | `folderPlus` | mono (reg+bold) | — |
| `icon-file-folder-shared-outline` | `psyche_folder_shared` | `folderShared` | mono (reg+bold) | — |
| `icon-file-generic-color` | `psyche_file_generic` | `generic` | color | — |
| `icon-file-note-text-outline` | `psyche_note_text` | `noteText` | mono (reg+bold) | — |
| `icon-file-paperclip-outline` | `psyche_paperclip` | `paperclip` | mono (reg+bold) | — |
| `icon-file-pdf-color` | `psyche_file_pdf` | `pdf` | color | — |
| `icon-file-photo-color` | `psyche_file_photo` | `photo` | color | — |
| `icon-file-plus-rectangle-on-folder-outline` | `psyche_plus_rectangle_on_folder` | `plusRectangleOnFolder` | mono (reg+bold) | — |
| `icon-file-ppt-color` | `psyche_file_ppt` | `ppt` | color | — |
| `icon-file-sheet-color` | `psyche_file_sheet` | `sheet` | color | — |
| `icon-file-slide-color` | `psyche_file_slide` | `slide` | color | — |
| `icon-file-terminal-circle-outline` | `psyche_terminal_circle` | `terminalCircle` | mono (reg+bold) | — |
| `icon-file-terminal-filled` | `psyche_terminal_filled` | `terminalFilled` | mono (reg+bold) | — |
| `icon-file-terminal-outline` | `psyche_terminal` | `terminal` | mono (reg+bold) | — |
| `icon-file-text-align-left-outline` | `psyche_text_align_left` | `textAlignLeft` | mono (reg+bold) | — |
| `icon-file-text-bubble-outline` | `psyche_text_bubble` | `textBubble` | mono (reg+bold) | — |
| `icon-file-text-cursor-outline` | `psyche_text_cursor` | `textCursor` | mono (reg+bold) | — |
| `icon-file-text-insert-outline` | `psyche_text_insert` | `textInsert` | mono (reg+bold) | — |
| `icon-file-video-color` | `psyche_file_video` | `video` | color | — |
| `icon-file-word-color` | `psyche_file_word` | `word` | color | — |

### `device` (19)

| Taxonomy ID (`-{regular,bold}`) | Xcode Asset Key | Swift `PsycheIcon` Case | Rendering | Widget |
| --- | --- | --- | --- | --- |
| `icon-device-cpu-filled` | `psyche_cpu_filled` | `cpuFilled` | mono (reg+bold) | — |
| `icon-device-cpu-outline` | `psyche_cpu` | `cpu` | mono (reg+bold) | — |
| `icon-device-cylinder-split-outline` | `psyche_cylinder_split` | `cylinderSplit` | mono (reg+bold) | — |
| `icon-device-doc-gear-outline` | `psyche_doc_gear` | `docGear` | mono (reg+bold) | — |
| `icon-device-external-drive-connected-outline` | `psyche_external_drive_connected` | `externalDriveConnected` | mono (reg+bold) | — |
| `icon-device-folder-gear-outline` | `psyche_folder_gear` | `folderGear` | mono (reg+bold) | — |
| `icon-device-ipad-outline` | `psyche_ipad` | `ipad` | mono (reg+bold) | — |
| `icon-device-laptop-outline` | `psyche_laptop` | `laptop` | mono (reg+bold) | — |
| `icon-device-memory-chip-outline` | `psyche_memory_chip` | `memoryChip` | mono (reg+bold) | — |
| `icon-device-monitor-outline` | `psyche_monitor` | `monitor` | mono (reg+bold) | — |
| `icon-device-network-outline` | `psyche_network` | `network` | mono (reg+bold) | — |
| `icon-device-phone-outline` | `psyche_phone` | `phone` | mono (reg+bold) | — |
| `icon-device-picture-in-picture-outline` | `psyche_picture_in_picture` | `pictureInPicture` | mono (reg+bold) | — |
| `icon-device-printer-outline` | `psyche_printer` | `printer` | mono (reg+bold) | — |
| `icon-device-server-rack-outline` | `psyche_server_rack` | `serverRack` | mono (reg+bold) | — |
| `icon-device-settings-filled` | `psyche_settings_filled` | `settingsFilled` | mono (reg+bold) | — |
| `icon-device-settings-outline` | `psyche_settings` | `settings` | mono (reg+bold) | — |
| `icon-device-storage-outline` | `psyche_storage` | `storage` | mono (reg+bold) | — |
| `icon-device-wrench-outline` | `psyche_wrench` | `wrench` | mono (reg+bold) | — |
