//
//  BotProactivity.swift
//  Psyche - proactive Bot helpers: check-in offer, live check-in framing, look state,
//  proactivity switches, Bot findings, routine checklist and update_plan reminders.
//
//  Self-contained and Foundation-only, adapted from OpenBot's shared/proactivity/*
//  (check-in-offer.ts, live-check-in.ts, paused-look.ts, bot-looking.ts,
//  bot-findings.ts, plan-reminder.ts, routine-checklist.ts) for Psyche's iOS app.
//

import Foundation

enum BotProactivityToolNames {
    static let offerCheckIn = "offer_check_in"
    static let readBotFindings = "read_bot_findings"
    static let updatePlan = "update_plan"
    static let suggestNextStep = "suggest_next_step"
}

// MARK: - Check-in offer

/// What the Bot passes to `offer_check_in`; the card shows it and sends it back when accepted.
struct BotCheckInOffer: Codable, Equatable, Sendable {
    /// What to watch, in a few words the person reads: "Launch brief in Notion", "Your Gmail inbox".
    var subject: String
    /// What to look for there, in the person's terms, for the check-in to read.
    var focus: String?
    /// The page or place, where there is one to link to.
    var link: String?

    init(subject: String, focus: String? = nil, link: String? = nil) {
        self.subject = subject
        self.focus = focus
        self.link = link
    }

    /// Parses `offer_check_in` arguments. Returns nil when `subject` is missing or blank.
    static func parse(args: [String: Any]) -> BotCheckInOffer? {
        guard let rawSubject = args["subject"] as? String else { return nil }
        let subject = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty else { return nil }
        let focus = trimmedOptional(args["focus"] as? String)
        let link = trimmedOptional(args["link"] as? String)
        return BotCheckInOffer(subject: subject, focus: focus, link: link)
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = ["subject": subject]
        if let focus = focus { result["focus"] = focus }
        if let link = link { result["link"] = link }
        return result
    }

    private static func trimmedOptional(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Live check-in framing

/// The words that open a check-in a person is watching. The first look a Bot takes right
/// after the person set it up runs live in their conversation with it.
enum BotLiveCheckIn {
    static let frameLines: [String] = [
        "This is a check-in your person just asked for, and they are watching this conversation now.",
        "Do the check-in in this turn. What you raise with suggest_next_step appears here as cards they can start with one press.",
    ]

    /// The frame and the blank line under it, which is what `read` strips.
    static let prefix: String = frameLines.joined(separator: "\n") + "\n\n"

    static func frame(_ instruction: String) -> String {
        frameLines.joined(separator: "\n") + "\n\n" + instruction
    }

    /// The instruction back out of a framed message, or nil when this is not a live check-in.
    /// Matching the whole frame (not just the first sentence) keeps a person quoting it
    /// from being redrawn as a check-in.
    static func read(_ text: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count))
    }
}

// MARK: - Paused look (waiting on the person)

/// A look's run, as much of it as says whether it waits on the person.
struct BotLookRun: Equatable, Sendable {
    var outcome: String
    /// Set while it is paused at its limit, waiting on the person; nil otherwise.
    var pausedRunId: String?

    init(outcome: String, pausedRunId: String? = nil) {
        self.outcome = outcome
        self.pausedRunId = pausedRunId
    }
}

enum BotLookState {
    /// Whether the look is paused at its limit, waiting on the person.
    static func waitsOnYou(_ run: BotLookRun?) -> Bool {
        guard let run = run else { return false }
        return run.outcome == "running" && !(run.pausedRunId ?? "").isEmpty
    }

    /// Whether the look is under way now: running, and not paused waiting on the person.
    static func isRunning(_ run: BotLookRun?) -> Bool {
        guard let run = run else { return false }
        return run.outcome == "running" && (run.pausedRunId ?? "").isEmpty
    }

    /// Reads an activity look's outcome state and pausedRunId as the same rule.
    static func activityLookRun(outcomeState: String, pausedRunId: String?) -> BotLookRun {
        BotLookRun(outcome: outcomeState, pausedRunId: pausedRunId)
    }
}

// MARK: - Bot looking state

enum BotLookingState: String, Codable, Equatable, Sendable {
    /// None of its checks is on.
    case off
    /// On, but proactivity is off for all the person's Bots.
    case offForAll = "off-for-all"
    /// On, but paused for the person after 14 days unanswered.
    case paused
    /// It looks, on its schedule.
    case on
}

struct BotLookingBadge: Equatable, Sendable {
    let label: String
    /// "on", "paused" or "off".
    let tone: String
}

enum BotProactivityState {
    /// The one rule every screen, card and phone row reads.
    static func lookingState(on: Bool, offForAll: Bool, paused: Bool) -> BotLookingState {
        if !on { return .off }
        if offForAll { return .offForAll }
        if paused { return .paused }
        return .on
    }

    /// What a row that names a Bot says beside its name; nil while off for all Bots.
    static func badge(for state: BotLookingState) -> BotLookingBadge? {
        switch state {
        case .on:
            return BotLookingBadge(label: "Proactivity on", tone: "on")
        case .paused:
            return BotLookingBadge(label: "Proactivity paused", tone: "paused")
        case .off:
            return BotLookingBadge(label: "Proactivity off", tone: "off")
        case .offForAll:
            return nil
        }
    }
}

// MARK: - Bot findings

enum BotProactivityFindingsLimits {
    /// Bots read in one call.
    static let bots = 20
    /// Open items per Bot, newest first.
    static let items = 20
    /// Routine results per Bot, newest first.
    static let routines = 5
}

/// One open item a Bot raised for the person.
struct BotFoundItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var botId: String
    var botName: String
    var checkInId: String
    var title: String
    var detail: String
    var sourceApp: String?
    var sourceRef: String?
    var sourceLink: String?
    var status: String
    var pingId: String?
    var deliveredAt: Date?
    var resolvedAt: Date?
    var createdAt: Date

    init(
        id: String,
        botId: String,
        botName: String,
        checkInId: String = "",
        title: String,
        detail: String = "",
        sourceApp: String? = nil,
        sourceRef: String? = nil,
        sourceLink: String? = nil,
        status: String = "open",
        pingId: String? = nil,
        deliveredAt: Date? = nil,
        resolvedAt: Date? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.botId = botId
        self.botName = botName
        self.checkInId = checkInId
        self.title = title
        self.detail = detail
        self.sourceApp = sourceApp
        self.sourceRef = sourceRef
        self.sourceLink = sourceLink
        self.status = status
        self.pingId = pingId
        self.deliveredAt = deliveredAt
        self.resolvedAt = resolvedAt
        self.createdAt = createdAt
    }
}

enum BotProactiveRunOutcome: String, Codable, Equatable, Sendable {
    case quiet
    case raised
    case failed
}

/// How a Bot's last proactive run that reached its end ended, and when it ran.
struct BotProactivityLastRun: Codable, Equatable, Sendable {
    var outcome: BotProactiveRunOutcome
    var at: Date
    var itemsRaised: Int
}

/// One of a Bot's recent routine runs for the person.
struct BotRoutineResultSummary: Codable, Equatable, Sendable {
    /// The routine, by the name the person knows it by.
    var routine: String
    /// How the run ended: succeeded, failed, skipped, waiting, or running.
    var outcome: String
    var at: Date
    /// What it said, cut short, or why it did not finish.
    var summary: String?
}

/// What one Bot found for the person.
struct BotFinding: Codable, Equatable, Sendable {
    var botId: String
    var botName: String
    var openItems: [BotFoundItem]
    var lastProactive: BotProactivityLastRun?
    var recentRoutines: [BotRoutineResultSummary]

    init(
        botId: String,
        botName: String,
        openItems: [BotFoundItem] = [],
        lastProactive: BotProactivityLastRun? = nil,
        recentRoutines: [BotRoutineResultSummary] = []
    ) {
        self.botId = botId
        self.botName = botName
        self.openItems = openItems
        self.lastProactive = lastProactive
        self.recentRoutines = recentRoutines
    }
}

/// Names each Bot a call asked for and could not read, and why.
struct BotFindingsRefusal: Codable, Equatable, Sendable {
    var bot: String
    var why: String
}

/// The `read_bot_findings` answer.
struct BotFindings: Codable, Equatable, Sendable {
    var findings: [BotFinding]
    var refused: [BotFindingsRefusal]?
}

enum BotFindingsReader {
    /// Bounds a findings answer so one call stays small enough for a model to use.
    static func build(
        findings: [BotFinding],
        refused: [BotFindingsRefusal]? = nil,
        botLimit: Int = BotProactivityFindingsLimits.bots,
        itemLimit: Int = BotProactivityFindingsLimits.items,
        routineLimit: Int = BotProactivityFindingsLimits.routines
    ) -> BotFindings {
        let bounded = findings.prefix(max(0, botLimit)).map { finding in
            BotFinding(
                botId: finding.botId,
                botName: finding.botName,
                openItems: Array(finding.openItems.prefix(max(0, itemLimit))),
                lastProactive: finding.lastProactive,
                recentRoutines: Array(finding.recentRoutines.prefix(max(0, routineLimit)))
            )
        }
        return BotFindings(
            findings: Array(bounded),
            refused: (refused?.isEmpty ?? true) ? nil : refused
        )
    }

    static func encodeJSON(_ findings: BotFindings) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(findings) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Plan reminder (update_plan)

struct BotPlanStep: Equatable, Sendable {
    var text: String
    var status: String

    init(text: String = "", status: String = "pending") {
        self.text = text
        self.status = status
    }
}

struct BotPlan: Equatable, Sendable {
    var steps: [BotPlanStep]

    init(steps: [BotPlanStep]) {
        self.steps = steps
    }

    var statuses: [String] {
        steps.map { $0.status }
    }
}

/// One message of a conversation, as the plan reminder reads it.
enum BotPlanReminderEntry: Equatable, Sendable {
    /// The person's own words: a new job, and a new plan.
    case person
    /// One of the model's messages: the plans among its calls, and whether it called anything.
    case model(plans: [BotPlan], calls: Bool)
    /// A tool's result.
    case result
    /// Anything else: instructions, a note from the app.
    case other
}

enum BotPlanReminder {
    /// The plan tool's name.
    static let updatePlanToolName = BotProactivityToolNames.updatePlan
    /// Stale steps in a row before the reminder.
    static let stalePlanSteps = 5
    static let reminderText = "Your plan hasn't been updated in a while. If you've finished a step or moved on to the next, send the plan again with them marked, in the same step as your next call."

    /// The statuses of a plan's steps from `update_plan` arguments (object form).
    /// Returns nil when there is no non-empty `steps` array.
    static func statusesOf(args: [String: Any]) -> [String]? {
        guard let steps = args["steps"] as? [Any], !steps.isEmpty else { return nil }
        return steps.map { step in
            if let dict = step as? [String: Any],
               let status = dict["status"] as? String,
               !status.isEmpty {
                return status
            }
            return "pending"
        }
    }

    /// Same as `statusesOf(args:)` when the arguments arrive as a JSON string.
    static func statusesOf(argsJSON: String) -> [String]? {
        guard let data = argsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        return statusesOf(args: dict)
    }

    /// A step is left while it is pending or in progress: completed, cancelled and failed are over.
    static func unfinished(_ statuses: [String]?) -> Bool {
        guard let statuses = statuses else { return false }
        return statuses.contains { $0 == "pending" || $0 == "in_progress" }
    }

    /// Where plan reminders go: the index of each message a reminder follows, the last result
    /// of the step that ended a stale stretch. The model's messages in a row are one step.
    /// Never between results and the person's own next words, and only after results.
    static func planReminderPlaces(entries: [BotPlanReminderEntry]) -> [Int] {
        struct Unit {
            var kind: String
            var last: Int
            var plans: [BotPlan]
            var calls: Bool
        }
        var units: [Unit] = []
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .person:
                units.append(Unit(kind: "person", last: index, plans: [], calls: false))
            case .model(let plans, let calls):
                if let last = units.last, last.kind == "model" {
                    units[units.count - 1].plans.append(contentsOf: plans)
                    units[units.count - 1].calls = units[units.count - 1].calls || calls
                    units[units.count - 1].last = index
                } else {
                    units.append(Unit(kind: "model", last: index, plans: plans, calls: calls))
                }
            case .result:
                units.append(Unit(kind: "result", last: index, plans: [], calls: false))
            case .other:
                units.append(Unit(kind: "other", last: index, plans: [], calls: false))
            }
        }
        var places: [Int] = []
        var plan: [String]? = nil
        var stale = 0
        var reminded = false
        var due = false
        for (position, unit) in units.enumerated() {
            if due && unit.kind != "result" {
                if unit.kind != "person",
                   position > 0,
                   units[position - 1].kind == "result" {
                    places.append(units[position - 1].last)
                }
                due = false
            }
            if unit.kind == "person" {
                plan = nil
                stale = 0
                reminded = false
                continue
            }
            if unit.kind != "model" || !unit.calls { continue }
            let sent: [String]? = unit.plans.last.map { $0.statuses }
            if let sent = sent {
                plan = sent
                stale = 0
                reminded = false
                continue
            }
            if !unfinished(plan) { continue }
            stale += 1
            if stale >= stalePlanSteps && !reminded {
                due = true
                reminded = true
            }
        }
        if due, let latest = units.last, latest.kind == "result" {
            places.append(latest.last)
        }
        return places
    }

    /// Each place a reminder goes, with the words it says there, merged when two land on
    /// the same results.
    static func remindersAt(_ reminders: [(places: [Int], text: String)]) -> [Int: String] {
        var at: [Int: String] = [:]
        for reminder in reminders {
            for place in reminder.places {
                if let said = at[place] {
                    at[place] = said + " " + reminder.text
                } else {
                    at[place] = reminder.text
                }
            }
        }
        return at
    }
}

// MARK: - Routine checklist

struct BotOpenPart: Equatable, Sendable {
    let number: Int
    let text: String
}

/// Reads the checklist a multi-part routine's run has to close.
enum BotRoutineChecklist {
    /// A list longer than this is data rather than parts.
    static let mostParts = 10
    /// How much of a part a nudge quotes back, in code points.
    static let partShown = 80

    private static let listItemPattern = "^(\\s*)(?:[-*•+]|\\d{1,2}[.)]|[a-z][.)])\\s+(\\S.*)$"
    private static let inlineStepPattern = "(?:^|\\s)(\\d{1,2})[.)]\\s+"
    private static let statusPattern = "\\b(?:done|blocked|skipped)\\b"
    private static let numberedPattern = "^(?:part|item|step)?\\s*#?(\\d{1,2})\\s*(?:[.):|\\]–—-]|\\s(?=done|blocked|skipped))"

    /// The parts of an instruction written as a list, or none.
    /// Only the outermost list counts; fewer than two or more than `mostParts` items is none.
    static func routineParts(_ instruction: String) -> [String] {
        var items: [(indent: Int, text: String)] = []
        guard let regex = try? NSRegularExpression(
            pattern: listItemPattern,
            options: [.caseInsensitive]
        ) else { return [] }
        for line in instruction.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let match = regex.firstMatch(in: line, options: [], range: fullRange) else { continue }
            let indentRaw = rangeSubstring(nsLine, match.range(at: 1))
            let textRaw = rangeSubstring(nsLine, match.range(at: 2))
            let indent = indentRaw.replacingOccurrences(of: "\t", with: "    ").count
            let text = collapseWhitespace(textRaw)
            items.append((indent: indent, text: text))
        }
        if items.isEmpty {
            return inlineSteps(instruction)
        }
        guard let outer = items.map({ $0.indent }).min() else { return [] }
        let parts = items
            .filter { $0.indent == outer && !$0.text.isEmpty }
            .map { shorten($0.text) }
        return parts.count >= 2 && parts.count <= mostParts ? parts : []
    }

    /// The parts nothing in `said` has closed yet. A part is closed by a line that names it
    /// and says Done, Blocked or Skipped, by number or by the start of its own words.
    static func openParts(parts: [String], said: String) -> [BotOpenPart] {
        var closed = Set<Int>()
        let statusRegex = try? NSRegularExpression(pattern: statusPattern, options: [.caseInsensitive])
        let numberedRegex = try? NSRegularExpression(pattern: numberedPattern, options: [.caseInsensitive])
        for rawLine in said.components(separatedBy: .newlines) {
            let nsRaw = rawLine as NSString
            let rawRange = NSRange(location: 0, length: nsRaw.length)
            guard let statusRegex = statusRegex,
                  statusRegex.firstMatch(in: rawLine, options: [], range: rawRange) != nil else {
                continue
            }
            let line = stripLeadingNonAlphanumerics(rawLine)
            if let numberedRegex = numberedRegex {
                let nsLine = line as NSString
                let lineRange = NSRange(location: 0, length: nsLine.length)
                if let match = numberedRegex.firstMatch(in: line, options: [], range: lineRange) {
                    let numberText = rangeSubstring(nsLine, match.range(at: 1))
                    if let number = Int(numberText) {
                        closed.insert(number)
                        continue
                    }
                }
            }
            let words = normalize(line)
            for (index, part) in parts.enumerated() {
                let start = String(normalize(part).prefix(30))
                if start.count >= 8 && words.contains(start) {
                    closed.insert(index + 1)
                }
            }
        }
        var open: [BotOpenPart] = []
        for (index, part) in parts.enumerated() where !closed.contains(index + 1) {
            open.append(BotOpenPart(number: index + 1, text: part))
        }
        return open
    }

    // MARK: Helpers

    private static func inlineSteps(_ instruction: String) -> [String] {
        let text = collapseWhitespace(instruction)
        let nsText = text as NSString
        guard let regex = try? NSRegularExpression(pattern: inlineStepPattern, options: []) else {
            return []
        }
        let matches = regex.matches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: nsText.length)
        )
        var steps: [(at: Int, from: Int)] = []
        for match in matches {
            let numberText = rangeSubstring(nsText, match.range(at: 1))
            guard let number = Int(numberText), number == steps.count + 1 else { continue }
            let at = match.range.location
            let from = match.range.location + match.range.length
            steps.append((at: at, from: from))
        }
        guard steps.count >= 2 && steps.count <= mostParts else { return [] }
        var result: [String] = []
        for (index, step) in steps.enumerated() {
            let nextAt = index + 1 < steps.count ? steps[index + 1].at : nsText.length
            guard step.from <= nextAt, nextAt <= nsText.length else { continue }
            let slice = nsText.substring(with: NSRange(location: step.from, length: nextAt - step.from))
            result.append(shorten(slice.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return result
    }

    private static func rangeSubstring(_ text: NSString, _ range: NSRange) -> String {
        guard range.location != NSNotFound, range.location + range.length <= text.length else {
            return ""
        }
        return text.substring(with: range)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func normalize(_ text: String) -> String {
        collapseWhitespace(text.lowercased())
    }

    private static func shorten(_ text: String) -> String {
        let characters = Array(text)
        if characters.count <= partShown { return text }
        return String(characters.prefix(partShown)) + "…"
    }

    private static func stripLeadingNonAlphanumerics(_ text: String) -> String {
        let dropped = text.drop(while: { character in
            !(character.isLetter || character.isNumber)
        })
        return String(dropped)
    }
}
