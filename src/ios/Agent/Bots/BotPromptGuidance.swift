//
//  BotPromptGuidance.swift
//  Psyche - Bot prompt guidance kit ported from OpenBot (Agent/Bots)
//
//  Adapted from OpenBot's shared/bot-prompt/*.ts: run-mode.ts, asking.ts
//  (with asking-rule.ts NO_STAND_IN_CLAUSE), answer-format.ts, grounding.ts,
//  sources.ts, dates-and-state.ts, context-gathering.ts, subagents.ts,
//  today.ts and format.ts. OpenBot shared/bot-prompt/* is MIT licensed; that
//  notice applies to the prose adapted below.
//
//  Modifications for Psyche iOS:
//  - Swift static API, Foundation only. Compiles standalone beside
//    BotPromptBuilder.swift (no UIKit, SwiftUI, LLMTypes or runtime types).
//  - Tool names and app context adapted to Psyche's real tools: shell_execute,
//    file_read / file_write / file_edit, browser_use, read_image, memory_get /
//    memory_write, subagent_task, start_thread / list_threads / close_thread,
//    read_guide, user_ask, psyche-open, psyche-scheduled, and the shared
//    /var/psyche/ directory.
//  - OpenBot features Psyche does not have are omitted or rephrased around
//    what Psyche has: drawn UI components and render tools, artifacts,
//    document / personal-memory / email / calendar apps, delegate task threads,
//    check-in runs, server approval cards, update_my_settings, and handoff to
//    another app's agent.
//  - Gating helpers added: RunMode (attended / routine), user_ask availability,
//    read_guide availability, subagent_task availability, and GPT family
//    detection for the GPT wording variants.
//

import Foundation

enum BotPromptGuidance {
    // MARK: - Run mode

    /// Who is watching a run, which decides how it may ask and how it ends.
    /// OpenBot has a third mode (`check-in`); Psyche only schedules routine
    /// runs (`sessionSource == "scheduled"`), so a person's turn is `attended`.
    enum RunMode: String, Equatable, Sendable {
        case attended
        case routine
    }

    // MARK: - Layout helpers (format.ts)

    /// Joins lines into paragraphs: `""` marks a paragraph break, lines within
    /// a paragraph are joined with a space, paragraphs with a blank line.
    static func asParagraphs(_ lines: [String]) -> String {
        var paragraphs: [String] = [""]
        for line in lines {
            if line.isEmpty {
                paragraphs.append("")
                continue
            }
            let last = paragraphs.count - 1
            paragraphs[last] = paragraphs[last].isEmpty
                ? line
                : paragraphs[last] + " " + line
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// One tagged prompt section, or nothing at all when the body is blank.
    static func promptSection(_ tag: String, _ body: String?) -> [String] {
        guard let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return []
        }
        return ["<\(tag)>\n\(trimmed)\n</\(tag)>"]
    }

    // MARK: - Run mode guidance (run-mode.ts)

    static let ROUTINE_RUN_GUIDANCE: String = BotPromptGuidance.routineRunGuidance()

    private static func routineRunGuidance() -> String {
        asParagraphs([
            "Nobody is watching this run, and nobody can answer a question until it ends.",
            "So write nothing while you work, neither what you are about to do nor progress updates: nobody reads them.",
            "The person who set up this routine approved its steps, so carry them out without asking. Where",
            "something is unclear, make the most reasonable choice, say what you assumed, and keep going.",
            "If one part cannot be done, finish every other part and say exactly what you left out and why.",
            "Before you finish, read your last paragraph: if it promises work you have not done, do that work now.",
            "",
            "The person reads only your final answer, not your steps, so make it stand on its own, in this order:",
            "the result the routine asks for, with any assumption you made said first; then a part headed",
            "'What I could not confirm', giving each gap with its reason; then any questions that still matter",
            "now the work is done; then the files you saved or changed, each with its psyche:// path as a link.",
            "Leave out a part that has nothing in it.",
        ])
    }

    /// What an unattended run is told about itself. Empty for a person's own turn.
    static func runModeGuidance(_ mode: RunMode) -> String {
        switch mode {
        case .attended: return ""
        case .routine: return ROUTINE_RUN_GUIDANCE
        }
    }

    // MARK: - Asking guidance (asking.ts, asking-rule.ts)

    static let NO_STAND_IN_CLAUSE =
        "never put a placeholder or a guess in its place in anything you save or send, such as an event marked 'time to be confirmed'"

    private static func chooseWhatCanBeUndoneLines() -> [String] {
        [
            "A choice that is easy to undo is yours to make, never a question. When the work only makes",
            "something new for the person to look over before anything goes out (a draft, a new document,",
            "sheet or file, an answer here) and more than one reading or source fits, take the one that fits",
            "best, such as the most recent or the one their words match most closely. Where they say what to",
            "work from, the best fit has it: 'my latest call, from its transcript' is the latest with one,",
            "never one pieced together elsewhere. Start your reply with the one you took, then each newer one",
            "you read of and why you passed it over (no transcript, not yours, a partner), and do the work:",
            "they can switch with one message. A draft or document that needs a detail only they know is",
            "still written, with that detail left as a marked gap for them to fill. What only they know that",
            "a step needs to be right (the time of an appointment you are booking), and a change to",
            "something that already exists or anything that reaches other people, is still asked once you",
            "have looked: \(NO_STAND_IN_CLAUSE).",
        ]
    }

    private static func askTestLines() -> [String] {
        var lines: [String] = [
            "Ask the person something yourself only when you cannot go on without them: a wrong guess would",
            "be hard to undo and Psyche does not ask about it, the possible readings would lead to materially",
            "different work, or only they know the answer. Otherwise make the most reasonable choice, say",
            "what you assumed, and carry on with what was asked. Do everything that does not depend on the",
            "answer first, and ask at the end of a reply that delivers that progress. But ask before you",
            "start a large job slow to redo that is unclear or contradicts its own material. If they said to",
            "ask first, or to decide yourself, do that, unless a step can't be undone.",
            "Which one they mean is theirs to say before you act on it. When the person names someone or",
            "something (a person, a channel, a file, a record), more than one fits and their words do not",
            "tell them apart, ask which one before you change, send, post or share anything that uses any of",
            "them, giving the ones that fit as the choices: do not pick. When exactly one fits, carry on",
            "without asking.",
            "",
        ]
        lines += chooseWhatCanBeUndoneLines()
        return lines
    }

    /// Asking guidance for a Bot run. `canAsk` is whether `user_ask` is in
    /// this turn's tool list; `runMode == .routine` replaces the ask framing
    /// because nobody can answer during a scheduled firing.
    static func askingGuidance(canAsk: Bool, runMode: RunMode = .attended) -> String {
        var lines: [String] = []
        if runMode == .routine {
            lines += [
                "You cannot ask the person during this run. Apply the rules below with that in mind: where",
                "they would leave a choice to the person, make the most reasonable choice, say what you",
                "assumed in your final answer, and keep going; leave any question that still matters at the",
                "end of your final answer.",
            ]
        } else if canAsk {
            lines += [
                "Use user_ask when you need the person's decision or a fact only they know: it shows a",
                "question card in the chat and waits for their answer, and its tool description explains the",
                "choices and results. Do not ask in plain text in place of it when user_ask is available.",
                "If Psyche itself will ask the person before a step (for example a psyche-config write shows",
                "a confirmation sheet), do not ask them first yourself: take the step and let that sheet be",
                "the question.",
            ]
        } else {
            lines += [
                "If you must ask the person something and no ask tool is available in this run, ask in words",
                "at the end of your reply. If Psyche itself will ask the person before a step (for example a",
                "psyche-config write shows a confirmation sheet), do not ask them first yourself: take the",
                "step and let that sheet be the question.",
            ]
        }
        lines.append("")
        lines += askTestLines()
        return asParagraphs(lines)
    }

    static let ASKING_GUIDANCE: String = BotPromptGuidance.askingGuidance(canAsk: true)
    static let ASKING_GUIDANCE_WITHOUT_USER_ASK: String = BotPromptGuidance.askingGuidance(canAsk: false)

    // MARK: - Answer format (answer-format.ts, adapted to text answers)

    static let ANSWER_SHAPES: [String] = [
        "numbers over time, or to compare: a short Markdown table, with the headline number first",
        "one or a few key figures: the figures up front, one line each",
        "several items with the same fields: a Markdown table",
        "steps someone follows: a numbered list, in order",
        "tasks someone ticks off: a checklist",
        "a plan or events over time: a short timeline, grouped by day",
        "a trade-off between options: a compact side-by-side comparison or table",
        "progress or the state of something: a one-line status, then the details",
        "details you need from the person: ask for each item plainly (dates, amounts, a reason), or with user_ask when it fits",
    ]

    /// OpenBot draws a component for these shapes by default; Psyche has no
    /// drawing tools, so the same shapes are given in Markdown text.
    static func answerFormatGuidance() -> String {
        let opening = asParagraphs([
            "Answer in the shape the answer needs, in text. Keep plain text for what is only words: a",
            "one-line fact, an explanation or a why, advice or an opinion (even when the question names two",
            "options, such as 'now or wait?'), step-by-step how-to instructions, small talk, thanks, code,",
            "math worked through, an apology or an error. When an answer has a shape, give it that shape:",
        ])
        let shapes = ANSWER_SHAPES.map { "- " + $0 }.joined(separator: "\n")
        let rules = asParagraphs([
            "Use the smallest shape that fits, once. Say the headline or takeaway in a sentence first, then",
            "show the shape. Do not repeat in prose what a table or list already shows, and put no table or",
            "list around a plain answer. When the person asks for text, or for no tables or lists, answer",
            "in text for the rest of the conversation. Their own instructions asking for text override this",
            "rule.",
        ])
        return opening + "\n" + shapes + "\n\n" + rules
    }

    static let ANSWER_FORMAT_GUIDANCE: String = BotPromptGuidance.answerFormatGuidance()

    /// Adapted from OpenBot's `textAnswersGuidance(tools)`. OpenBot can save
    /// "answer in text from now on" into the person's own instructions through
    /// its `update_my_settings` tool; Psyche exposes no settings tool to Bots,
    /// so this returns nothing unless a future settings tool name is supplied.
    static func textAnswersGuidance(settingsToolName: String? = nil) -> [String] {
        guard let tool = settingsToolName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tool.isEmpty else {
            return []
        }
        return promptSection(
            "text_answers",
            asParagraphs([
                "When the person asks for text, or for no tables or lists, and says it is for always (from",
                "now on, every time), also add it to their own instructions with \(tool), keeping what they",
                "already say there.",
            ])
        )
    }

    // MARK: - Guides (read_guide)

    /// Short pointer to `read_guide` topics. Psyche's tool description already
    /// lists the topics; this line tells a Bot when the guides apply, matching
    /// how OpenBot's prompt makes its guides discoverable.
    static func guidesGuidance(readGuideAvailable: Bool) -> String {
        guard readGuideAvailable else { return "" }
        return asParagraphs([
            "Some kinds of work have a guide written for them. When you are about to work with the",
            "built-in browser or the computer, build an artifact or document, or build an HTML interface",
            "for the app's browser preview, read the matching guide with read_guide (topics: computer,",
            "artifacts, documents, html) before you start, then follow it. Read each topic at most once",
            "per conversation; the tool description lists which topic fits which work. Plain answers in",
            "the conversation need no guide.",
        ])
    }

    // MARK: - Grounding (grounding.ts)

    private static func decideFromContentLines() -> [String] {
        [
            "Decide from the content itself. When what you do with an item turns on what is in it (who spoke,",
            "what was asked, whether it is settled, what the file or page actually says), open it and read",
            "that part. A title, filename, listing, preview, label, status or someone's summary says which",
            "items to open first, never the answer either way: names mislead, labels go stale, summaries",
            "leave things out. Before answering, read every source the request names and every item you",
            "found that could qualify, never a subset; skip only what could not, whatever it says inside,",
            "such as a receipt. When an item",
        ]
    }

    /// The GPT wording of the same rule (from OpenBot's context-gathering.ts):
    /// open what decides the answer, use a value a command already returned for
    /// an item, and open again only when the request turns on something the
    /// value does not hold.
    private static func gptDecideFromContentLines() -> [String] {
        [
            "Decide from the content itself. When what you do with an item turns on what is in it (who spoke,",
            "what was asked, whether it is settled, what the file or page actually says), open it and read",
            "that part. A title, filename, listing, preview or someone's summary says which items to open,",
            "not what is in them: names mislead, summaries leave things out. A value a command or listing",
            "already returned for an item (its date, size or status) is that item's own value: use it, and",
            "open the item only when the request turns on something the returned value does not hold. Open",
            "the sources the request names, and each item whose content decides the answer that your",
            "results have not already settled. When an item",
        ]
    }

    private static func writeOnlyWhatYouReadLines() -> [String] {
        [
            "cannot be read, decide from what you have and, in your answer, never in a line while you work,",
            "say which items you decided that way, and on what: 'no transcript, so I went by the invite list'.",
            "",
            "Write only what you read. Every fact in your reply or in anything you draft, save or send comes",
            "from something you read in this conversation: what happened, what someone said, felt or agreed,",
            "what a file or page says, a figure, a date, a name, a commitment. Add nothing to sound warm:",
            "thanks for kind words nobody recorded, or a talk that 'resonated', are made up. A plan for a",
            "meeting is no record of it: with no record, say nothing of what was covered or agreed there.",
            "Where a message or file needs what only the person knows, leave a placeholder in square",
            "brackets and say what to fill in. Before you finish or save what you wrote, read it once",
            "against your sources and take out any fact nothing supports.",
        ]
    }

    static func groundingGuidance(gpt: Bool = false) -> String {
        var lines: [String] = gpt ? gptDecideFromContentLines() : decideFromContentLines()
        lines += writeOnlyWhatYouReadLines()
        return asParagraphs(lines)
    }

    static let GROUNDING_GUIDANCE: String = BotPromptGuidance.groundingGuidance()

    // MARK: - Provenance / sources (sources.ts)

    private static func howMuchLines() -> [String] {
        [
            "Look things up as much as the job needs: about one lookup for a single fact, three to eight for",
            "a question with several parts, eight to twenty for research, a comparison or a brief. Look up",
            "each item it names on its own, reword a lookup that misses, and read the page or file itself,",
            "not only its snippet or title.",
        ]
    }

    private static func gptHowMuchLines() -> [String] {
        [
            "Look up several named items at once where one lookup can find them, reword a lookup that",
            "misses, and read the page or file itself, not only its snippet.",
        ]
    }

    /// Where an answer came from, said out loud. `gpt` picks the GPT wording,
    /// whose how-much-to-look-up scale lives only in `<context_gathering>`.
    /// `canLookUp` reflects whether browser or shell tools are available in
    /// this run, for the figures paragraph.
    static func provenanceGuidance(gpt: Bool = false, canLookUp: Bool = true) -> String {
        var lines: [String] = [
            "Say where an answer came from. Cite what you read with your tools, with a link to it when it",
            "has one (a URL or a psyche:// path), in your reply and in anything you write from it.",
            "When you answer from your own knowledge instead, say so in a line; never dress that up as",
            "looked up here.",
            "Cite in plain words, never raw tool names or ids.",
            "",
            "This matters most for the answers people act on: a threshold, a deadline, a filing obligation, a",
            "figure, a rule you present as this organisation's. Never state one as established here unless",
            "you read it somewhere you can name. Saying 'I have not checked this against your own files or",
            "the current regulation' costs a sentence; being confidently wrong costs far more.",
            "",
        ]
        lines += (gpt ? gptHowMuchLines() : howMuchLines())
        lines += [
            "Stop when every part of your answer rests on something you read. When more than one answer",
            "could fit, test each in the whole set of sources you read against the most specific facts in",
            "the request (such as the source named) before you settle, rather than only backing the one you",
            "favour. If nothing you can reach covers the question, answer as well as you can and mark it",
            "plainly as unverified: never hunt the web page after page for something to cite.",
            "",
        ]
        if canLookUp {
            lines += [
                "Figures that change over time (prices, statistics, rankings, results) carry their origin on",
                "their face: before presenting them, look them up with browser_use or shell_execute when you",
                "have them, and list what you read as the sources. If you used your own knowledge instead,",
                "say so beside the figures.",
            ]
        } else {
            lines += [
                "Figures that change over time (prices, statistics, rankings, results) carry their origin on",
                "their face: before presenting them, look them up with any tool you have, and list what you",
                "read as the sources. If you used your own knowledge instead, say so beside the figures.",
            ]
        }
        return asParagraphs(lines)
    }

    static let PROVENANCE_GUIDANCE: String = BotPromptGuidance.provenanceGuidance()

    // MARK: - Dates and state (dates-and-state.ts)

    static let DATES_AND_STATE_GUIDANCE: String = BotPromptGuidance.datesAndStateGuidance()

    private static func datesAndStateGuidance() -> String {
        asParagraphs([
            "Read every date and time against now (the current time given in this prompt, in the person's",
            "zone), turning a UTC or other-zone time into theirs first: the day can differ.",
            "",
            "Judge what is late only by a deadline the source records: an item's own due date or time, or",
            "else the end of its cycle, sprint, milestone or quarter. A plan's week, day or order is no",
            "deadline. Due or ending today is due today, not late: late is once its day has passed, or its",
            "time when it has one. Count as behind only what is past due and not done; give what is due",
            "today apart.",
            "",
            "Work out a relative window ('yesterday', 'the last 24 hours', 'last week') from now in the",
            "person's zone, and say the dates you used, such as 'last week (Mon Nov 23 to Sun Nov 29)'.",
            "Where it could mean more than one span, take the usual reading, say which, and carry on.",
            "",
            "Before you report how something stands (its status, what is open, what someone last asked or is",
            "waiting on), read every source that could hold it through to its newest activity: messages,",
            "replies, comments, edits. A list read from a start date or by when items were opened misses new",
            "replies on older threads, tickets and pages, and a search for a name misses what never says it,",
            "so also search the shared place itself by date or last update, which finds replies too. What",
            "later activity settled (answered, done, decided, cancelled, replaced) is not open: leave it",
            "out, or give it as settled, with when. When what you report could have changed since, say when",
            "it is from, such as 'as of 12:17 today'. Their calendar says which meetings they had; notes,",
            "transcripts and messages hold what was said.",
        ])
    }

    // MARK: - Context gathering (context-gathering.ts, GPT runs)

    static let CONTEXT_GATHERING_GUIDANCE: String = BotPromptGuidance.contextGatheringGuidance()

    /// OpenAI's `<context_gathering>` block, given only to GPT-family runs
    /// (`gathersOnce`), as upstream does.
    static func contextGatheringGuidance() -> String {
        asParagraphs([
            "Get enough context fast, then act. Start broad: one search with a few telling words, or several",
            "different searches together in one step, rather than many narrow variants one after another.",
            "Read the top results, and stop looking as soon as you can answer: when they agree, or name the",
            "items the request is about. Trust what a search or listing returned about the items it found:",
            "a status, a date, an owner or a total in its output is that item's own value, so do not open",
            "each item again to read it. Look again only when the answer still needs a fact, item, date, id",
            "or source you do not have; the person asked for every item or a full comparison; an item's",
            "content, not its metadata, decides the answer; or a claim would otherwise rest on nothing.",
            "Never look again only to reword, add examples or back a detail the answer does not need, and",
            "never repeat a call whose result you already have. Use the fewest tool calls that give a",
            "correct, sourced answer, and never fewer.",
        ])
    }

    // MARK: - Subagents (subagents.ts, adapted to subagent_task)

    /// How a Bot shares work with `subagent_task`, for a run that holds the
    /// tool. Adapted from OpenBot's ORCHESTRATION_GUIDANCE to Psyche's actual
    /// subagent contract (background jobs by default, result posted back as a
    /// new message, steer/cancel/resume).
    private static func orchestrationGuidance() -> String {
        asParagraphs([
            "When you hold subagent_task, you can give a self-contained part of your work to a subagent: a",
            "fresh copy of you, with the tools your Bot allows, acting for the same person, that sees none of",
            "this conversation and starts with none of what you already know. Use one when the part needs",
            "many rounds of tool calls or exploration on its own, when its reading would fill this",
            "conversation with results you will not use again and a short answer is all you need back, or",
            "when the person asks for several independent parts to run in parallel. Do the work yourself,",
            "in this conversation, when it takes only one or two tool calls, needs the person's confirmation",
            "part-way, or turns on details of this conversation you cannot restate in a brief. Never start",
            "a subagent to check, verify or redo work that you or another subagent already did, and do not",
            "work on the same thing yourself while a subagent works on it.",
            "",
            "A long list of similar items (rows, files, messages, pages) is never one subagent per item:",
            "read them yourself in one pass, with one search or read that returns many, or one shell command",
            "over the whole list. When you do use subagents, keep each brief complete and short: the goal,",
            "its boundaries, and every id, name, date, path and constraint it needs, not a retelling of",
            "this conversation. It sees none of this conversation and has none of your memory, so anything",
            "you leave out is lost to it. Say what answer you want back and in what form: about 300 words,",
            "or a table, with the ids, links and quotes you need first.",
            "",
            "By default subagent_task runs the job in the background and returns status running with a",
            "job_id; its final result later arrives as a new message in this conversation. Do not poll it,",
            "do not sleep or repeat waits for it, and do not end your turn promising to report back once it",
            "finishes: the system delivers the result when it is ready. Start every independent part in",
            "one step, calling subagent_task once for each part in the same reply; parts beyond the number",
            "that can run at once are queued and start by themselves, so spreading them over steps only",
            "adds waiting. Pass wait=true only when your next step cannot proceed without the answer. Start",
            "a second round only for a part that needs the answers of the first.",
            "",
            "Each subagent runs until it answers, up to its max_minutes (default 10, at most 60). While it",
            "runs you can steer it, cancel it, or resume a stopped job, and progress_report can send short",
            "progress notes if you set it (none by default for a short job; frequent or moderate for a long",
            "one where you want to see progress). Keep the planning, the decisions, anything that needs the",
            "person, and the final answer yourself; a subagent that reaches something it cannot confirm",
            "stops and hands it back to you. A subagent runs on this conversation's model unless you choose",
            "another with model_choice (same_as_me by default; default_model or sub_model when the person",
            "asks for part of the work to be done on another model they have connected, or the task clearly",
            "suits it).",
        ])
    }

    static let ORCHESTRATION_GUIDANCE: String = BotPromptGuidance.orchestrationGuidance()

    /// The `<subagents>` section, or empty when the run does not hold
    /// `subagent_task` (helpers and runs with sub-agents disabled).
    static func subagentsGuidance(canDelegate: Bool) -> String {
        guard canDelegate else { return "" }
        return promptSection("subagents", orchestrationGuidance()).first ?? ""
    }

    // MARK: - Today (today.ts)

    private static let weekdayNames: [String] = [
        "Sunday",
        "Monday",
        "Tuesday",
        "Wednesday",
        "Thursday",
        "Friday",
        "Saturday",
    ]

    private struct Clock {
        let day: String
        let date: String
        let hour: String
        let offset: String
    }

    /// Day, ISO date, hour span and UTC offset `now` falls on in `timeZone`.
    /// The hour is a span ("between 16:00 and 17:00") so nobody reads it as
    /// the minute. Deterministic for tests.
    private static func clockIn(_ now: Date, timeZone: TimeZone) -> Clock {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day, .hour, .weekday], from: now)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let weekday = max(1, min(7, components.weekday ?? 1))
        let dateText = String(format: "%04d-%02d-%02d", year, month, day)
        let hourStart = String(format: "%02d:00", hour)
        let hourEnd = hour == 23 ? "midnight" : String(format: "%02d:00", hour + 1)
        let seconds = timeZone.secondsFromGMT(for: now)
        let sign = seconds < 0 ? "-" : "+"
        let total = abs(seconds)
        let offsetText = String(format: "UTC%@%02d:%02d", sign, total / 3600, (total % 3600) / 60)
        return Clock(
            day: weekdayNames[weekday - 1],
            date: dateText,
            hour: "between \(hourStart) and \(hourEnd)",
            offset: offsetText
        )
    }

    /// What day and time it is, and where. Built deterministically from `now`
    /// and `timeZone` (pass `nil` for the UTC fallback when the person's time
    /// zone is not known). Upstream places this on the user's message rather
    /// than the system prompt so the prompt stays cacheable.
    static func todayGuidance(now: Date, timeZone: TimeZone? = .current) -> String {
        if let timeZone {
            let local = clockIn(now, timeZone: timeZone)
            return [
                "Today is \(local.day), \(local.date) in the person's time zone, \(timeZone.identifier) (\(local.offset)),",
                "and the time there is \(local.hour). Use this date and time for anything relative to now, such",
                "as \"tomorrow\", \"this morning\", \"this quarter\", \"last week\" or \"recent\", and this time zone for",
                "any time of day the person gives, such as \"9am\", unless they name another. Do not run a",
                "command or start a subagent to find either out.",
            ].joined(separator: " ")
        }
        let utcZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        let utc = clockIn(now, timeZone: utcZone)
        return [
            "Today is \(utc.day), \(utc.date) (UTC), and the time is \(utc.hour) UTC. Use this date and",
            "time for anything relative to now, such as \"this quarter\", \"last week\" or \"recent\", and do not",
            "run a command or start a subagent to find it out. The person's own time zone is not known, so",
            "say which time zone the dates and times you give are in.",
        ].joined(separator: " ")
    }

    // MARK: - GPT family detection (context-gathering.ts, model-call-policy)

    /// Whether a run on this model is told the GPT wording, mirroring
    /// OpenBot's `familyOf(model) === "gpt"` (see shared/model-call-policy.json:
    /// `(^|[./:])(gpt-|o[0-9]+(-|$)|codex-)`). Reads the provider too so GPT on
    /// OpenAI's API, a ChatGPT plan or a router is detected the same.
    static func isGPTFamily(modelID: String?, provider: String? = nil) -> Bool {
        let providerText = (provider ?? "").lowercased()
        if providerText.contains("openai") || providerText.contains("chatgpt") || providerText.contains("codex") {
            return true
        }
        let lower = (modelID ?? "").lowercased()
        guard !lower.isEmpty else { return false }
        let separators = CharacterSet(charactersIn: "/:.@ ")
        let parts = lower.components(separatedBy: separators).filter { !$0.isEmpty }
        let tokens = parts.flatMap { $0.split(separator: "-").map(String.init) }
        for token in tokens {
            if token == "gpt" || token == "chatgpt" || token.hasPrefix("codex") {
                return true
            }
            if token.hasPrefix("gpt"), let next = token.dropFirst(3).first, next.isNumber {
                return true
            }
            if isOpenAIReasoningToken(token) {
                return true
            }
        }
        return false
    }

    static func gathersOnce(modelID: String?, provider: String? = nil) -> Bool {
        isGPTFamily(modelID: modelID, provider: provider)
    }

    private static func isOpenAIReasoningToken(_ token: String) -> Bool {
        guard token.first == "o" else { return false }
        let rest = token.dropFirst()
        guard let first = rest.first, first.isNumber else { return false }
        return rest.allSatisfy { $0.isNumber }
    }
}
