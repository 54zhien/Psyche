//
//  ToolFoldPlanner.swift
//  Psyche
//

import Foundation

/// Folding rule for consecutive tool calls (Settings → Appearance → Tool Calls).
enum ToolFoldPlanner {
    /// The minimum number of tool blocks in a run before it folds. 2, lowered from 3 at the user's request:
    /// a pair of calls before a reply is already enough to crowd the conversation.
    static let minimumToolCount = 2

    enum ToolOutcome: Equatable {
        case unfinished
        case succeeded
        case failed
        case cancelled
    }

    /// What the planner needs to know about one block.
    enum Input: Equatable {
        /// A foldable tool call (shell, file, browser, image, memory).
        case tool(ToolOutcome)
        case thinking
        /// A text block; `isEmpty` is true while it has no visible content.
        case text(isEmpty: Bool)
        /// A one-line text with a tool call after it - a remark between calls, not the reply.
        case note
        /// Always visible and ends a run: info rows and sub agent delegations.
        case barrier
    }

    struct Group: Equatable {
        /// Indices of the folded blocks, first tool through last tool.
        let range: ClosedRange<Int>
        let toolCount: Int
        let failedCount: Int
        let cancelledCount: Int
    }

    static func plan(_ blocks: [Input], enabled: Bool) -> [Group] {
        guard enabled else { return [] }
        var groups: [Group] = []
        var start: Int?
        /// First thinking block of the unbroken thinking / empty-text stretch just before the current position,
        /// while no run is open.
        var leadThinking: Int?
        var lastMember = 0
        var tools = 0, failed = 0, cancelled = 0
        /// The run as it stood at its latest note (the soft end).
        var softEnd: Group?

        func reset() {
            start = nil
            tools = 0; failed = 0; cancelled = 0
            softEnd = nil
        }
        /// The run was cut without a reply: fold what came before its latest note, if that much qualifies on
        /// its own.
        func closeAtSoftEnd() {
            if let g = softEnd, g.toolCount >= minimumToolCount { groups.append(g) }
        }

        for (i, block) in blocks.enumerated() {
            switch block {
            case .tool(.unfinished), .barrier:
                closeAtSoftEnd()
                reset()
                leadThinking = nil
            case .tool(let outcome):
                if start == nil { start = leadThinking ?? i }
                leadThinking = nil
                lastMember = i
                tools += 1
                if outcome == .failed { failed += 1 }
                if outcome == .cancelled { cancelled += 1 }
            case .note:
                guard let s = start else { leadThinking = nil; continue }
                lastMember = i
                softEnd = Group(range: s...i, toolCount: tools,
                                failedCount: failed, cancelledCount: cancelled)
            case .thinking:
                if start == nil, leadThinking == nil { leadThinking = i }
            case .text(isEmpty: true):
                continue
            case .text(isEmpty: false):
                if let s = start, tools >= minimumToolCount {
                    groups.append(Group(range: s...lastMember, toolCount: tools,
                                        failedCount: failed, cancelledCount: cancelled))
                }
                reset()
                leadThinking = nil
            }
        }
        closeAtSoftEnd()
        return groups
    }

    /// Marks the one-line remarks a model writes between tool calls ("Now let me check the logs.") as
    /// `.note`, so a run of calls folds with them instead of being cut into single-call pieces.
    static func markingNotes(_ inputs: [Input], isSingleLine: (Int) -> Bool) -> [Input] {
        guard let lastTool = inputs.lastIndex(where: { if case .tool = $0 { return true }; return false })
        else { return inputs }
        var out = inputs
        for i in 0..<lastTool where out[i] == .text(isEmpty: false) && isSingleLine(i) {
            out[i] = .note
        }
        return out
    }

    /// One line by line BREAKS, not by how it wraps on screen: no newline between its first and last
    /// visible character.
    static func isSingleLine(_ text: String) -> Bool {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return true }
        return !text[first...last].contains(where: \.isNewline)
    }

    // MARK: When a run folds [T-fold-at-request-end]

    /// The fewest lines a request's reply needs for the end of that request to fold the tool runs before
    /// it.
    static let separatorMinimumLines = 2

    /// Lines by line BREAKS, not by on-screen wrapping, so the answer never depends on the width: lines
    /// with at least one visible character.
    static func nonEmptyLineCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isNewline)
            .filter { $0.contains(where: { !$0.isWhitespace }) }
            .count
    }

    /// Whether a request whose reply text (all its text blocks, joined) is `requestText` folds the runs
    /// before it when it ends.
    static func isFoldSeparator(requestText: String) -> Bool {
        var lines = 0
        for line in requestText.split(whereSeparator: \.isNewline)
        where line.contains(where: { !$0.isWhitespace }) {
            lines += 1
            if lines >= separatorMinimumLines { return true }
        }
        return false
    }

    /// For a message whose task is still running: how many of its leading blocks may be planned.
    static func foldHorizon<ID: Hashable>(blockIds: [ID], separators: Set<ID>) -> Int {
        guard !separators.isEmpty,
              let last = blockIds.lastIndex(where: { separators.contains($0) }) else { return 0 }
        return last + 1
    }

    /// Whether a run that is due to fold is held back for now because folding it would move what the user
    /// is reading.
    static func holdsBack(browsing: Bool, alreadyFolded: Bool, inRunningMessage: Bool,
                          shownAsRows: () -> Bool) -> Bool {
        guard browsing, !alreadyFolded else { return false }
        return inRunningMessage || shownAsRows()
    }
}
// END ToolFoldPlanner

extension ToolFoldPlanner {
    /// The planner's view of one message's blocks, with the one-line remarks between tool calls marked as
    /// notes.
    static func inputs(for blocks: [AssistantBlock]) -> [Input] {
        markingNotes(blocks.map(input(for:))) { isSingleLine(blocks[$0].content) }
    }

    /// The planner's view of a live block.
    static func input(for block: AssistantBlock) -> Input {
        switch block.kind {
        case .text:
            return .text(isEmpty: !block.content.contains(where: { !$0.isWhitespace }))
        case .thinking:
            return .thinking
        case .info, .delegateTool, .userAskTool:
            return .barrier
        case .shellTool, .fileReadTool, .fileWriteTool, .fileEditTool,
             .browserTool, .readImageTool, .memoryTool:
            switch block.toolStatus {
            case .success: return .tool(.succeeded)
            case .failed: return .tool(.failed)
            case .cancelled: return .tool(.cancelled)
            case .streaming, .running, .none: return .tool(.unfinished)
            }
        }
    }

    /// One folded run as every surface draws it: the message list's "Ran N tools · 9s" row and the share
    /// picker / export.
    struct FoldedRun: Equatable {
        /// Expanded-state key: the first TOOL's provider `toolUseId`, which survives a session reload (block
        /// ids are regenerated on every load); its block id when there is none.
        let key: String
        /// The first folded block (a thinking block when lead thinking folds).
        let firstBlockId: UUID
        /// Every folded block, in order.
        let memberIds: [UUID]
        let group: Group
        /// Summed execution time of the folded tool calls; nil when none of them recorded one.
        let duration: TimeInterval?
    }

    /// The runs `blocks` fold into (`plan` over `inputs(for:)`), with what drawing them needs.
    static func foldedRuns(in blocks: [AssistantBlock]) -> [FoldedRun] {
        plan(inputs(for: blocks), enabled: true).map { group in
            let members = blocks[group.range]
            let firstTool = members.first { $0.toolUseId != nil } ?? members[members.startIndex]
            let durations = members.compactMap(\.toolDuration)
            return FoldedRun(key: firstTool.toolUseId ?? firstTool.id.uuidString,
                             firstBlockId: members[members.startIndex].id,
                             memberIds: members.map(\.id),
                             group: group,
                             duration: durations.isEmpty ? nil : durations.reduce(0, +))
        }
    }

    /// How many of `message`'s leading blocks may be planned now: all of them, unless it is the message the
    /// running loop is writing into - then only through its latest fold separator.
    @MainActor
    static func foldHorizon(for message: ChatMessage, runningMessageId: UUID?,
                            separators: [UUID: Set<UUID>]) -> Int {
        guard message.id == runningMessageId else { return message.blocks.count }
        return foldHorizon(blockIds: message.blocks.map(\.id), separators: separators[message.id] ?? [])
    }

    /// Settings key for the feature.
    static let settingsKey = "chat.foldConsecutiveTools"

    static var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: settingsKey) as? Bool) ?? false
    }
}
