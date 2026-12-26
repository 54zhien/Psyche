import Foundation

enum PsycheSpacing {
    static let px: CGFloat = 1
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let xsPlus: CGFloat = 6
    static let sm: CGFloat = 8
    static let smPlus: CGFloat = 10
    static let md: CGFloat = 12
    static let mdPlus: CGFloat = 14
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    static let s36: CGFloat = 36
    static let s40: CGFloat = 40
    static let s44: CGFloat = 44
    static let s48: CGFloat = 48
    static let s56: CGFloat = 56
    static let s64: CGFloat = 64
}

enum PsycheRadius {
    static let none: CGFloat = 0
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let control: CGFloat = 12
    static let surface: CGFloat = 16
    static let bubble: CGFloat = 18
    static let composer: CGFloat = 22
    static let card: CGFloat = 24
    static let section: CGFloat = 27
    static let pill: CGFloat = 999
}

enum PsycheControlHeight {
    static let sm: CGFloat = 32
    static let compact: CGFloat = 36
    static let md: CGFloat = 40
    static let standard: CGFloat = 44
    static let lg: CGFloat = 48
    static let navItem: CGFloat = 52
    static let settingsRow: CGFloat = 56
    static let settingsToggle: CGFloat = 63
    static let settingsNavMultiLine: CGFloat = 72
}

enum PsycheMetrics {
    enum Sidebar {
        static let panelWidthPercent: CGFloat = 0.88
        static let panelMaxWidth: CGFloat = 380
        static let edgeWidth = PsycheSpacing.xxl
        static let rowMinHeight = PsycheControlHeight.standard
        static let itemSpacing = PsycheSpacing.smPlus
        static let pinnedIconSpacing = PsycheSpacing.xsPlus
        static let statusIndicatorSlot = PsycheSpacing.lg
        static let iconSize: CGFloat = 28
        static let rowPaddingH = PsycheSpacing.lg
        static let drawerCardMarginH = PsycheSpacing.mdPlus
        static let drawerCardRowPaddingH = PsycheSpacing.mdPlus + PsycheSpacing.md
        static let drawerTitleSize: CGFloat = 16
        static let drawerRowMinHeight: CGFloat = 46
        static let sectionHeaderHeight = PsycheControlHeight.sm
        static let badgeTrailingPadding = PsycheSpacing.sm
        static let indicatorLeadingPadding = PsycheSpacing.md
        static let indicatorTrailingPadding = PsycheSpacing.sm
    }

    enum Conversation {
        static let rowPaddingH = PsycheSpacing.lg
        static let liveRowMinHeight = PsycheControlHeight.standard
        static let codeHeaderMinHeight = PsycheControlHeight.compact
        static let paragraphSpacing = PsycheSpacing.xxl
        static let listItemSpacing = PsycheSpacing.xxs
        static let activitySpacing = PsycheSpacing.md
        static let activityChildSpacing = PsycheSpacing.sm
        static let compactGroupSpacing = PsycheSpacing.xxl
        static let summaryAnswerSpacing = PsycheSpacing.smPlus
        static let followLatestDistance: CGFloat = 50
        static let jumpToLatestDistance: CGFloat = 32
        static let loadOlderDistance: CGFloat = 240
        static let bottomFadeHeight = PsycheSpacing.s44
        /// Generous extra top host height so Apple's native iOS 26 `.soft` top scroll-edge
        /// effect extends smoothly underneath navigation bar controls on every scrollable screen.
        static let topFadeExtraHeight: CGFloat = 120
    }

    enum Composer {
        static let cornerRadius = PsycheRadius.composer
        static let minHeight = PsycheControlHeight.standard
        static let paddingH = PsycheSpacing.lg
        static let paddingV = PsycheSpacing.smPlus
        static let buttonVisualSize = PsycheSpacing.xxxl
        static let buttonHitSize = PsycheControlHeight.standard
        static let buttonSpacing = PsycheSpacing.sm
        static let outerMarginH = PsycheSpacing.lg
        /// The keyboard has a straight top edge. Reclaim the screen-corner
        /// allowance when the conversation or home dock lifts above it.
        static let raisedMarginH = PsycheSpacing.sm
        static let outerMarginBottom = PsycheSpacing.sm
    }

    enum AgentCard {
        static let padding = PsycheSpacing.lg
        static let gap = PsycheSpacing.lg
        static let cornerRadius = PsycheRadius.card
        static let borderWidth: CGFloat = 0.5
        static let diffPadding = PsycheSpacing.md
        static let diffGap = PsycheSpacing.md
        static let progressHeight = PsycheSpacing.sm
        static let progressRadius = PsycheRadius.xs
    }

    enum Settings {
        static let sectionGap = PsycheSpacing.xl
        static let pageInset: CGFloat = 22
        static let iconSize: CGFloat = 26
        static let iconSpacing: CGFloat = 14
        static let lineInset = iconSize + iconSpacing
        static let sectionRadius = PsycheRadius.section
        static let rowMinHeight = PsycheControlHeight.settingsRow
        static let rowPaddingV = PsycheSpacing.lg
        static let rowPaddingH = PsycheSpacing.lg
        static let toggleRowMinHeight = PsycheControlHeight.settingsToggle
        static let navRowMinHeight = PsycheControlHeight.settingsNavMultiLine
        static let sectionHeaderFontSize: CGFloat = 13
        static let sectionHeaderLineHeight: CGFloat = 18
        static let sectionHeaderTopSpacing = PsycheSpacing.xxl
        static let sectionHeaderBottomSpacing = PsycheSpacing.sm
        static let sectionHeaderPaddingH = PsycheSpacing.xxxl
        static let disclosureSize: CGFloat = 12
    }
}
