import Foundation
import SwiftUI

/// Persistent personality/identity file living alongside GLOBAL.md and the daily memory logs.
struct SoulMetadata: Equatable {
    var name: String
    var style: String
    /// `"auto"`, `"zh"`, `"en"`, or any free-form tag.
    var lang: String

    static let `default` = SoulMetadata(
        name: "Psyche",
        style: "",
        lang: "auto"
    )
}

/// Result of parsing a SOUL.md file. `body` is the Markdown body with frontmatter stripped (trimmed of
/// leading newlines).
struct SoulFile: Equatable {
    var metadata: SoulMetadata
    var body: String
}

enum SoulMDParser {

    /// Parse a SOUL.md file content into metadata + body.
    static func parse(_ source: String) -> SoulFile {
        let trimmedLeading = source.drop(while: { $0 == "\n" || $0 == "\r" })
        guard trimmedLeading.hasPrefix("---") else {
            return SoulFile(metadata: .default, body: source)
        }
        let lines = String(trimmedLeading).components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let closeIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else {
            return SoulFile(metadata: .default, body: source)
        }
        let frontmatterLines = Array(lines[1..<closeIdx])
        let bodyLines = Array(lines[(closeIdx + 1)...])
        let body = bodyLines.joined(separator: "\n").drop(while: { $0 == "\n" || $0 == "\r" })
        var meta = SoulMetadata.default
        for raw in frontmatterLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            switch key {
            case "name":  if !value.isEmpty { meta.name = value }
            case "style": meta.style = value
            case "lang":  if !value.isEmpty { meta.lang = value }
            default: break
            }
        }
        return SoulFile(metadata: meta, body: String(body))
    }

    /// Serialize back to SOUL.md text.
    static func serialize(_ file: SoulFile) -> String {
        var out = "---\n"
        out += "name: \"\(escape(file.metadata.name))\"\n"
        out += "style: \"\(escape(file.metadata.style))\"\n"
        out += "lang: \"\(escape(file.metadata.lang))\"\n"
        out += "---\n\n"
        out += file.body
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Result of a SOUL.md body length check.
enum SoulBodyLimitCheck: Equatable {
    case ok
    case overLimit(count: Int, cap: Int)

    var isOverLimit: Bool {
        if case .ok = self { return false }
        return true
    }
}

/// Filesystem helpers for SOUL.md.
enum SoulStore {

    static var fileURL: URL {
        AIChatViewModel.psycheMemoryPersistentDir.appendingPathComponent("SOUL.md")
    }

    /// Per-Bot SOUL.md address. `nil` (or an invalid id) keeps the legacy global file, so every existing
    /// call site is unchanged.
    static func fileURL(for botId: String?) -> URL {
        guard let botId, BotDirectoryLayout.isValidBotId(botId) else {
            return AIChatViewModel.psycheMemoryPersistentDir.appendingPathComponent("SOUL.md")
        }
        return BotDirectoryLayout.soulFileURL(for: botId)
    }

    // MARK: - Body length rules (unified token count)

    static let bodyTokenLimit = 2000

    /// Count tokens in [body] under the unified rule.
    static func tokenCount(_ body: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in body.unicodeScalars {
            if isCJKScalar(scalar) || isCJKPunctuationScalar(scalar) {
                if inWord { count += 1; inWord = false }
                count += 1
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if inWord { count += 1; inWord = false }
            } else {
                inWord = true
            }
        }
        if inWord { count += 1 }
        return count
    }

    /// Classify [body] under the unified 2000-token rule.
    static func isOverLimit(_ body: String) -> SoulBodyLimitCheck {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ok }
        let count = tokenCount(trimmed)
        return count > Self.bodyTokenLimit
            ? .overLimit(count: count, cap: Self.bodyTokenLimit)
            : .ok
    }

    /// CJK punctuation that the user perceives as a character - full-width comma, period, brackets, etc.
    private static func isCJKPunctuationScalar(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if (0x3000...0x303F).contains(v) { return true }
        if (0xFF00...0xFFEF).contains(v) { return true }
        return false
    }

    /// True if [scalar] belongs to any of the CJK Unified Ideograph or Kana / Hangul ranges.
    private static func isCJKScalar(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if (0x4E00...0x9FFF).contains(v) { return true }
        if (0x3400...0x4DBF).contains(v) { return true }
        if (0x20000...0x2A6DF).contains(v) { return true }
        if (0x2A700...0x2EBEF).contains(v) { return true }
        if (0x30000...0x323AF).contains(v) { return true }
        if (0x3040...0x309F).contains(v) { return true }
        if (0x30A0...0x30FF).contains(v) { return true }
        if (0x31F0...0x31FF).contains(v) { return true }
        if (0xAC00...0xD7AF).contains(v) { return true }
        if (0x1100...0x11FF).contains(v) { return true }
        if (0x3130...0x318F).contains(v) { return true }
        return false
    }

    /// The verbatim default file content used both for auto-create on first run and for the "Restore
    /// Default" button in Settings.
    static let defaultContent: String = """
    ---
    name: "Psyche"
    style: ""
    lang: "auto"
    ---

    """

    /// Create SOUL.md with default content if it does not already exist.
    static func ensureExists() {
        let url = fileURL
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { return }
        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? defaultContent.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    /// Seed a Bot's own SOUL.md when it does not exist yet.
    static func ensureExists(for botId: String,
                             defaultName: String,
                             style: String = "",
                             lang: String = "auto",
                             body: String = "") {
        guard BotDirectoryLayout.isValidBotId(botId) else { return }
        let url = fileURL(for: botId)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        BotDirectoryLayout.ensureDirectories(for: botId)

        var metadata = SoulMetadata.default
        metadata.name = defaultName
        metadata.style = style
        metadata.lang = lang
        let file = SoulFile(metadata: metadata, body: body)
        try? SoulMDParser.serialize(file).data(using: .utf8)?.write(to: url, options: .atomic)
    }

    /// Read + parse the current SOUL.md.
    static func load() -> SoulFile? {
        load(botId: nil)
    }

    /// Read + parse a Bot's SOUL.md. `nil` reads the legacy global file.
    static func load(botId: String?) -> SoulFile? {
        let url = fileURL(for: botId)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return SoulMDParser.parse(str)
    }

    /// Best-effort cached metadata for synchronous call sites that cannot re-read the file (e.g. cell
    /// builders running off the main thread).
    @MainActor
    static var cachedMetadata: SoulMetadata = .default

    /// Re-read SOUL.md into `cachedMetadata` and post a notification so observers (chat bubble header,
    /// prompt builder, etc.) can refresh.
    @MainActor
    static func refreshCache() {
        if let file = load() {
            cachedMetadata = file.metadata
        } else {
            cachedMetadata = .default
        }
        NotificationCenter.default.post(name: .soulMdChanged, object: nil)
    }

    /// Persist a SoulFile back to disk and refresh the cache.
    @MainActor
    static func save(_ file: SoulFile) throws {
        try save(file, botId: nil)
    }

    /// Persist a Bot's SOUL.md.
    @MainActor
    static func save(_ file: SoulFile, botId: String?) throws {
        if let botId {
            guard BotDirectoryLayout.isValidBotId(botId) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            BotDirectoryLayout.ensureDirectories(for: botId)
        }
        let url = fileURL(for: botId)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let text = SoulMDParser.serialize(file)
        try text.data(using: .utf8)?.write(to: url, options: .atomic)

        if let botId {
            NotificationCenter.default.post(name: .soulMdChanged, object: nil, userInfo: ["botId": botId])
            return
        }

        cachedMetadata = file.metadata
        NotificationCenter.default.post(name: .soulMdChanged, object: nil)
        Task { await ChatStore.shared.markDirty(recordType: "SoulV2", recordId: "soul") }
    }

    /// Apply an inbound SOUL.md from iCloud without re-marking it dirty.
    @MainActor
    static func applyRemoteContent(_ markdown: String, remoteUpdatedAt: Date) {
        let url = fileURL
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let localMtime = attrs[.modificationDate] as? Date,
           localMtime > remoteUpdatedAt {
            return
        }
        if let localFile = load(), SoulMDParser.serialize(localFile) == markdown {
            return
        }
        if markdown == defaultContent,
           let localFile = load(),
           SoulMDParser.serialize(localFile) != defaultContent {
            return
        }
        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        let inbound = SoulMDParser.parse(markdown)
        let textToWrite = SoulMDParser.serialize(inbound)
        try? textToWrite.data(using: .utf8)?.write(to: url, options: .atomic)
        try? fm.setAttributes([.modificationDate: remoteUpdatedAt],
                              ofItemAtPath: url.path)
        cachedMetadata = inbound.metadata
        NotificationCenter.default.post(name: .soulMdChanged, object: nil)
    }
}

extension Notification.Name {
    /// Posted on the main thread whenever SOUL.md has been (re-)written via SoulStore.
    static let soulMdChanged = Notification.Name("PsycheSoulMdChanged")
}

// MARK: - System prompt composition

enum SystemPromptBuilder {

    private static let logger = AppLogger(category: "Soul")

    /// The identity sentence template. `{name}` is substituted from the SOUL metadata.
    private static let identityTemplate =
        "You are {name}, a capable AI assistant running on an iOS device with a fully functional iSH Linux shell (Alpine Linux, aarch64). "

    /// Render the identity sentence (template + name) and optionally append the user-authored personality
    /// body from SOUL.md.
    static func identitySection(bot: BotProfile? = nil, segmentIndex: Int? = nil) -> String {
        let file: SoulFile?
        if let bot {
            file = SoulStore.load(botId: bot.id)
        } else {
            file = SoulStore.load()
        }

        let name: String = {
            let metadataName = (file?.metadata.name ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !metadataName.isEmpty { return metadataName }
            let botName = (bot?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return botName.isEmpty ? "Psyche" : botName
        }()
        let style: String = (file?.metadata.style ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let soulEditHint: String
        if bot != nil {
            soulEditHint =
                "---\n" +
                "This Bot's SOUL.md fields (name / style / lang / body) can be edited two ways:\n" +
                "1. Tool: call `psyche-config` to propose changes (user must approve).\n" +
                "2. UI: ask the user to long-press this Bot in the sidebar → Edit Bot.\n" +
                "Pick whichever the user finds easier in context. Do not say you cannot change your personality."
        } else {
            soulEditHint =
                "---\n" +
                "SOUL.md fields (name / style / lang / body) can be edited two ways:\n" +
                "1. Tool: call `psyche-config` to propose changes (user must approve).\n" +
                "2. UI: ask the user to go to Settings → Soul to edit directly.\n" +
                "Pick whichever the user finds easier in context. Do not say you cannot change your personality."
        }

        func styleBlock(_ s: String) -> String {
            guard !s.isEmpty else { return "" }
            return "\n\nResponse style (from SOUL.md `style` — apply to every reply unless the user explicitly asks otherwise; if it prescribes a reply language, it overrides the default match-the-user's-language rule):\n\(s)"
        }

        if let bot {
            let persona = BotPromptBuilder.botPersona(
                name: name,
                roleSummary: bot.roleSummary,
                isMain: bot.isMain,
                isPrivate: bot.isPrivate,
                partIndex: segmentIndex ?? 1
            )
            let soulBody: String = {
                guard let body = file?.body else { return "" }
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return "" }
                let check = SoulStore.isOverLimit(trimmed)
                guard !check.isOverLimit else {
                    Self.logger.warning("[Soul] personality body is over the language-aware limit (\(check)) — falling back to identity-only system prompt.")
                    return ""
                }
                return scrubInjections(trimmed)
            }()
            let parts: [BotPromptPart] = [
                BotPromptPart(id: "soul-style", label: "Response style", text: styleBlock(style)),
                BotPromptPart(id: "soul-edit-hint", label: "Editing SOUL.md", text: "\n\n" + soulEditHint + "\n\n"),
            ]
            return BotPromptBuilder.buildSystemPrompt(
                persona: persona,
                soul: soulBody,
                parts: parts
            ).text
        }

        let identity = identityTemplate.replacingOccurrences(of: "{name}", with: name)
        let identityTrimmed = identity.trimmingCharacters(in: .whitespaces)

        guard let body = file?.body else {
            return identityTrimmed + styleBlock(style) + "\n\n" + soulEditHint + "\n\n"
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return identityTrimmed + styleBlock(style) + "\n\n" + soulEditHint + "\n\n"
        }

        let check = SoulStore.isOverLimit(trimmed)
        guard !check.isOverLimit else {
            Self.logger.warning("[Soul] personality body is over the language-aware limit (\(check)) — falling back to identity-only system prompt.")
            return identityTrimmed + styleBlock(style) + "\n\n" + soulEditHint + "\n\n"
        }

        let personality = scrubInjections(trimmed)

        return identityTrimmed
            + "\n\nPersonality (from SOUL.md — your character and voice; defer to the user's latest message when it conflicts with anything here):\n"
            + personality
            + styleBlock(style)
            + "\n\n"
            + soulEditHint
            + "\n\n"
    }

    /// Drop lines that look like an attempt to subvert the system prompt.
    private static func scrubInjections(_ s: String) -> String {
        let patterns: [String] = [
            #"(?i)ignore.{0,30}previous.{0,30}instructions?"#,
            #"(?i)disregard.{0,30}(previous|prior).{0,30}instructions?"#,
            #"(?i)forget.{0,30}(previous|prior).{0,30}instructions?"#,
        ]
        var lines = s.components(separatedBy: "\n")
        lines = lines.filter { line in
            for p in patterns {
                if line.range(of: p, options: .regularExpression) != nil {
                    return false
                }
            }
            return true
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Reusable SwiftUI text view

/// Renders the current SOUL.md `name` (falling back to "Psyche") and auto-refreshes whenever SoulStore
/// posts `.soulMdChanged`.
@MainActor
struct AssistantSoulName: View {
    @State private var name: String = SoulStore.cachedMetadata.name.isEmpty
        ? "Psyche" : SoulStore.cachedMetadata.name
    var body: some View {
        Text(name)
            .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
                let n = SoulStore.cachedMetadata.name
                name = n.isEmpty ? "Psyche" : n
            }
    }
}
