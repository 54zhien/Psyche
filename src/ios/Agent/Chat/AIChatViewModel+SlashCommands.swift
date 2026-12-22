import Combine
import Foundation

// MARK: - Slash Commands

extension AIChatViewModel {

    struct SlashCommand: Identifiable {
        let id: String
        let icon: String
        let title: String
        let subtitle: String
        /// True when this row comes from a user-installed Skill (vs. one of the built-in commands).
        let isSkill: Bool
        /// True when this row comes from a configured MCP server.
        let isMCP: Bool

        init(id: String, icon: String, title: String, subtitle: String, isSkill: Bool = false, isMCP: Bool = false) {
            self.id = id
            self.icon = icon
            self.title = title
            self.subtitle = subtitle
            self.isSkill = isSkill
            self.isMCP = isMCP
        }
    }

    static let availableSlashCommands: [SlashCommand] = [
        SlashCommand(id: "clear", icon: "trash", title: "Clear", subtitle: "Clear all messages in this session"),
        SlashCommand(id: "compact", icon: "arrow.down.right.and.arrow.up.left", title: "Compact", subtitle: "Compress conversation history into summary"),
        SlashCommand(id: "memory", icon: "brain.head.profile", title: "Memory", subtitle: "Toggle memory writes on/off (reads unaffected)"),
        SlashCommand(id: "thinking", icon: "lightbulb", title: "Thinking", subtitle: "Toggle deep thinking mode on/off"),
    ]

    /// [WP-4] Bot-only: start the next continuous segment (Part N+1).
    static let newPartSlashCommand = SlashCommand(
        id: "new-part",
        icon: "rectangle.stack.badge.plus",
        title: "new-part",
        subtitle: "Start a fresh conversation part for this Bot"
    )

    /// Show slash menu without replacing existing input text.
    func showSlashMenuOverInput() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            inputText = "/"
        } else {
            savedInputBeforeSlash = inputText
            savedCaretBeforeSlash = inputCaret
            inputText = "/ " + inputText
            pendingCaret = 1
            showSlashMenu = true
            slashFilter = ""
            slashMenuSelectedIndex = -1
        }
    }

    /// Dismiss slash menu, restoring saved input + caret if any.
    func dismissSlashMenu() {
        if let saved = savedInputBeforeSlash {
            inputText = saved
            if let caret = savedCaretBeforeSlash {
                pendingCaret = caret
            }
            savedInputBeforeSlash = nil
            savedCaretBeforeSlash = nil
        } else {
            inputText = ""
        }
        showSlashMenu = false
        slashMenuSelectedIndex = -1
    }

    /// Update slash menu state based on current input text.
    func updateSlashMenuState() {
        let text = inputText
        if savedInputBeforeSlash != nil {
            guard text.hasPrefix("/") else {
                showSlashMenu = false
                slashMenuSelectedIndex = -1
                return
            }
            let afterSlash = text.dropFirst()
            let filterEnd = afterSlash.firstIndex(where: { $0.isWhitespace }) ?? afterSlash.endIndex
            slashFilter = String(afterSlash[..<filterEnd])
            showSlashMenu = true
            return
        }
        if text.hasPrefix("/") && !text.contains("\n") && text.count < 30 {
            showSlashMenu = true
            slashFilter = String(text.dropFirst())
            slashMenuSelectedIndex = -1
        } else {
            showSlashMenu = false
            slashMenuSelectedIndex = -1
        }
    }

    /// Move slash menu selection up.
    func slashMenuUp() {
        let count = filteredSlashCommands.count
        guard count > 0 else { return }
        if slashMenuSelectedIndex <= 0 {
            slashMenuSelectedIndex = count - 1
        } else {
            slashMenuSelectedIndex -= 1
        }
    }

    /// Move slash menu selection down.
    func slashMenuDown() {
        let count = filteredSlashCommands.count
        guard count > 0 else { return }
        if slashMenuSelectedIndex >= count - 1 {
            slashMenuSelectedIndex = 0
        } else {
            slashMenuSelectedIndex += 1
        }
    }

    /// Execute the currently selected slash command, if any.
    func executeSelectedSlashCommand() -> Bool {
        let commands = filteredSlashCommands
        guard slashMenuSelectedIndex >= 0, slashMenuSelectedIndex < commands.count else { return false }
        executeSlashCommand(commands[slashMenuSelectedIndex])
        return true
    }

    /// Filter available slash commands by current filter text, with dynamic subtitles.
    var filteredSlashCommands: [SlashCommand] {
        let filter = slashFilter.lowercased()
        var commands = Self.availableSlashCommands.map { cmd -> SlashCommand in
            if cmd.id == "memory" {
                let status = memoryEnabled ? "on" : "off"
                return SlashCommand(id: cmd.id, icon: cmd.icon, title: cmd.title, subtitle: "Writes \(status) — tap to toggle")
            }
            return cmd
        }
        if activeBotId != nil {
            commands.append(Self.newPartSlashCommand)
        }
        let currentSessionId = self.sessionId
        let allowedSkillIds = activeBotProfile?.toolPolicy.allowedSkillIds.map { Set($0) }
        let skillRows: [SlashCommand] = SkillStore.shared.skills
            .filter { skill in
                if let allowed = allowedSkillIds, !allowed.contains(skill.id) { return false }
                guard let sid = currentSessionId else { return skill.isEnabled }
                return SkillStore.shared.isEnabledForSession(skill.id, sessionId: sid)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { skill in
                var desc = skill.description.trimmingCharacters(in: .whitespacesAndNewlines)
                if desc.first == "|" || desc.first == ">" {
                    let rest = desc.dropFirst()
                    if rest.isEmpty || rest.allSatisfy({ $0 == "-" || $0 == "+" || $0.isNumber }) {
                        desc = ""
                    }
                }
                let sub = desc.isEmpty ? "Skill · v\(skill.version)" : desc
                return SlashCommand(
                    id: "skill:\(skill.id)",
                    icon: "puzzlepiece.extension",
                    title: skill.name,
                    subtitle: sub,
                    isSkill: true
                )
            }
        commands.append(contentsOf: skillRows)

        let allowedMCPServerIds = activeBotProfile?.toolPolicy.allowedMCPServerIds.map { Set($0) }
        let mcpRows: [SlashCommand] = MCPStore.shared.servers
            .filter { server in
                if let allowed = allowedMCPServerIds, !allowed.contains(server.id) { return false }
                guard let sid = currentSessionId else { return server.enabled }
                return MCPStore.shared.isEnabledForSession(server.id, sessionId: sid)
            }
            .sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
            .map { server in
                let note = (server.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let sub = note.isEmpty ? "MCP · \(server.isSTDIO ? "STDIO" : "HTTP")" : note
                return SlashCommand(
                    id: "mcp:\(server.id)",
                    icon: "wrench.and.screwdriver",
                    title: server.id,
                    subtitle: sub,
                    isMCP: true
                )
            }
        commands.append(contentsOf: mcpRows)

        if filter.isEmpty {
            let usage = slashCommandUsage()
            let builtins = commands.filter { !$0.isSkill && !$0.isMCP }
            let skills = commands.filter { $0.isSkill }
            let mcps = commands.filter { $0.isMCP }
            let rankByUsage: ([SlashCommand]) -> [SlashCommand] = { rows in
                rows.sorted { a, b in
                    let ta = usage[a.id] ?? 0
                    let tb = usage[b.id] ?? 0
                    if ta != tb { return ta > tb }
                    return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }
            }
            return Array((builtins + rankByUsage(skills) + rankByUsage(mcps)).prefix(100))
        }
        return commands.filter { $0.title.lowercased().contains(filter) }
    }

    /// Per-slash-command last-used timestamp, loaded from UserDefaults.
    private static let slashUsageDefaultsKey = "chat.slashUsage"
    private func slashCommandUsage() -> [String: Double] {
        (UserDefaults.standard.dictionary(forKey: Self.slashUsageDefaultsKey) as? [String: Double]) ?? [:]
    }
    private func recordSlashCommandUsage(id: String) {
        var usage = slashCommandUsage()
        usage[id] = Date().timeIntervalSince1970
        if usage.count > 200 {
            let keep = usage.sorted { $0.value > $1.value }.prefix(200)
            usage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(usage, forKey: Self.slashUsageDefaultsKey)
    }

    /// Tab autocomplete: fill the selected (or only) command into the input field.
    func slashMenuAutocomplete() {
        let commands = filteredSlashCommands
        guard !commands.isEmpty else { return }
        let idx = (slashMenuSelectedIndex >= 0 && slashMenuSelectedIndex < commands.count)
            ? slashMenuSelectedIndex : 0
        let cmd = commands[idx]
        if let saved = savedInputBeforeSlash {
            let prefix = "/\(cmd.title) "
            inputText = prefix + saved
            pendingCaret = prefix.count
            savedInputBeforeSlash = nil
            savedCaretBeforeSlash = nil
        } else {
            inputText = "/\(cmd.title) "
        }
        showSlashMenu = false
        slashMenuSelectedIndex = -1
        requestComposerFocusSignal.send()
    }

    /// Check if the input text is a slash command and execute it instead of sending.
    func tryExecuteInputAsSlashCommand() -> Bool {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") else { return false }
        let name = String(text.dropFirst()).lowercased()
        if activeBotId != nil && name == "new-part" {
            executeSlashCommand(Self.newPartSlashCommand)
            return true
        }
        guard let cmd = Self.availableSlashCommands.first(where: { $0.title.lowercased() == name }) else {
            return false
        }
        executeSlashCommand(cmd)
        return true
    }

    func executeSlashCommand(_ cmd: SlashCommand) {
        recordSlashCommandUsage(id: cmd.id)
        if cmd.isSkill || cmd.isMCP {
            if let saved = savedInputBeforeSlash {
                let prefix = "/\(cmd.title) "
                inputText = prefix + saved
                pendingCaret = prefix.count
                savedInputBeforeSlash = nil
                savedCaretBeforeSlash = nil
            } else {
                inputText = "/\(cmd.title) "
            }
            showSlashMenu = false
            slashMenuSelectedIndex = -1
            requestComposerFocusSignal.send()
            return
        }
        if let saved = savedInputBeforeSlash {
            inputText = saved
            if let caret = savedCaretBeforeSlash {
                pendingCaret = caret
            }
            savedInputBeforeSlash = nil
            savedCaretBeforeSlash = nil
        } else {
            inputText = ""
        }
        showSlashMenu = false
        slashMenuSelectedIndex = -1
        switch cmd.id {
        case "new-part":
            if isProcessing || isCompacting || isRollingOverBotPart {
                errorMessage = "Wait for the current reply to finish before starting a new part."
                return
            }
            if let botId = activeBotId {
                let entries = botReplayEntries(from: agentHistory, previousSummary: cachedLatestMarker?.summary)
                let summary = (try? BotCompactionSummary.deterministicSummary(entries)) ?? ""
                createBotPartWithHandoff(botId: botId, entries: entries, summary: summary)
            }
        case "compact":
            compactAll()
        case "memory":
            memoryEnabled.toggle()
            if let sid = sessionId {
                Task { await ChatStore.shared.setMemoryEnabled(sessionId: sid, enabled: memoryEnabled) }
            }
            let status = memoryEnabled ? "enabled" : "disabled"
            appendSystemInfo("Memory writes \(status). Reads are unaffected.", icon: "brain.head.profile")
        case "clear":
            clearChatConfirmRequested = true
        default:
            break
        }
    }
}
