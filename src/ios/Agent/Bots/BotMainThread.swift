//
//  BotMainThread.swift
//  Psyche - deterministic Main Bot intro & main-thread rules (Agent/Bots)
//
//  1:1 port of OpenMausBot/server/main-thread.ts + intro/refusal helpers
//  from OpenMausBot/server/default-bot.ts, adapted for Psyche iOS Bots.
//
//  Foundation-only on purpose: this file must compile standalone via
//  `xcrun swiftc src/ios/Agent/Bots/BotMainThread.swift ...` without UIKit,
//  SwiftUI, SQLite3, or runtime types.
//

import Foundation

struct BotThreadCandidate: Equatable, Sendable {
    let threadId: String
    let createdAt: TimeInterval
    var archivedAt: TimeInterval? = nil
    var routineRunId: String? = nil
    var askedAt: TimeInterval? = nil
    /// Set when a bot opened the thread: a hand-off, a burst lane, its own side job.
    var openedByBot: Bool = false

    init(
        threadId: String,
        createdAt: TimeInterval,
        archivedAt: TimeInterval? = nil,
        routineRunId: String? = nil,
        askedAt: TimeInterval? = nil,
        openedByBot: Bool = false
    ) {
        self.threadId = threadId
        self.createdAt = createdAt
        self.archivedAt = archivedAt
        self.routineRunId = routineRunId
        self.askedAt = askedAt
        self.openedByBot = openedByBot
    }
}

enum BotThreadTitleMode: String, Equatable, Sendable {
    case automatic
    case manual
}

struct BotTitledThread: Equatable, Sendable {
    let threadId: String
    var title: String
    var titleMode: BotThreadTitleMode? = nil
    var titleFromFirstMessage: Bool = false

    init(
        threadId: String,
        title: String,
        titleMode: BotThreadTitleMode? = nil,
        titleFromFirstMessage: Bool = false
    ) {
        self.threadId = threadId
        self.title = title
        self.titleMode = titleMode
        self.titleFromFirstMessage = titleFromFirstMessage
    }
}

enum BotMainThread {
    static let mainThreadTitle = "Main"
    static let untitledThread = "New thread"
    static let untitledTask = "New task"

    static func isOpen(_ task: BotThreadCandidate) -> Bool {
        task.routineRunId == nil && task.archivedAt == nil
    }

    static func oldestThread(_ tasks: [BotThreadCandidate]) -> String? {
        let visible = tasks.filter { $0.routineRunId == nil }
        let open = visible.filter { $0.archivedAt == nil }
        let pool = open.isEmpty ? visible : open
        return pool.reduce(nil as BotThreadCandidate?) { oldest, task in
            guard let oldest else { return task }
            return task.createdAt < oldest.createdAt ? task : oldest
        }?.threadId
    }

    static func wasOldestThread(_ tasks: [BotThreadCandidate], threadId: String) -> Bool {
        guard let saved = tasks.first(where: { $0.threadId == threadId && $0.routineRunId == nil }) else {
            return false
        }
        return !tasks.contains {
            $0.routineRunId == nil && $0.archivedAt == nil && $0.createdAt < saved.createdAt
        }
    }

    /// A bot's main thread, where it opens to with threads hidden and where its routines and briefs report:
    /// the one saved as its choice (while it is open), else the oldest open conversation a person started,
    /// else the oldest open one.
    static func mainThread(_ tasks: [BotThreadCandidate], chosenId: String? = nil) -> String? {
        if let chosenId, !chosenId.isEmpty, tasks.contains(where: { $0.threadId == chosenId && isOpen($0) }) {
            return chosenId
        }
        return oldestThread(tasks.filter { !$0.openedByBot && isOpen($0) }) ?? oldestThread(tasks)
    }

    /// The thread to save as a bot's choice so its main thread stays put: nothing while the saved one is open.
    /// A bot that never had one keeps the thread it showed until now: the open one a person last wrote in,
    /// else the selected one, else the oldest open one. One whose saved thread was archived or deleted moves
    /// to the oldest open conversation a person started, else the oldest open one, and reopening the old one
    /// moves nothing.
    static func mainThreadToKeep(
        _ tasks: [BotThreadCandidate],
        chosenId: String? = nil,
        selectedId: String? = nil
    ) -> String? {
        let live = tasks.filter(isOpen)
        if let chosenId, !chosenId.isEmpty {
            return live.contains(where: { $0.threadId == chosenId })
                ? nil
                : (oldestThread(live.filter { !$0.openedByBot }) ?? oldestThread(live))
        }
        // Only tasks with a non-nil `askedAt` count as asked (mirroring JS `(task.askedAt ?? -1) > (latest?.askedAt ?? -1)`).
        let asked = live.reduce(nil as BotThreadCandidate?) { latest, task in
            guard let taskAskedAt = task.askedAt else { return latest }
            guard let latestAskedAt = latest?.askedAt else { return task }
            return taskAskedAt > latestAskedAt ? task : latest
        }
        return asked?.threadId
            ?? live.first(where: { $0.threadId == selectedId })?.threadId
            ?? oldestThread(live)
    }

    /// The conversation whose saves stay in the bot's own memory: the one the person set as main while it is open,
    /// else the oldest, archived or not. Unlike `mainThread` it does not follow where the person last wrote, so a
    /// conversation's notes keep their scope.
    static func memoryHomeThread(_ tasks: [BotThreadCandidate], chosenId: String? = nil) -> String? {
        let conversations = tasks.filter { $0.routineRunId == nil }
        if let chosenId, !chosenId.isEmpty,
           conversations.contains(where: { $0.threadId == chosenId && $0.archivedAt == nil }) {
            return chosenId
        }
        return conversations.reduce(nil as BotThreadCandidate?) { oldest, task in
            guard let oldest else { return task }
            return task.createdAt < oldest.createdAt ? task : oldest
        }?.threadId
    }

    /// Clients see the main thread as `mainThreadTitle` ("Main") until a person names it, never its first message
    /// or a generated title. A title from before `titleMode` existed counts as a person's unless it is the factory
    /// one or came from the first message.
    static func withMainThreadTitle(_ tasks: [BotTitledThread], mainThreadId: String?) -> [BotTitledThread] {
        func isAutomatic(_ task: BotTitledThread) -> Bool {
            if task.titleMode == .automatic {
                return true
            }
            if task.titleMode == nil {
                return task.titleFromFirstMessage
                    || task.title == untitledThread
                    || task.title == untitledTask
            }
            return false
        }

        return tasks.map { task in
            guard let mainThreadId, task.threadId == mainThreadId, isAutomatic(task) else {
                return task
            }
            var copy = task
            copy.title = mainThreadTitle
            return copy
        }
    }

    static func defaultBotRefusal(name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Psyche" : trimmed
        return "\(resolvedName) is the permanent Main Bot and cannot be deleted."
    }

    static func defaultBotIntroText(name: String, isMain: Bool) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? (isMain ? "Psyche" : "Bot") : trimmed
        if isMain {
            return "Hey! I'm \(resolvedName), your Main Bot in Psyche. I'm here as your chief helper — you can chat with me continuously in this thread, ask me to run tools, browse, manage files or memories, or set up other specialized Bots from the sidebar."
        }
        return "Hi! I'm \(resolvedName), your personal Bot in Psyche. Everything we do here stays in my own workspace and memory."
    }
}

/// Pure Foundation guard rules for `start_thread` / `close_thread`.
/// 1:1 port of OpenMausBot/server/self-threads.e2e.test.ts + main-thread protection.
enum BotThreadGuard {
    static let selfThreadOnlyPersonError =
        "Only a person's own request can open separate threads on yourself."
    static let mainThreadProtectedError =
        "The Main thread cannot be closed."

    static func startThreadDenial(
        isBotSession: Bool,
        isHelper: Bool,
        sessionSource: String?
    ) -> String? {
        if !isBotSession {
            return "start_thread is only available in a Bot conversation."
        }
        if isHelper
            || sessionSource == "bot-self-thread"
            || sessionSource == "scheduled"
            || sessionSource == "shortcut" {
            return selfThreadOnlyPersonError
        }
        return nil
    }

    static func closeThreadDenial(
        targetThreadId: String,
        mainThreadId: String?
    ) -> String? {
        if let mainThreadId, targetThreadId == mainThreadId {
            return mainThreadProtectedError
        }
        return nil
    }
}
