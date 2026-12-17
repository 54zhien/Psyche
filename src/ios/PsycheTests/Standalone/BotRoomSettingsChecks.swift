//
//  BotRoomSettingsChecks.swift
//  PsycheTests - standalone advanced Room/group-chat settings & planning checks
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotPeerRoster.swift \
//      src/ios/Agent/Bots/BotRoomEngine.swift \
//      src/ios/Agent/Bots/BotRoomContext.swift \
//      src/ios/Agent/Bots/BotRoomModels.swift \
//      src/ios/Agent/Bots/BotRoomPlanStore.swift \
//      src/ios/PsycheTests/Standalone/BotRoomSettingsChecks.swift \
//      -o "$RUNNER_TEMP/psyche-bot-room-settings-checks"
//
//  Foundation only on purpose: the room model/context/planning sources must
//  stay typecheckable without UIKit, SwiftUI, SQLite3, XCTest, or runtime types.
//

import Foundation

@main
enum BotRoomSettingsChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func expectThrows(_ message: String, _ body: () throws -> Void) {
        do {
            try body()
            expect(false, message)
        } catch {
            // Expected.
        }
    }

    static func main() {
        checkLegacyRoomDecodeDefaults()
        checkAdvancedRoomCodableRoundTrip()
        checkSettingsPayloadMigrationAndPolicies()
        checkContextSettingsAndCompaction()
        checkContextTrackerPlanHandoff()
        checkTurnBudgetAndTimeoutCalculations()
        checkPlanStoreAndPrompt()
        checkActivityLogAndRoomActivity()
        checkSteerPointedThreadCloseAndPrompt()

        if failures > 0 {
            print("\(failures) BotRoomSettings check(s) failed.")
            exit(1)
        }
        print("BotRoomSettings checks passed.")
    }

    // MARK: - 1. Legacy data decodes with defaults

    private static func checkLegacyRoomDecodeDefaults() {
        let legacyJSON = """
        {
          "id": "legacy-room",
          "name": "Legacy",
          "topic": "Old data",
          "icon": "",
          "memberBotIds": ["a", "b"],
          "turnsPerMember": 1,
          "createdAt": 1700000000,
          "updatedAt": 1700000010
        }
        """
        guard let room = try? JSONDecoder().decode(BotRoom.self, from: Data(legacyJSON.utf8)) else {
            expect(false, "legacy room JSON without advanced fields must decode")
            return
        }
        expect(room.id == "legacy-room", "legacy id preserved")
        expect(room.name == "Legacy", "legacy name preserved")
        expect(room.memberBotIds == ["a", "b"], "legacy members preserved")
        expect(room.contextSettings.autoCompact, "legacy autoCompact defaults true")
        expect(room.contextSettings.roomCompactAt == 0.9, "legacy roomCompactAt defaults to 0.9")
        expect(!room.contextSettings.roomSessions, "legacy roomSessions defaults false")
        expect(room.goal.isEmpty && room.planSummary.isEmpty && room.planRevision.isEmpty, "legacy plan fields default empty")
        expect(room.activities.isEmpty, "legacy activities default empty")
        expect(room.steerAddressee == nil && room.turnLevel == nil, "legacy optional steering defaults nil")
        expect(room.turnBudget == nil && room.turnTimeoutMinutes == nil, "legacy budget/timeout default nil")
        expect(!room.threadClosed && room.threadClose == nil, "legacy thread close defaults open")
        expect(room.workingDirectory == nil && room.folder == nil, "legacy folders default nil")
        expect(room.feedSince == nil && room.pointed == nil, "legacy feedSince/pointed default nil")

        let emptyPayload = Data("{}".utf8)
        guard let payload = try? JSONDecoder().decode(BotRoomSettingsPayload.self, from: emptyPayload) else {
            expect(false, "empty settings payload must decode")
            return
        }
        expect(payload.contextSettings.roomCompactAt == 0.9, "empty settings payload gets default compactAt")
        expect(payload.goal.isEmpty && payload.activities.isEmpty && !payload.threadClosed, "empty settings payload gets defaults")
    }

    // MARK: - 2. Advanced room Codable round-trip

    private static func checkAdvancedRoomCodableRoundTrip() {
        var room = BotRoom(
            id: "room-advanced",
            name: "Advanced",
            memberBotIds: ["a", "b"],
            contextSettings: BotRoomContextPreferences(
                autoCompact: false,
                roomCompactAt: 0.75,
                roomSessions: true
            ),
            goal: "Ship planning parity",
            planSummary: "Halfway",
            planRevision: "rev-1",
            steerAddressee: "a",
            turnLevel: "deep",
            turnBudget: 5,
            turnTimeoutMinutes: 12,
            workingDirectory: "/tmp/room",
            folder: "/tmp/folder",
            feedSince: 1_760_000_000.5
        )
        room.threadClosed = true
        room.threadClosedAt = 1_760_000_100
        room.threadClosedByBotId = "a"
        room.threadClosedByName = "Ada"
        room.pointed = BotRoomPointed(
            refs: [BotRoomPointedRef(id: "spec", kind: "file", title: "Spec")],
            blocks: ["a": "read this", "b": "and this"]
        )
        room.recordActivity(BotRoomActivityEntry(
            botId: "a",
            threadId: "t1",
            activity: .working,
            at: 1_760_000_050,
            note: "working"
        ))

        guard let data = try? JSONEncoder().encode(room),
              let decoded = try? JSONDecoder().decode(BotRoom.self, from: data) else {
            expect(false, "advanced room Codable round-trip must succeed")
            return
        }
        expect(decoded == room, "advanced room round-trips all fields")
        expect(decoded.contextSettings.roomCompactAt == 0.75, "contextSettings round-trip")
        expect(decoded.contextSettings.roomSessions, "roomSessions round-trip")
        expect(decoded.pointed?.block(for: "a") == "read this", "pointed blocks round-trip")
        expect(decoded.threadClose?.byBotId == "a", "thread close round-trip")
        expect(decoded.latestActivity(botId: "a")?.activity == .working, "activity round-trip")

        // Sanitization on decode/init.
        let messy = BotRoom(
            name: "Messy",
            contextSettings: BotRoomContextPreferences(roomCompactAt: -3),
            steerAddressee: "   ",
            turnLevel: "  ",
            turnBudget: 0,
            turnTimeoutMinutes: 9999,
            threadClosedAt: -1,
            feedSince: 0
        )
        expect(messy.contextSettings.roomCompactAt == 0.9, "invalid compactAt sanitizes to 0.9")
        expect(messy.steerAddressee == nil && messy.turnLevel == nil, "blank optional strings normalize nil")
        expect(messy.turnBudget == nil, "out-of-range turn budget sanitizes nil")
        expect(messy.turnTimeoutMinutes == nil, "out-of-range timeout sanitizes nil")
        expect(messy.threadClosedAt == nil && messy.feedSince == nil, "non-positive timestamps sanitize nil")

        var capped = BotRoom(name: "Capped")
        for index in 0..<(BotRoom.maxActivityEntries + 5) {
            capped.recordActivity(BotRoomActivityEntry(
                botId: "b",
                activity: .working,
                at: Double(index + 1)
            ))
        }
        expect(capped.activities.count == BotRoom.maxActivityEntries, "activity log caps at maxActivityEntries")
        expect(capped.activities.first?.at == 6, "activity log keeps newest entries")
    }

    // MARK: - 3. Settings payload + feed/folder/cwd policies

    private static func checkSettingsPayloadMigrationAndPolicies() {
        let source = BotRoom(
            id: "room-settings",
            name: "Settings",
            contextSettings: BotRoomContextPreferences(
                autoCompact: true,
                roomCompactAt: 0.8,
                roomSessions: true
            ),
            goal: "Goal text",
            planSummary: "Summary text",
            planRevision: "rev",
            steerAddressee: "b",
            turnLevel: "fast",
            turnBudget: 3,
            turnTimeoutMinutes: 7,
            threadClosed: true,
            threadClosedAt: 1_760_000_010,
            threadClosedByBotId: "b",
            threadClosedByName: "Bob",
            workingDirectory: "/tmp/work",
            folder: "/tmp/folder",
            feedSince: 1_760_000_005,
            pointed: BotRoomPointed(refs: [BotRoomPointedRef(id: "x")], blocks: ["b": "block"])
        )
        let payload = BotRoomSettingsPayload(room: source)
        var target = BotRoom(id: "room-settings", name: "Settings")
        payload.applying(to: &target)
        expect(target.contextSettings == source.contextSettings, "payload applies contextSettings")
        expect(target.goal == "Goal text" && target.planSummary == "Summary text", "payload applies plan fields")
        expect(target.steerAddressee == "b" && target.turnLevel == "fast" && target.turnBudget == 3, "payload applies turn settings")
        expect(target.turnTimeoutMinutes == 7, "payload applies timeout")
        expect(target.threadClosed && target.threadClosedByBotId == "b", "payload applies thread close")
        expect(target.workingDirectory == "/tmp/work" && target.folder == "/tmp/folder", "payload applies folders")
        expect(target.feedSince == 1_760_000_005 && target.pointed?.block(for: "b") == "block", "payload applies feed/pointed")

        if let data = try? JSONEncoder().encode(payload),
           let decoded = try? JSONDecoder().decode(BotRoomSettingsPayload.self, from: data) {
            expect(decoded == payload, "settings payload round-trip")
        } else {
            expect(false, "settings payload must round-trip")
        }

        let now = 1_760_000_200.0
        expect(BotRoomFeedSincePolicy.resolvedSince(existing: nil, now: now) == now, "feedSince initializes to now")
        expect(BotRoomFeedSincePolicy.resolvedSince(existing: 100, now: now) == 100, "feedSince preserves existing")
        if let encoded = BotRoomFeedSincePolicy.encodeSince(1234.5),
           let decoded = BotRoomFeedSincePolicy.decodeSince(from: encoded) {
            expect(decoded == 1234.5, "feedSince file round-trip")
        } else {
            expect(false, "feedSince encode/decode must succeed")
        }
        expect(BotRoomFeedSincePolicy.decodeSince(from: Data("bad".utf8)) == nil, "feedSince rejects malformed data")

        expect(BotRoomCwdPolicy.groupTurnCwd(memberDefault: nil, pinRoomCwd: "/room") == nil, "off-host member never takes room cwd")
        expect(BotRoomCwdPolicy.groupTurnCwd(memberDefault: "/member", pinRoomCwd: nil) == "/member", "member default cwd used without pin")
        expect(BotRoomCwdPolicy.groupTurnCwd(memberDefault: "/member", pinRoomCwd: "/room") == "/room", "room cwd pins member cwd")
        expect(BotRoom(name: "R", workingDirectory: "/room").groupTurnCwd(memberDefault: "/member") == "/room", "room helper prefers workingDirectory")
        expect(BotRoom(name: "R", folder: "/folder").groupTurnCwd(memberDefault: "/member") == "/folder", "room helper falls back to folder")

        expect(BotRoomFolderPolicy.missingFolderMessage(for: nil, fileExists: { _ in false }) == nil, "nil folder is not missing")
        expect(BotRoomFolderPolicy.missingFolderMessage(for: "/gone", fileExists: { _ in true }) == nil, "existing folder passes")
        let missing = BotRoomFolderPolicy.missingFolderMessage(for: "/gone", fileExists: { _ in false })
        expect(missing?.contains("/gone") == true, "missing folder message names folder")
        expectThrows("missing folder throws") {
            try BotRoomFolderPolicy.assertExists("/gone", fileExists: { _ in false })
        }
    }

    // MARK: - 4. Context settings & compaction

    private static func checkContextSettingsAndCompaction() {
        expect(BotRoomContextPreferences.sanitizedCompactAt(.nan) == 0.9, "NaN compactAt sanitizes")
        expect(BotRoomContextPreferences.sanitizedCompactAt(0) == 0.9, "zero compactAt sanitizes")
        expect(BotRoomContextPreferences.sanitizedCompactAt(0.5) == 0.5, "valid ratio kept")
        expect(BotRoomContextPreferences.sanitizedCompactAt(100) == 100, "absolute token threshold kept")

        let on = BotRoomContextPreferences(roomSessions: true)
        let off = BotRoomContextPreferences(roomSessions: false)
        expect(BotRoomContextPreferences.roomSessionsEnabled(settings: nil, environment: [:]) == false, "sessions off by default")
        expect(BotRoomContextPreferences.roomSessionsEnabled(settings: on, environment: [:]) == true, "room sessions setting respected")
        expect(BotRoomContextPreferences.roomSessionsEnabled(settings: off, environment: ["OMB_ROOM_SESSIONS": "1"]) == true, "env 1 forces sessions on")
        expect(BotRoomContextPreferences.roomSessionsEnabled(settings: on, environment: ["OMB_ROOM_SESSIONS": " 0 "]) == false, "env 0 forces sessions off")

        let settings = BotRoomContextSettings(autoCompact: true, roomCompactAt: 0.5, roomSessions: true)
        expect(BotRoomContext.compactTokens(window: 1000, settings: settings) == 500, "ratio compact threshold")
        expect(BotRoomContext.compactTokens(window: 1000, settings: BotRoomContextSettings(roomCompactAt: 400)) == 400, "absolute compact threshold")
        expect(BotRoomContext.compactTokens(window: 1000, settings: BotRoomContextSettings(autoCompact: false)) == nil, "autoCompact false disables compaction")
        expect(BotRoomContext.compactTokens(window: 1000, settings: nil) == 900, "default threshold is 0.9")
        expect(BotRoomContext.compactTokens(window: 1000, settings: BotRoomContextSettings(roomCompactAt: 2)) == 2, "fraction floor from absolute threshold")
        expect(BotRoomContextSettings(roomCompactAt: -1).roomCompactAt == nil, "invalid context setting sanitizes nil")
    }

    // MARK: - 5. Context tracker two-stage plan handoff

    private static func checkContextTrackerPlanHandoff() {
        let tracker = BotRoomContextTracker(now: { 1_000 })
        let settings = BotRoomContextSettings(autoCompact: true, roomCompactAt: 0.5, roomSessions: true)
        tracker.record(threadId: "thread-1", botId: "a", tokens: 600, window: 1000)

        let first = tracker.dispatch(
            threadId: "thread-1",
            botId: "a",
            engineId: "engine",
            settings: settings,
            waitForPlanHandoff: true
        )
        expect(first.reset?.reason == .threshold, "threshold reset detected")
        expect(first.reset?.planHandoff == true, "first reset asks for plan handoff")
        expect(tracker.planHandoffPending(threadId: "thread-1", botId: "a"), "plan handoff pending after first dispatch")
        expect(tracker.forThread("thread-1")?["a"] != nil, "reading retained for handoff turn")

        let second = tracker.dispatch(
            threadId: "thread-1",
            botId: "a",
            engineId: "engine",
            settings: settings,
            waitForPlanHandoff: true
        )
        expect(second.reset?.planHandoff == false, "second reset performs the actual reset")
        expect(second.reset?.reason == .threshold, "second reset keeps reason")
        expect(!tracker.planHandoffPending(threadId: "thread-1", botId: "a"), "plan handoff cleared after reset")
        expect(tracker.forThread("thread-1") == nil, "reading removed after reset")

        tracker.record(threadId: "thread-2", botId: "b", tokens: 100, window: 1000)
        expect(tracker.requestCompact(threadId: "thread-2", botId: "b"), "compact request accepted")
        let requested = tracker.takeReset(
            threadId: "thread-2",
            botId: "b",
            settings: settings,
            waitForPlanHandoff: false
        )
        expect(requested?.reason == .requested && requested?.planHandoff == false, "requested reset bypasses handoff")
    }

    // MARK: - 6. Turn budget, timeout parsing and deadline math

    private static func checkTurnBudgetAndTimeoutCalculations() {
        expect(BotRoom.sanitizedTurnBudget(1) == 1, "min turn budget kept")
        expect(BotRoom.sanitizedTurnBudget(50) == 50, "max turn budget kept")
        expect(BotRoom.sanitizedTurnBudget(0) == nil, "zero turn budget rejected")
        expect(BotRoom.sanitizedTurnBudget(51) == nil, "over-max turn budget rejected")

        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(nil) == .ok(nil), "nil timeout clears override")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(NSNull()) == .ok(nil), "null timeout clears override")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(15) == .ok(15), "valid integer timeout parsed")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(" 30 ") == .ok(30), "numeric string timeout parsed")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout("") == .ok(nil), "empty string timeout clears")
        let failure = BotRoomTurnTimeout.ParseResult.failure(BotRoomTurnTimeout.parseErrorMessage)
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(0) == failure, "zero timeout rejected")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(1441) == failure, "over-max timeout rejected")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(1.5) == failure, "fractional timeout rejected")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout(true) == failure, "boolean timeout rejected")
        expect(BotRoomTurnTimeout.parseConversationTurnTimeout("abc") == failure, "non-numeric timeout rejected")

        expect(BotRoomTurnTimeout.sanitizedMinutes(1) == 1, "min timeout sanitized kept")
        expect(BotRoomTurnTimeout.sanitizedMinutes(1440) == 1440, "max timeout sanitized kept")
        expect(BotRoomTurnTimeout.sanitizedMinutes(0) == nil, "zero timeout sanitized nil")
        expect(BotRoomTurnTimeout.effectiveRoomTurnTimeoutMinutes(global: 30, override: nil) == 30, "global timeout fallback")
        expect(BotRoomTurnTimeout.effectiveRoomTurnTimeoutMinutes(global: 30, override: 15) == 15, "room override wins")
        expect(BotRoomTurnTimeout.effectiveRoomTurnTimeoutMinutes(global: 30, override: 0) == 30, "invalid override falls back to global")
        expect(BotRoomTurnTimeout.roomTurnTimeoutMs(minutes: 2) == 120_000, "timeout ms conversion")
        expect(BotRoomTurnTimeout.roomTurnTimeoutMs(minutes: nil) == nil, "nil timeout has no ms")
        expect(
            BotRoomTurnTimeout.timeoutMessage(botName: "Ada", minutes: 1) == "@Ada timed out after 1 minute and was stopped.",
            "singular timeout message"
        )
        expect(
            BotRoomTurnTimeout.timeoutMessage(botName: "Ada", minutes: 2) == "@Ada timed out after 2 minutes and was stopped.",
            "plural timeout message"
        )

        var deadline = BotRoomTurnDeadlineModel(limitMs: 10_000, startedAt: 0)
        expect(deadline.remainingMs(at: 2) == 8_000, "deadline remaining time")
        _ = deadline.look(at: 5)
        expect(deadline.expireIfNeeded(at: 9.9) == false, "deadline not expired before limit")
        expect(deadline.expireIfNeeded(at: 10) == true, "deadline expires at limit")
        expect(deadline.expireIfNeeded(at: 20) == false, "deadline fires only once")

        var sleeping = BotRoomTurnDeadlineModel(limitMs: 10_000, startedAt: 0)
        _ = sleeping.look(at: 100)
        expect(sleeping.expireIfNeeded(at: 105) == false, "long sleep gap is discounted")
        expect(sleeping.expireIfNeeded(at: 110) == true, "deadline counts after wake")

        var waiting = BotRoomTurnDeadlineModel(limitMs: 1_000, startedAt: 0)
        waiting.setWaiting(true, at: 0.5)
        expect(waiting.expireIfNeeded(at: 10) == false, "waiting pauses deadline")
        waiting.setWaiting(false, at: 10)
        expect(waiting.expireIfNeeded(at: 10.4) == false, "idle before wait still counts")
        expect(waiting.expireIfNeeded(at: 10.5) == true, "deadline expires after wait plus remaining idle")

        var toolDeadline = BotRoomTurnDeadlineModel(limitMs: 10_000, startedAt: 0)
        toolDeadline.toolStarted("tool-1", at: 1)
        expect(toolDeadline.quietLimitMs == BotRoomTurnTimeout.toolQuietLimitMs, "running tool raises quiet limit")
        expect(toolDeadline.expireIfNeeded(at: 20) == false, "tool quiet window not expired")
        toolDeadline.toolCompleted("tool-1", at: 21)
        expect(toolDeadline.quietLimitMs == 10_000, "completed tool restores limit")
        expect(toolDeadline.expireIfNeeded(at: 31) == true, "deadline expires after tool completes")
    }

    // MARK: - 7. Plan store, revisions, conflicts and prompt

    private static func checkPlanStoreAndPrompt() {
        let store = BotRoomPlanStore.inMemory()
        let roomId = "room-plan-\(UUID().uuidString)"

        expect(store.snapshot(roomId: roomId).isEmpty, "new room plan starts empty")
        expectThrows("invalid slug rejected") {
            try store.write(roomId: roomId, slug: "Bad Slug", content: "x")
        }
        expectThrows("secret slug rejected") {
            try store.write(roomId: roomId, slug: "sk-secret123", content: "x")
        }
        expectThrows("empty content rejected") {
            try store.write(roomId: roomId, slug: "plan", content: "   ")
        }

        guard let first = try? store.write(
            roomId: roomId,
            slug: "plan",
            title: "Main Plan",
            kind: "plan",
            content: "Step 1 with sk-1234567890abcdef",
            botId: "a",
            botName: "Ada"
        ) else {
            expect(false, "plan write must succeed")
            return
        }
        expect(first.kind == .plan && first.slug == "plan", "plan page created")
        expect(!first.content.contains("sk-1234567890abcdef"), "secret redacted from page content")
        expect(first.content.contains("[redacted]"), "redaction marker present")
        expect(first.updatedBy?.botId == "a" && first.updatedBy?.name == "Ada", "editor recorded")

        let staleError: String? = {
            do {
                _ = try store.write(
                    roomId: roomId,
                    slug: "plan",
                    content: "stale overwrite",
                    baseRevision: "stale-revision",
                    botId: "a",
                    botName: "Ada"
                )
                return nil
            } catch let error as BotRoomPlanError {
                if case .conflict(let current) = error {
                    return current
                }
                return "wrong-error"
            } catch {
                return "other-error"
            }
        }()
        expect(staleError?.contains("Step 1") == true, "conflict returns current content")

        guard let appended = try? store.append(
            roomId: roomId,
            slug: "plan",
            content: "Step 2",
            botId: "b",
            botName: "Bob"
        ) else {
            expect(false, "append must succeed")
            return
        }
        expect(appended.content.contains("Step 1") && appended.content.contains("Step 2"), "append merges content")
        expect(appended.revision != first.revision, "append bumps revision")

        expectThrows("kind cannot change") {
            try store.write(
                roomId: roomId,
                slug: "plan",
                kind: "handoff",
                content: "changed kind",
                baseRevision: appended.revision
            )
        }
        expectThrows("stale append rejected") {
            try store.append(roomId: roomId, slug: "plan", content: "late", baseRevision: first.revision)
        }
        expectThrows("missing page rejected") {
            try store.read(roomId: roomId, slug: "missing")
        }

        guard let handoff = try? store.write(
            roomId: roomId,
            slug: "handoff",
            title: "Handoff",
            kind: "handoff",
            content: "Where we got to",
            botId: "a",
            continuesFrom: "plan"
        ) else {
            expect(false, "handoff write must succeed")
            return
        }
        expect(handoff.kind == .handoff && handoff.continuesFrom == "plan", "handoff links previous page")
        let updatedPlan = try? store.read(roomId: roomId, slug: "plan")
        expect(updatedPlan?.continuedBy == "handoff", "previous page records continuedBy")

        let crossRoomId = "room-plan-\(UUID().uuidString)"
        _ = try? store.write(roomId: crossRoomId, slug: "plan", content: "x")
        expectThrows("continues_from self cycle rejected") {
            try store.write(
                roomId: roomId,
                slug: "loop",
                content: "x",
                continuesFrom: "loop"
            )
        }
        expectThrows("handoff byte limit enforced") {
            try store.write(
                roomId: crossRoomId,
                slug: "big-handoff",
                kind: "handoff",
                content: String(repeating: "a", count: BotRoomPlanStore.handoffLimit + 1)
            )
        }
        expectThrows("title length enforced") {
            try store.write(
                roomId: crossRoomId,
                slug: "bad-title",
                title: String(repeating: "t", count: BotRoomPlanStore.maxTitleLength + 1),
                content: "x"
            )
        }

        guard let summary = try? store.writeSummary(
            roomId: roomId,
            summary: "Summary with token ghp_1234567890abcdef",
            botId: "a",
            botName: "Ada"
        ) else {
            expect(false, "summary write must succeed")
            return
        }
        expect(!summary.summary.contains("ghp_1234567890abcdef"), "summary redacts secrets")
        expectThrows("stale summary revision rejected") {
            try store.writeSummary(roomId: roomId, summary: "new", baseRevision: "old")
        }
        guard let nextSummary = try? store.writeSummary(
            roomId: roomId,
            summary: "Fresh summary",
            baseRevision: summary.revision,
            botId: "b"
        ) else {
            expect(false, "summary update with current revision must succeed")
            return
        }
        expect(nextSummary.summary == "Fresh summary", "summary updated")

        let snapshot = store.snapshot(roomId: roomId)
        expect(snapshot.pages.count == 2, "snapshot contains both pages")
        expect(store.list(roomId: roomId).count == 2, "list contains both pages")

        var room = BotRoom(id: roomId, name: "Planning")
        expect(BotRoomPlanPrompt.prompt(room: room, snapshot: .empty) == "", "empty plan prompt is empty")
        room.goal = "Ship the release"
        let prompt = BotRoomPlanPrompt.prompt(
            room: room,
            snapshot: snapshot,
            toolGuidance: true,
            handoffReminder: true
        )
        expect(prompt.hasPrefix(BotRoomPlanPrompt.header), "prompt starts with plan header")
        expect(prompt.contains("Goal: Ship the release"), "prompt includes goal")
        expect(prompt.contains("Summary: Fresh summary"), "prompt includes summary")
        expect(prompt.contains("handoff"), "prompt lists handoff page")
        expect(prompt.contains(BotRoomPlanPrompt.toolGuidance), "prompt includes tool guidance")
        expect(prompt.contains(BotRoomPlanPrompt.handoffReminder), "prompt includes handoff reminder")
        expect(BotRoomPlanStore.utf8Bytes(prompt) <= BotRoomPlanStore.promptLimit, "prompt stays within byte limit")

        let reminder = BotRoomPlanPrompt.reminder(room: room, snapshot: snapshot, nearReset: true)
        expect(reminder.contains(BotRoomPlanPrompt.handoffReminder), "near-reset reminder asks for handoff")
        expect(reminder.contains("Ship the release"), "near-reset reminder includes goal")
        expect(BotRoomPlanPrompt.reminder(room: room, snapshot: snapshot, nearReset: false).isEmpty, "no reminder outside reset")

        store.removeRoomPlan(roomId: roomId)
        expect(store.snapshot(roomId: roomId).isEmpty, "removeRoomPlan clears plan")

        // Bathroom-sink checks for helper redaction/byte limits.
        expect(BotRoomPlanStore.isValidSlug("plan-2"), "valid slug accepted")
        expect(BotRoomPlanStore.looksSecret("sk-abc"), "secret heuristic detects sk-")
        expect(BotRoomPlanStore.clipBytes("abcdef", limit: 3) == "abc", "clipBytes clips")
        expect(BotRoomPlanStore.utf8Bytes("é") == 2, "utf8Bytes counts bytes")
    }

    // MARK: - 8. Activity log + persisted room activity

    private static func checkActivityLogAndRoomActivity() {
        let log = BotRoomActivityLog(maxEntriesPerRoom: 4)
        expect(log.of(roomId: "r", botId: "a").activity == .idle, "default activity idle")
        expect(log.set(roomId: "r", botId: "a", threadId: "t1", activity: .working), "working activity change recorded")
        expect(!log.set(roomId: "r", botId: "a", threadId: "t1", activity: .working), "unchanged activity returns false")
        let state = log.of(roomId: "r", botId: "a", threadId: "t1")
        expect(state.activity == .working && state.busy, "working activity is busy")
        expect(log.activities(roomId: "r", botId: "a")["t1"] == .working, "activities map returns thread activity")
        expect(log.busyThreads(roomId: "r", botId: "a") == ["t1"], "busyThreads lists active threads")
        expect(log.busyIn(roomId: "r", botId: "a", threadId: "t1"), "busyIn true for active thread")
        expect(!log.busyIn(roomId: "r", botId: "a", threadId: "other"), "busyIn false for unrelated thread")
        expect(log.entries(roomId: "r").count == 1, "entries reflect active state")
        expect(log.set(roomId: "r", botId: "a", threadId: "t1", activity: .idle), "idle clears activity")
        expect(!log.busyIn(roomId: "r", botId: "a", threadId: "t1"), "idle clears busy state")
        expect(log.of(roomId: "r", botId: "a").activity == .idle, "bot returns to idle")

        expect(log.set(roomId: "r", botId: "b", activity: .waitingOnYou), "waiting-on-you recorded")
        expect(log.set(roomId: "r", botId: "b", activity: .noSignal), "no-signal recorded")
        log.forget(roomId: "r", botId: "b")
        expect(log.of(roomId: "r", botId: "b").activity == .idle, "forget clears bot")
        log.forgetRoom("r")
        expect(log.entries(roomId: "r").isEmpty, "forgetRoom clears room")

        var room = BotRoom(name: "Activity")
        let entry = BotRoomActivityEntry(
            botId: "a",
            threadId: "t1",
            activity: .waitingOnYou,
            at: 1_760_000_000,
            note: "needs input"
        )
        room.recordActivity(entry)
        expect(room.latestActivity(botId: "a") == entry, "room stores activity entry")
        expect(room.latestActivity(botId: "a", threadId: "t2") == nil, "thread filter honored")
        expect(room.activities.count == 1, "room activities count")
        expect(BotRoomActivity.waitingOnYou.rawValue == "waiting-on-you", "activity raw value stable")
        expect(BotRoomActivity.noSignal.rawValue == "no-signal", "no-signal raw value stable")
    }

    // MARK: - 9. Steering, pointed context, thread close, engine prompt

    private static func checkSteerPointedThreadCloseAndPrompt() {
        // Steer addressee helpers.
        expect(BotRoomEngine.roomLeadId(defaultResponder: .member(botId: "lead")) == "lead", "member responder is lead")
        expect(BotRoomEngine.roomLeadId(defaultResponder: .auto(fallbackBotId: "fb")) == "fb", "auto fallback is lead")
        expect(BotRoomEngine.roomLeadId(defaultResponder: .all) == nil, "all has no single lead")
        expect(BotRoomEngine.roomLeadId(defaultResponder: .none) == nil, "none has no lead")

        expect(
            BotRoomEngine.steerMeantForSpeaker(speakerId: "a", mentioned: ["a"], leadId: "b", speakerOnHandedWork: true),
            "mention routes steer to mentioned speaker"
        )
        expect(
            !BotRoomEngine.steerMeantForSpeaker(speakerId: "a", mentioned: ["b"], leadId: "a", speakerOnHandedWork: false),
            "mention for another member is not for speaker"
        )
        expect(
            BotRoomEngine.steerMeantForSpeaker(speakerId: "a", mentioned: [], leadId: "a", speakerOnHandedWork: true),
            "unnamed steer reaches lead on handed work"
        )
        expect(
            !BotRoomEngine.steerMeantForSpeaker(speakerId: "a", mentioned: [], leadId: "b", speakerOnHandedWork: true),
            "unnamed steer skipped for non-lead on handed work"
        )
        expect(
            BotRoomEngine.steerMeantForSpeaker(speakerId: "a", mentioned: [], leadId: nil, speakerOnHandedWork: false),
            "unnamed steer reaches speaker not on handed work"
        )
        expect(
            BotRoomEngine.aimedSteerAddressee(
                steerAddressee: "b",
                speakerId: "a",
                mentioned: ["a"],
                leadId: "a",
                speakerOnHandedWork: false
            ) == false,
            "explicit steer addressee overrides mention"
        )
        expect(
            BotRoomEngine.aimedSteerAddressee(
                steerAddressee: "a",
                speakerId: "a",
                mentioned: [],
                leadId: nil,
                speakerOnHandedWork: true
            ),
            "explicit steer addressee targets named bot"
        )

        // Turn level tracker.
        let levels = BotRoomTurnLevelTracker()
        let releaseFirst = levels.dispatched(threadId: "t", botId: "a", level: "deep")
        expect(levels.activeLevel(threadId: "t", botId: "a") == "deep", "dispatched level active")
        expect(levels.level(threadId: "t", botId: "a", own: { "own" }) == "deep", "stored level overrides own")
        let releaseSecond = levels.dispatched(threadId: "t", botId: "a", level: "fast")
        releaseFirst()
        expect(levels.activeLevel(threadId: "t", botId: "a") == "fast", "stale release does not clear newer turn")
        releaseSecond()
        expect(levels.activeLevel(threadId: "t", botId: "a") == nil, "release clears current turn")
        expect(levels.level(threadId: "t", botId: "a", own: { "own" }) == "own", "own fallback used without stored level")
        levels.clearAll()

        // Pointed pick.
        var pick = BotRoomPointed(
            refs: [
                BotRoomPointedRef(id: "a", kind: "bot", title: "Ada"),
                BotRoomPointedRef(id: "file", kind: "file", title: "Spec"),
            ],
            blocks: ["a": "for ada", "b": "for bob"]
        )
        expect(pick.botIds() == ["a", "b"], "pointed bot ids sorted")
        expect(pick.block(for: "a") == "for ada", "pointed block read")
        expect(pick.takeBlock(for: "a") == "for ada", "pointed block consumed")
        expect(pick.block(for: "a").isEmpty, "taken block removed")
        expect(pick.undeliveredBotIds(responderIds: ["a"]) == ["b"], "undelivered keeps remaining responder")
        expect(!pick.isEmpty, "pointed pick not empty with remaining block")
        let copy = pick.copying()
        _ = pick.takeBlock(for: "b")
        expect(pick.isEmpty, "pointed pick empty after consuming all blocks")
        expect(copy.block(for: "b") == "for bob", "copying gives independent pick")

        let ada = BotRosterMember(id: "a", name: "Ada")
        let bob = BotRosterMember(id: "b", name: "Bob")
        let ghost = BotRosterMember(id: "g", name: "Ghost", isHidden: true)
        let picked = BotRoomEngine.pointedResponders(
            pick: BotRoomPointed(refs: pick.refs, blocks: ["a": "for ada", "b": "for bob"]),
            members: [ada, bob, ghost],
            named: { [bob] }
        )
        expect(picked.map(\.id) == ["a", "b"], "pointed responders prioritize visible page bots and dedupe named")
        let ghostOnly = BotRoomEngine.pointedResponders(
            pick: BotRoomPointed(refs: [], blocks: ["g": "ghost"]),
            members: [ada, bob, ghost],
            named: { [ada] }
        )
        expect(ghostOnly.isEmpty, "hidden-only pointed page yields no responders")
        expect(
            BotRoomEngine.pointedResponders(pick: nil, members: [ada], named: { [ada] }).isEmpty,
            "nil pointed pick yields no responders"
        )

        // Pending thread close.
        let pending = BotRoomPendingThreadClose()
        pending.request(threadId: "t1", by: "a", name: "Ada", at: 100)
        expect(pending.pendingClose(threadId: "t1")?.byBotId == "a", "pending close stored")
        pending.request(threadId: "t2", by: "b", name: "Bob", at: 101)
        pending.cancel(threadId: "t2")
        expect(pending.pendingClose(threadId: "t2") == nil, "cancel removes pending close")
        expect(pending.take(threadId: "t1")?.byBotName == "Ada", "take returns pending close")
        expect(pending.pendingClose(threadId: "t1") == nil, "take consumes pending close")
        pending.clearAll()

        // Engine prompt includes the advanced context and preserves defaults.
        let transcript = BotRoomTranscriptMessage(
            senderId: "user",
            senderName: "User",
            isBot: false,
            text: "hello",
            timestamp: 1
        )
        let basePrompt = BotRoomEngine.formatRoomTurnPrompt(
            roomName: "Ops",
            roomTopic: "Coordination",
            selfBot: ada,
            members: [ada, bob],
            outsidePeers: [],
            recentMessages: [],
            triggeringMessage: transcript
        )
        expect(basePrompt.contains("Current message:"), "base prompt includes trigger")
        expect(!basePrompt.contains("Room goal:"), "default prompt has no goal section")
        expect(!basePrompt.contains("Room working folder:"), "default prompt has no folder section")

        let advancedPrompt = BotRoomEngine.formatRoomTurnPrompt(
            roomName: "Ops",
            roomTopic: "Coordination",
            selfBot: ada,
            members: [ada, bob],
            outsidePeers: [],
            recentMessages: [],
            triggeringMessage: transcript,
            finalTurnNotice: "Final turn.",
            roomGoal: "Ship it",
            planContext: "\n\nRoom plan (shared by every bot in this group):\nGoal: Ship it",
            steerNotice: "Turn budget: up to 2 room posts from you in this round.",
            activityContext: "Activity: Bob is working.",
            workingDirectory: "/tmp/room"
        )
        expect(advancedPrompt.contains("Room goal:\nShip it"), "advanced prompt includes goal")
        expect(advancedPrompt.contains("Room plan (shared by every bot in this group)"), "advanced prompt includes plan context")
        expect(advancedPrompt.contains("Turn budget: up to 2 room posts"), "advanced prompt includes steer notice")
        expect(advancedPrompt.contains("Activity: Bob is working."), "advanced prompt includes activity context")
        expect(advancedPrompt.contains("Room working folder: /tmp/room"), "advanced prompt includes working folder")
        expect(advancedPrompt.contains("Current message:"), "advanced prompt still includes trigger")
    }
}
