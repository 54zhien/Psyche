import Foundation

/// Parse only top-level tagged fences in assistant text. Ordinary code,
/// unsupported versions and interrupted responses stay available as Markdown.
enum PsycheUIParser {
    enum Part: Equatable {
        case markdown(String)
        case card(PsycheUICard, json: String)
        case pending
    }

    static func candidate(_ text: String) -> Bool {
        text.utf8.count <= 128 * 1024 && (text.contains("- [ ] ") ||
            (text.contains("psyche-ui") && (text.contains("```") || text.contains("~~~"))))
    }

    /// Only interactive rows need to bypass the normal stable Markdown height cache.
    static func needsInteractiveLayout(_ text: String, enabled: Bool) -> Bool {
        guard enabled, candidate(text) else { return false }
        if checklist(text, title: "Checklist") != nil { return true }
        return parts(text).contains { part in
            if case .card = part { return true }
            return false
        }
    }

    /// Loading a long reply can move its introductory prose to another
    /// collection-view cell. Only preceding cards contribute to the ordinal.
    static func cardCount<S: Sequence>(_ parts: S) -> Int where S.Element == Part {
        parts.reduce(0) { total, part in
            if case .card = part { return total + 1 }
            return total
        }
    }

    // Height measurement and display can request the same reply within one frame.
    // Only immutable parses of complete cards are shared. A byte-exact key preserves
    // the original Markdown. Selection and other per-conversation state stay separate.
    private final class ParseCache: @unchecked Sendable {
        final class Entry {
            let parts: [Part]
            init(_ parts: [Part]) { self.parts = parts }
        }
        let values = NSCache<NSData, Entry>()
        init() {
            values.countLimit = 32
            values.totalCostLimit = 1024 * 1024
        }
    }
    private static let completed = ParseCache()

    static func parts(_ text: String, streaming: Bool = false) -> [Part] {
        guard candidate(text) else { return [.markdown(text)] }
        if streaming { return parse(text, streaming: true) }
        guard text.contains("psyche-ui") else { return [.markdown(text)] }
        let key = Data(text.utf8) as NSData
        if let cached = completed.values.object(forKey: key) { return cached.parts }
        let result = parse(text, streaming: false)
        if cardCount(result) > 0 {
            completed.values.setObject(ParseCache.Entry(result), forKey: key, cost: key.length * 3)
        }
        return result
    }

    private static func parse(_ text: String, streaming: Bool) -> [Part] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= 4096 else { return [.markdown(text)] }
        var result: [Part] = []
        var start = 0
        var cursor = 0
        var count = 0
        func emit(until end: Int) {
            guard end > start else { return }
            let markdown = lines[start..<end].joined(separator: "\n")
            if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.markdown(markdown))
            }
        }

        while cursor < lines.count && count < 3 {
            let raw = lines[cursor]
            cursor += 1
            guard raw.prefix(4) != "    ", raw.first != "\t" else { continue }
            let line = raw.drop(while: { $0 == " " })
            guard let marker = line.first, marker == "`" || marker == "~" else { continue }
            let width = line.prefix(while: { $0 == marker }).count
            guard width >= 3 else { continue }
            let info = line.dropFirst(width).trimmingCharacters(in: .whitespaces)
            let tagged = info == "psyche-ui"
            let open = cursor - 1
            var closed = false
            while cursor < lines.count {
                let next = lines[cursor]
                cursor += 1
                guard next.prefix(4) != "    ", next.first != "\t" else { continue }
                let fence = next.drop(while: { $0 == " " })
                let marks = fence.prefix(while: { $0 == marker }).count
                if marks >= width && fence.dropFirst(marks).allSatisfy({ $0 == " " || $0 == "\t" }) {
                    closed = true
                    break
                }
            }
            guard tagged else { continue }
            if !closed {
                if streaming {
                    emit(until: open)
                    result.append(.pending)
                    return result
                }
                break
            }
            let json = lines[(open + 1)..<(cursor - 1)].joined(separator: "\n")
            guard let card = PsycheUICard.parse(json) else { continue }
            emit(until: open)
            result.append(.card(card, json: json))
            count += 1
            start = cursor
        }
        guard count > 0 else { return [.markdown(text)] }
        emit(until: lines.count)
        return result
    }

    /// A weaker model may return only a Markdown checklist. Offer a local
    /// interactive copy, keeping that answer and its formatting intact.
    static func checklist(_ text: String, title: String) -> PsycheUICard? {
        guard text.utf8.count <= 8192, text.contains("- [ ] "),
              !text.contains("```"), !text.contains("~~~") else { return nil }
        var items: [PsycheUIItem] = []
        var leftList = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("- [ ] ") {
                let label = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                guard !leftList, items.count < 12, !label.isEmpty, label.count <= 96 else { return nil }
                items.append(PsycheUIItem(label: label))
            } else {
                if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") { return nil }
                if !items.isEmpty { leftList = true }
            }
        }
        guard items.count >= 2 else { return nil }
        return PsycheUICard(kind: .checklist, title: title, unit: "", items: items,
                            parameters: [], operation: .sum, quiz: nil)
    }
}
