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

enum HomeMessageFormatting {
    static func highlightedAttributedString(text: String, query: String, baseColor: Color) -> AttributedString {
        PerfTrace.measure("HomeMessageFormatting.highlightedAttributedString") {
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
            // Clamp to attr length; `AttributedString.index(_:offsetByCharacters:)`
            // traps on out-of-range, so we guard up front. AttributedString
            // built from a Swift `String` shares the same character count
            // as `text.count` (grapheme-cluster clusters identical), so a
            // single bounds check is enough.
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


    static func listTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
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
