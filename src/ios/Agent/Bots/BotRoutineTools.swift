//
//  BotRoutineTools.swift
//  Psyche - routine tool catalog & pure JSON-in/text-out handlers (Agent/Bots)
//
//  Tool names (Psyche namespace):
//    routine_create  routine_list   routine_update  routine_pause
//    routine_resume  routine_run    routine_remove  routine_undo
//    routine_runs
//  The catalog also publishes metadata for the proactivity tools
//  (`offer_check_in`, `read_bot_findings`, `update_plan`).
//
//  Handlers are Foundation-only and drive `BotRoutineEngine`; the app maps
//  `BotRoutineToolCatalog.specs` to `AgentToolDefinition` (see the handoff report).
//

import Foundation

// MARK: - Tool names

enum BotRoutineToolName {
    static let create = "routine_create"
    static let list = "routine_list"
    static let update = "routine_update"
    static let pause = "routine_pause"
    static let resume = "routine_resume"
    static let run = "routine_run"
    static let remove = "routine_remove"
    static let undo = "routine_undo"
    static let runs = "routine_runs"
}

// MARK: - Tool metadata

enum BotRoutineToolParamType: String, Equatable, Sendable {
    case string
    case integer
    case boolean
    case array
}

struct BotRoutineToolParamSpec: Equatable, Sendable {
    let name: String
    let type: BotRoutineToolParamType
    let description: String
    let enumValues: [String]?
    let required: Bool
}

struct BotRoutineToolSpec: Equatable, Sendable {
    let name: String
    let description: String
    let parameters: [BotRoutineToolParamSpec]

    var parameterNames: [String] {
        parameters.map { $0.name }
    }

    var requiredParameters: [String] {
        parameters.filter { $0.required }.map { $0.name }
    }
}

enum BotRoutineToolCatalog {
    static let toolTitleParameterName = "tool_title"

    private static func param(
        _ name: String,
        _ type: BotRoutineToolParamType,
        _ description: String,
        required: Bool = false,
        enumValues: [String]? = nil
    ) -> BotRoutineToolParamSpec {
        BotRoutineToolParamSpec(
            name: name,
            type: type,
            description: description,
            enumValues: enumValues,
            required: required
        )
    }

    private static var toolTitle: BotRoutineToolParamSpec {
        param(
            toolTitleParameterName,
            .string,
            "A concise 5-10 word summary of what this tool call does, shown to the user. Use the same language as the user.",
            required: true
        )
    }

    private static var scheduleParameters: [BotRoutineToolParamSpec] {
        [
            param("schedule_type", .string, "Schedule kind.", enumValues: ["once", "interval", "daily", "weekly", "cron"]),
            param("at", .string, "For once: when to run, as ISO 8601 or epoch seconds."),
            param("every_minutes", .integer, "For interval: minutes between runs (5-1440)."),
            param("anchor_at", .string, "For interval: alignment anchor as ISO 8601 or epoch seconds (defaults to now)."),
            param("weekdays", .array, "Optional weekdays (0 = Sunday ... 6 = Saturday). Daily with no weekdays means every day; weekly requires at least one."),
            param("window_start", .string, "For interval: optional daily window start HH:MM."),
            param("window_end", .string, "For interval: optional daily window end HH:MM."),
            param("ends_at", .string, "For interval: optional last day/time the schedule may run."),
            param("time", .string, "For daily/weekly: local wall-clock time HH:MM (24-hour)."),
            param("expr", .string, "For cron: 5-field expression (minute hour day-of-month month day-of-week)."),
            param("timezone", .string, "Optional IANA time zone identifier, e.g. America/New_York."),
        ]
    }

    private static var routineBodyParameters: [BotRoutineToolParamSpec] {
        [
            param("name", .string, "Short routine name."),
            param("prompt", .string, "The natural-language instruction the Bot carries out each time the routine fires."),
            param("target", .string, "Where the routine runs.", enumValues: ["bot", "room_goal", "room_message"]),
            param("bot_id", .string, "Bot that runs (or owns) the routine; defaults to the current Bot."),
            param("room_id", .string, "Room id for room_goal / room_message targets."),
            param("mentions", .array, "Bot ids to mention when posting to a room."),
            param("duration_minutes", .integer, "Expected run length in minutes (default 15)."),
            param("timeout_minutes", .integer, "Optional hard run limit in minutes."),
            param("overlap", .string, "What to do when a previous run is still active.", enumValues: ["skip", "queue"]),
            param("run_on_startup", .boolean, "Also run once shortly after app start."),
            param("continuity", .boolean, "Carry a short progress note from the previous successful run."),
            param("same_conversation", .boolean, "Reuse the Bot's main conversation."),
            param("checks", .array, "Optional pre-checks: names like calendar, mail, runs, or objects {kind, app, account_id, query, enabled, poll_minutes}. Quiet checks skip the AI turn."),
            param("deliver_to_room_id", .string, "Optional room id where the result summary is delivered."),
            param("push_line", .string, "Optional short line shown with the push notification."),
            param("enabled", .boolean, "Whether the routine is enabled (default true)."),
        ]
    }

    static let specs: [BotRoutineToolSpec] = [
        BotRoutineToolSpec(
            name: BotRoutineToolName.create,
            description: "Create a routine: a saved natural-language instruction that fires on a schedule for this Bot, a room goal, or a room message. Use one of once, interval, daily, weekly, or cron schedules.",
            parameters: [toolTitle, param("name", .string, "Short routine name.", required: true), param("prompt", .string, "The natural-language instruction to carry out on each firing.", required: true)] + scheduleParameters + routineBodyParameters
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.list,
            description: "List routines with their schedule, next run time, enabled/paused state, target and last run status. Optionally filter by Bot or room.",
            parameters: [toolTitle, param("bot_id", .string, "Only routines for this Bot."), param("room_id", .string, "Only routines for this room.")]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.update,
            description: "Update a routine's name, instruction, target, schedule, checks or behavior flags. Only the fields passed are changed.",
            parameters: [toolTitle, param("routine_id", .string, "Routine id.", required: true)] + routineBodyParameters + scheduleParameters
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.pause,
            description: "Pause a routine so it stops firing until resumed. Returns an undo token.",
            parameters: [toolTitle, param("routine_id", .string, "Routine id.", required: true), param("reason", .string, "Optional reason shown to the person."), param("resume_at", .string, "Optional suggestion for when to resume (ISO 8601 or epoch seconds)."), param("by", .string, "Who paused it (person, bot, system).")]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.resume,
            description: "Resume a paused routine and recompute its next future run. Fails when no future occurrence is left.",
            parameters: [toolTitle, param("routine_id", .string, "Routine id.", required: true)]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.run,
            description: "Run a routine immediately, outside its schedule.",
            parameters: [toolTitle, param("routine_id", .string, "Routine id.", required: true)]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.remove,
            description: "Remove a routine and return an undo token that can restore it briefly.",
            parameters: [toolTitle, param("routine_id", .string, "Routine id.", required: true)]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.undo,
            description: "Undo a recent routine pause or removal using the undo token it returned.",
            parameters: [toolTitle, param("token", .string, "Undo token from routine_pause or routine_remove.", required: true)]
        ),
        BotRoutineToolSpec(
            name: BotRoutineToolName.runs,
            description: "List recent runs for a routine (or all routines), newest first, with status, output and errors.",
            parameters: [toolTitle, param("routine_id", .string, "Optional routine id."), param("limit", .integer, "Maximum runs to return (default 20, max 100).")]
        ),
        BotRoutineToolSpec(
            name: BotProactivityToolNames.offerCheckIn,
            description: "Offer the person a recurring check-in on one thing they just looked at together. The card shows the subject, optional focus and optional link.",
            parameters: [toolTitle, param("subject", .string, "What to watch, in a few words the person reads.", required: true), param("focus", .string, "What to look for there, in the person's terms."), param("link", .string, "Optional page or place to link to.")]
        ),
        BotRoutineToolSpec(
            name: BotProactivityToolNames.readBotFindings,
            description: "Read what the person's other Bots found: their open items, last proactive run outcome, and recent routine results.",
            parameters: [toolTitle, param("bot_ids", .array, "Optional Bot ids to read; defaults to the Bots this Bot may ask.")]
        ),
        BotRoutineToolSpec(
            name: BotProactivityToolNames.updatePlan,
            description: "Send the current step-by-step plan, marking finished steps completed before moving on.",
            parameters: [toolTitle, param("steps", .array, "Plan steps, each an object with text and status (pending, in_progress, completed, cancelled, failed).", required: true)]
        ),
    ]

    static func spec(named name: String) -> BotRoutineToolSpec? {
        specs.first { $0.name == name }
    }

    static var routineSpecs: [BotRoutineToolSpec] {
        specs.filter { $0.name.hasPrefix("routine_") }
    }
}

// MARK: - Results

struct BotRoutineToolResult: Equatable, Sendable {
    let output: String
    let success: Bool

    var isError: Bool { !success }

    static func ok(_ fields: [String: Any] = [:]) -> BotRoutineToolResult {
        var object = fields
        object["ok"] = true
        return BotRoutineToolResult(output: BotRoutineToolJSON.stringify(object), success: true)
    }

    static func error(_ message: String) -> BotRoutineToolResult {
        BotRoutineToolResult(
            output: BotRoutineToolJSON.stringify(["ok": false, "error": message]),
            success: false
        )
    }
}

// MARK: - Handlers

enum BotRoutineToolHandlers {
    static func handle(
        name: String,
        args: [String: Any],
        engine: BotRoutineEngine,
        defaultBotId: String = "",
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        switch name {
        case BotRoutineToolName.create:
            return await create(args: args, engine: engine, defaultBotId: defaultBotId, now: now)
        case BotRoutineToolName.list:
            return await list(args: args, engine: engine)
        case BotRoutineToolName.update:
            return await update(args: args, engine: engine, now: now)
        case BotRoutineToolName.pause:
            return await pause(args: args, engine: engine, now: now)
        case BotRoutineToolName.resume:
            return await resume(args: args, engine: engine, now: now)
        case BotRoutineToolName.run:
            return await run(args: args, engine: engine, now: now)
        case BotRoutineToolName.remove:
            return await remove(args: args, engine: engine, now: now)
        case BotRoutineToolName.undo:
            return await undo(args: args, engine: engine, now: now)
        case BotRoutineToolName.runs:
            return await runs(args: args, engine: engine)
        default:
            return BotRoutineToolResult.error("Unknown routine tool '\(name)'.")
        }
    }

    static func create(
        args: [String: Any],
        engine: BotRoutineEngine,
        defaultBotId: String = "",
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let name = BotRoutineToolArgs.trimmedString(args, "name"), !name.isEmpty else {
            return BotRoutineToolResult.error("`name` is required.")
        }
        guard let prompt = BotRoutineToolArgs.trimmedString(args, "prompt"), !prompt.isEmpty else {
            return BotRoutineToolResult.error("`prompt` is required.")
        }
        let targetRaw = BotRoutineToolArgs.string(args, "target") ?? "bot"
        guard let kind = BotRoutineTargetKind.parse(targetRaw) else {
            return BotRoutineToolResult.error("Unknown target '\(targetRaw)'. Use bot, room_goal, or room_message.")
        }
        let fallbackBot = defaultBotId.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitBot = BotRoutineToolArgs.trimmedString(args, "bot_id")
        let ownerBotId = explicitBot ?? (fallbackBot.isEmpty ? "" : fallbackBot)
        if kind == .bot && ownerBotId.isEmpty {
            return BotRoutineToolResult.error("Bot routines need `bot_id` (or a current Bot).")
        }
        let roomId = BotRoutineToolArgs.trimmedString(args, "room_id")
        if kind != .bot && (roomId ?? "").isEmpty {
            return BotRoutineToolResult.error("Room routines need `room_id`.")
        }
        if kind != .bot && ownerBotId.isEmpty {
            return BotRoutineToolResult.error("Room routines need an owning `bot_id`.")
        }
        let schedule: BotRoutineSchedule
        do {
            guard let parsed = try BotRoutineToolArgs.parseSchedule(args: args, existing: nil, now: now) else {
                return BotRoutineToolResult.error("`schedule_type` is required (once, interval, daily, weekly, or cron) with its schedule fields.")
            }
            schedule = parsed
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
        let checks: [BotRoutineCheckConfig]
        do {
            checks = try BotRoutineToolArgs.parseOptionalChecks(args)
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
        let overlap: BotRoutineOverlapPolicy
        if let rawOverlap = BotRoutineToolArgs.string(args, "overlap") {
            guard let parsed = BotRoutineOverlapPolicy.parse(rawOverlap) else {
                return BotRoutineToolResult.error("Unknown overlap '\(rawOverlap)'. Use skip or queue.")
            }
            overlap = parsed
        } else {
            overlap = .skip
        }
        let timeoutMinutes = BotRoutineToolArgs.int(args, "timeout_minutes")
        if let timeoutMinutes = timeoutMinutes, timeoutMinutes <= 0 {
            return BotRoutineToolResult.error("`timeout_minutes` must be greater than 0.")
        }
        let durationMinutes = BotRoutineToolArgs.int(args, "duration_minutes") ?? BotRoutineLimits.defaultDurationMinutes
        if durationMinutes <= 0 {
            return BotRoutineToolResult.error("`duration_minutes` must be greater than 0.")
        }
        let mentions = BotRoutineToolArgs.stringArray(args, "mentions") ?? []
        let target = BotRoutineTarget(
            kind: kind,
            botId: kind == .bot ? ownerBotId : nil,
            roomId: roomId,
            mentions: mentions
        )
        let routine = BotRoutine(
            id: "",
            name: name,
            prompt: prompt,
            target: target,
            botId: ownerBotId,
            enabled: BotRoutineToolArgs.bool(args, "enabled") ?? true,
            schedule: schedule,
            timeZone: BotRoutineToolArgs.string(args, "timezone") ?? BotRoutineToolArgs.string(args, "time_zone"),
            durationMinutes: durationMinutes,
            timeoutMinutes: timeoutMinutes,
            overlap: overlap,
            runOnStartup: BotRoutineToolArgs.bool(args, "run_on_startup") ?? false,
            checks: checks,
            checkState: nil,
            deliverToRoomId: BotRoutineToolArgs.trimmedString(args, "deliver_to_room_id"),
            pushLine: BotRoutineToolArgs.trimmedString(args, "push_line"),
            continuity: BotRoutineToolArgs.bool(args, "continuity") ?? false,
            sameConversation: BotRoutineToolArgs.bool(args, "same_conversation") ?? false,
            nextRunAt: nil,
            lastRunAt: nil,
            failureStreak: 0,
            skippedRuns: 0,
            warning: nil,
            heldFor: nil,
            pause: nil,
            createdAt: now,
            updatedAt: now
        )
        do {
            let created = try await engine.createRoutine(routine, now: now)
            return BotRoutineToolResult.ok([
                "routine": BotRoutineToolJSON.routine(created),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func list(args: [String: Any], engine: BotRoutineEngine) async -> BotRoutineToolResult {
        let routines = await engine.listRoutines(
            botId: BotRoutineToolArgs.trimmedString(args, "bot_id"),
            roomId: BotRoutineToolArgs.trimmedString(args, "room_id")
        )
        return BotRoutineToolResult.ok([
            "count": routines.count,
            "routines": routines.map { BotRoutineToolJSON.routine($0) },
        ])
    }

    static func update(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let routineId = BotRoutineToolArgs.trimmedString(args, "routine_id"), !routineId.isEmpty else {
            return BotRoutineToolResult.error("`routine_id` is required.")
        }
        guard let existing = await engine.routine(id: routineId) else {
            return BotRoutineToolResult.error("No routine with id '\(routineId)'.")
        }
        var updated = existing
        if let rawName = BotRoutineToolArgs.string(args, "name") {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return BotRoutineToolResult.error("`name` cannot be empty.")
            }
            updated.name = name
        }
        if let rawPrompt = BotRoutineToolArgs.string(args, "prompt") {
            let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else {
                return BotRoutineToolResult.error("`prompt` cannot be empty.")
            }
            updated.prompt = prompt
        }
        if let enabled = BotRoutineToolArgs.bool(args, "enabled") {
            updated.enabled = enabled
        }
        if let duration = BotRoutineToolArgs.int(args, "duration_minutes") {
            guard duration > 0 else {
                return BotRoutineToolResult.error("`duration_minutes` must be greater than 0.")
            }
            updated.durationMinutes = duration
        }
        if args["timeout_minutes"] != nil || args["timeout_minutes"] is NSNull {
            if args["timeout_minutes"] is NSNull {
                updated.timeoutMinutes = nil
            } else if let timeout = BotRoutineToolArgs.int(args, "timeout_minutes") {
                guard timeout > 0 else {
                    return BotRoutineToolResult.error("`timeout_minutes` must be greater than 0.")
                }
                updated.timeoutMinutes = timeout
            }
        }
        if let rawOverlap = BotRoutineToolArgs.string(args, "overlap") {
            guard let parsed = BotRoutineOverlapPolicy.parse(rawOverlap) else {
                return BotRoutineToolResult.error("Unknown overlap '\(rawOverlap)'. Use skip or queue.")
            }
            updated.overlap = parsed
        }
        if let runOnStartup = BotRoutineToolArgs.bool(args, "run_on_startup") {
            updated.runOnStartup = runOnStartup
        }
        if let continuity = BotRoutineToolArgs.bool(args, "continuity") {
            updated.continuity = continuity
        }
        if let sameConversation = BotRoutineToolArgs.bool(args, "same_conversation") {
            updated.sameConversation = sameConversation
        }
        if let deliver = BotRoutineToolArgs.trimmedString(args, "deliver_to_room_id") {
            updated.deliverToRoomId = deliver
        }
        if let pushLine = BotRoutineToolArgs.string(args, "push_line") {
            updated.pushLine = pushLine
        }
        if let timeZone = BotRoutineToolArgs.string(args, "timezone") ?? BotRoutineToolArgs.string(args, "time_zone") {
            updated.timeZone = timeZone.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if args["checks"] != nil {
            do {
                updated.checks = try BotRoutineToolArgs.parseOptionalChecks(args)
            } catch {
                return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
            }
        }
        if args["target"] != nil || args["room_id"] != nil || args["mentions"] != nil || args["bot_id"] != nil {
            let kind: BotRoutineTargetKind
            if let rawTarget = BotRoutineToolArgs.string(args, "target") {
                guard let parsed = BotRoutineTargetKind.parse(rawTarget) else {
                    return BotRoutineToolResult.error("Unknown target '\(rawTarget)'. Use bot, room_goal, or room_message.")
                }
                kind = parsed
            } else {
                kind = existing.target.kind
            }
            let ownerBotId = BotRoutineToolArgs.trimmedString(args, "bot_id") ?? existing.botId
            let targetBotId: String?
            if kind == .bot {
                targetBotId = BotRoutineToolArgs.trimmedString(args, "bot_id") ?? existing.target.botId ?? existing.botId
                if (targetBotId ?? "").isEmpty {
                    return BotRoutineToolResult.error("Bot routines need `bot_id`.")
                }
            } else {
                targetBotId = nil
            }
            let roomId = BotRoutineToolArgs.trimmedString(args, "room_id") ?? existing.target.roomId
            if kind != .bot && (roomId ?? "").isEmpty {
                return BotRoutineToolResult.error("Room routines need `room_id`.")
            }
            let mentions = BotRoutineToolArgs.stringArray(args, "mentions") ?? existing.target.mentions
            updated.botId = ownerBotId
            updated.target = BotRoutineTarget(
                kind: kind,
                botId: targetBotId,
                roomId: roomId,
                mentions: mentions
            )
        }
        do {
            if let parsedSchedule = try BotRoutineToolArgs.parseSchedule(args: args, existing: existing.schedule, now: now) {
                updated.schedule = parsedSchedule
            }
            let saved = try await engine.updateRoutine(updated, now: now)
            return BotRoutineToolResult.ok([
                "routine": BotRoutineToolJSON.routine(saved),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func pause(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let routineId = BotRoutineToolArgs.trimmedString(args, "routine_id"), !routineId.isEmpty else {
            return BotRoutineToolResult.error("`routine_id` is required.")
        }
        let resumeAt: Date?
        if args["resume_at"] != nil {
            guard let parsed = BotRoutineToolArgs.date(args, "resume_at") else {
                return BotRoutineToolResult.error("`resume_at` must be an ISO 8601 date or epoch seconds.")
            }
            resumeAt = parsed
        } else {
            resumeAt = nil
        }
        let by = BotRoutineToolArgs.trimmedString(args, "by") ?? "person"
        let reason = BotRoutineToolArgs.trimmedString(args, "reason")
        do {
            guard let paused = try await engine.pause(
                routineId: routineId,
                at: now,
                by: by,
                reason: reason,
                resumeAt: resumeAt
            ) else {
                return BotRoutineToolResult.error("No routine with id '\(routineId)'.")
            }
            return BotRoutineToolResult.ok([
                "routine": BotRoutineToolJSON.routine(paused),
                "undo_token": paused.pause?.undoToken ?? NSNull(),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func resume(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let routineId = BotRoutineToolArgs.trimmedString(args, "routine_id"), !routineId.isEmpty else {
            return BotRoutineToolResult.error("`routine_id` is required.")
        }
        do {
            guard let resumed = try await engine.resume(routineId: routineId, at: now) else {
                return BotRoutineToolResult.error("No routine with id '\(routineId)'.")
            }
            return BotRoutineToolResult.ok([
                "routine": BotRoutineToolJSON.routine(resumed),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func run(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let routineId = BotRoutineToolArgs.trimmedString(args, "routine_id"), !routineId.isEmpty else {
            return BotRoutineToolResult.error("`routine_id` is required.")
        }
        do {
            guard let run = try await engine.runNow(routineId: routineId, now: now) else {
                return BotRoutineToolResult.error("No routine with id '\(routineId)'.")
            }
            return BotRoutineToolResult.ok([
                "run": BotRoutineToolJSON.run(run),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func remove(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let routineId = BotRoutineToolArgs.trimmedString(args, "routine_id"), !routineId.isEmpty else {
            return BotRoutineToolResult.error("`routine_id` is required.")
        }
        do {
            guard let record = try await engine.removeRoutine(id: routineId, at: now) else {
                return BotRoutineToolResult.error("No routine with id '\(routineId)'.")
            }
            return BotRoutineToolResult.ok([
                "removed": true,
                "routine_id": routineId,
                "undo_token": record.token,
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func undo(
        args: [String: Any],
        engine: BotRoutineEngine,
        now: Date = Date()
    ) async -> BotRoutineToolResult {
        guard let token = BotRoutineToolArgs.trimmedString(args, "token"), !token.isEmpty else {
            return BotRoutineToolResult.error("`token` is required.")
        }
        do {
            guard let restored = try await engine.undo(token: token, at: now) else {
                return BotRoutineToolResult.error("That undo token is unknown or expired.")
            }
            return BotRoutineToolResult.ok([
                "routine": BotRoutineToolJSON.routine(restored),
            ])
        } catch {
            return BotRoutineToolResult.error(BotRoutineToolArgs.message(for: error))
        }
    }

    static func runs(args: [String: Any], engine: BotRoutineEngine) async -> BotRoutineToolResult {
        let limit = min(100, max(1, BotRoutineToolArgs.int(args, "limit") ?? 20))
        let history = await engine.runs(routineId: BotRoutineToolArgs.trimmedString(args, "routine_id"), limit: limit)
        return BotRoutineToolResult.ok([
            "count": history.count,
            "runs": history.map { BotRoutineToolJSON.run($0) },
        ])
    }
}

// MARK: - Argument parsing

enum BotRoutineToolArgs {
    static func string(_ args: [String: Any], _ key: String) -> String? {
        if let value = args[key] as? String { return value }
        return nil
    }

    static func trimmedString(_ args: [String: Any], _ key: String) -> String? {
        guard let value = BotRoutineToolArgs.string(args, key) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func int(_ args: [String: Any], _ key: String) -> Int? {
        if let value = args[key] as? Int { return value }
        if let number = args[key] as? NSNumber { return number.intValue }
        if let text = args[key] as? String {
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func bool(_ args: [String: Any], _ key: String) -> Bool? {
        if let value = args[key] as? Bool { return value }
        if let number = args[key] as? NSNumber { return number.boolValue }
        if let text = args[key] as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1", "on":
                return true
            case "false", "no", "0", "off":
                return false
            default:
                return nil
            }
        }
        return nil
    }

    static func stringArray(_ args: [String: Any], _ key: String) -> [String]? {
        guard let raw = args[key] else { return nil }
        if let array = raw as? [String] {
            return array
        }
        if let array = raw as? [Any] {
            return array.compactMap { $0 as? String }
        }
        if let text = raw as? String {
            let pieces = text
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return pieces
        }
        return nil
    }

    static func intArray(_ args: [String: Any], _ key: String) -> [Int]? {
        guard let raw = args[key] else { return nil }
        if let array = raw as? [Int] {
            return array
        }
        if let array = raw as? [Any] {
            var result: [Int] = []
            for element in array {
                if let value = element as? Int {
                    result.append(value)
                } else if let number = element as? NSNumber {
                    result.append(number.intValue)
                } else if let text = element as? String, let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    result.append(value)
                } else {
                    return nil
                }
            }
            return result
        }
        if let text = raw as? String {
            let pieces = text
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var result: [Int] = []
            for piece in pieces {
                guard let value = Int(piece) else { return nil }
                result.append(value)
            }
            return result
        }
        return nil
    }

    static func date(_ args: [String: Any], _ key: String) -> Date? {
        parseDate(args[key])
    }

    static func parseDate(_ value: Any?) -> Date? {
        guard let value = value, !(value is NSNull) else { return nil }
        if let date = value as? Date { return date }
        if let number = value as? NSNumber {
            let seconds = number.doubleValue
            return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        }
        if let number = value as? Double {
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
        }
        if let number = value as? Int {
            let seconds = Double(number)
            return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        }
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let numeric = Double(trimmed) {
            return Date(timeIntervalSince1970: numeric > 100_000_000_000 ? numeric / 1000 : numeric)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: trimmed) { return parsed }
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: trimmed) { return parsed }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        if let parsed = formatter.date(from: trimmed) { return parsed }
        formatter.dateFormat = "yyyy-MM-dd"
        if let parsed = formatter.date(from: trimmed) { return parsed }
        return nil
    }

    static func parseOptionalChecks(_ args: [String: Any]) throws -> [BotRoutineCheckConfig] {
        guard let raw = args["checks"], !(raw is NSNull) else { return [] }
        return try parseChecks(raw)
    }

    static func parseChecks(_ value: Any) throws -> [BotRoutineCheckConfig] {
        if let single = value as? String {
            let pieces = single
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return try pieces.map { try checkConfig(from: $0) }
        }
        if let array = value as? [Any] {
            var configs: [BotRoutineCheckConfig] = []
            for element in array {
                if let text = element as? String {
                    configs.append(try checkConfig(from: text))
                } else if let dict = element as? [String: Any] {
                    let rawKind = string(dict, "kind") ?? string(dict, "check") ?? string(dict, "type") ?? ""
                    let kind: BotRoutineCheckKind
                    var app = string(dict, "app")
                    if let parsed = BotRoutineCheckKind.parse(rawKind) {
                        kind = parsed
                    } else if !rawKind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        kind = .custom
                        if app == nil { app = rawKind.trimmingCharacters(in: .whitespacesAndNewlines) }
                    } else {
                        throw BotRoutineEngineError.invalidInput("Each check object needs a `kind`.")
                    }
                    configs.append(BotRoutineCheckConfig(
                        kind: kind,
                        app: app,
                        accountId: string(dict, "account_id") ?? string(dict, "account"),
                        query: string(dict, "query"),
                        enabled: bool(dict, "enabled") ?? true,
                        pollMinutes: int(dict, "poll_minutes") ?? BotRoutineLimits.checkPollMinutes
                    ))
                } else {
                    throw BotRoutineEngineError.invalidInput("Checks must be strings or objects.")
                }
            }
            return configs
        }
        throw BotRoutineEngineError.invalidInput("`checks` must be a string or an array of check names or objects.")
    }

    private static func checkConfig(from raw: String) throws -> BotRoutineCheckConfig {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let kind = BotRoutineCheckKind.parse(trimmed) {
            return BotRoutineCheckConfig(kind: kind)
        }
        guard !trimmed.isEmpty else {
            throw BotRoutineEngineError.invalidInput("Check name cannot be empty.")
        }
        return BotRoutineCheckConfig(kind: .custom, app: trimmed)
    }

    static func parseSchedule(
        args: [String: Any],
        existing: BotRoutineSchedule?,
        now: Date
    ) throws -> BotRoutineSchedule? {
        let scheduleKeys: Set<String> = [
            "schedule_type", "schedule", "at", "every_minutes", "anchor_at",
            "time", "weekdays", "window_start", "window_end", "ends_at",
            "expr", "cron", "timezone", "time_zone",
        ]
        let hasAny = scheduleKeys.contains { args[$0] != nil }
        if !hasAny { return nil }
        let rawType = BotRoutineToolArgs.string(args, "schedule_type") ?? BotRoutineToolArgs.string(args, "schedule")
        let type = (rawType ?? existing?.typeName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch type {
        case "once":
            let at: Date
            if let parsed = date(args, "at") {
                at = parsed
            } else if case .once(let existingAt)? = existing {
                at = existingAt
            } else {
                throw BotRoutineEngineError.invalidInput("A once schedule needs `at` as ISO 8601 or epoch seconds.")
            }
            return .once(at: at)
        case "interval":
            var every: Int? = BotRoutineToolArgs.int(args, "every_minutes")
            if every == nil, case .interval(let existingEvery, _, _, _, _)? = existing {
                every = existingEvery
            }
            guard let everyMinutes = every else {
                throw BotRoutineEngineError.invalidInput("An interval schedule needs `every_minutes`.")
            }
            var anchor: Date? = date(args, "anchor_at")
            if anchor == nil, case .interval(_, let existingAnchor, _, _, _)? = existing {
                anchor = existingAnchor
            }
            let resolvedAnchor = anchor ?? now
            var weekdays: [Int] = BotRoutineToolArgs.intArray(args, "weekdays") ?? []
            if args["weekdays"] == nil, case .interval(_, _, let existingDays, _, _)? = existing {
                weekdays = existingDays
            }
            var window: BotRoutineDailyWindow? = nil
            if args["window_start"] != nil || args["window_end"] != nil {
                guard let startRaw = BotRoutineToolArgs.string(args, "window_start"),
                      let endRaw = BotRoutineToolArgs.string(args, "window_end"),
                      let start = BotRoutineTimeOfDay.parse(startRaw),
                      let end = BotRoutineTimeOfDay.parse(endRaw) else {
                    throw BotRoutineEngineError.invalidInput("`window_start` and `window_end` must both be HH:MM times.")
                }
                window = BotRoutineDailyWindow(start: start, end: end)
            } else if case .interval(_, _, _, let existingWindow, _)? = existing {
                window = existingWindow
            }
            var endsAt: Date? = date(args, "ends_at")
            if args["ends_at"] == nil, case .interval(_, _, _, _, let existingEndsAt)? = existing {
                endsAt = existingEndsAt
            }
            return .interval(
                everyMinutes: everyMinutes,
                anchorAt: resolvedAnchor,
                weekdays: weekdays,
                window: window,
                endsAt: endsAt
            )
        case "daily", "weekly":
            let time: BotRoutineTimeOfDay
            if let rawTime = BotRoutineToolArgs.string(args, "time") {
                guard let parsed = BotRoutineTimeOfDay.parse(rawTime) else {
                    throw BotRoutineScheduleValidationError.invalidTime(rawTime)
                }
                time = parsed
            } else if case .daily(let existingTime, _)? = existing {
                time = existingTime
            } else if case .weekly(let existingTime, _)? = existing {
                time = existingTime
            } else {
                throw BotRoutineEngineError.invalidInput("A \(type) schedule needs `time` as HH:MM.")
            }
            var weekdays: [Int] = BotRoutineToolArgs.intArray(args, "weekdays") ?? []
            if args["weekdays"] == nil {
                if case .daily(_, let existingDays)? = existing {
                    weekdays = existingDays
                } else if case .weekly(_, let existingDays)? = existing {
                    weekdays = existingDays
                }
            }
            if type == "weekly" {
                if weekdays.isEmpty {
                    throw BotRoutineScheduleValidationError.weeklyNeedsWeekdays
                }
                return .weekly(time: time, weekdays: weekdays)
            }
            return .daily(time: time, weekdays: weekdays)
        case "cron":
            var expr: String? = BotRoutineToolArgs.string(args, "expr") ?? BotRoutineToolArgs.string(args, "cron")
            if expr == nil, case .cron(let existingExpr, _)? = existing {
                expr = existingExpr
            }
            guard let cronExpr = expr?.trimmingCharacters(in: .whitespacesAndNewlines), !cronExpr.isEmpty else {
                throw BotRoutineEngineError.invalidInput("A cron schedule needs `expr` (5 fields: minute hour day-of-month month day-of-week).")
            }
            var timeZone = BotRoutineToolArgs.string(args, "timezone") ?? BotRoutineToolArgs.string(args, "time_zone")
            if timeZone == nil, case .cron(_, let existingZone)? = existing {
                timeZone = existingZone
            }
            return .cron(expr: cronExpr, timeZone: timeZone)
        default:
            throw BotRoutineEngineError.invalidInput("Unknown schedule_type '\(type)'. Use once, interval, daily, weekly, or cron.")
        }
    }

    static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let nsError = error as NSError
        if !nsError.localizedDescription.isEmpty {
            return nsError.localizedDescription
        }
        return String(describing: error)
    }
}

// MARK: - JSON shaping

enum BotRoutineToolJSON {
    static func stringify(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"error\":\"Failed to encode result.\"}"
        }
        return text
    }

    static func iso(_ date: Date?) -> Any {
        guard let date = date else { return NSNull() }
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }

    static func target(_ target: BotRoutineTarget) -> [String: Any] {
        var object: [String: Any] = [
            "kind": target.kind.rawValue,
            "bot_id": target.botId ?? NSNull(),
            "room_id": target.roomId ?? NSNull(),
            "mentions": target.mentions,
        ]
        if target.botId == nil { object["bot_id"] = NSNull() }
        return object
    }

    static func schedule(_ schedule: BotRoutineSchedule) -> [String: Any] {
        switch schedule {
        case .once(let at):
            return ["type": "once", "at": iso(at)]
        case .interval(let everyMinutes, let anchorAt, let weekdays, let window, let endsAt):
            var object: [String: Any] = [
                "type": "interval",
                "every_minutes": everyMinutes,
                "anchor_at": iso(anchorAt),
                "weekdays": weekdays,
            ]
            if let window = window {
                object["window"] = ["start": window.start.text, "end": window.end.text]
            }
            if let endsAt = endsAt {
                object["ends_at"] = iso(endsAt)
            }
            return object
        case .daily(let time, let weekdays):
            return ["type": "daily", "time": time.text, "weekdays": weekdays]
        case .weekly(let time, let weekdays):
            return ["type": "weekly", "time": time.text, "weekdays": weekdays]
        case .cron(let expr, let timeZone):
            var object: [String: Any] = ["type": "cron", "expr": expr]
            if let timeZone = timeZone {
                object["time_zone"] = timeZone
            }
            return object
        }
    }

    static func check(_ config: BotRoutineCheckConfig) -> [String: Any] {
        return [
            "kind": config.kind.rawValue,
            "app": config.app ?? NSNull(),
            "account_id": config.accountId ?? NSNull(),
            "query": config.query ?? NSNull(),
            "enabled": config.enabled,
            "poll_minutes": config.pollMinutes,
        ]
    }

    static func pause(_ pause: BotRoutinePauseState?) -> Any {
        guard let pause = pause else { return NSNull() }
        return [
            "paused_at": iso(pause.pausedAt),
            "paused_by": pause.pausedBy,
            "reason": pause.reason ?? NSNull(),
            "resume_at": iso(pause.resumeAt),
            "undo_token": pause.undoToken ?? NSNull(),
        ]
    }

    static func routine(_ routine: BotRoutine) -> [String: Any] {
        return [
            "id": routine.id,
            "name": routine.name,
            "prompt": routine.prompt,
            "target": target(routine.target),
            "bot_id": routine.botId,
            "enabled": routine.enabled,
            "schedule": schedule(routine.schedule),
            "time_zone": routine.timeZone ?? NSNull(),
            "duration_minutes": routine.durationMinutes,
            "timeout_minutes": routine.timeoutMinutes ?? NSNull(),
            "overlap": routine.overlap.rawValue,
            "run_on_startup": routine.runOnStartup,
            "checks": routine.checks.map { check($0) },
            "deliver_to_room_id": routine.deliverToRoomId ?? NSNull(),
            "push_line": routine.pushLine ?? NSNull(),
            "continuity": routine.continuity,
            "same_conversation": routine.sameConversation,
            "next_run_at": iso(routine.nextRunAt),
            "last_run_at": iso(routine.lastRunAt),
            "failure_streak": routine.failureStreak,
            "skipped_runs": routine.skippedRuns,
            "warning": routine.warning ?? NSNull(),
            "held_for": routine.heldFor ?? NSNull(),
            "paused": routine.isPaused,
            "pause": pause(routine.pause),
            "created_at": iso(routine.createdAt),
            "updated_at": iso(routine.updatedAt),
        ]
    }

    static func run(_ run: BotRoutineRun) -> [String: Any] {
        return [
            "id": run.id,
            "routine_id": run.routineId,
            "routine_name": run.routineName,
            "bot_id": run.botId,
            "target": target(run.target),
            "scheduled_for": iso(run.scheduledFor),
            "occurrence_for": iso(run.occurrenceFor),
            "trigger": run.trigger.rawValue,
            "status": run.status.rawValue,
            "goal_status": run.goalStatus?.rawValue ?? NSNull(),
            "attempt": run.attempt,
            "busy_retries": run.busyRetries,
            "missed_count": run.missedCount ?? NSNull(),
            "parent_run_id": run.parentRunId ?? NSNull(),
            "wait_id": run.waitId ?? NSNull(),
            "retried": run.retried?.rawValue ?? NSNull(),
            "started_at": iso(run.startedAt),
            "finished_at": iso(run.finishedAt),
            "output": run.output ?? NSNull(),
            "error": run.error ?? NSNull(),
            "attention": run.attention ?? NSNull(),
            "partial": run.partial,
            "created_at": iso(run.createdAt),
            "updated_at": iso(run.updatedAt),
        ]
    }
}
