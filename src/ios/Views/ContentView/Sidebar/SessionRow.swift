//
//  SessionRow.swift
//  Psyche
//

import SwiftUI

// MARK: - Session Row

/// Shared symbol and muted tint for session rows and folder summaries.
func sessionCategoryIcon(for category: String?) -> (systemName: String, color: Color) {
    let icon = sessionCategoryBadge(for: category)
    return (icon.systemName, icon.tint.color)
}

private func sessionCategoryBadge(for category: String?) -> (systemName: String, tint: PsycheCategoryTint) {
    switch category {
    case "code":         return ("terminal.fill", .orange)
    case "writing":      return ("doc.text.fill", .blue)
    case "research":     return ("globe.americas.fill", .green)
    case "analysis":     return ("chart.pie.fill", .purple)
    case "creative":     return ("paintbrush.pointed.fill", .red)
    case "chat":         return ("bubble.left.fill", .green)
    case "math":         return ("number.circle.fill", .purple)
    case "translation":  return ("character.bubble", .blue)
    case "health":       return ("heart.fill", .red)
    case "finance":      return ("banknote.fill", .green)
    case "travel":       return ("map.fill", .orange)
    case "education":    return ("book.closed.fill", .blue)
    case "design":       return ("paintpalette.fill", .red)
    case "productivity": return ("calendar.badge.checkmark", .orange)
    case "support":      return ("gearshape.fill", .orange)
    case "other":        return ("square.grid.2x2.fill", .neutral)
    default:             return ("bubble.left.fill", .neutral)
    }
}

struct SessionRow: View, Equatable {
    static func == (lhs: SessionRow, rhs: SessionRow) -> Bool {
        lhs.session.id == rhs.session.id
            && lhs.session.title == rhs.session.title
            && lhs.session.lastMessage == rhs.session.lastMessage
            && lhs.session.updatedAt == rhs.session.updatedAt
            && lhs.session.pinnedAt == rhs.session.pinnedAt
            && lhs.session.category == rhs.session.category
            && lhs.session.source == rhs.session.source
            && lhs.session.remoteDeviceId == rhs.session.remoteDeviceId
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.highlightQuery == rhs.highlightQuery
            && lhs.matchSnippet == rhs.matchSnippet
            && lhs.isActiveOverride == rhs.isActiveOverride
            && lhs.isSuspendedOverride == rhs.isSuspendedOverride
            && lhs.isFrameless == rhs.isFrameless
    }

    let session: ChatSession
    var isHighlighted: Bool = false
    var highlightQuery: String? = nil
    /// When set, replaces the generic `lastMessage` preview in the subtitle slot with this body-extracted
    /// snippet (~100 chars around the first hit).
    var matchSnippet: String? = nil
    /// Running / suspended state passed in as VALUES by the sidebar list so a flip changes this view's
    /// value and re-evaluates `body` in place (same ForEach identity - no cell rebuild / scroll jump).
    var isActiveOverride: Bool? = nil
    var isSuspendedOverride: Bool? = nil
    let isFrameless: Bool
    @ObservedObject private var activityTracker = SessionActivityTracker.shared
    @ObservedObject private var concurrencyManager = SessionConcurrencyManager.shared
    @ObservedObject private var lockStore = SessionLockStore.shared
    @ObservedObject private var badgeStore = SessionBadgeStore.shared
    @ObservedObject private var fontSettings = FontSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    init(session: ChatSession,
         isHighlighted: Bool = false,
         isActive: Bool? = nil,
         isSuspended: Bool? = nil,
         highlightQuery: String? = nil,
         matchSnippet: String? = nil,
         isFrameless: Bool = false) {
        self.session = session
        self.isHighlighted = isHighlighted
        self.isActiveOverride = isActive
        self.isSuspendedOverride = isSuspended
        self.highlightQuery = highlightQuery
        self.matchSnippet = matchSnippet
        self.isFrameless = isFrameless
    }

    private var isActive: Bool {
        isActiveOverride ?? activityTracker.isActive(session.id)
    }

    private var isSuspended: Bool {
        isSuspendedOverride ?? concurrencyManager.isSuspended(session.id)
    }

    /// True when the row should render the lock affordance - global toggle on, biometric supported, this
    /// session is in the locked set, AND the user hasn't unlocked it in the current run.
    private var isVisuallyLocked: Bool {
        lockStore.isVisuallyLocked(session.id)
    }

    /// The transient badge to render for this row, after suppressing states that contradict the row's live
    /// activity.
    private var visibleBadge: SessionBadgeState? {
        guard let badge = badgeStore.topCornerBadge(for: session.id) else { return nil }
        if badge == .paused && isActive { return nil }
        return badge
    }

    /// Unread is independent of the status badge, so a paused session can also show its unread dot.
    private var showsUnreadDot: Bool {
        guard !isHighlighted else { return false }
        return badgeStore.hasUnread(for: session.id)
    }

    var body: some View {
        if isFrameless {
            framelessRow
        } else {
            detailedRow
        }
    }

    private var framelessRow: some View {
        let icon = sessionCategoryBadge(for: session.category)
        let titleSize = fontSettings.scaledApp(PsycheMetrics.Sidebar.drawerTitleSize)
        return HStack(spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: icon.systemName, size: 12.5, fallbackWeight: .semibold)
                .foregroundStyle(icon.tint.color)
                .frame(width: 24, height: 24)
                .background(
                    icon.tint.color.opacity(colorScheme == .dark ? 0.18 : 0.12),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                highlightedText(
                    session.title ?? AppLocalized("New Chat"),
                    font: .system(size: titleSize, weight: isHighlighted ? .semibold : .medium),
                    color: PsycheColors.textPrimary
                )
                .lineLimit(1)

                if let snippet = matchSnippet, !snippet.isEmpty {
                    highlightedText(
                        snippet,
                        font: .system(size: fontSettings.scaledApp(13)),
                        color: PsycheColors.textSecondary
                    )
                    .lineLimit(2)
                }
            }
            .modifier(LockedRowEffect(isLocked: isVisuallyLocked))
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Text(relativeDate(session.updatedAt))
                .font(.system(size: fontSettings.scaledApp(11.5)))
                .foregroundStyle(PsycheColors.textTertiary)
                .lineLimit(1)

            statusIndicators(tint: icon.tint.color, titleSize: titleSize)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
        .padding(.vertical, 6)
        .frame(minHeight: PsycheMetrics.Sidebar.drawerRowMinHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isVisuallyLocked ? Text("Locked") : Text(verbatim: session.title ?? AppLocalized("New Chat")))
        .accessibilityValue(Text(verbatim: accessibilityDetails(date: relativeDate(session.updatedAt))))
    }

    @ViewBuilder
    private var detailedRow: some View {
        let icon = sessionCategoryBadge(for: session.category)
        let date = relativeDate(session.updatedAt)
        HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
            PsycheListIconBadge(systemImage: icon.systemName, tint: icon.tint)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheMetrics.Sidebar.pinnedIconSpacing) {
                    if session.isPinned {
                        PsycheIconView(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(PsycheColors.textTertiary)
                            .accessibilityHidden(true)
                    }
                    highlightedText(
                        session.title ?? "New Chat",
                        font: .system(size: fontSettings.scaledApp(16), weight: .semibold),
                        color: PsycheColors.textPrimary
                    )
                    .lineLimit(1)
                }

                if let snippet = matchSnippet, !snippet.isEmpty {
                    highlightedText(
                        snippet,
                        font: .system(size: fontSettings.scaledApp(14)),
                        color: PsycheColors.textSecondary
                    )
                    .lineLimit(2)
                } else {
                    highlightedText(
                        session.lastMessage ?? "No messages yet",
                        font: .system(size: fontSettings.scaledApp(14)),
                        color: PsycheColors.textSecondary
                    )
                    .lineLimit(1)
                }
            }
            .modifier(LockedRowEffect(isLocked: isVisuallyLocked))
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(date)
                .font(.system(size: fontSettings.scaledApp(13)))
                .foregroundStyle(PsycheColors.textTertiary)
                .lineLimit(1)

            statusIndicators(tint: icon.tint.color, titleSize: fontSettings.scaledApp(16))
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.rowPaddingH)
        .padding(.vertical, PsycheSpacing.xxs)
        .frame(minHeight: PsycheMetrics.Sidebar.rowMinHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isVisuallyLocked ? Text("Locked") : Text(verbatim: session.title ?? AppLocalized("New Chat"))
        )
        .accessibilityValue(Text(verbatim: accessibilityDetails(date: date)))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    @ViewBuilder
    private func statusIndicators(tint: Color, titleSize: CGFloat) -> some View {
        if visibleBadge == .paused && !isVisuallyLocked && !isSuspended {
            PsycheIconView(.warningCircle, size: titleSize)
                .foregroundStyle(PsycheColors.statusErrorText)
                .fixedSize()
                .accessibilityHidden(true)
        } else if isActive || isSuspended || isVisuallyLocked || visibleBadge != nil
            || session.source == "shortcut" || session.isRemote || showsUnreadDot {
            VStack(spacing: PsycheSpacing.xxs) {
                if isSuspended || isActive {
                    SidebarRowActivity(isSuspended: isSuspended, tint: tint)
                }
                if isVisuallyLocked {
                    SidebarRowBadge(systemImage: "lock.fill", tint: PsycheColors.textSecondary)
                } else if let badge = visibleBadge {
                    badgeView(for: badge)
                } else if session.source == "shortcut" {
                    SidebarRowBadge(systemImage: "bolt.fill", tint: PsycheColors.statusWarningText)
                } else if session.isRemote {
                    SidebarRowBadge(systemImage: "icloud.fill", tint: PsycheCategoryTint.blue.color)
                }
                if showsUnreadDot {
                    SidebarUnreadDot()
                }
            }
            .frame(width: PsycheMetrics.Sidebar.statusIndicatorSlot)
            .padding(.trailing, isFrameless ? 0 : PsycheMetrics.Sidebar.badgeTrailingPadding)
            .accessibilityHidden(true)
        }
    }

    private func accessibilityDetails(date: String) -> String {
        var details: [String] = []
        if session.isPinned { details.append(AppLocalized("Pinned")) }
        if showsUnreadDot { details.append(AppLocalized("Unread")) }
        if isSuspended {
            details.append(AppLocalized("Paused"))
        } else if isActive {
            details.append(AppLocalized("Running"))
        } else if visibleBadge == .paused {
            details.append(AppLocalized("Paused"))
        }
        if !isVisuallyLocked, let preview = matchSnippet ?? session.lastMessage {
            details.append(preview)
        }
        details.append(date)
        return details.joined(separator: ", ")
    }

    @ViewBuilder
    private func badgeView(for state: SessionBadgeState) -> some View {
        switch state {
        case .paused:
            EmptyView()
        case .iCloudSyncing:
            SidebarRowBadge(systemImage: "icloud.fill", tint: PsycheCategoryTint.blue.color)
        case .unread:
            EmptyView()
        }
    }

    @ViewBuilder
    private func highlightedText(_ text: String, font: Font, color: Color) -> some View {
        if let query = highlightQuery, !query.isEmpty,
           SearchKeywords.firstHit(in: text, terms: SearchKeywords.terms(query)) != nil {
            Text(Self.highlightedAttributedString(text: text, query: query, baseColor: color))
                .font(font)
        } else {
            Text(text).font(font).foregroundStyle(color)
        }
    }

    /// Build a SwiftUI `AttributedString` with `backgroundColor` painted on every case-insensitive
    /// occurrence of every keyword of `query` (: whitespace separates keywords, and a line holding several
    /// has all of them marked).
    static func highlightedAttributedString(text: String, query: String, baseColor: Color) -> AttributedString {
        PerfTrace.measure("SessionRow.highlightedAttributedString") {
            highlightedAttributedStringImpl(text: text, query: query, baseColor: baseColor)
        }
    }

    private static func highlightedAttributedStringImpl(text: String, query: String, baseColor: Color) -> AttributedString {
        var attr = AttributedString(text)
        attr.foregroundColor = baseColor
        guard !query.isEmpty else { return attr }
        let highlightBg = PsycheColors.textAccent.opacity(0.18)
        let totalChars = text.count
        for range in SearchKeywords.hitRanges(in: text, terms: SearchKeywords.terms(query)) {
            let lo = text.distance(from: text.startIndex, to: range.lowerBound)
            let hi = text.distance(from: text.startIndex, to: range.upperBound)
            guard lo >= 0, hi <= totalChars, lo < hi else { continue }
            let attrLo = attr.index(attr.startIndex, offsetByCharacters: lo)
            let attrHi = attr.index(attr.startIndex, offsetByCharacters: hi)
            let r = attrLo..<attrHi
            attr[r].backgroundColor = highlightBg
            attr[r].foregroundColor = PsycheColors.textPrimary
            attr[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return attr
    }


    private func relativeDate(_ date: Date) -> String {
        PerfTrace.measure("SessionRow.relativeDate") {
            Self.relativeDateImpl(date)
        }
    }

    static func relativeDateImpl(_ date: Date) -> String {
        let now = Date()
        let calendar = Calendar.current
        let seconds = Int(now.timeIntervalSince(date))
        if calendar.isDateInToday(date) {
            if seconds < 60 {
                return AppLocalized("Just now")
            } else if seconds < 3600 {
                let mins = seconds / 60
                return AppLocalized("\(mins) min ago")
            } else {
                let hrs = seconds / 3600
                return AppLocalized("\(hrs) hr ago")
            }
        } else if calendar.isDateInYesterday(date) {
            return AppLocalized("Yesterday")
        } else {
            let diff = calendar.dateComponents([.day], from: date, to: now)
            let formatter = DateFormatter()
            if let days = diff.day, days < 7 {
                formatter.setLocalizedDateFormatFromTemplate("EEEE")
            } else {
                formatter.setLocalizedDateFormatFromTemplate("Md")
            }
            return formatter.string(from: date)
        }
    }
}

/// Gate the blur + clip + gradient-mask trio on the lock flag so iOS 16 does not pay the always-on
/// `.mask { Rectangle() }` color-drain cost for unlocked rows (T-ios16-title-color).
private struct LockedRowEffect: ViewModifier {
    let isLocked: Bool

    func body(content: Content) -> some View {
        if isLocked {
            content
                .blur(radius: 4)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.82),
                            .init(color: .black.opacity(0.0), location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .accessibilityHidden(true)
        } else {
            content
        }
    }
}

/// Row for a session synced from another device.
struct RemoteSessionRow: View {
    let session: ChatSession
    var isHighlighted = false
    var isFrameless = false
    @ObservedObject private var fontSettings = FontSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if isFrameless {
            HStack(spacing: PsycheSpacing.smPlus) {
                Text(session.title ?? AppLocalized("Untitled"))
                    .font(.system(size: fontSettings.scaledApp(PsycheMetrics.Sidebar.drawerTitleSize),
                                  weight: isHighlighted ? .semibold : .medium))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PsycheIconView(systemName: "icloud")
                    .font(.system(size: 12))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PsycheMetrics.Sidebar.drawerCardRowPaddingH)
            .frame(minHeight: PsycheMetrics.Sidebar.drawerRowMinHeight)
            .contentShape(Rectangle())
        } else {
            detailedRow
        }
    }

    @ViewBuilder
    private var detailedRow: some View {
        let icon = sessionCategoryBadge(for: session.category)
        HStack(spacing: PsycheMetrics.Sidebar.itemSpacing) {
            PsycheListIconBadge(systemImage: icon.systemName, tint: icon.tint)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(session.title ?? "Untitled")
                    .font(.system(size: fontSettings.scaledApp(16), weight: .semibold))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                Text(session.updatedAt, style: .relative)
                    .font(.system(size: fontSettings.scaledApp(14)))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SidebarRowBadge(systemImage: "icloud.fill", tint: PsycheCategoryTint.blue.color)
                .padding(.trailing, PsycheMetrics.Sidebar.badgeTrailingPadding)
        }
        .padding(.horizontal, PsycheMetrics.Sidebar.rowPaddingH)
        .padding(.vertical, PsycheSpacing.xxs)
        .frame(minHeight: PsycheMetrics.Sidebar.rowMinHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct SidebarRowBadge: View {
    let systemImage: String
    let tint: Color

    var body: some View {
        PsycheIconView(systemName: systemImage, size: 10, fallbackWeight: .semibold)
            .foregroundStyle(tint)
            .frame(width: PsycheMetrics.Sidebar.statusIndicatorSlot,
                   height: PsycheMetrics.Sidebar.statusIndicatorSlot)
            .background(PsycheColors.bgListIcon, in: Circle())
            .accessibilityHidden(true)
    }
}

struct SidebarUnreadDot: View {
    var body: some View {
        Circle()
            .fill(PsycheColors.statusErrorText)
            .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct SidebarRowActivity: View {
    let isSuspended: Bool
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isSuspended {
                SuspendedRing(color: PsycheColors.statusWarningText)
            } else if reduceMotion {
                PsycheIconView(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                SpinningRing(color: tint)
            }
        }
        .frame(width: PsycheMetrics.Sidebar.statusIndicatorSlot, height: PsycheMetrics.Sidebar.statusIndicatorSlot)
        .accessibilityHidden(true)
    }
}

/// A dashed circle ring indicating a session is suspended (waiting for a concurrency slot).
private struct SuspendedRing: View {
    let color: Color

    var body: some View {
        Circle()
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
    }
}
