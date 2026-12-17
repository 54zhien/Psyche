import Foundation

// Shared, Foundation-only memory primitives adapted from OpenMausBot's server memory
// modules (memory-entries.ts, memory-tidy.ts, memory-organize.ts, memory-capture.ts,
// memory-forget.ts, memory-topics.ts, shared/redact.ts) plus the on-disk memory journal.
//
// Everything here is deterministic/injectable: no global clocks, no app types, no
// fatalError/force unwraps on untrusted input. The same file is compiled into the
// standalone BotMemoryUpkeepChecks executable.

enum BotMemoryCore {
    static let maxLines = 200
    static let maxBytes = 24_000
    static let entryMaxChars = 1_000
    static let entryMaxLines = 20
    static let fileMaxBytes = 256 * 1024
    static let headerBytes = 2_048
    static let contradictionShare = 0.2
    static let promptEntries = 200
    static let organizePromptEntries = 60
    static let maxMoves = 20
    static let diffCap = 8_000
    static let beforeCap = 512 * 1024
    static let journalEntriesCap = 500

    // MARK: - Regular expressions and small regex helpers

    private static let datedRE = try? NSRegularExpression(pattern: #"^(- (\d{4}-\d{2}-\d{2}) · (?:from [^·\n]* · )?)(.*)$"#, options: [])
    private static let untilDateRE = try? NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#, options: [])
    private static let untilMarkRE = try? NSRegularExpression(pattern: #" · until (\d{4}-\d{2}-\d{2})(?= · |$)"#, options: [])
    private static let trailingMarksRE = try? NSRegularExpression(pattern: #"(?: · (?:updated|confirmed|until|expired|superseded|moved) \d{4}-\d{2}-\d{2})+$"#, options: [])
    private static let bulletRE = try? NSRegularExpression(pattern: #"^\s*(?:[-*•]|\d+[.)])\s+"#, options: [])
    private static let whitespaceRE = try? NSRegularExpression(pattern: #"\s+"#, options: [])
    private static let fenceRE = try? NSRegularExpression(pattern: #"```"#, options: [])
    private static let learnedPrefixRE = try? NSRegularExpression(pattern: #"^\s*-\s*\d{4}-\d{2}-\d{2} · learned by [^·\n]* · "#, options: [])
    private static let learnedLineRE = try? NSRegularExpression(pattern: #"^\s*-\s*\d{4}-\d{2}-\d{2} · learned by [^·\n]* · (.*)$"#, options: [])
    private static let alwaysCoreRE = try? NSRegularExpression(pattern: #"\b(?:allerg\w*|anaphyla\w*|intoleran\w*|vegetarian|vegan|halal|kosher|gluten|lactose|diet\w*|diabet\w*|asthma\w*|epilep\w*|pregnan\w*|medicat\w*|medicine|medical|disabilit\w*|wheelchair|blind|deaf|health)\b"#, options: [.caseInsensitive])
    private static let personRuleRE = try? NSRegularExpression(pattern: #"^(?:always|never|don[’']?t|do not|from now on|every time|whenever)\b"#, options: [.caseInsensitive])
    private static let trailingWhitespaceRE = try? NSRegularExpression(pattern: #"\s+$"#, options: [])
    private static let trailingPeriodRE = try? NSRegularExpression(pattern: #"\.$"#, options: [])
    private static let fencedJSONRE = try? NSRegularExpression(pattern: #"```(?:json)?\s*([\s\S]*?)```"#, options: [])
    private static let sentenceSplitRE = try? NSRegularExpression(pattern: #"(?<=[.!?])\s+|\n+"#, options: [])
    private static let wordRE = try? NSRegularExpression(pattern: #"[a-z0-9]+"#, options: [])
    private static let maskRE = try? NSRegularExpression(pattern: #"^«redacted \d+ chars»$"#, options: [])

    private static let pemRE = try? NSRegularExpression(pattern: #"(?s)(-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----)(.*?)(-----END [A-Z0-9 ]*PRIVATE KEY-----)"#, options: [])
    private static let keyPrefixRE = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(?:om[dg]_[A-Za-z0-9_-]{43}|sk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_-]{16,}|sk_(?:live|test)_[A-Za-z0-9]{16,}|xai-[A-Za-z0-9_-]{20,}|gsk_[A-Za-z0-9]{20,}|csk-[A-Za-z0-9]{32,}|LLM\|\d{6,}\|[A-Za-z0-9_-]{16,}|hf_[A-Za-z0-9]{20,}|pypi-AgE[A-Za-z0-9_-]{20,}|(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|gl(?:pat|dt|rtr?)-[A-Za-z0-9_-]{20,}(?:\.[A-Za-z0-9_-]+)*|xox[abposr]-[A-Za-z0-9-]{20,}|xapp-\d-[A-Za-z0-9-]{20,}|(?:AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|ya29\.[\w.+=/-]{20,}|npm_[A-Za-z0-9]{20,}|ntn_[A-Za-z0-9]{46}|pplx-[A-Za-z0-9]{48}|whsec_[A-Za-z0-9_-]{20,}|SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}|bak_[A-Za-z0-9_-]{20,})"#, options: [])
    private static let jwtRE = try? NSRegularExpression(pattern: #"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#, options: [])
    private static let bearerRE = try? NSRegularExpression(pattern: #"(?i)(\bBearer\s+)([A-Za-z0-9._~+/=-]{12,})"#, options: [])
    private static let basicRE = try? NSRegularExpression(pattern: #"(?i)(\bAuthorization\s*:\s*Basic\s+)([A-Za-z0-9+/=]{12,})"#, options: [])
    private static let keyValueRE = try? NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9])((?:api[_-]?key|apikey|secret|token|password|passwd|authorization|auth[_-]?token|access[_-]?key|private[_-]?key)s?)(["']?\s*[=:]\s*)(["']?)([A-Za-z0-9._~+/=-]{8,})\3"#, options: [])
    private static let keySuffixRE = try? NSRegularExpression(pattern: #"(?i)((?<=[A-Za-z0-9_-])([_-]key)s?=)(["']?)([A-Za-z0-9._~+/=-]+)\3"#, options: [])
    private static let secretFlagRE = try? NSRegularExpression(pattern: #"(?i)(--(?:token|password|passwd|api-key|apikey|secret|access-key|auth-token)(?:=|\s+))(["']?)(?!-)([A-Za-z0-9._~+/=-]+)"#, options: [])
    private static let urlUserInfoRE = try? NSRegularExpression(pattern: #"([a-z][a-z0-9+.-]{0,31}:\/\/[^\s/:@'"]+:)([^\s/@'"«»]+)(@)"#, options: [.caseInsensitive])

    private static func nsRange(_ range: Range<String.Index>, in text: String) -> NSRange {
        NSRange(range, in: text)
    }

    private static func allMatches(_ re: NSRegularExpression?, in text: String) -> [NSTextCheckingResult] {
        guard let re = re else { return [] }
        let length = (text as NSString).length
        return re.matches(in: text, options: [], range: NSRange(location: 0, length: length))
    }

    private static func firstMatch(_ re: NSRegularExpression?, in text: String) -> NSTextCheckingResult? {
        guard let re = re else { return nil }
        let length = (text as NSString).length
        return re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: length))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        let ns = text as NSString
        guard range.location + range.length <= ns.length else { return nil }
        return ns.substring(with: range)
    }

    private static func replacingMatches(_ re: NSRegularExpression?, in text: String, with replacement: String) -> String {
        guard let re = re else { return text }
        let length = (text as NSString).length
        return re.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: length), withTemplate: replacement)
    }

    private static func stripBullet(_ text: String) -> String {
        guard let match = firstMatch(bulletRE, in: text) else { return text }
        let ns = text as NSString
        let r = match.range(at: 0)
        guard r.location != NSNotFound, r.location + r.length <= ns.length else { return text }
        return ns.substring(from: r.location + r.length)
    }

    private static func togglesFence(_ line: String) -> Bool {
        let count = allMatches(fenceRE, in: line).count
        return count % 2 == 1
    }

    // MARK: - Dates

    static func memoryDate(_ date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        func pad(_ value: Int, _ width: Int) -> String {
            let raw = String(value)
            return String(repeating: "0", count: max(0, width - raw.count)) + raw
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    static func isMemoryDate(_ value: String) -> Bool {
        let length = (value as NSString).length
        guard firstMatch(untilDateRE, in: value) != nil, length == 10 else { return false }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        var cal = Calendar(identifier: .gregorian)
        if let utc = TimeZone(identifier: "UTC") { cal.timeZone = utc }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        guard let date = cal.date(from: comps) else { return false }
        let back = cal.dateComponents([.year, .month, .day], from: date)
        return back.year == parts[0] && back.month == parts[1] && back.day == parts[2]
    }

    // MARK: - Text and injection safety

    static func collapseWhitespace(_ text: String) -> String {
        let collapsed = replacingMatches(whitespaceRE, in: text, with: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sliceChars(_ text: String, _ maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        if text.count <= maxChars { return text }
        return String(text.prefix(maxChars))
    }

    static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        var view = String.UnicodeScalarView()
        var used = 0
        for scalar in text.unicodeScalars {
            let size = String(scalar).utf8.count
            if used + size > maxBytes { break }
            view.append(scalar)
            used += size
        }
        var result = String(view)
        while result.unicodeScalars.last?.value == 0xFFFD {
            result.removeLast()
        }
        return result
    }

    /// Strip control characters, bidi overrides and zero-width formatters that could hide
    /// text or break prompt framing. Newlines/tabs are optionally collapsed to spaces.
    static func sanitizeText(_ text: String, keepNewlines: Bool = false) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x0A || v == 0x0D || v == 0x09 {
                if keepNewlines {
                    scalars.append(scalar)
                } else {
                    scalars.append(" ")
                }
                continue
            }
            if v < 0x20 || v == 0x7F { continue }
            if v == 0x200B || v == 0x200C || v == 0x200D || v == 0x200E || v == 0x200F { continue }
            if v >= 0x202A && v <= 0x202E { continue }
            if v >= 0x2066 && v <= 0x2069 { continue }
            if v == 0xFEFF || v == 0x00AD { continue }
            scalars.append(scalar)
        }
        let cleaned = String(scalars)
        return keepNewlines ? cleaned : collapseWhitespace(cleaned)
    }

    static func jsonStringLiteral(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16, uppercase: false)
                    out += "\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    // MARK: - Secret redaction

    static func isMasked(_ value: String) -> Bool {
        firstMatch(maskRE, in: value) != nil
    }

    static func redactionMask(_ value: String) -> String {
        if isMasked(value) { return value }
        return "«redacted \(value.count) chars»"
    }

    private static func maskGroup(_ text: String, _ re: NSRegularExpression?, groupIndex: Int) -> String {
        guard let re = re else { return text }
        let ns = text as NSString
        let matches = allMatches(re, in: text)
        if matches.isEmpty { return text }
        let out = NSMutableString(string: text)
        for match in matches.reversed() {
            guard groupIndex < match.numberOfRanges else { continue }
            let range = match.range(at: groupIndex)
            guard range.location != NSNotFound, range.length > 0, range.location + range.length <= out.length else { continue }
            let original = out.substring(with: range)
            if isMasked(original) { continue }
            out.replaceCharacters(in: range, with: redactionMask(original))
        }
        return out as String
    }

    static func redactSecretsInText(_ text: String) -> String {
        if text.isEmpty || text.count < 8 { return text }
        var out = text
        out = maskGroup(out, pemRE, groupIndex: 2)
        out = maskGroup(out, keyPrefixRE, groupIndex: 0)
        out = maskGroup(out, jwtRE, groupIndex: 0)
        out = maskGroup(out, bearerRE, groupIndex: 2)
        out = maskGroup(out, basicRE, groupIndex: 2)
        out = maskGroup(out, keyValueRE, groupIndex: 4)
        out = maskGroup(out, keySuffixRE, groupIndex: 4)
        out = maskGroup(out, secretFlagRE, groupIndex: 3)
        out = maskGroup(out, urlUserInfoRE, groupIndex: 2)
        return out
    }

    static func containsSecrets(_ text: String) -> Bool {
        !text.isEmpty && redactSecretsInText(text) != text
    }

    // MARK: - Folding and matching

    static func factIdentity(_ text: String) -> String {
        var value = text.precomposedStringWithCanonicalMapping
        value = stripBullet(value)
        value = replacingMatches(whitespaceRE, in: value, with: " ")
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix(".") { value.removeLast() }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func foldForMatch(_ text: String) -> String {
        var value = text.precomposedStringWithCompatibilityMapping.lowercased()
        value = value.replacingOccurrences(of: "‘", with: "'")
        value = value.replacingOccurrences(of: "’", with: "'")
        value = value.replacingOccurrences(of: "ʼ", with: "'")
        value = value.replacingOccurrences(of: "“", with: "\"")
        value = value.replacingOccurrences(of: "”", with: "\"")
        value = replacingMatches(whitespaceRE, in: value, with: " ")
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func passageMatcher(_ passage: String) -> ((String) -> Bool)? {
        let folded = foldForMatch(passage)
        let alnum = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        if alnum < 3 { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: folded)
        let pattern = "(?<![\\p{L}\\p{N}])" + escaped + "(?![\\p{L}\\p{N}])"
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        return { text in
            let haystack = foldForMatch(text)
            let length = (haystack as NSString).length
            return re.firstMatch(in: haystack, options: [], range: NSRange(location: 0, length: length)) != nil
        }
    }

    static func stableSortLexicographic(_ values: [String]) -> [String] {
        values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Entry grammar

    struct MemoryEntryLine: Equatable {
        var line: Int
        var end: Int
        var raw: String
        var prefix: String
        var body: String
        var date: String
        var until: String?
        var struck: Bool
    }

    struct MemoryUpdate: Equatable {
        enum Action: String {
            case append
            case replace
            case remove
            case supersede
        }

        var action: Action
        var text: String?
        var oldText: String?
        var until: String?

        init(action: Action, text: String? = nil, oldText: String? = nil, until: String? = nil) {
            self.action = action
            self.text = text
            self.oldText = oldText
            self.until = until
        }
    }

    struct MemoryEditFailure: Error, Equatable {
        var code: String
        var error: String
    }

    enum MemoryEditResult: Equatable {
        case ok(next: String, entry: String?)
        case failure(MemoryEditFailure)

        var isOk: Bool {
            if case .ok = self { return true }
            return false
        }

        var failureValue: MemoryEditFailure? {
            if case .failure(let failure) = self { return failure }
            return nil
        }

        var nextValue: String? {
            if case .ok(let next, _) = self { return next }
            return nil
        }

        var entryValue: String? {
            if case .ok(_, let entry) = self { return entry }
            return nil
        }
    }

    struct MemoryEditOptions {
        var source: String
        var today: String
        var maxLines: Int
        var maxBytes: Int
        var entryMaxChars: Int
        var entryMaxLines: Int
        var fileMaxBytes: Int

        init(source: String = "bot", today: String, maxLines: Int = BotMemoryCore.maxLines, maxBytes: Int = BotMemoryCore.maxBytes, entryMaxChars: Int = BotMemoryCore.entryMaxChars, entryMaxLines: Int = BotMemoryCore.entryMaxLines, fileMaxBytes: Int = BotMemoryCore.fileMaxBytes) {
            self.source = source
            self.today = today
            self.maxLines = maxLines
            self.maxBytes = maxBytes
            self.entryMaxChars = entryMaxChars
            self.entryMaxLines = entryMaxLines
            self.fileMaxBytes = fileMaxBytes
        }
    }

    static func untilMark(_ until: String?) -> String {
        guard let until = until, isMemoryDate(until) else { return "" }
        return " · until \(until)"
    }

    static func parseMemoryEntries(_ text: String) -> [MemoryEntryLine] {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if line.hasSuffix("\r") { return String(line.dropLast()) }
            return line
        }
        var out: [MemoryEntryLine] = []
        var line = 0
        while line < lines.count {
            let raw = lines[line]
            guard let match = firstMatch(datedRE, in: raw),
                  let prefix = group(match, 1, in: raw),
                  let date = group(match, 2, in: raw),
                  let rest = group(match, 3, in: raw) else {
                line += 1
                continue
            }
            var open = togglesFence(raw)
            var end = line + 1
            var next = line + 1
            while next < lines.count && firstMatch(datedRE, in: lines[next]) == nil {
                let candidate = lines[next]
                let indented = candidate.hasPrefix(" ") || candidate.hasPrefix("\t")
                if !open && !indented && !candidate.hasPrefix("```") { break }
                if togglesFence(candidate) { open = !open }
                if !open { end = next + 1 }
                next += 1
            }
            let struck = rest.hasPrefix("~~")
            var until: String?
            if let mark = firstMatch(untilMarkRE, in: rest),
               let value = group(mark, 1, in: rest) {
                until = value
            }
            var body = replacingMatches(trailingMarksRE, in: rest, with: "")
            if body.hasPrefix("~~") { body.removeFirst(2) }
            if body.hasSuffix("~~") { body.removeLast(2) }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(MemoryEntryLine(line: line, end: end, raw: raw, prefix: prefix, body: body, date: date, until: until, struck: struck))
            line = end
        }
        return out
    }

    static func undatedLines(_ text: String) -> [String] {
        let entries = parseMemoryEntries(text)
        var inEntry = Set<Int>()
        for entry in entries {
            for index in entry.line..<entry.end { inEntry.insert(index) }
        }
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if line.hasSuffix("\r") { return String(line.dropLast()) }
            return line
        }
        var out: [String] = []
        for (index, raw) in lines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || inEntry.contains(index) || trimmed.hasPrefix("#") { continue }
            out.append(trimmed)
        }
        return out
    }

    static func isExpired(_ entry: MemoryEntryLine, today: String) -> Bool {
        guard !entry.struck, let until = entry.until else { return false }
        return until < today
    }

    static func isRetired(_ entry: MemoryEntryLine) -> Bool {
        let range = NSRange(location: 0, length: (entry.raw as NSString).length)
        if let re = try? NSRegularExpression(pattern: #" · until \d{4}-\d{2}-\d{2}(?: · (?:updated|confirmed) \d{4}-\d{2}-\d{2})* · expired \d{4}-\d{2}-\d{2}(?: · |$)"#, options: []),
           re.firstMatch(in: entry.raw, options: [], range: range) != nil {
            return true
        }
        if let match = firstMatch(trailingMarksRE, in: entry.raw),
           let trailing = group(match, 0, in: entry.raw),
           trailing.range(of: #" · expired \d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func lastChanged(_ entry: MemoryEntryLine) -> String {
        var dates: [String] = [entry.date]
        if let match = firstMatch(trailingMarksRE, in: entry.raw),
           let trailing = group(match, 0, in: entry.raw),
           let re = try? NSRegularExpression(pattern: #" · (?:updated|confirmed) (\d{4}-\d{2}-\d{2})"#, options: []) {
            let ns = trailing as NSString
            for mark in re.matches(in: trailing, options: [], range: NSRange(location: 0, length: ns.length)) {
                if let value = group(mark, 1, in: trailing) { dates.append(value) }
            }
        }
        return dates.sorted().last ?? entry.date
    }

    static func alwaysCore(_ body: String) -> Bool {
        firstMatch(alwaysCoreRE, in: body) != nil
    }

    static func lineFactIdentity(_ line: String) -> String {
        if let entry = parseMemoryEntries(line).first {
            return entry.struck ? "" : factIdentity(entry.body)
        }
        return factIdentity(line.replacingOccurrences(of: "~~", with: ""))
    }

    static func notebookIdentities(_ text: String) -> Set<String> {
        var out = Set<String>()
        for line in text.components(separatedBy: "\n") {
            let identity = lineFactIdentity(line)
            if !identity.isEmpty { out.insert(identity) }
        }
        return out
    }

    static func withoutExpired(_ text: String, today: String) -> (text: String, hidden: Int) {
        let expired = parseMemoryEntries(text).filter { isExpired($0, today: today) }
        if expired.isEmpty { return (text, 0) }
        var dropped = Set<Int>()
        for entry in expired {
            for index in entry.line..<entry.end { dropped.insert(index) }
        }
        let lines = text.components(separatedBy: "\n")
        let kept = lines.enumerated().filter { !dropped.contains($0.offset) }.map { $0.element }
        return (kept.joined(separator: "\n"), expired.count)
    }

    static func withoutSuperseded(_ text: String) -> String {
        var dropped = Set<Int>()
        for entry in parseMemoryEntries(text) where entry.struck {
            for index in entry.line..<entry.end { dropped.insert(index) }
        }
        if dropped.isEmpty { return text }
        let lines = text.components(separatedBy: "\n")
        return lines.enumerated().filter { !dropped.contains($0.offset) }.map { $0.element }.joined(separator: "\n")
    }

    static func withoutMentions(_ text: String, mentions: (String) -> Bool) -> (text: String, removed: [String]) {
        let lines = text.components(separatedBy: "\n")
        let entries = parseMemoryEntries(text)
        var drop = Set<Int>()
        var entryLines = Set<Int>()
        var removed: [String] = []
        for entry in entries {
            for index in entry.line..<entry.end { entryLines.insert(index) }
            var parts: [String] = [entry.body]
            if entry.line + 1 < entry.end {
                parts.append(contentsOf: lines[(entry.line + 1)..<min(entry.end, lines.count)])
            }
            let joined = parts.joined(separator: "\n")
            if !mentions(joined) { continue }
            for index in entry.line..<entry.end { drop.insert(index) }
            removed.append(entry.body)
        }
        var frontmatter = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
        for (index, line) in lines.enumerated() {
            if index > 0 && frontmatter && line.trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
                frontmatter = false
                continue
            }
            if frontmatter || entryLines.contains(index) { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#") { continue }
            let bare = stripBullet(trimmed).replacingOccurrences(of: "~~", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if bare.isEmpty || !mentions(bare) { continue }
            drop.insert(index)
            removed.append(bare)
        }
        if drop.isEmpty { return (text, []) }
        let kept = lines.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }
        return (kept.joined(separator: "\n"), removed)
    }

    // MARK: - Memory entry/update (workspace updateMemory parity)

    static func normaliseEntryText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = stripBullet(text)
        if text.contains("```") {
            let parts = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            text = parts.enumerated().map { $0.offset == 0 ? $0.element : "  " + $0.element }.joined(separator: "\n")
        } else {
            text = collapseWhitespace(text)
        }
        text = sliceChars(text, entryMaxChars)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitizeSource(_ source: String?) -> String {
        let raw = source ?? ""
        var clean = raw.replacingOccurrences(of: "·", with: "-")
        clean = collapseWhitespace(clean)
        return sliceChars(clean, 60)
    }

    static func memoryEntry(text: String, source: String?, today: String, until: String? = nil) -> String {
        let safe = redactSecretsInText(text)
        let body = normaliseEntryText(safe)
        let src = sanitizeSource(source)
        let prefix = "- \(today) · " + (src.isEmpty ? "" : "from \(src) · ")
        return prefix + body + untilMark(until)
    }

    static func memoryLineCount(_ text: String) -> Int {
        if text.isEmpty { return 0 }
        var count = text.components(separatedBy: "\n").count
        if text.hasSuffix("\n") { count -= 1 }
        return max(0, count)
    }

    static func memoryOverBudget(_ text: String, maxLines: Int = BotMemoryCore.maxLines, maxBytes: Int = BotMemoryCore.maxBytes) -> Bool {
        memoryLineCount(text) > maxLines || text.utf8.count > maxBytes
    }

    static func truncateMemory(_ text: String, maxLines: Int = BotMemoryCore.maxLines, maxBytes: Int = BotMemoryCore.maxBytes) -> (text: String, truncated: Bool) {
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { lines.removeLast() }
        var truncated = false
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            truncated = true
        }
        var result = lines.joined(separator: "\n")
        if result.utf8.count > maxBytes {
            result = truncateUTF8(result, maxBytes: maxBytes)
            truncated = true
        }
        return (result, truncated)
    }

    private static func appendMemoryEntry(_ current: String, _ entry: String) -> String {
        let base = replacingMatches(trailingWhitespaceRE, in: current, with: "")
        if base.isEmpty { return entry + "\n" }
        return base + "\n" + entry + "\n"
    }

    private static func entryResidual(_ line: String) -> String {
        if let parsed = parseMemoryEntries(line).first {
            return factIdentity(parsed.body)
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return factIdentity(stripBullet(trimmed).replacingOccurrences(of: "~~", with: ""))
    }

    private static func checkedEdit(current: String, next: String, entry: String?, options: MemoryEditOptions) -> MemoryEditResult {
        var final = next
        if !final.isEmpty && !final.hasSuffix("\n") { final += "\n" }
        if final.utf8.count > options.fileMaxBytes {
            return .failure(MemoryEditFailure(code: "full", error: "MEMORY.md would exceed \(options.fileMaxBytes) bytes."))
        }
        if memoryOverBudget(final, maxLines: options.maxLines, maxBytes: options.maxBytes) && final.count > current.count {
            return .failure(MemoryEditFailure(code: "full", error: "MEMORY.md is over its budget (\(options.maxLines) lines / \(options.maxBytes) bytes); tidy it before adding more."))
        }
        return .ok(next: final, entry: entry)
    }

    private static func failure(_ code: String, _ error: String) -> MemoryEditResult {
        .failure(MemoryEditFailure(code: code, error: error))
    }

    static func editMemoryText(current: String, update: MemoryUpdate, options: MemoryEditOptions) -> MemoryEditResult {
        let action = update.action
        let today = options.today
        guard isMemoryDate(today) else {
            return failure("invalid", "today must be a date (YYYY-MM-DD).")
        }
        if let until = update.until, !isMemoryDate(until) {
            return failure("invalid", "until must be a date (YYYY-MM-DD).")
        }
        if action == .remove && update.until != nil {
            return failure("invalid", "remove does not take until.")
        }

        let rawText = update.text ?? ""
        let rawOld = update.oldText ?? ""

        if action == .append || action == .supersede || action == .replace {
            let cleaned = normaliseEntryText(redactSecretsInText(rawText))
            if cleaned.isEmpty {
                return failure("invalid", "\(action.rawValue) needs text.")
            }
        }
        if action != .append {
            if rawOld.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let verb: String
                switch action {
                case .remove: verb = "remove"
                case .replace: verb = "replace"
                case .supersede: verb = "supersede"
                case .append: verb = "append"
                }
                return failure("invalid", "\(action.rawValue) needs old_text: the passage to \(verb).")
            }
        }

        if action == .append {
            let entry = memoryEntry(text: rawText, source: options.source, today: today, until: update.until)
            let next = appendMemoryEntry(current, entry)
            return checkedEdit(current: current, next: next, entry: entry, options: options)
        }

        guard let range = current.range(of: rawOld) else {
            return failure("conflict", "old_text was not found in the memory.")
        }
        if current.range(of: rawOld, range: range.upperBound..<current.endIndex) != nil {
            return failure("conflict", "old_text matches more than once in the memory. Pass a longer, unique passage.")
        }

        var lines = current.components(separatedBy: "\n")
        let prefixPart = current[..<range.lowerBound]
        let throughPart = current[..<range.upperBound]
        let startLine = prefixPart.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let endLine = throughPart.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }

        if startLine != endLine {
            if action == .supersede {
                return failure("invalid", "supersede needs old_text on one line.")
            }
            var next = current
            if action == .remove {
                next.removeSubrange(range)
            } else {
                let replacement = normaliseEntryText(redactSecretsInText(rawText))
                next.replaceSubrange(range, with: replacement)
            }
            return checkedEdit(current: current, next: next, entry: nil, options: options)
        }

        guard startLine >= 0, startLine < lines.count else {
            return failure("conflict", "old_text was not found in the memory.")
        }
        let line = lines[startLine]
        guard let relative = line.range(of: rawOld) else {
            return failure("conflict", "old_text was not found in the memory.")
        }
        let parsed = parseMemoryEntries(line).first
        let cleanText = normaliseEntryText(redactSecretsInText(rawText))

        switch action {
        case .remove:
            var restLine = line
            restLine.removeSubrange(relative)
            if parsed != nil {
                if entryResidual(restLine).isEmpty {
                    lines.remove(at: startLine)
                } else {
                    lines[startLine] = replacingMatches(trailingWhitespaceRE, in: restLine, with: "")
                }
            } else {
                if entryResidual(restLine).isEmpty {
                    lines.remove(at: startLine)
                } else {
                    lines[startLine] = restLine
                }
            }
            return checkedEdit(current: current, next: lines.joined(separator: "\n"), entry: nil, options: options)

        case .supersede:
            guard let parsed = parsed else {
                return failure("conflict", "old_text must match a dated memory entry to supersede.")
            }
            if parsed.struck {
                return failure("conflict", "That entry is already superseded.")
            }
            let until = update.until ?? parsed.until
            let entry = memoryEntry(text: rawText, source: options.source, today: today, until: until)
            let struck = "\(parsed.prefix)~~\(parsed.body)~~ · superseded \(today)"
            lines[startLine] = struck
            var next = lines.joined(separator: "\n")
            next = appendMemoryEntry(next, entry)
            return checkedEdit(current: current, next: next, entry: entry, options: options)

        case .replace:
            if let parsed = parsed {
                if parsed.struck {
                    return failure("conflict", "That entry is superseded; append a new entry instead.")
                }
                var restLine = line
                restLine.replaceSubrange(relative, with: cleanText)
                let reparsed = parseMemoryEntries(restLine).first
                let body = reparsed?.body ?? cleanText
                let until = update.until ?? parsed.until
                let updatedLine = parsed.prefix + body + " · updated \(today)" + untilMark(until)
                lines[startLine] = updatedLine
                return checkedEdit(current: current, next: lines.joined(separator: "\n"), entry: updatedLine, options: options)
            }
            var restLine = line
            restLine.replaceSubrange(relative, with: cleanText)
            lines[startLine] = restLine
            return checkedEdit(current: current, next: lines.joined(separator: "\n"), entry: nil, options: options)

        case .append:
            return failure("invalid", "append is handled above.")
        }
    }

    // MARK: - Tidy / contradictions

    struct Contradiction: Equatable {
        var a: Int
        var b: Int
        var keep: String
        var remainder: String?
    }

    struct TidySupersede: Equatable {
        var loser: MemoryEntryLine
        var winner: MemoryEntryLine
        var remainder: String?
    }

    struct TidyPlan: Equatable {
        var expired: [MemoryEntryLine]
        var duplicates: [MemoryEntryLine]
        var superseded: [TidySupersede]
        var deferred: Int
    }

    private static func duplicatesOf(_ live: [MemoryEntryLine]) -> [MemoryEntryLine] {
        var byKey: [String: [MemoryEntryLine]] = [:]
        for entry in live {
            let key = factIdentity(entry.body)
            if key.isEmpty { continue }
            byKey[key, default: []].append(entry)
        }
        var older: [MemoryEntryLine] = []
        for (_, group) in byKey {
            if group.count < 2 { continue }
            let sorted = group.sorted { x, y in
                if x.date == y.date { return x.line > y.line }
                return x.date > y.date
            }
            older.append(contentsOf: sorted.dropFirst())
        }
        return older.sorted { $0.line < $1.line }
    }

    static func contradictionCandidates(_ text: String, today: String) -> [MemoryEntryLine] {
        let live = parseMemoryEntries(text).filter { !$0.struck && !isExpired($0, today: today) }
        let dupes = Set(duplicatesOf(live).map { $0.line })
        return live.filter { !dupes.contains($0.line) }
    }

    static func contradictionBudget(_ liveEntries: Int) -> Int {
        Int(floor(Double(liveEntries) * contradictionShare))
    }

    static func planTidy(_ text: String, today: String, contradictions: [Contradiction] = [], minimumBudget: Int = 0) -> TidyPlan {
        let entries = parseMemoryEntries(text)
        let expired = entries.filter { isExpired($0, today: today) }
        let live = entries.filter { !$0.struck && !isExpired($0, today: today) }
        let duplicates = duplicatesOf(live)
        let candidates = contradictionCandidates(text, today: today)
        let budget = max(minimumBudget, contradictionBudget(live.count))
        var touched = Set<Int>()
        var superseded: [TidySupersede] = []
        var deferred = 0
        for pair in contradictions {
            guard pair.a >= 0, pair.b >= 0, pair.a < candidates.count, pair.b < candidates.count else { continue }
            let first = candidates[pair.a]
            let second = candidates[pair.b]
            if first.line == second.line { continue }
            let winner: MemoryEntryLine
            let loser: MemoryEntryLine
            if pair.keep == "a" {
                winner = first
                loser = second
            } else {
                winner = second
                loser = first
            }
            if touched.contains(winner.line) || touched.contains(loser.line) { continue }
            if superseded.count >= budget {
                deferred += 1
                continue
            }
            superseded.append(TidySupersede(loser: loser, winner: winner, remainder: pair.remainder))
            touched.insert(loser.line)
            touched.insert(winner.line)
        }
        return TidyPlan(expired: expired, duplicates: duplicates, superseded: superseded, deferred: deferred)
    }

    static func planChanges(_ plan: TidyPlan) -> Int {
        plan.expired.count + plan.duplicates.count + plan.superseded.count
    }

    static func applyTidy(_ text: String, plan: TidyPlan, today: String) -> (text: String, archived: [String]) {
        let originalLines = text.components(separatedBy: "\n")
        var lines = originalLines
        var drop = Set<Int>()
        for duplicate in plan.duplicates { drop.insert(duplicate.line) }
        for entry in plan.expired {
            for index in entry.line..<entry.end { drop.insert(index) }
        }
        for item in plan.superseded {
            guard item.loser.line >= 0, item.loser.line < lines.count else { continue }
            let struck = "\(item.loser.prefix)~~\(item.loser.body)~~ · superseded \(today)"
            if let remainder = item.remainder, !remainder.isEmpty {
                lines[item.loser.line] = struck + "\n- \(today) · from tidy-up · \(remainder)"
            } else {
                lines[item.loser.line] = struck
            }
        }
        var archived: [String] = []
        for entry in plan.expired {
            var pieces: [String] = ["\(entry.raw) · expired \(today)"]
            if entry.line + 1 < entry.end {
                let upper = min(entry.end, originalLines.count)
                if entry.line + 1 < upper {
                    pieces.append(contentsOf: originalLines[(entry.line + 1)..<upper])
                }
            }
            archived.append(pieces.joined(separator: "\n"))
        }
        let kept = lines.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }
        return (kept.joined(separator: "\n"), archived)
    }

    static func contradictionPrompt(_ candidates: [MemoryEntryLine]) -> String {
        let listed = candidates.prefix(promptEntries).enumerated().map { index, entry in
            "[\(index)] (\(entry.date)) \(entry.body)"
        }.joined(separator: "\n")
        return [
            "You are the TIDY step of a memory system. You have no tools. Read only the numbered notebook lines below, each with the date it was written.",
            "",
            listed.isEmpty ? "(nothing)" : listed,
            "",
            "Find pairs of lines that cannot both be true now: a direct contradiction about the same thing (a changed number, a new city, a reversed preference) — not a refinement, not two different topics, not two facts that can both hold.",
            "Numbers, signs and symbols matter: \"balance is -10\" and \"balance is 10\" contradict; \"uses C\" and \"uses C++\" may both be true.",
            "For each pair say which to keep: the later line unless the earlier one is clearly the correction.",
            "When the line that loses also states other facts that are still true, give them as remainder, one sentence, worded as in the line; otherwise omit remainder.",
            "Answer with one JSON object and nothing else:",
            "{\"pairs\": [{\"a\": <index>, \"b\": <index>, \"keep\": \"a\"|\"b\", \"remainder\": \"optional\"}]}",
            "An empty list {\"pairs\": []} is the normal answer. Never invent a contradiction.",
        ].joined(separator: "\n")
    }

    private static func jsonInt(_ value: Any?) -> Int? {
        guard let value = value, !(value is Bool) else { return nil }
        if let number = value as? NSNumber {
            let double = number.doubleValue
            if double.isFinite && double.rounded() == double && double >= -9_007_199_254_740_991 && double <= 9_007_199_254_740_991 {
                return number.intValue
            }
        }
        if let int = value as? Int { return int }
        return nil
    }

    private static func jsonDouble(_ value: Any?) -> Double? {
        guard let value = value, !(value is Bool) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        return nil
    }

    private static func jsonString(_ value: Any?) -> String? {
        value as? String
    }

    private static func stripFencedJSON(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = firstMatch(fencedJSONRE, in: trimmed),
           let inner = group(match, 1, in: trimmed) {
            return inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func jsonObjectSlice(_ text: String) -> String? {
        let candidate = stripFencedJSON(text)
        guard let start = candidate.firstIndex(of: "{"), let end = candidate.lastIndex(of: "}"), start < end else { return nil }
        return String(candidate[start...end])
    }

    static func parseContradictions(_ text: String, count: Int) -> [Contradiction] {
        guard let slice = jsonObjectSlice(text),
              let data = slice.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any],
              let pairs = dict["pairs"] as? [Any] else { return [] }
        var out: [Contradiction] = []
        var seen = Set<String>()
        let limit = min(count, promptEntries)
        for pair in pairs {
            guard let dict = pair as? [String: Any] else { continue }
            guard let a = jsonInt(dict["a"]), let b = jsonInt(dict["b"]), a != b else { continue }
            guard let keep = jsonString(dict["keep"]), keep == "a" || keep == "b" else { continue }
            if a < 0 || b < 0 || a >= limit || b >= limit { continue }
            let key = "\(min(a, b)):\(max(a, b))"
            if seen.contains(key) { continue }
            seen.insert(key)
            var remainder: String?
            if let raw = jsonString(dict["remainder"]) {
                let cleaned = sliceChars(collapseWhitespace(raw.replacingOccurrences(of: "~~", with: "")), 300)
                if !cleaned.isEmpty { remainder = cleaned }
            }
            out.append(Contradiction(a: a, b: b, keep: keep, remainder: remainder))
        }
        return out
    }

    // MARK: - Organize

    struct TopicMove: Equatable {
        var entry: MemoryEntryLine
        var topic: String
        var aliases: [String]
    }

    static func organizeCandidates(_ text: String, today: String, core: Set<String>) -> [MemoryEntryLine] {
        let entries = parseMemoryEntries(text).filter { entry in
            if entry.struck || isExpired(entry, today: today) { return false }
            if core.contains(factIdentity(entry.body)) { return false }
            if alwaysCore(entry.body) { return false }
            let trimmed = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if firstMatch(personRuleRE, in: trimmed) != nil { return false }
            return true
        }
        return Array(entries.prefix(organizePromptEntries))
    }

    static func organizePrompt(_ candidates: [MemoryEntryLine], topics: String, today: String? = nil) -> String {
        let listed = candidates.enumerated().map { index, entry in
            "[\(index)] \(entry.body) (noted \(entry.date))"
        }.joined(separator: "\n")
        let datePart = today.map { " (today is \($0))" } ?? ""
        return [
            "You are the ORGANIZE step of a memory system. You have no tools. Read only what is below.",
            "",
            "An assistant's core notebook, loaded into every conversation, holds these numbered lines\(datePart):",
            listed.isEmpty ? "(nothing)" : listed,
            "",
            "Topic files it already keeps:\n\(topics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(none yet)" : topics.trimmingCharacters(in: .whitespacesAndNewlines))",
            "",
            "Core, never moved: facts about the person themselves that matter in any conversation — their name, where they live now, their company and role, their diet, allergies and health needs, how they like to be spoken to, and standing decisions.",
            "Move a line only when it is detail about a particular subject: another person (\"asha\"), a project or client, a trip or a place, likes and dislikes in one domain (\"food\"). Reuse an existing topic name when one fits; otherwise name a new one in one or two words.",
            "Also move a work log that is finished or stale: a progress or status line about one task, ticket, pull request, release, deploy or errand that is done, merged, shipped or cancelled, or that was noted more than two weeks ago and has not changed since. File it under its project's topic when one fits, otherwise under \"work-log\".",
            "Never move a rule or preference the person gave (\"always…\", \"never…\", \"from now on…\"), even when it names a project.",
            "When in doubt, keep the line in the notebook.",
            "For each line to move, give its number, the topic, and aliases: two to five other words someone might use when asking about that subject.",
            "Answer with one JSON object and nothing else:",
            "{\"moves\": [{\"i\": <number>, \"topic\": \"name\", \"aliases\": [\"...\"]}]}",
            "When every line is core, answer {\"moves\": []}.",
        ].joined(separator: "\n")
    }

    static func parseMoves(_ text: String, candidates: [MemoryEntryLine]) -> [TopicMove]? {
        guard let slice = jsonObjectSlice(text),
              let data = slice.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any],
              let moves = dict["moves"] as? [Any] else { return nil }
        var out: [TopicMove] = []
        var seen = Set<Int>()
        for move in moves {
            guard let moveDict = move as? [String: Any] else { return nil }
            guard let index = jsonInt(moveDict["i"]), index >= 0, index < candidates.count else { return nil }
            guard let topicRaw = jsonString(moveDict["topic"]), let topic = topicFileName(topicRaw) else { return nil }
            if seen.contains(index) { continue }
            seen.insert(index)
            var aliases: [String] = []
            if let rawAliases = moveDict["aliases"] as? [Any] {
                for item in rawAliases {
                    guard let raw = item as? String else { continue }
                    var cleaned = raw
                    for ch in [",", "[", "]"] {
                        cleaned = cleaned.replacingOccurrences(of: ch, with: " ")
                    }
                    cleaned = collapseWhitespace(cleaned.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " "))
                    cleaned = sliceChars(cleaned, 40)
                    if cleaned.isEmpty { continue }
                    if !aliases.contains(cleaned) { aliases.append(cleaned) }
                    if aliases.count >= 8 { break }
                }
            }
            out.append(TopicMove(entry: candidates[index], topic: topic, aliases: aliases))
        }
        return out
    }

    static func applyMoves(_ text: String, moves: [TopicMove]) -> (text: String, byTopic: [String: (lines: [String], aliases: [String])]) {
        let lines = text.components(separatedBy: "\n")
        var drop = Set<Int>()
        var byTopic: [String: (lines: [String], aliases: [String])] = [:]
        for move in moves {
            if move.entry.line < move.entry.end {
                for index in move.entry.line..<move.entry.end { drop.insert(index) }
            }
            let upper = min(move.entry.end, lines.count)
            var rawLines: [String] = []
            if move.entry.line < upper {
                rawLines = Array(lines[move.entry.line..<upper])
            }
            var group = byTopic[move.topic] ?? (lines: [], aliases: [])
            group.lines.append(rawLines.joined(separator: "\n"))
            for alias in move.aliases where !group.aliases.contains(alias) {
                group.aliases.append(alias)
            }
            byTopic[move.topic] = group
        }
        let kept = lines.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }
        return (kept.joined(separator: "\n"), byTopic)
    }

    // MARK: - Topics

    struct TopicHeader: Equatable {
        var title: String?
        var description: String?
        var aliases: [String]
    }

    static let topicIndexMaxTopics = 40
    static let topicIndexMaxChars = 2_000

    private static func unquoteYAML(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            let inner = String(value.dropFirst().dropLast())
            if let data = ("\"" + inner + "\"").data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data, options: []),
               let parsed = object as? String {
                return parsed.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    static func parseTopicHeader(_ text: String) -> TopicHeader {
        var header = TopicHeader(title: nil, description: nil, aliases: [])
        let lines = text.components(separatedBy: "\n")
        var index = 0
        var heading: String?
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { index += 1; continue }
            if trimmed.hasPrefix("#") {
                let stripped = String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                if heading == nil && !stripped.isEmpty { heading = sliceChars(stripped, 160) }
                index += 1
                continue
            }
            break
        }
        if index < lines.count, lines[index].trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
            var fieldLines: [String] = []
            var cursor = index + 1
            while cursor < lines.count {
                if lines[cursor].trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
                    cursor += 1
                    break
                }
                fieldLines.append(lines[cursor])
                cursor += 1
            }
            var lineIndex = 0
            while lineIndex < fieldLines.count {
                let line = fieldLines[lineIndex]
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    let key = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let valueRaw = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if key == "title" || key == "description" {
                        let parsed = valueRaw.isEmpty ? "" : sliceChars(unquoteYAML(valueRaw), 160)
                        if !parsed.isEmpty {
                            if key == "title" { header.title = parsed } else { header.description = parsed }
                        }
                    } else if key == "aliases" || key == "tags" {
                        var items: [String] = []
                        if valueRaw.hasPrefix("[") {
                            let inner = valueRaw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                            items.append(contentsOf: inner.split(separator: ",", omittingEmptySubsequences: false).map(String.init))
                        } else if !valueRaw.isEmpty {
                            items.append(contentsOf: valueRaw.split(separator: ",", omittingEmptySubsequences: false).map(String.init))
                        } else {
                            var lookahead = lineIndex + 1
                            while lookahead < fieldLines.count {
                                let candidate = fieldLines[lookahead].trimmingCharacters(in: .whitespaces)
                                if candidate.hasPrefix("- ") {
                                    items.append(String(candidate.dropFirst(2)))
                                    lineIndex = lookahead
                                    lookahead += 1
                                } else {
                                    break
                                }
                            }
                        }
                        for item in items {
                            let cleaned = sliceChars(unquoteYAML(item), 40)
                            if cleaned.isEmpty { continue }
                            if !header.aliases.contains(cleaned) { header.aliases.append(cleaned) }
                        }
                    }
                }
                lineIndex += 1
            }
        }
        header.aliases = Array(header.aliases.prefix(12))
        if header.title == nil, let heading = heading { header.title = heading }
        return header
    }

    static func topicWords(name: String, header: TopicHeader) -> [String] {
        let base = name.replacingOccurrences(of: ".md", with: "", options: .caseInsensitive)
        let nameWords = base.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
        let combined = ([nameWords, header.title ?? "", header.description ?? ""] + header.aliases).joined(separator: " ").lowercased()
        var seen = Set<String>()
        var out: [String] = []
        for word in combined.components(separatedBy: CharacterSet.alphanumerics.inverted) {
            if word.count < 3 { continue }
            if seen.contains(word) { continue }
            seen.insert(word)
            out.append(word)
        }
        return out
    }

    static func topicBody(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = trimmed.components(separatedBy: "\n")
        while let first = lines.first {
            let probe = first.trimmingCharacters(in: .whitespacesAndNewlines)
            if probe.isEmpty || probe.hasPrefix("#") {
                lines.removeFirst()
            } else {
                break
            }
        }
        if lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
            var idx = 1
            while idx < lines.count && lines[idx].trimmingCharacters(in: .whitespacesAndNewlines) != "---" { idx += 1 }
            if idx < lines.count { lines.removeFirst(idx + 1) }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func renderTopicIndex(_ topics: [(name: String, header: TopicHeader)]) -> String {
        if topics.isEmpty { return "" }
        let ordered = topics.sorted { a, b in
            let aArchive = a.name == "archive.md"
            let bArchive = b.name == "archive.md"
            if aArchive != bArchive { return !aArchive }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        var lines: [String] = []
        var length = 0
        var omitted = 0
        for item in ordered {
            if lines.count >= topicIndexMaxTopics {
                omitted += 1
                continue
            }
            let about: String
            if item.name == "archive.md" {
                about = "older notes moved out of MEMORY.md, kept for the record"
            } else {
                about = [item.header.title, item.header.description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            }
            let also = item.header.aliases.isEmpty ? "" : " (also: \(item.header.aliases.joined(separator: ", ")))"
            var line = "- memory/\(item.name)"
            if !about.isEmpty { line += " — \(about)" }
            line += also
            line = collapseWhitespace(line)
            if length + line.count + 1 > topicIndexMaxChars {
                omitted += 1
                continue
            }
            lines.append(line)
            length += line.count + 1
        }
        if omitted > 0 { lines.append("- …and \(omitted) more in memory/") }
        return lines.joined(separator: "\n")
    }

    private static func yamlScalar(_ raw: String) -> String {
        let clean = sliceChars(collapseWhitespace(raw), 160)
        return jsonStringLiteral(clean)
    }

    static func mergeTopicText(existing: String?, title: String, description: String? = nil, aliases: [String], lines: [String]) -> String {
        let body = lines.joined(separator: "\n")
        let cleanTitle = sliceChars(collapseWhitespace(title), 160)
        let cleanDescription = description.map { sliceChars(collapseWhitespace($0), 160) }.flatMap { $0.isEmpty ? nil : $0 }
        if existing == nil || (existing ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var uniqueAliases: [String] = []
            for alias in aliases where !alias.isEmpty && !uniqueAliases.contains(alias) {
                uniqueAliases.append(alias)
                if uniqueAliases.count >= 12 { break }
            }
            var out = "---\ntitle: \(yamlScalar(cleanTitle))\n"
            if let description = cleanDescription { out += "description: \(yamlScalar(description))\n" }
            if !uniqueAliases.isEmpty { out += "aliases: [\(uniqueAliases.joined(separator: ", "))]\n" }
            out += "---\n\n\(body)\n"
            return out
        }
        let current = existing ?? ""
        let header = parseTopicHeader(current)
        let oldTitle = header.title ?? ""
        let newTitle = oldTitle.isEmpty ? cleanTitle : oldTitle
        let newDescription = cleanDescription ?? header.description
        var newAliases = header.aliases
        for alias in aliases where !alias.isEmpty && !newAliases.contains(alias) {
            newAliases.append(alias)
        }
        newAliases = Array(newAliases.prefix(12))
        let existingBody = topicBody(current)
        let sep = existingBody.isEmpty ? "" : "\n"
        var out = "---\ntitle: \(yamlScalar(newTitle))\n"
        if let description = newDescription, !description.isEmpty { out += "description: \(yamlScalar(description))\n" }
        if !newAliases.isEmpty { out += "aliases: [\(newAliases.joined(separator: ", "))]\n" }
        out += "---\n\n\(existingBody)\(sep)\(body)\n"
        return out
    }

    // MARK: - Capture

    enum CandidateKind: String, Equatable {
        case preference
        case fact
        case decision
        case outcome
    }

    struct Candidate: Equatable {
        var text: String
        var kind: CandidateKind
        var until: String?
        var aboutUser: Bool
        var evidence: String?
        var topic: String?
        var topicTitle: String?
        var topicDescription: String?
        var topicAliases: [String]
        var from: String?
        var noted: Bool

        init(text: String, kind: CandidateKind, until: String? = nil, aboutUser: Bool = false, evidence: String? = nil, topic: String? = nil, topicTitle: String? = nil, topicDescription: String? = nil, topicAliases: [String] = [], from: String? = nil, noted: Bool = false) {
            self.text = text
            self.kind = kind
            self.until = until
            self.aboutUser = aboutUser
            self.evidence = evidence
            self.topic = topic
            self.topicTitle = topicTitle
            self.topicDescription = topicDescription
            self.topicAliases = topicAliases
            self.from = from
            self.noted = noted
        }
    }

    static let minConfidence = 0.6
    static let maxCandidates = 8
    static let candidateTextMax = 300
    static let trivialBytes = 24
    static let captureMarker = "You are the CAPTURE step of a memory system"

    static func topicFileName(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".md") { value.removeLast(3) }
        var out = ""
        var lastDash = false
        for scalar in value.unicodeScalars {
            let isLetter = CharacterSet.alphanumerics.contains(scalar)
            if isLetter {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        out = sliceChars(out, 40)
        while out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty || out == "archive" || out == "memory" { return nil }
        return out + ".md"
    }

    static func worthCapturing(said: String, replied: String) -> Bool {
        said.utf8.count >= trivialBytes || replied.utf8.count >= trivialBytes
    }

    static func parseCandidates(_ text: String, today: String, max: Int = BotMemoryCore.maxCandidates) -> [Candidate] {
        let candidateText = stripFencedJSON(text)
        guard let data = candidateText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) else { return [] }
        var rawItems: [Any]
        if let array = object as? [Any] {
            rawItems = array
        } else if let dict = object as? [String: Any], let array = dict["candidates"] as? [Any] {
            rawItems = array
        } else {
            return []
        }
        var out: [Candidate] = []
        let limit = Swift.max(0, min(max, maxCandidates))
        for item in rawItems {
            if out.count >= limit { break }
            guard let dict = item as? [String: Any] else { continue }
            guard let kindRaw = jsonString(dict["kind"]), let kind = CandidateKind(rawValue: kindRaw.lowercased()) else { continue }
            guard let confidence = jsonDouble(dict["confidence"]), confidence >= minConfidence else { continue }
            guard let textRaw = jsonString(dict["text"]) else { continue }
            let cleaned = sliceChars(collapseWhitespace(redactSecretsInText(textRaw)), candidateTextMax)
            if cleaned.isEmpty { continue }
            var until: String?
            if let rawUntil = jsonString(dict["until"]), isMemoryDate(rawUntil), rawUntil >= today {
                until = rawUntil
            }
            var aboutUser = (dict["aboutUser"] as? Bool) ?? false
            if aboutUser && (kind != .preference && kind != .fact) { aboutUser = false }
            if aboutUser && until != nil { aboutUser = false }
            var evidence: String?
            if let rawEvidence = jsonString(dict["evidence"]) {
                let cleanedEvidence = sliceChars(collapseWhitespace(redactSecretsInText(rawEvidence)), 300)
                if !cleanedEvidence.isEmpty { evidence = cleanedEvidence }
            }
            let topic = topicFileName(jsonString(dict["topic"]))
            let topicTitle = jsonString(dict["topicTitle"]).map { sliceChars(collapseWhitespace($0), 160) }.flatMap { $0.isEmpty ? nil : $0 }
            let topicDescription = jsonString(dict["topicDescription"]).map { sliceChars(collapseWhitespace($0), 160) }.flatMap { $0.isEmpty ? nil : $0 }
            var aliases: [String] = []
            if let rawAliases = dict["topicAliases"] as? [Any] {
                for alias in rawAliases {
                    guard let raw = alias as? String else { continue }
                    let cleanedAlias = sliceChars(collapseWhitespace(raw), 40)
                    if cleanedAlias.isEmpty || aliases.contains(cleanedAlias) { continue }
                    aliases.append(cleanedAlias)
                    if aliases.count >= 8 { break }
                }
            }
            let from = jsonString(dict["from"]).map { sliceChars(collapseWhitespace($0), 160) }.flatMap { $0.isEmpty ? nil : $0 }
            let noted = (dict["noted"] as? Bool) ?? false
            out.append(Candidate(text: cleaned, kind: kind, until: until, aboutUser: aboutUser, evidence: evidence, topic: topic, topicTitle: topicTitle, topicDescription: topicDescription, topicAliases: aliases, from: from, noted: noted))
        }
        return out
    }

    private static func splitSentences(_ text: String) -> [String] {
        guard let re = sentenceSplitRE else { return [text] }
        let ns = text as NSString
        let length = ns.length
        let matches = allMatches(re, in: text)
        var chunks: [String] = []
        var last = 0
        for match in matches {
            let range = match.range(at: 0)
            if range.location < last || range.location > length { continue }
            chunks.append(ns.substring(with: NSRange(location: last, length: range.location - last)))
            last = range.location + range.length
        }
        if last <= length {
            chunks.append(ns.substring(with: NSRange(location: last, length: length - last)))
        }
        return chunks
    }

    static func isQuestionOrHypothetical(_ evidence: String, in text: String) -> Bool {
        let foldedEvidence = foldForMatch(evidence)
        let trimmedEvidence = evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedEvidence.hasSuffix("?") { return true }
        let chunks = splitSentences(text)
        let containing: String
        if let found = chunks.first(where: { foldForMatch($0).contains(foldedEvidence) }) {
            containing = found
        } else if foldForMatch(text).contains(foldedEvidence) {
            containing = text
        } else {
            return false
        }
        let lowered = containing.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.hasSuffix("?") { return true }
        let hypotheticalPrefixes = ["suppose ", "imagine ", "what if ", "let's say ", "lets say ", "if i ", "if we ", "if you "]
        for prefix in hypotheticalPrefixes where lowered.hasPrefix(prefix) { return true }
        if lowered.contains("what if ") || lowered.contains("suppose i ") || lowered.contains("suppose we ") || lowered.contains("let's say ") { return true }
        return false
    }

    static func statedInConversation(_ candidate: Candidate, personText: String, botText: String) -> Bool {
        let evidence = collapseWhitespace(candidate.evidence ?? "")
        if candidate.kind == .preference || candidate.kind == .fact {
            if evidence.isEmpty { return false }
        }
        if evidence.isEmpty { return true }
        let haystack = candidate.aboutUser ? personText : (personText + "\n" + botText)
        let foldedEvidence = foldForMatch(evidence)
        if !foldForMatch(haystack).contains(foldedEvidence) { return false }
        if isQuestionOrHypothetical(evidence, in: haystack) { return false }
        return true
    }

    static func heldBySkill(evidence: String, skillTexts: [String]) -> Bool {
        let words = foldForMatch(evidence).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 }
        if words.count < 3 { return false }
        for skill in skillTexts {
            let skillFolded = foldForMatch(skill)
            var present = 0
            for word in words where skillFolded.contains(word) { present += 1 }
            if Double(present) / Double(words.count) >= 0.7 { return true }
        }
        return false
    }

    static func newCandidates(_ candidates: [Candidate], notebookIdentities: Set<String>) -> [Candidate] {
        var known = notebookIdentities
        var out: [Candidate] = []
        for candidate in candidates {
            if candidate.noted { continue }
            let key = factIdentity(candidate.text)
            if key.isEmpty || known.contains(key) { continue }
            known.insert(key)
            out.append(candidate)
        }
        return out
    }

    static func capturedLines(_ candidates: [Candidate], today: String, source: String?) -> [String] {
        candidates.map { candidate in
            memoryEntry(text: candidate.text, source: source, today: today, until: candidate.until)
        }
    }

    // MARK: - Prompt fragments

    static func promptFragment(notes: String, truncated: Bool, rules: String) -> String {
        let body = "This conversation's notes:\n" + (notes.isEmpty ? "(none yet)" : notes) + (truncated ? " [Only the first 100 lines / 12000 bytes are shown.]" : "")
        if rules.isEmpty { return body }
        return rules + "\n\n" + body
    }
}

// MARK: - Journal

final class BotMemoryJournal {
    struct Entry: Codable, Equatable {
        var id: String
        var at: String
        var botId: String
        var path: String
        var actor: String
        var via: String
        var threadId: String?
        var kind: String
        var beforeHash: String
        var afterHash: String
        var before: String?
        var diff: String
        var added: Int
        var removed: Int
        var canRevert: Bool
        var revertUnavailableReason: String?
    }

    enum RevertError: Error, Equatable {
        case notFound
        case cannotRevert(String)
        case conflict
        case writeFailed
    }

    private let fileURL: URL
    private let fileManager: FileManager
    private let maxEntries: Int
    private let maxBytes: Int
    private(set) var entries: [Entry] = []

    init(fileURL: URL, fileManager: FileManager = .default, maxEntries: Int = BotMemoryCore.journalEntriesCap, maxBytes: Int = 8 * 1024 * 1024) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
        load()
    }

    convenience init(rootDirectory: URL, fileManager: FileManager = .default, maxEntries: Int = BotMemoryCore.journalEntriesCap, maxBytes: Int = 8 * 1024 * 1024) {
        self.init(fileURL: rootDirectory.appendingPathComponent("memory-journal.json"), fileManager: fileManager, maxEntries: maxEntries, maxBytes: maxBytes)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return }
        guard let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = decoded
    }

    private func persist() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Journal persistence is best effort; memory files remain authoritative.
        }
    }

    private static func fnv1a64(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    private static func isoNow(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func unifiedDiff(path: String, before: String, after: String) -> String {
        if before == after { return "" }
        let oldLines = before.components(separatedBy: "\n")
        let newLines = after.components(separatedBy: "\n")
        var output = "--- a/\(path)\n+++ b/\(path)\n"
        let n = oldLines.count
        let m = newLines.count
        var ops: [(Character, String)] = []
        if n * m <= 4_000_000 && n > 0 && m > 0 {
            let width = m + 1
            var dp = [Int32](repeating: 0, count: (n + 1) * width)
            if n > 0 && m > 0 {
                for i in 1...n {
                    let row = i * width
                    let prev = (i - 1) * width
                    for j in 1...m {
                        if oldLines[i - 1] == newLines[j - 1] {
                            dp[row + j] = dp[prev + j - 1] + 1
                        } else {
                            let left = dp[row + j - 1]
                            let up = dp[prev + j]
                            dp[row + j] = max(left, up)
                        }
                    }
                }
            }
            var i = n
            var j = m
            while i > 0 || j > 0 {
                if i > 0 && j > 0 && oldLines[i - 1] == newLines[j - 1] {
                    ops.append((" ", oldLines[i - 1]))
                    i -= 1
                    j -= 1
                } else if j > 0 && (i == 0 || dp[i * width + (j - 1)] >= dp[(i - 1) * width + j]) {
                    ops.append(("+", newLines[j - 1]))
                    j -= 1
                } else if i > 0 {
                    ops.append(("-", oldLines[i - 1]))
                    i -= 1
                } else {
                    break
                }
            }
            ops.reverse()
        } else {
            for line in oldLines { ops.append(("-", line)) }
            for line in newLines { ops.append(("+", line)) }
        }
        let changeIndices = ops.enumerated().filter { $0.element.0 != " " }.map { $0.offset }
        guard let firstChange = changeIndices.first, let lastChange = changeIndices.last else { return output }
        let context = 2
        let start = max(0, firstChange - context)
        let end = min(ops.count, lastChange + context + 1)
        var oldStart = 1
        var newStart = 1
        for index in 0..<start {
            let op = ops[index].0
            if op == " " || op == "-" { oldStart += 1 }
            if op == " " || op == "+" { newStart += 1 }
        }
        var oldCount = 0
        var newCount = 0
        var bodyLines: [String] = []
        for index in start..<end {
            let op = ops[index].0
            let line = ops[index].1
            if op == " " { oldCount += 1; newCount += 1 } else if op == "-" { oldCount += 1 } else if op == "+" { newCount += 1 }
            bodyLines.append("\(op)\(line)")
        }
        output += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n"
        output += bodyLines.joined(separator: "\n")
        if output.count > BotMemoryCore.diffCap {
            output = String(output.prefix(BotMemoryCore.diffCap)) + "\n… (diff cut here)"
        }
        return output
    }

    @discardableResult
    func record(botId: String, path: String, actor: String, via: String, threadId: String? = nil, kind: String, before: String, after: String, at: Date = Date()) -> Entry? {
        if before == after { return nil }
        let safeBefore = BotMemoryCore.redactSecretsInText(before)
        let safeAfter = BotMemoryCore.redactSecretsInText(after)
        let diff = BotMemoryJournal.unifiedDiff(path: path, before: safeBefore, after: safeAfter)
        var added = 0
        var removed = 0
        for line in diff.components(separatedBy: "\n") {
            if line.hasPrefix("+") && !line.hasPrefix("+++") { added += 1 }
            if line.hasPrefix("-") && !line.hasPrefix("---") { removed += 1 }
        }
        let secretInBefore = BotMemoryCore.containsSecrets(before)
        let tooLarge = before.utf8.count > BotMemoryCore.beforeCap
        let canRevert = !tooLarge && !secretInBefore
        let entry = Entry(
            id: UUID().uuidString.lowercased(),
            at: BotMemoryJournal.isoNow(at),
            botId: botId,
            path: path,
            actor: actor,
            via: via,
            threadId: threadId,
            kind: kind,
            beforeHash: BotMemoryJournal.fnv1a64(safeBefore),
            afterHash: BotMemoryJournal.fnv1a64(safeAfter),
            before: canRevert ? safeBefore : nil,
            diff: diff,
            added: added,
            removed: removed,
            canRevert: canRevert,
            revertUnavailableReason: canRevert ? nil : "The previous text is too large or contains secrets to revert safely."
        )
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        // Trim oldest entries if the serialized journal would exceed maxBytes.
        while entries.count > 1, let data = try? JSONEncoder().encode(entries), data.count > maxBytes {
            entries.removeFirst()
        }
        persist()
        return entry
    }

    func recent(limit: Int = 50) -> [Entry] {
        let cap = max(0, limit)
        return Array(entries.suffix(cap).reversed())
    }

    func entry(id: String) -> Entry? {
        entries.first { $0.id == id }
    }

    func revert(id: String, current: String?, writing: (String) -> Bool) -> Result<String, RevertError> {
        guard let entry = entry(id: id) else { return .failure(.notFound) }
        guard entry.canRevert, let before = entry.before else {
            return .failure(.cannotRevert(entry.revertUnavailableReason ?? "This change cannot be reverted."))
        }
        guard let current = current else { return .failure(.cannotRevert("The file no longer exists.")) }
        guard BotMemoryJournal.fnv1a64(BotMemoryCore.redactSecretsInText(current)) == entry.afterHash else {
            return .failure(.conflict)
        }
        guard writing(before) else { return .failure(.writeFailed) }
        return .success(before)
    }
}
