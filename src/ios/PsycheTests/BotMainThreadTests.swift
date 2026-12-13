//
//  BotMainThreadTests.swift
//  PsycheTests - WP-6B BotMainThread tests
//
//  1:1 port of OpenMausBot/server/main-thread.test.ts plus intro/refusal
//  helper checks adapted from OpenMausBot/server/default-bot.ts.
//

import XCTest
@testable import Psyche

final class BotMainThreadTests: XCTestCase {

    private let first = BotThreadCandidate(threadId: "first", createdAt: 1)
    private let later = BotThreadCandidate(threadId: "later", createdAt: 2)
    private let latest = BotThreadCandidate(threadId: "latest", createdAt: 3)

    private func candidate(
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

    // MARK: - a bot's main thread

    func testMainThreadIsOldestOpenConversationRegardlessOfAskedAt() {
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]
        XCTAssertEqual(BotMainThread.mainThread(tasks), "first")

        let newest = BotThreadCandidate(threadId: "newest", createdAt: 4, askedAt: 40)
        XCTAssertEqual(BotMainThread.mainThread(tasks + [newest]), "first")
    }

    func testMainThreadIsChosenWhileOpenElseOldestOpen() {
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]
        XCTAssertEqual(BotMainThread.mainThread(tasks, chosenId: "later"), "later")
        XCTAssertEqual(BotMainThread.mainThread([candidate(latest, archivedAt: 5), later, first], chosenId: "latest"), "first")
        XCTAssertEqual(BotMainThread.mainThread([candidate(latest, routineRunId: "run"), later, first], chosenId: "latest"), "first")
        XCTAssertEqual(BotMainThread.mainThread(tasks, chosenId: "deleted"), "first")
    }

    func testMainThreadMovesOnlyWhenArchivedOrDeleted() {
        XCTAssertEqual(BotMainThread.mainThread([latest, later, candidate(first, archivedAt: 9)]), "later")
        XCTAssertEqual(BotMainThread.mainThread([latest, later]), "later")
    }

    func testMainThreadIgnoresBotOpenedWhilePersonHasOpen() {
        let handed = candidate(first, openedByBot: true)
        XCTAssertEqual(BotMainThread.mainThread([latest, later, handed]), "later")
        XCTAssertEqual(BotMainThread.mainThread([latest, candidate(later, archivedAt: 5), handed]), "latest")
        XCTAssertEqual(
            BotMainThread.mainThread([candidate(latest, routineRunId: "run"), candidate(later, archivedAt: 5), handed]),
            "first"
        )
        XCTAssertEqual(BotMainThread.mainThread([latest, later, handed], chosenId: "first"), "first")
    }

    func testMainThreadIsNeverRoutineRunOrArchived() {
        XCTAssertEqual(
            BotMainThread.mainThread([latest, candidate(later, archivedAt: 41), candidate(first, routineRunId: "run")]),
            "latest"
        )
    }

    func testMainThreadFallsBackToOldestArchivedAndNilWhenEmpty() {
        XCTAssertEqual(BotMainThread.mainThread([candidate(latest, archivedAt: 9), candidate(later, archivedAt: 8)]), "later")
        XCTAssertNil(BotMainThread.mainThread([candidate(first, routineRunId: "run")]))
        XCTAssertNil(BotMainThread.mainThread([]))
    }

    // MARK: - the main thread a bot keeps

    func testMainThreadToKeepPicksLastAskedAt() {
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]
        XCTAssertEqual(BotMainThread.mainThreadToKeep(tasks), "later")
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, archivedAt: 31, askedAt: 30), candidate(first, askedAt: 20)]),
            "first"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, routineRunId: "run", askedAt: 30), first]),
            "first"
        )
    }

    func testMainThreadToKeepUsesSelectedWhenNobodyWrote() {
        XCTAssertEqual(BotMainThread.mainThreadToKeep([latest, later, first], selectedId: "later"), "later")
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, later, candidate(first, openedByBot: true)], selectedId: "first"),
            "first"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, askedAt: 30), first], selectedId: "latest"),
            "later"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, archivedAt: 5), first], selectedId: "later"),
            "first"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, routineRunId: "run"), first], selectedId: "later"),
            "first"
        )
        XCTAssertEqual(BotMainThread.mainThreadToKeep([latest, later, first], selectedId: "deleted"), "first")
    }

    func testMainThreadToKeepFallsBackToOldestOpenAndNilWhenNoneOpen() {
        XCTAssertEqual(BotMainThread.mainThreadToKeep([latest, later, candidate(first, openedByBot: true)]), "first")
        XCTAssertEqual(BotMainThread.mainThreadToKeep([latest, candidate(first, routineRunId: "run")]), "latest")
        XCTAssertNil(BotMainThread.mainThreadToKeep([candidate(first, archivedAt: 2)], selectedId: "first"))
    }

    func testMainThreadToKeepReturnsNilWhileSavedOpen() {
        let tasks = [
            candidate(latest, askedAt: 10),
            candidate(later, askedAt: 30),
            candidate(first, askedAt: 20),
        ]
        XCTAssertNil(BotMainThread.mainThreadToKeep(tasks, chosenId: "latest"))
    }

    func testMainThreadToKeepMovesToOldestPersonStartedOnceSavedArchivedOrDeleted() {
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, askedAt: 30), candidate(first, archivedAt: 40)], chosenId: "first"),
            "later"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([candidate(latest, askedAt: 50), later], chosenId: "first"),
            "later"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, later, candidate(first, archivedAt: 40)], chosenId: "first", selectedId: "latest"),
            "later"
        )
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([latest, candidate(later, openedByBot: true)], chosenId: "first", selectedId: "later"),
            "latest"
        )
    }

    func testMainThreadToKeepMovesToBotOpenedWhenNoPersonStartedLeft() {
        let handed = candidate(later, openedByBot: true)
        XCTAssertEqual(
            BotMainThread.mainThreadToKeep([candidate(latest, openedByBot: true), handed, candidate(first, archivedAt: 40)], chosenId: "first"),
            "later"
        )
        XCTAssertEqual(BotMainThread.mainThreadToKeep([handed], chosenId: "first"), "later")
        XCTAssertNil(BotMainThread.mainThreadToKeep([handed, first], chosenId: "later"))
        XCTAssertNil(BotMainThread.mainThreadToKeep([candidate(handed, archivedAt: 41), candidate(first, archivedAt: 40)], chosenId: "first"))
    }

    // MARK: - oldestThread & wasOldestThread & memoryHomeThread

    func testOldestThread() {
        XCTAssertEqual(BotMainThread.oldestThread([latest, later, candidate(first, routineRunId: "run")]), "later")
        XCTAssertEqual(BotMainThread.oldestThread([latest, candidate(first, archivedAt: 4)]), "latest")
        XCTAssertEqual(BotMainThread.oldestThread([candidate(latest, archivedAt: 6), candidate(later, archivedAt: 5)]), "later")
    }

    func testWasOldestThread() {
        XCTAssertTrue(BotMainThread.wasOldestThread([latest, later, first], threadId: "first"))
        XCTAssertTrue(BotMainThread.wasOldestThread([latest, later, candidate(first, archivedAt: 9)], threadId: "first"))
        XCTAssertTrue(BotMainThread.wasOldestThread([latest, candidate(later, archivedAt: 9), candidate(first, archivedAt: 8)], threadId: "later"))
        XCTAssertFalse(BotMainThread.wasOldestThread([latest, later, first], threadId: "later"))
        XCTAssertFalse(BotMainThread.wasOldestThread([latest, candidate(later, archivedAt: 9), first], threadId: "later"))
        XCTAssertTrue(BotMainThread.wasOldestThread([latest, later, candidate(first, routineRunId: "run")], threadId: "later"))
        XCTAssertFalse(BotMainThread.wasOldestThread([latest, candidate(later, routineRunId: "run")], threadId: "later"))
        XCTAssertFalse(BotMainThread.wasOldestThread([latest, later], threadId: "deleted"))
    }

    func testMemoryHomeThread() {
        XCTAssertEqual(BotMainThread.memoryHomeThread([latest, later, first], chosenId: "later"), "later")
        XCTAssertEqual(
            BotMainThread.memoryHomeThread([latest, candidate(later, archivedAt: 5), candidate(first, archivedAt: 4)], chosenId: "later"),
            "first"
        )
        XCTAssertEqual(BotMainThread.memoryHomeThread([latest, candidate(first, routineRunId: "run")]), "latest")
    }

    // MARK: - withMainThreadTitle

    func testWithMainThreadTitle() {
        func titled(_ title: String, mode: BotThreadTitleMode? = nil, fromFirst: Bool = false) -> BotTitledThread {
            BotTitledThread(threadId: "main", title: title, titleMode: mode, titleFromFirstMessage: fromFirst)
        }
        func shown(_ task: BotTitledThread, main: String? = "main") -> String {
            BotMainThread.withMainThreadTitle([task], mainThreadId: main)[0].title
        }

        XCTAssertEqual(shown(titled("hey there, good morning", mode: .automatic, fromFirst: true)), "Main")
        XCTAssertEqual(shown(titled("Weekly planning", mode: .automatic)), "Main")
        XCTAssertEqual(shown(titled("New thread")), "Main")
        XCTAssertEqual(shown(titled("hey there", fromFirst: true)), "Main")

        XCTAssertEqual(shown(titled("My plans", mode: .manual)), "My plans")
        XCTAssertEqual(shown(titled("Named before title modes")), "Named before title modes")
        XCTAssertEqual(shown(titled("plan my week", mode: .automatic), main: "other"), "plan my week")
        XCTAssertEqual(BotMainThread.withMainThreadTitle([titled("New thread")], mainThreadId: nil)[0].title, "New thread")
    }

    // MARK: - defaultBotIntroText & defaultBotRefusal

    func testDefaultBotIntroAndRefusal() {
        let mainIntro = BotMainThread.defaultBotIntroText(name: "Psyche", isMain: true)
        XCTAssertTrue(mainIntro.contains("Hey! I'm Psyche, your Main Bot in Psyche."))
        XCTAssertTrue(mainIntro.contains("chat with me continuously in this thread"))

        let regularIntro = BotMainThread.defaultBotIntroText(name: "Kiwi", isMain: false)
        XCTAssertEqual(
            regularIntro,
            "Hi! I'm Kiwi, your personal Bot in Psyche. Everything we do here stays in my own workspace and memory."
        )

        XCTAssertEqual(
            BotMainThread.defaultBotRefusal(name: "Psyche"),
            "Psyche is the permanent Main Bot and cannot be deleted."
        )
    }
}
