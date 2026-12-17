//
//  BotRoutineModels.swift
//  Psyche - Bot routines: targets, schedules, checks, waits, run state (Agent/Bots)
//
//  Foundation only on purpose, like the other Bot standalone checks.
//  Adapted from OpenMausBot's routine wire models and schedule rules
//  (packages/phone-protocol/src/routines.ts, server/routine-schedules.ts,
//  server/waits.ts, server/host/routine-checks.ts) for Psyche's local iOS runtime.
//

import Foundation

// MARK: - Limits

enum BotRoutineLimits {
    static let minIntervalMinutes = 5
    static let maxIntervalMinutes = 1440
    static let defaultDurationMinutes = 15
    static let maxRunLimitMinutes = 180
    static let maxRoomGoalLimitMinutes = 720
    /// Newest occurrence that came due runs late when no more than 12 hours late.
    static let catchUpGraceSeconds: TimeInterval = 12 * 60 * 60
    /// A firing within this many seconds of its scheduled time counts as on time.
    static let onTimeToleranceSeconds: TimeInterval = 120
    /// Catch-up routines found late start 15 seconds apart.
    static let missedStaggerSeconds: TimeInterval = 15
    static let continuityMaxChars = 2000
    static let maxAutomaticRetries = 1
    static let retryDelaySeconds = 15
    static let rateLimitRetryDelaySeconds = 60
    static let busyRecheckSeconds: TimeInterval = 30
    static let busyWindowSeconds: TimeInterval = 60 * 60
    static let maxBusyRetries = 120
    /// Default run limit: 3 hours for a Bot routine, 12 hours for a room goal.
    static let stallTimeoutSeconds: TimeInterval = 180 * 60
    static let checkBackoffBaseSeconds: TimeInterval = 15 * 60
    static let checkBackoffMaxSeconds: TimeInterval = 4 * 60 * 60
    static let checkPollMinutes = 15
    static let maxWaitErrors = 3
    static let waitRetrySeconds: TimeInterval = 60
    static let undoTTLSeconds: TimeInterval = 15 * 60
    static let maxUndoRecords = 20
    static let maxSeenCheckIds = 500
    static let maxFindingsPerCheck = 20
}

// MARK: - Targets

enum BotRoutineTargetKind: String, Codable, Sendable, CaseIterable {
    /// Fire a turn to a Bot.
    case bot
    /// Start a goal inside a room (the room's bots work on the prompt together).
    case roomGoal = "room-goal"
    /// Post a message into a room (optionally mentioning bots).
    case roomMessage = "room-message"

    static func parse(_ raw: String) -> BotRoutineTargetKind? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        switch cleaned {
        case "bot", "chat", "turn":
            return .bot
        case "room-goal", "roomgoal", "goal":
            return .roomGoal
        case "room-message", "roommessage", "post", "message":
            return .roomMessage
        default:
            return nil
        }
    }
}

struct BotRoutineTarget: Codable, Equatable, Hashable, Sendable {
    var kind: BotRoutineTargetKind
    /// Bot id for `.bot` targets.
    var botId: String?
    /// Room id for `.roomGoal` and `.roomMessage` targets.
    var roomId: String?
    /// Bot ids mentioned when posting a room message or starting a room goal.
    var mentions: [String]

    init(kind: BotRoutineTargetKind, botId: String? = nil, roomId: String? = nil, mentions: [String] = []) {
        self.kind = kind
        self.botId = botId
        self.roomId = roomId
        self.mentions = mentions
    }
}

// MARK: - Time of day & schedule

struct BotRoutineTimeOfDay: Codable, Equatable, Hashable, Sendable {
    var hour: Int
    var minute: Int

    init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    var isValid: Bool {
        (0...23).contains(hour) && (0...59).contains(minute)
    }

    var text: String {
        String(format: "%02d:%02d", hour, minute)
    }

    /// Parses "HH:MM" (24-hour clock).
    static func parse(_ raw: String) -> BotRoutineTimeOfDay? {
        let parts = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        return BotRoutineTimeOfDay(hour: hour, minute: minute)
    }
}

struct BotRoutineDailyWindow: Codable, Equatable, Hashable, Sendable {
    var start: BotRoutineTimeOfDay
    var end: BotRoutineTimeOfDay

    init(start: BotRoutineTimeOfDay, end: BotRoutineTimeOfDay) {
        self.start = start
        self.end = end
    }
}

enum BotRoutineScheduleValidationError: Error, Equatable, Sendable, LocalizedError {
    case invalidTime(String)
    case weeklyNeedsWeekdays
    case invalidWeekday(Int)
    case invalidInterval(Int)
    case invalidWindow(String)
    case invalidEndsAt
    case invalidCron(String)
    case invalidTimeZone(String)

    var errorDescription: String? {
        switch self {
        case .invalidTime(let raw):
            return "Invalid time '\(raw)'. Use 24-hour HH:MM (for example 09:30)."
        case .weeklyNeedsWeekdays:
            return "A weekly schedule needs at least one weekday (0 = Sunday ... 6 = Saturday)."
        case .invalidWeekday(let day):
            return "Invalid weekday \(day). Use 0 (Sunday) through 6 (Saturday)."
        case .invalidInterval(let minutes):
            return "Interval must be between \(BotRoutineLimits.minIntervalMinutes) and \(BotRoutineLimits.maxIntervalMinutes) minutes (got \(minutes))."
        case .invalidWindow(let reason):
            return "Invalid daily window: \(reason)"
        case .invalidEndsAt:
            return "The interval end time must be at or after its anchor time."
        case .invalidCron(let reason):
            return "Invalid cron schedule: \(reason)"
        case .invalidTimeZone(let identifier):
            return "Unknown time zone '\(identifier)'."
        }
    }
}

/// A routine schedule. Weekdays use 0 = Sunday ... 6 = Saturday, matching cron's day-of-week.
enum BotRoutineSchedule: Codable, Equatable, Hashable, Sendable {
    case once(at: Date)
    case interval(
        everyMinutes: Int,
        anchorAt: Date,
        weekdays: [Int],
        window: BotRoutineDailyWindow?,
        endsAt: Date?
    )
    case daily(time: BotRoutineTimeOfDay, weekdays: [Int])
    case weekly(time: BotRoutineTimeOfDay, weekdays: [Int])
    case cron(expr: String, timeZone: String? = nil)

    private enum CodingKeys: String, CodingKey {
        case type
        case at
        case everyMinutes = "every_minutes"
        case anchorAt = "anchor_at"
        case weekdays
        case window
        case endsAt = "ends_at"
        case time
        case expr
        case timeZone = "time_zone"
    }

    var typeName: String {
        switch self {
        case .once: return "once"
        case .interval: return "interval"
        case .daily: return "daily"
        case .weekly: return "weekly"
        case .cron: return "cron"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "once":
            let seconds = try container.decode(Double.self, forKey: .at)
            self = .once(at: Date(timeIntervalSince1970: seconds))
        case "interval":
            let every = try container.decode(Int.self, forKey: .everyMinutes)
            let anchorSeconds = try container.decode(Double.self, forKey: .anchorAt)
            let weekdays = try container.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
            let window = try container.decodeIfPresent(BotRoutineDailyWindow.self, forKey: .window)
            let endsSeconds = try container.decodeIfPresent(Double.self, forKey: .endsAt)
            self = .interval(
                everyMinutes: every,
                anchorAt: Date(timeIntervalSince1970: anchorSeconds),
                weekdays: weekdays,
                window: window,
                endsAt: endsSeconds.map { Date(timeIntervalSince1970: $0) }
            )
        case "daily":
            let time = try container.decode(BotRoutineTimeOfDay.self, forKey: .time)
            let weekdays = try container.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
            self = .daily(time: time, weekdays: weekdays)
        case "weekly":
            let time = try container.decode(BotRoutineTimeOfDay.self, forKey: .time)
            let weekdays = try container.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
            self = .weekly(time: time, weekdays: weekdays)
        case "cron":
            let expr = try container.decode(String.self, forKey: .expr)
            let timeZone = try container.decodeIfPresent(String.self, forKey: .timeZone)
            self = .cron(expr: expr, timeZone: timeZone)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown routine schedule type: \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .once(let at):
            try container.encode("once", forKey: .type)
            try container.encode(at.timeIntervalSince1970, forKey: .at)
        case .interval(let everyMinutes, let anchorAt, let weekdays, let window, let endsAt):
            try container.encode("interval", forKey: .type)
            try container.encode(everyMinutes, forKey: .everyMinutes)
            try container.encode(anchorAt.timeIntervalSince1970, forKey: .anchorAt)
            if !weekdays.isEmpty {
                try container.encode(weekdays, forKey: .weekdays)
            }
            if let window = window {
                try container.encode(window, forKey: .window)
            }
            if let endsAt = endsAt {
                try container.encode(endsAt.timeIntervalSince1970, forKey: .endsAt)
            }
        case .daily(let time, let weekdays):
            try container.encode("daily", forKey: .type)
            try container.encode(time, forKey: .time)
            try container.encode(weekdays, forKey: .weekdays)
        case .weekly(let time, let weekdays):
            try container.encode("weekly", forKey: .type)
            try container.encode(time, forKey: .time)
            try container.encode(weekdays, forKey: .weekdays)
        case .cron(let expr, let timeZone):
            try container.encode("cron", forKey: .type)
            try container.encode(expr, forKey: .expr)
            if let timeZone = timeZone {
                try container.encode(timeZone, forKey: .timeZone)
            }
        }
    }

    /// Validates and canonicalizes the schedule (bounds, weekday ordering, windows, cron syntax).
    func normalized() throws -> BotRoutineSchedule {
        switch self {
        case .once(let at):
            return .once(at: at)
        case .interval(let everyMinutes, let anchorAt, let weekdays, let window, let endsAt):
            guard everyMinutes >= BotRoutineLimits.minIntervalMinutes,
                  everyMinutes <= BotRoutineLimits.maxIntervalMinutes else {
                throw BotRoutineScheduleValidationError.invalidInterval(everyMinutes)
            }
            for day in weekdays where !(0...6).contains(day) {
                throw BotRoutineScheduleValidationError.invalidWeekday(day)
            }
            let cleanedDays = Array(Set(weekdays)).sorted()
            if let window = window {
                guard window.start.isValid, window.end.isValid else {
                    throw BotRoutineScheduleValidationError.invalidWindow("start and end must be valid HH:MM times.")
                }
                let startMinutes = window.start.hour * 60 + window.start.minute
                let endMinutes = window.end.hour * 60 + window.end.minute
                guard endMinutes > startMinutes else {
                    throw BotRoutineScheduleValidationError.invalidWindow("the window must end after it starts on the same day.")
                }
                guard endMinutes - startMinutes >= everyMinutes else {
                    throw BotRoutineScheduleValidationError.invalidWindow("the window must be at least \(everyMinutes) minutes long.")
                }
            }
            if let endsAt = endsAt, endsAt < anchorAt {
                throw BotRoutineScheduleValidationError.invalidEndsAt
            }
            return .interval(
                everyMinutes: everyMinutes,
                anchorAt: anchorAt,
                weekdays: cleanedDays,
                window: window,
                endsAt: endsAt
            )
        case .daily(let time, let weekdays):
            guard time.isValid else {
                throw BotRoutineScheduleValidationError.invalidTime(time.text)
            }
            let cleaned = Array(Set(weekdays.filter { (0...6).contains($0) })).sorted()
            return .daily(time: time, weekdays: cleaned)
        case .weekly(let time, let weekdays):
            guard time.isValid else {
                throw BotRoutineScheduleValidationError.invalidTime(time.text)
            }
            guard !weekdays.isEmpty else {
                throw BotRoutineScheduleValidationError.weeklyNeedsWeekdays
            }
            for day in weekdays where !(0...6).contains(day) {
                throw BotRoutineScheduleValidationError.invalidWeekday(day)
            }
            let cleaned = Array(Set(weekdays)).sorted()
            guard !cleaned.isEmpty else {
                throw BotRoutineScheduleValidationError.weeklyNeedsWeekdays
            }
            return .weekly(time: time, weekdays: cleaned)
        case .cron(let expr, let timeZone):
            _ = try BotCronExpression(expr)
            if let timeZone = timeZone, TimeZone(identifier: timeZone) == nil {
                throw BotRoutineScheduleValidationError.invalidTimeZone(timeZone)
            }
            return .cron(expr: expr, timeZone: timeZone)
        }
    }

    /// The next occurrence strictly after `after`, or nil when the schedule is exhausted.
    func nextOccurrence(after: Date, timeZone: TimeZone = .current) -> Date? {
        switch self {
        case .once(let at):
            return at > after ? at : nil
        case .interval(let everyMinutes, let anchorAt, let weekdays, let window, let endsAt):
            return nextIntervalOccurrence(
                after: after,
                everyMinutes: everyMinutes,
                anchorAt: anchorAt,
                weekdays: weekdays,
                window: window,
                endsAt: endsAt,
                timeZone: timeZone
            )
        case .daily(let time, let weekdays):
            return nextDailyOccurrence(
                after: after,
                time: time,
                weekdays: weekdays,
                requireWeekday: false,
                timeZone: timeZone
            )
        case .weekly(let time, let weekdays):
            return nextDailyOccurrence(
                after: after,
                time: time,
                weekdays: weekdays,
                requireWeekday: true,
                timeZone: timeZone
            )
        case .cron(let expr, let timeZoneIdentifier):
            guard let cron = try? BotCronExpression(expr) else { return nil }
            let resolved: TimeZone
            if let timeZoneIdentifier = timeZoneIdentifier,
               let parsed = TimeZone(identifier: timeZoneIdentifier) {
                resolved = parsed
            } else {
                resolved = timeZone
            }
            return cron.nextDate(after: after, timeZone: resolved)
        }
    }

    private func nextDailyOccurrence(
        after: Date,
        time: BotRoutineTimeOfDay,
        weekdays: [Int],
        requireWeekday: Bool,
        timeZone: TimeZone
    ) -> Date? {
        guard time.isValid else { return nil }
        let allowed = Set(weekdays)
        if requireWeekday && allowed.isEmpty { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: after)
        var dayOffset = 0
        while dayOffset <= 8 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else { break }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = time.hour
            components.minute = time.minute
            components.second = 0
            if let candidate = calendar.date(from: components), candidate > after {
                let weekday = calendar.component(.weekday, from: candidate) - 1
                if allowed.isEmpty || allowed.contains(weekday) {
                    return candidate
                }
            }
            dayOffset += 1
        }
        return nil
    }

    private func nextIntervalOccurrence(
        after: Date,
        everyMinutes: Int,
        anchorAt: Date,
        weekdays: [Int],
        window: BotRoutineDailyWindow?,
        endsAt: Date?,
        timeZone: TimeZone
    ) -> Date? {
        guard everyMinutes >= 1 else { return nil }
        let interval = TimeInterval(everyMinutes) * 60
        if let endsAt = endsAt, endsAt <= after { return nil }
        let base: Date
        if after < anchorAt {
            base = anchorAt
        } else {
            let delta = after.timeIntervalSince(anchorAt)
            let steps = floor(delta / interval) + 1
            base = anchorAt.addingTimeInterval(steps * interval)
        }
        let allowed = Set(weekdays)
        if allowed.isEmpty && window == nil {
            if let endsAt = endsAt, base > endsAt { return nil }
            return base
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var candidate = base
        var attempts = 0
        while attempts < 20000 {
            if let endsAt = endsAt, candidate > endsAt { return nil }
            let weekday = calendar.component(.weekday, from: candidate) - 1
            let dayOk = allowed.isEmpty || allowed.contains(weekday)
            var windowOk = true
            if let window = window {
                let hour = calendar.component(.hour, from: candidate)
                let minute = calendar.component(.minute, from: candidate)
                let minuteOfDay = hour * 60 + minute
                let start = window.start.hour * 60 + window.start.minute
                let end = window.end.hour * 60 + window.end.minute
                windowOk = minuteOfDay >= start && minuteOfDay < end
            }
            if dayOk && windowOk {
                return candidate
            }
            candidate = candidate.addingTimeInterval(interval)
            attempts += 1
        }
        return nil
    }
}

// MARK: - Cron expression

/// Five-field cron expression (minute hour day-of-month month day-of-week).
/// Supports `*`, lists, ranges, steps, and day-of-week 0/7 = Sunday.
/// When both day-of-month and day-of-week are restricted, either may match.
struct BotCronExpression: Equatable, Sendable {
    let expression: String
    let minutes: [Int]
    let hours: [Int]
    let daysOfMonth: [Int]
    let months: [Int]
    let daysOfWeek: [Int]
    let dayOfMonthRestricted: Bool
    let dayOfWeekRestricted: Bool

    init(_ expression: String) throws {
        let fields = expression
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
        guard fields.count == 5 else {
            throw BotRoutineScheduleValidationError.invalidCron(
                "expected 5 fields (minute hour day-of-month month day-of-week), got \(fields.count)."
            )
        }
        let minuteValues = try BotCronExpression.parseField(fields[0], range: 0...59, name: "minute")
        let hourValues = try BotCronExpression.parseField(fields[1], range: 0...23, name: "hour")
        let dayOfMonthValues = try BotCronExpression.parseField(fields[2], range: 1...31, name: "day-of-month")
        let monthValues = try BotCronExpression.parseField(fields[3], range: 1...12, name: "month")
        var dayOfWeekValues = try BotCronExpression.parseField(fields[4], range: 0...7, name: "day-of-week")
        if dayOfWeekValues.contains(7) {
            dayOfWeekValues.remove(7)
            dayOfWeekValues.insert(0)
        }
        self.expression = expression
        self.minutes = minuteValues.sorted()
        self.hours = hourValues.sorted()
        self.daysOfMonth = dayOfMonthValues.sorted()
        self.months = monthValues.sorted()
        self.daysOfWeek = dayOfWeekValues.sorted()
        self.dayOfMonthRestricted = fields[2] != "*"
        self.dayOfWeekRestricted = fields[4] != "*"
    }

    private static func parseField(
        _ raw: String,
        range: ClosedRange<Int>,
        name: String
    ) throws -> Set<Int> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BotRoutineScheduleValidationError.invalidCron("empty \(name) field.")
        }
        var values = Set<Int>()
        for part in trimmed.split(separator: ",") {
            let piece = String(part)
            let stepParts = piece.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard stepParts.count <= 2 else {
                throw BotRoutineScheduleValidationError.invalidCron("invalid \(name) field '\(raw)'.")
            }
            let base = stepParts[0]
            var step = 1
            if stepParts.count == 2 {
                guard let parsedStep = Int(stepParts[1]), parsedStep > 0 else {
                    throw BotRoutineScheduleValidationError.invalidCron("invalid step in \(name) field '\(raw)'.")
                }
                step = parsedStep
            }
            let lower: Int
            let upper: Int
            if base == "*" {
                lower = range.lowerBound
                upper = range.upperBound
            } else if base.contains("-") {
                let bounds = base.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard bounds.count == 2,
                      let first = Int(bounds[0]),
                      let last = Int(bounds[1]),
                      first <= last,
                      range.contains(first),
                      range.contains(last) else {
                    throw BotRoutineScheduleValidationError.invalidCron("invalid range in \(name) field '\(raw)'.")
                }
                lower = first
                upper = last
            } else {
                guard let value = Int(base), range.contains(value) else {
                    throw BotRoutineScheduleValidationError.invalidCron("invalid value in \(name) field '\(raw)'.")
                }
                lower = value
                upper = stepParts.count == 2 ? range.upperBound : value
            }
            var value = lower
            while value <= upper {
                values.insert(value)
                value += step
            }
        }
        guard !values.isEmpty else {
            throw BotRoutineScheduleValidationError.invalidCron("\(name) field '\(raw)' matches no values.")
        }
        return values
    }

    private func matchesDay(dayOfMonth: Int, weekday: Int) -> Bool {
        let domMatch = daysOfMonth.contains(dayOfMonth)
        let dowMatch = daysOfWeek.contains(weekday)
        if dayOfMonthRestricted && dayOfWeekRestricted {
            return domMatch || dowMatch
        }
        if dayOfMonthRestricted {
            return domMatch
        }
        if dayOfWeekRestricted {
            return dowMatch
        }
        return true
    }

    /// Next matching local wall-clock time strictly after `after`.
    /// Nonexistent local times (DST spring-forward gaps) are skipped; a repeated hour
    /// only fires at its first occurrence.
    func nextDate(after: Date, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startMinute = floor(after.timeIntervalSince1970 / 60) * 60 + 60
        var cursor = Date(timeIntervalSince1970: startMinute)
        let maxDays = 366 * 9
        var day = 0
        while day < maxDays {
            let dayComponents = calendar.dateComponents([.year, .month, .day, .weekday], from: cursor)
            guard let year = dayComponents.year,
                  let month = dayComponents.month,
                  let dayOfMonth = dayComponents.day,
                  let weekday = dayComponents.weekday else { return nil }
            if months.contains(month) && matchesDay(dayOfMonth: dayOfMonth, weekday: weekday - 1) {
                for hour in hours {
                    for minute in minutes {
                        var candidateComponents = DateComponents()
                        candidateComponents.year = year
                        candidateComponents.month = month
                        candidateComponents.day = dayOfMonth
                        candidateComponents.hour = hour
                        candidateComponents.minute = minute
                        candidateComponents.second = 0
                        if let candidate = calendar.date(from: candidateComponents), candidate > after {
                            let check = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: candidate)
                            if check.year == year,
                               check.month == month,
                               check.day == dayOfMonth,
                               check.hour == hour,
                               check.minute == minute {
                                return candidate
                            }
                        }
                    }
                }
            }
            guard let nextCursor = calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: cursor)
            ) else { return nil }
            cursor = nextCursor
            day += 1
        }
        return nil
    }
}

// MARK: - Checks

enum BotRoutineCheckKind: String, Codable, Sendable, CaseIterable {
    case calendar
    case mail
    case runs
    case custom

    static func parse(_ raw: String) -> BotRoutineCheckKind? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cleaned {
        case "calendar", "calendar_events", "meetings":
            return .calendar
        case "mail", "email", "gmail", "inbox", "outlook":
            return .mail
        case "runs", "run_history", "failed_runs":
            return .runs
        case "custom", "other", "generic":
            return .custom
        default:
            return nil
        }
    }
}

struct BotRoutineCheckConfig: Codable, Equatable, Hashable, Sendable {
    var kind: BotRoutineCheckKind
    /// App name when relevant: gmail, googlecalendar, outlook, notion, ...
    var app: String?
    var accountId: String?
    var query: String?
    var enabled: Bool
    var pollMinutes: Int

    init(
        kind: BotRoutineCheckKind,
        app: String? = nil,
        accountId: String? = nil,
        query: String? = nil,
        enabled: Bool = true,
        pollMinutes: Int = BotRoutineLimits.checkPollMinutes
    ) {
        self.kind = kind
        self.app = app
        self.accountId = accountId
        self.query = query
        self.enabled = enabled
        self.pollMinutes = pollMinutes
    }

    var effectivePollMinutes: Int {
        max(1, pollMinutes)
    }
}

enum BotRoutineCheckOutcome: String, Codable, Equatable, Sendable {
    case quiet
    case pending
    case raised
    case failed
}

struct BotRoutineCheckFinding: Codable, Equatable, Hashable, Sendable {
    var id: String
    var kind: BotRoutineCheckKind
    var title: String
    var detail: String
    var sourceApp: String?
    var sourceRef: String?
    var sourceLink: String?
    var createdAt: Date

    init(
        id: String,
        kind: BotRoutineCheckKind,
        title: String,
        detail: String = "",
        sourceApp: String? = nil,
        sourceRef: String? = nil,
        sourceLink: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.sourceApp = sourceApp
        self.sourceRef = sourceRef
        self.sourceLink = sourceLink
        self.createdAt = createdAt
    }
}

struct BotRoutineCheckResult: Codable, Equatable, Sendable {
    var outcome: BotRoutineCheckOutcome
    var findings: [BotRoutineCheckFinding]
    var summary: String?
    var checkedAt: Date
    var nextCheckAt: Date?
    var error: String?

    init(
        outcome: BotRoutineCheckOutcome,
        findings: [BotRoutineCheckFinding] = [],
        summary: String? = nil,
        checkedAt: Date,
        nextCheckAt: Date? = nil,
        error: String? = nil
    ) {
        self.outcome = outcome
        self.findings = findings
        self.summary = summary
        self.checkedAt = checkedAt
        self.nextCheckAt = nextCheckAt
        self.error = error
    }
}

struct BotRoutineCheckState: Codable, Equatable, Sendable {
    var seenIds: [String]
    var lastCheckedAt: Date?
    var failureStreak: Int
    var nextAllowedAt: Date?
    var lastOutcome: BotRoutineCheckOutcome?

    init(
        seenIds: [String] = [],
        lastCheckedAt: Date? = nil,
        failureStreak: Int = 0,
        nextAllowedAt: Date? = nil,
        lastOutcome: BotRoutineCheckOutcome? = nil
    ) {
        self.seenIds = seenIds
        self.lastCheckedAt = lastCheckedAt
        self.failureStreak = failureStreak
        self.nextAllowedAt = nextAllowedAt
        self.lastOutcome = lastOutcome
    }
}

/// Plain-code source data a calendar/mail/other check reads before deciding whether
/// an AI turn is needed at all.
struct BotRoutineCalendarEvent: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var startsAt: Date
    var endsAt: Date
    var calendarName: String?
    var accountId: String?
    var isAllDay: Bool

    init(
        id: String,
        title: String,
        startsAt: Date,
        endsAt: Date,
        calendarName: String? = nil,
        accountId: String? = nil,
        isAllDay: Bool = false
    ) {
        self.id = id
        self.title = title
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.calendarName = calendarName
        self.accountId = accountId
        self.isAllDay = isAllDay
    }
}

struct BotRoutineMailMessage: Codable, Equatable, Sendable {
    var id: String
    var subject: String
    var sender: String
    var receivedAt: Date
    var isUnread: Bool
    var preview: String
    var link: String?
    var accountId: String?

    init(
        id: String,
        subject: String,
        sender: String,
        receivedAt: Date,
        isUnread: Bool = true,
        preview: String = "",
        link: String? = nil,
        accountId: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.sender = sender
        self.receivedAt = receivedAt
        self.isUnread = isUnread
        self.preview = preview
        self.link = link
        self.accountId = accountId
    }
}

struct BotRoutineExtraItem: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var detail: String
    var app: String?
    var accountId: String?
    var sourceLink: String?

    init(
        id: String,
        title: String,
        detail: String = "",
        app: String? = nil,
        accountId: String? = nil,
        sourceLink: String? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.app = app
        self.accountId = accountId
        self.sourceLink = sourceLink
    }
}

struct BotRoutineCheckSnapshot: Equatable, Sendable {
    var calendarEvents: [BotRoutineCalendarEvent]
    var mailMessages: [BotRoutineMailMessage]
    var items: [BotRoutineExtraItem]
    var now: Date

    init(
        calendarEvents: [BotRoutineCalendarEvent] = [],
        mailMessages: [BotRoutineMailMessage] = [],
        items: [BotRoutineExtraItem] = [],
        now: Date = Date()
    ) {
        self.calendarEvents = calendarEvents
        self.mailMessages = mailMessages
        self.items = items
        self.now = now
    }
}

/// Pure check evaluator: filters a snapshot down to unseen findings for the routine's
/// configured checks. `.runs` checks are resolved by the engine/check runner (they need
/// run history); this evaluator reports nothing for them.
enum BotRoutineCheckEvaluator {
    static func evaluate(
        routine: BotRoutine,
        snapshot: BotRoutineCheckSnapshot
    ) -> BotRoutineCheckResult {
        let enabledChecks = routine.checks.filter { $0.enabled }
        guard !enabledChecks.isEmpty else {
            return BotRoutineCheckResult(
                outcome: .quiet,
                findings: [],
                summary: nil,
                checkedAt: snapshot.now,
                nextCheckAt: nil,
                error: nil
            )
        }
        let seen = Set(routine.checkState?.seenIds ?? [])
        var findings: [BotRoutineCheckFinding] = []
        for config in enabledChecks {
            switch config.kind {
            case .calendar:
                let horizon = snapshot.now.addingTimeInterval(24 * 60 * 60)
                for event in snapshot.calendarEvents
                where event.endsAt >= snapshot.now && event.startsAt <= horizon {
                    if !matchesAccount(config: config, accountId: event.accountId) { continue }
                    if let query = config.query, !query.isEmpty {
                        let inTitle = event.title.localizedCaseInsensitiveContains(query)
                        let inCalendar = (event.calendarName ?? "").localizedCaseInsensitiveContains(query)
                        if !inTitle && !inCalendar { continue }
                    }
                    let id = "calendar:\(event.id)"
                    if seen.contains(id) { continue }
                    findings.append(BotRoutineCheckFinding(
                        id: id,
                        kind: .calendar,
                        title: event.title,
                        detail: "\(formatDate(event.startsAt)) – \(formatDate(event.endsAt))",
                        sourceApp: config.app ?? event.calendarName,
                        sourceRef: event.id,
                        sourceLink: nil,
                        createdAt: snapshot.now
                    ))
                }
            case .mail:
                for message in snapshot.mailMessages where message.isUnread {
                    if !matchesAccount(config: config, accountId: message.accountId) { continue }
                    if let query = config.query, !query.isEmpty {
                        let inSubject = message.subject.localizedCaseInsensitiveContains(query)
                        let inSender = message.sender.localizedCaseInsensitiveContains(query)
                        let inPreview = message.preview.localizedCaseInsensitiveContains(query)
                        if !inSubject && !inSender && !inPreview { continue }
                    }
                    let id = "mail:\(message.id)"
                    if seen.contains(id) { continue }
                    findings.append(BotRoutineCheckFinding(
                        id: id,
                        kind: .mail,
                        title: message.subject,
                        detail: "\(message.sender): \(message.preview)",
                        sourceApp: config.app ?? "mail",
                        sourceRef: message.id,
                        sourceLink: message.link,
                        createdAt: snapshot.now
                    ))
                }
            case .runs:
                continue
            case .custom:
                for item in snapshot.items {
                    if !matchesAccount(config: config, accountId: item.accountId) { continue }
                    if let app = config.app, !app.isEmpty {
                        let itemApp = item.app ?? ""
                        if itemApp.caseInsensitiveCompare(app) != .orderedSame { continue }
                    }
                    if let query = config.query, !query.isEmpty {
                        let inTitle = item.title.localizedCaseInsensitiveContains(query)
                        let inDetail = item.detail.localizedCaseInsensitiveContains(query)
                        if !inTitle && !inDetail { continue }
                    }
                    let id = "custom:\(item.id)"
                    if seen.contains(id) { continue }
                    findings.append(BotRoutineCheckFinding(
                        id: id,
                        kind: .custom,
                        title: item.title,
                        detail: item.detail,
                        sourceApp: config.app ?? item.app,
                        sourceRef: item.id,
                        sourceLink: item.sourceLink,
                        createdAt: snapshot.now
                    ))
                }
            }
        }
        let capped = Array(findings.prefix(BotRoutineLimits.maxFindingsPerCheck))
        let pollMinutes = enabledChecks.map { $0.effectivePollMinutes }.min() ?? BotRoutineLimits.checkPollMinutes
        return BotRoutineCheckResult(
            outcome: capped.isEmpty ? .quiet : .raised,
            findings: capped,
            summary: capped.isEmpty ? nil : "\(capped.count) new item(s)",
            checkedAt: snapshot.now,
            nextCheckAt: snapshot.now.addingTimeInterval(TimeInterval(pollMinutes) * 60),
            error: nil
        )
    }

    private static func matchesAccount(config: BotRoutineCheckConfig, accountId: String?) -> Bool {
        guard let account = config.accountId, !account.isEmpty else { return true }
        return (accountId ?? "").caseInsensitiveCompare(account) == .orderedSame
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }
}

// MARK: - Run state

enum BotRoutineOverlapPolicy: String, Codable, Equatable, Sendable {
    case skip
    case queue

    static func parse(_ raw: String) -> BotRoutineOverlapPolicy? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "skip", "drop":
            return .skip
        case "queue", "wait":
            return .queue
        default:
            return nil
        }
    }
}

enum BotRoutineRunStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case succeeded
    case failed
    case paused
    case needsAttention = "needs_attention"
    case missed
    case skipped
    case cancelled
}

enum BotRoutineRunTrigger: String, Codable, Equatable, Sendable {
    case schedule
    case manual
    case startup
    case retry
    case waitFollowUp = "wait_follow_up"
}

enum BotRoutineGoalStatus: String, Codable, Equatable, Sendable {
    case completed
    case needsInput = "needs-input"
    case blocked
    case limitReached = "limit-reached"
    case paused
    case stopped
    case failed
}

enum BotRoutineRetryCause: String, Codable, Equatable, Sendable {
    case stalled
    case restarted
    case rateLimited = "rate_limited"
    case provider
    case usageLimit = "usage_limit"
    case failed
}

struct BotRoutineRun: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var routineId: String
    var routineName: String
    var botId: String
    var target: BotRoutineTarget
    /// When this run was due to start (may be staggered for catch-up runs).
    var scheduledFor: Date
    /// The schedule occurrence this run is executing, when it came from a schedule.
    var occurrenceFor: Date?
    var trigger: BotRoutineRunTrigger
    var status: BotRoutineRunStatus
    var goalStatus: BotRoutineGoalStatus?
    /// 0 for the original attempt, 1 for its single automatic retry.
    var attempt: Int
    var busyRetries: Int
    var missedCount: Int?
    var parentRunId: String?
    var waitId: String?
    /// Prompt used instead of the routine prompt (e.g. a wait's follow-up instruction).
    var promptOverride: String?
    var retried: BotRoutineRetryCause?
    var startedAt: Date?
    var finishedAt: Date?
    var output: String?
    var error: String?
    var attention: String?
    var partial: Bool
    var seenAt: Date?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String,
        routineId: String,
        routineName: String,
        botId: String,
        target: BotRoutineTarget,
        scheduledFor: Date,
        occurrenceFor: Date? = nil,
        trigger: BotRoutineRunTrigger,
        status: BotRoutineRunStatus = .pending,
        goalStatus: BotRoutineGoalStatus? = nil,
        attempt: Int = 0,
        busyRetries: Int = 0,
        missedCount: Int? = nil,
        parentRunId: String? = nil,
        waitId: String? = nil,
        promptOverride: String? = nil,
        retried: BotRoutineRetryCause? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        output: String? = nil,
        error: String? = nil,
        attention: String? = nil,
        partial: Bool = false,
        seenAt: Date? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.routineId = routineId
        self.routineName = routineName
        self.botId = botId
        self.target = target
        self.scheduledFor = scheduledFor
        self.occurrenceFor = occurrenceFor
        self.trigger = trigger
        self.status = status
        self.goalStatus = goalStatus
        self.attempt = attempt
        self.busyRetries = busyRetries
        self.missedCount = missedCount
        self.parentRunId = parentRunId
        self.waitId = waitId
        self.promptOverride = promptOverride
        self.retried = retried
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.output = output
        self.error = error
        self.attention = attention
        self.partial = partial
        self.seenAt = seenAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Waits

/// A condition a paused run is waiting on. Time-based conditions (`untilDate`, `duration`)
/// are evaluated by the engine itself; the rest are delegated to the injected wait evaluator.
enum BotRoutineWaitCondition: Equatable, Hashable, Sendable {
    case untilDate(Date)
    case duration(seconds: Int)
    case urlContains(String)
    case fileExists(String)
    case botIdle(String)

    var typeName: String {
        switch self {
        case .untilDate: return "until_date"
        case .duration: return "duration"
        case .urlContains: return "url_contains"
        case .fileExists: return "file_exists"
        case .botIdle: return "bot_idle"
        }
    }
}

extension BotRoutineWaitCondition: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case date
        case seconds
        case value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "until_date":
            let seconds = try container.decode(Double.self, forKey: .date)
            self = .untilDate(Date(timeIntervalSince1970: seconds))
        case "duration":
            let seconds = try container.decode(Int.self, forKey: .seconds)
            self = .duration(seconds: seconds)
        case "url_contains":
            self = .urlContains(try container.decode(String.self, forKey: .value))
        case "file_exists":
            self = .fileExists(try container.decode(String.self, forKey: .value))
        case "bot_idle":
            self = .botIdle(try container.decode(String.self, forKey: .value))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown wait condition type: \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .untilDate(let date):
            try container.encode("until_date", forKey: .type)
            try container.encode(date.timeIntervalSince1970, forKey: .date)
        case .duration(let seconds):
            try container.encode("duration", forKey: .type)
            try container.encode(seconds, forKey: .seconds)
        case .urlContains(let value):
            try container.encode("url_contains", forKey: .type)
            try container.encode(value, forKey: .value)
        case .fileExists(let value):
            try container.encode("file_exists", forKey: .type)
            try container.encode(value, forKey: .value)
        case .botIdle(let value):
            try container.encode("bot_idle", forKey: .type)
            try container.encode(value, forKey: .value)
        }
    }
}

enum BotRoutineWaitEnding: String, Codable, Equatable, Sendable {
    case fired
    case expired
    case stopped
}

struct BotRoutineWait: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var routineId: String
    var runId: String
    var botId: String
    var label: String
    var condition: BotRoutineWaitCondition
    var followUp: String?
    var createdAt: Date
    var expiresAt: Date?
    var satisfiedAt: Date?
    var endedAt: Date?
    var ending: BotRoutineWaitEnding?
    var nextCheckAt: Date?
    var errors: Int
    var tries: Int

    init(
        id: String,
        routineId: String,
        runId: String,
        botId: String,
        label: String,
        condition: BotRoutineWaitCondition,
        followUp: String? = nil,
        createdAt: Date,
        expiresAt: Date? = nil,
        satisfiedAt: Date? = nil,
        endedAt: Date? = nil,
        ending: BotRoutineWaitEnding? = nil,
        nextCheckAt: Date? = nil,
        errors: Int = 0,
        tries: Int = 0
    ) {
        self.id = id
        self.routineId = routineId
        self.runId = runId
        self.botId = botId
        self.label = label
        self.condition = condition
        self.followUp = followUp
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.satisfiedAt = satisfiedAt
        self.endedAt = endedAt
        self.ending = ending
        self.nextCheckAt = nextCheckAt
        self.errors = errors
        self.tries = tries
    }
}

enum BotRoutineWaitEvaluation: Equatable, Sendable {
    case pending(nextCheckAt: Date?)
    case satisfied
    case expired
    case failed(String)
}

// MARK: - Pause & undo metadata

struct BotRoutinePauseState: Codable, Equatable, Sendable {
    var pausedAt: Date
    var pausedBy: String
    var reason: String?
    var resumeAt: Date?
    var undoToken: String?
    var undoTtlSeconds: Int

    init(
        pausedAt: Date,
        pausedBy: String = "person",
        reason: String? = nil,
        resumeAt: Date? = nil,
        undoToken: String? = nil,
        undoTtlSeconds: Int = Int(BotRoutineLimits.undoTTLSeconds)
    ) {
        self.pausedAt = pausedAt
        self.pausedBy = pausedBy
        self.reason = reason
        self.resumeAt = resumeAt
        self.undoToken = undoToken
        self.undoTtlSeconds = undoTtlSeconds
    }
}

enum BotRoutineUndoAction: String, Codable, Equatable, Sendable {
    case pause
    case remove
}

struct BotRoutineUndoRecord: Codable, Equatable, Sendable {
    var token: String
    var action: BotRoutineUndoAction
    var routine: BotRoutine
    var createdAt: Date
    var expiresAt: Date
}

// MARK: - Routine

struct BotRoutine: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// The natural-language instruction the Bot carries out on each firing.
    var prompt: String
    var target: BotRoutineTarget
    /// The Bot that owns this routine.
    var botId: String
    var enabled: Bool
    var schedule: BotRoutineSchedule
    /// IANA time zone identifier used for wall-clock schedules; nil = device local time.
    var timeZone: String?
    var durationMinutes: Int
    var timeoutMinutes: Int?
    var overlap: BotRoutineOverlapPolicy
    var runOnStartup: Bool
    var checks: [BotRoutineCheckConfig]
    var checkState: BotRoutineCheckState?
    var deliverToRoomId: String?
    var pushLine: String?
    var continuity: Bool
    var sameConversation: Bool
    var nextRunAt: Date?
    var lastRunAt: Date?
    var failureStreak: Int
    var skippedRuns: Int
    var warning: String?
    var heldFor: String?
    var pause: BotRoutinePauseState?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String = "",
        name: String,
        prompt: String,
        target: BotRoutineTarget,
        botId: String,
        enabled: Bool = true,
        schedule: BotRoutineSchedule,
        timeZone: String? = nil,
        durationMinutes: Int = BotRoutineLimits.defaultDurationMinutes,
        timeoutMinutes: Int? = nil,
        overlap: BotRoutineOverlapPolicy = .skip,
        runOnStartup: Bool = false,
        checks: [BotRoutineCheckConfig] = [],
        checkState: BotRoutineCheckState? = nil,
        deliverToRoomId: String? = nil,
        pushLine: String? = nil,
        continuity: Bool = false,
        sameConversation: Bool = false,
        nextRunAt: Date? = nil,
        lastRunAt: Date? = nil,
        failureStreak: Int = 0,
        skippedRuns: Int = 0,
        warning: String? = nil,
        heldFor: String? = nil,
        pause: BotRoutinePauseState? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.target = target
        self.botId = botId
        self.enabled = enabled
        self.schedule = schedule
        self.timeZone = timeZone
        self.durationMinutes = durationMinutes
        self.timeoutMinutes = timeoutMinutes
        self.overlap = overlap
        self.runOnStartup = runOnStartup
        self.checks = checks
        self.checkState = checkState
        self.deliverToRoomId = deliverToRoomId
        self.pushLine = pushLine
        self.continuity = continuity
        self.sameConversation = sameConversation
        self.nextRunAt = nextRunAt
        self.lastRunAt = lastRunAt
        self.failureStreak = failureStreak
        self.skippedRuns = skippedRuns
        self.warning = warning
        self.heldFor = heldFor
        self.pause = pause
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var isPaused: Bool {
        pause != nil
    }

    var resolvedTimeZone: TimeZone {
        if let timeZone = timeZone, let parsed = TimeZone(identifier: timeZone) {
            return parsed
        }
        return .current
    }

    var effectiveTimeoutSeconds: TimeInterval {
        if let timeoutMinutes = timeoutMinutes, timeoutMinutes > 0 {
            return TimeInterval(timeoutMinutes) * 60
        }
        if target.kind == .roomGoal {
            return TimeInterval(BotRoutineLimits.maxRoomGoalLimitMinutes) * 60
        }
        return BotRoutineLimits.stallTimeoutSeconds
    }
}

// MARK: - Persistence database

struct BotRoutineDatabase: Codable, Equatable, Sendable {
    var version: Int
    var routines: [BotRoutine]
    var runs: [BotRoutineRun]
    var waits: [BotRoutineWait]
    var undos: [BotRoutineUndoRecord]

    init(
        version: Int = 1,
        routines: [BotRoutine] = [],
        runs: [BotRoutineRun] = [],
        waits: [BotRoutineWait] = [],
        undos: [BotRoutineUndoRecord] = []
    ) {
        self.version = version
        self.routines = routines
        self.runs = runs
        self.waits = waits
        self.undos = undos
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case routines
        case runs
        case waits
        case undos
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.routines = try container.decodeIfPresent([BotRoutine].self, forKey: .routines) ?? []
        self.runs = try container.decodeIfPresent([BotRoutineRun].self, forKey: .runs) ?? []
        self.waits = try container.decodeIfPresent([BotRoutineWait].self, forKey: .waits) ?? []
        self.undos = try container.decodeIfPresent([BotRoutineUndoRecord].self, forKey: .undos) ?? []
    }
}
