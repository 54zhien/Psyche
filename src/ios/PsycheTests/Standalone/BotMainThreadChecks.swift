//
//  BotMainThreadChecks.swift
//  PsycheTests - standalone WP-6B BotMainThread checks
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotMainThread.swift \
//      src/ios/PsycheTests/Standalone/BotMainThreadChecks.swift \
//      -o /tmp/psyche-bot-main-thread-checks
//
//  Foundation only on purpose: BotMainThread.swift must stay typecheckable
//  on its own without UIKit, SwiftUI, XCTest, or Psyche runtime types.
//

import Foundation

@main
enum BotMainThreadChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        checkMainThread()
        checkMainThreadToKeep()
        checkOldestThread()
        checkWasOldestThread()
        checkMemoryHomeThread()
        checkWithMainThreadTitle()
        checkDefaultBotHelpers()
        checkBotThreadGuard()

        if failures > 0 {
            print("\(failures) BotMainThread check(s) failed.")
            exit(1)
        }
        print("BotMainThread checks passed.")
    }

    // MARK: - Fixtures

    private static let first = BotThreadCandidate(threadId: "first", createdAt: 1)
    private static let later = BotThreadCandidate(threadId: "later", createdAt: 2)
    private static let latest = BotThreadCandidate(threadId: "latest", createdAt: 3)

    private static func candidate(
        _ base: BotThreadCandidate,
        archivedAt: TimeInterval? = nil,
        routineRunId: String? = nil,
        askedAt: TimeInterval? = nil,
        openedByBot: Bool = false
    ) -> BotThreadCandidate {
        BotThreadCandidate(
            threadId: base.threadId,
            createdAt: base.createdAt,
            archivedAt: archivedAt ?? base.archivedAt,
            routineRunId: routineRunId ?? base.routineRunId,
            askedAt: askedAt ?? base.askedAt,
            openedByBot: openedByBot || base.openedByBot
        )
    }

    // MARK: - mainThread

    private static func checkMainThread() {
        // 1. Oldest open regardless of askedAt
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]
        expect(BotMainThread.mainThread(tasks) == "first", "mainThread picks oldest open regardless of askedAt")
        let newest = BotThreadCandidate(threadId: "newest", createdAt: 4, askedAt: 40)
        expect(BotMainThread.mainThread(tasks + [newest]) == "first", "mainThread stays on oldest when newer thread added")

        // 2. Chosen while open, else oldest open
        expect(BotMainThread.mainThread(tasks, chosenId: "later") == "later", "mainThread honors open chosenId")
        expect(
            BotMainThread.mainThread([candidate(latest, archivedAt: 5), later, first], chosenId: "latest") == "first",
            "mainThread ignores archived chosenId"
        )
        expect(
            BotMainThread.mainThread([candidate(latest, routineRunId: "run"), later, first], chosenId: "latest") == "first",
            "mainThread ignores routineRunId chosenId"
        )
        expect(BotMainThread.mainThread(tasks, chosenId: "deleted") == "first", "mainThread falls back when chosenId deleted")

        // 3. Moves to next oldest open only when archived or deleted
        expect(
            BotMainThread.mainThread([latest, later, candidate(first, archivedAt: 9)]) == "later",
            "mainThread moves to next oldest when first is archived"
        )
        expect(BotMainThread.mainThread([latest, later]) == "later", "mainThread moves to next oldest when first is deleted")

        // 4. Ignores bot-opened while person has an open thread
        let handed = candidate(first, openedByBot: true)
        expect(BotMainThread.mainThread([latest, later, handed]) == "later", "mainThread skips bot-opened thread")
        expect(
            BotMainThread.mainThread([latest, candidate(later, archivedAt: 5), handed]) == "latest",
            "mainThread skips bot-opened when person still has latest"
        )
        expect(
            BotMainThread.mainThread([candidate(latest, routineRunId: "run"), candidate(later, archivedAt: 5), handed]) == "first",
            "mainThread falls back to bot-opened when no person open thread remains"
        )
        expect(
            BotMainThread.mainThread([latest, later, handed], chosenId: "first") == "first",
            "mainThread honors bot-opened when explicitly chosen"
        )

        // 5. Never routine run or archived while open exists
        expect(
            BotMainThread.mainThread([latest, candidate(later, archivedAt: 41), candidate(first, routineRunId: "run")]) == "latest",
            "mainThread skips archived and routine runs"
        )

        // 6. Oldest archived fallback + empty / routine-only nil
        expect(
            BotMainThread.mainThread([candidate(latest, archivedAt: 9), candidate(later, archivedAt: 8)]) == "later",
            "mainThread falls back to oldest archived when all archived"
        )
        expect(BotMainThread.mainThread([candidate(first, routineRunId: "run")]) == nil, "mainThread nil for routine-only")
        expect(BotMainThread.mainThread([]) == nil, "mainThread nil for empty")
    }

    // MARK: - mainThreadToKeep

    private static func checkMainThreadToKeep() {
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]

        // 1. Last askedAt
        expect(BotMainThread.mainThreadToKeep(tasks) == "later", "mainThreadToKeep picks open thread with latest askedAt")
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, archivedAt: 31, askedAt: 30), candidate(first, askedAt: 20)]) == "first",
            "mainThreadToKeep ignores archived asked thread"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, routineRunId: "run", askedAt: 30), first]) == "first",
            "mainThreadToKeep ignores routine asked thread and picks oldest open when unasked"
        )

        // 2. Selected when nobody wrote
        expect(
            BotMainThread.mainThreadToKeep([latest, later, first], selectedId: "later") == "later",
            "mainThreadToKeep picks selectedId when nobody wrote"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, later, candidate(first, openedByBot: true)], selectedId: "first") == "first",
            "mainThreadToKeep honors selectedId even if openedByBot"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, askedAt: 30), first], selectedId: "latest") == "later",
            "mainThreadToKeep prefers askedAt over selectedId"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, archivedAt: 5), first], selectedId: "later") == "first",
            "mainThreadToKeep skips archived selectedId"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, routineRunId: "run"), first], selectedId: "later") == "first",
            "mainThreadToKeep skips routine selectedId"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, later, first], selectedId: "deleted") == "first",
            "mainThreadToKeep falls back to oldest open when selectedId deleted"
        )

        // 3. Oldest open fallback + nil when none open
        expect(
            BotMainThread.mainThreadToKeep([latest, later, candidate(first, openedByBot: true)]) == "first",
            "mainThreadToKeep falls back to oldest open regardless of openedByBot"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(first, routineRunId: "run")]) == "latest",
            "mainThreadToKeep skips routine run in oldest fallback"
        )
        expect(
            BotMainThread.mainThreadToKeep([candidate(first, archivedAt: 2)], selectedId: "first") == nil,
            "mainThreadToKeep returns nil when no open thread exists"
        )

        // 4. Nil while saved thread is open
        expect(BotMainThread.mainThreadToKeep(tasks, chosenId: "latest") == nil, "mainThreadToKeep returns nil while saved open")

        // 5. Moves to oldest person-started once saved archived/deleted
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, askedAt: 30), candidate(first, archivedAt: 40)], chosenId: "first") == "later",
            "mainThreadToKeep moves to oldest person-started when saved archived"
        )
        expect(
            BotMainThread.mainThreadToKeep([candidate(latest, askedAt: 50), later], chosenId: "first") == "later",
            "mainThreadToKeep moves to oldest person-started when saved deleted regardless of askedAt"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, later, candidate(first, archivedAt: 40)], chosenId: "first", selectedId: "latest") == "later",
            "mainThreadToKeep ignores selectedId once saved archived"
        )
        expect(
            BotMainThread.mainThreadToKeep([latest, candidate(later, openedByBot: true)], chosenId: "first", selectedId: "later") == "latest",
            "mainThreadToKeep skips bot-opened personless fallback while person open exists"
        )

        // 6. Moves to bot-opened when no person-started left
        let handed = candidate(later, openedByBot: true)
        expect(
            BotMainThread.mainThreadToKeep([candidate(latest, openedByBot: true), handed, candidate(first, archivedAt: 40)], chosenId: "first") == "later",
            "mainThreadToKeep moves to oldest bot-opened when no person open left"
        )
        expect(
            BotMainThread.mainThreadToKeep([handed], chosenId: "first") == "later",
            "mainThreadToKeep moves to single bot-opened when saved deleted"
        )
        expect(
            BotMainThread.mainThreadToKeep([handed, first], chosenId: "later") == nil,
            "mainThreadToKeep returns nil when saved bot-opened thread is still open"
        )
        expect(
            BotMainThread.mainThreadToKeep([candidate(handed, archivedAt: 41), candidate(first, archivedAt: 40)], chosenId: "first") == nil,
            "mainThreadToKeep returns nil when all threads archived"
        )
    }

    // MARK: - oldestThread

    private static func checkOldestThread() {
        expect(
            BotMainThread.oldestThread([latest, later, candidate(first, routineRunId: "run")]) == "later",
            "oldestThread ignores routine run"
        )
        expect(
            BotMainThread.oldestThread([latest, candidate(first, archivedAt: 4)]) == "latest",
            "oldestThread prefers open over archived"
        )
        expect(
            BotMainThread.oldestThread([candidate(latest, archivedAt: 6), candidate(later, archivedAt: 5)]) == "later",
            "oldestThread falls back to oldest archived when none open"
        )
    }

    // MARK: - wasOldestThread

    private static func checkWasOldestThread() {
        expect(BotMainThread.wasOldestThread([latest, later, first], threadId: "first") == true, "wasOldestThread first open")
        expect(BotMainThread.wasOldestThread([latest, later, candidate(first, archivedAt: 9)], threadId: "first") == true, "wasOldestThread first archived")
        expect(BotMainThread.wasOldestThread([latest, candidate(later, archivedAt: 9), candidate(first, archivedAt: 8)], threadId: "later") == true, "wasOldestThread later when older also archived")
        expect(BotMainThread.wasOldestThread([latest, later, first], threadId: "later") == false, "wasOldestThread false when older open exists")
        expect(BotMainThread.wasOldestThread([latest, candidate(later, archivedAt: 9), first], threadId: "later") == false, "wasOldestThread false when archived later has older open")
        expect(BotMainThread.wasOldestThread([latest, later, candidate(first, routineRunId: "run")], threadId: "later") == true, "wasOldestThread ignores routine runs")
        expect(BotMainThread.wasOldestThread([latest, candidate(later, routineRunId: "run")], threadId: "later") == false, "wasOldestThread false for routine run itself")
        expect(BotMainThread.wasOldestThread([latest, later], threadId: "deleted") == false, "wasOldestThread false for deleted")
    }

    // MARK: - memoryHomeThread

    private static func checkMemoryHomeThread() {
        expect(
            BotMainThread.memoryHomeThread([latest, later, first], chosenId: "later") == "later",
            "memoryHomeThread honors open chosenId"
        )
        expect(
            BotMainThread.memoryHomeThread([latest, candidate(later, archivedAt: 5), candidate(first, archivedAt: 4)], chosenId: "later") == "first",
            "memoryHomeThread falls back to oldest conversation (archived or not) when chosen archived"
        )
        expect(
            BotMainThread.memoryHomeThread([latest, candidate(first, routineRunId: "run")]) == "latest",
            "memoryHomeThread ignores routineRunId"
        )
    }

    // MARK: - withMainThreadTitle

    private static func checkWithMainThreadTitle() {
        func titled(
            _ title: String,
            mode: BotThreadTitleMode? = nil,
            fromFirst: Bool = false
        ) -> BotTitledThread {
            BotTitledThread(threadId: "main", title: title, titleMode: mode, titleFromFirstMessage: fromFirst)
        }
        func shown(_ task: BotTitledThread, main: String? = "main") -> String {
            BotMainThread.withMainThreadTitle([task], mainThreadId: main)[0].title
        }

        expect(shown(titled("hey there, good morning", mode: .automatic, fromFirst: true)) == "Main", "automatic + firstMessage becomes Main")
        expect(shown(titled("Weekly planning", mode: .automatic)) == "Main", "automatic becomes Main")
        expect(shown(titled("New thread")) == "Main", "untitledThread becomes Main")
        expect(shown(titled("hey there", fromFirst: true)) == "Main", "legacy firstMessage becomes Main")

        expect(shown(titled("My plans", mode: .manual)) == "My plans", "manual title preserved")
        expect(shown(titled("Named before title modes")) == "Named before title modes", "legacy manual title preserved")
        expect(shown(titled("plan my week", mode: .automatic), main: "other") == "plan my week", "non-main thread title preserved")
        expect(BotMainThread.withMainThreadTitle([titled("New thread")], mainThreadId: nil)[0].title == "New thread", "nil mainThreadId preserves title")
    }

    // MARK: - defaultBotIntroText & defaultBotRefusal

    private static func checkDefaultBotHelpers() {
        let mainIntro = BotMainThread.defaultBotIntroText(name: "Psyche", isMain: true)
        expect(mainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."), "main intro names Main Bot")
        expect(mainIntro.contains("chat with me continuously in this thread"), "main intro mentions continuous thread")

        let regularIntro = BotMainThread.defaultBotIntroText(name: "Kiwi", isMain: false)
        expect(regularIntro == "Hi! I'm Kiwi, your personal Bot in Psyche. Everything we do here stays in my own workspace and memory.", "regular bot intro matches exact copy")

        let blankMainIntro = BotMainThread.defaultBotIntroText(name: "  \n ", isMain: true)
        expect(blankMainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."), "blank main name falls back to Psyche")

        let refusal = BotMainThread.defaultBotRefusal(name: "Psyche")
        expect(refusal == "Psyche is the permanent Main Bot and cannot be deleted.", "defaultBotRefusal matches expected wording")
    }

    // MARK: - BotThreadGuard (self-threads.e2e.test.ts)

    private static func checkBotThreadGuard() {
        // User-initiated direct Bot conversation (Main or user side thread) is allowed.
        expect(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "bot") == nil,
            "user direct Bot Main thread allows start_thread"
        )
        expect(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: "bot-side") == nil,
            "user-opened side thread allows start_thread"
        )
        expect(
            BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: false, sessionSource: nil) == nil,
            "nil source Bot session allows start_thread"
        )

        // Non-Bot session is rejected.
        expect(
            BotThreadGuard.startThreadDenial(isBotSession: false, isHelper: false, sessionSource: nil)
                == "start_thread is only available in a Bot conversation.",
            "non-Bot session rejects start_thread"
        )

        // Helper / bot-self-thread / scheduled / shortcut cannot recursively open threads.
        for (label, isHelper, source) in [
            ("helper", true, "bot" as String?),
            ("bot-self-thread", false, "bot-self-thread" as String?),
            ("scheduled", false, "scheduled" as String?),
            ("shortcut", false, "shortcut" as String?),
        ] {
            expect(
                BotThreadGuard.startThreadDenial(isBotSession: true, isHelper: isHelper, sessionSource: source)
                    == BotThreadGuard.selfThreadOnlyPersonError,
                "\(label) denies recursive start_thread with exact OpenMausBot wording"
            )
        }

        // closeThreadDenial protects Main Thread and allows side threads.
        expect(
            BotThreadGuard.closeThreadDenial(targetThreadId: "main-1", mainThreadId: "main-1")
                == BotThreadGuard.mainThreadProtectedError,
            "closeThreadDenial refuses closing Main thread"
        )
        expect(
            BotThreadGuard.closeThreadDenial(targetThreadId: "side-1", mainThreadId: "main-1") == nil,
            "closeThreadDenial allows closing side thread"
        )
        expect(
            BotThreadGuard.closeThreadDenial(targetThreadId: "side-1", mainThreadId: nil) == nil,
            "closeThreadDenial allows when mainThreadId is nil"
        )
    }
}
