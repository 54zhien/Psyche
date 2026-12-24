//
//  QueuedCandidateSpacing.swift
//  PsycheApp
//
//  [T-queued-candidate-spacing] The two rules that keep a queued candidate
//  bubble with its withdraw button at the normal distance from the
//  "is thinking…" row and from the tool rows above it. Pure: they see flags and
//  heights only, so they are unit-tested without the list
//  (PsycheTests/Standalone/QueuedCandidateSpacingTests).
//

import Foundation

/// Which message the running turn is writing into.
///
/// A prompt sent while the agent is busy is appended to `messages` at once, as
/// a queued candidate, and stays there until the turn takes it. For all that
/// time the LAST message is that bubble, not the reply still being written
/// above it. Everything that asks "is this the message in progress" - the
/// typing indicator, the gap above it, which rows count as streaming - has to
/// look past the candidates, or the reply is treated as finished history the
/// moment the user queues something.
enum LiveTail {
    /// Index of the last row that is not a queued candidate. nil when there is
    /// none (no rows, or nothing but candidates).
    static func index<Row>(in rows: [Row], isQueuedCandidate: (Row) -> Bool) -> Int? {
        rows.lastIndex { !isQueuedCandidate($0) }
    }
}

/// The vertical gap the list puts after one row.
enum MessageRowGap {
    /// - Parameters:
    ///   - height: this row's height.
    ///   - isLast: nothing follows it.
    ///   - nextIsHuggingFooter: the next row is this message's quiet footer
    ///     (usage row, or nothing), which sits right under the content.
    ///   - gapWithheldBefore: the row before this one gave up its gap because
    ///     THIS row is its hugging footer.
    ///   - spacing: the list's normal gap between rows.
    ///
    /// A row with no height draws nothing, so it normally adds no gap either:
    /// the rows around it would end up two gaps apart. The exception is an
    /// empty hugging footer. The row above already withheld its gap for it, so
    /// with none after it either, whatever follows - a queued candidate, the
    /// next user bubble - would touch the reply. It hands the withheld gap on.
    static func after(height: CGFloat, isLast: Bool, nextIsHuggingFooter: Bool,
                      gapWithheldBefore: Bool, spacing: CGFloat) -> CGFloat {
        if isLast || nextIsHuggingFooter { return 0 }
        if height > 0 { return spacing }
        return gapWithheldBefore ? spacing : 0
    }
}

/// The final reply row changes from an empty streaming footer to an action
/// bar without changing its item identifier. Keep the same geometry in the
/// snapshot, the cell provider and the live completion path.
struct ReplyFooterLayout {
    static let iconSide: CGFloat = 16
    static let buttonWidth: CGFloat = 28
    static let barHeight: CGFloat = 36

    static func leadingInset(bubbleLeading: CGFloat) -> CGFloat {
        bubbleLeading - (buttonWidth - iconSide) / 2
    }

    var showsActions: Bool
    var prominent: Bool
    var showsUsage: Bool

    /// Error, resume, typing and usage sections still need self-sizing.
    var fixedHeight: CGFloat? {
        showsActions && !prominent && !showsUsage ? Self.barHeight : nil
    }

    var estimate: CGFloat {
        let actions = showsActions ? Self.barHeight : 0
        let banner: CGFloat = prominent ? 48 : 0
        let usage: CGFloat = showsUsage ? 22 : 0
        return max(4, actions + banner + usage)
    }
}

/// One pending tap per reply, even if its footer is recycled mid-animation.
/// Both the animation completion and the offscreen fallback may arrive.
struct ReplyRetryGate {
    struct Ticket {
        fileprivate let id = UUID()
        fileprivate let session: String?
        fileprivate let message: UUID
    }

    private var pending: UUID?

    mutating func start(session: String?, message: UUID) -> Ticket? {
        guard pending == nil else { return nil }
        let ticket = Ticket(session: session, message: message)
        pending = ticket.id
        return ticket
    }

    mutating func finish(_ ticket: Ticket, session: String?, tail: UUID?) -> Bool {
        guard pending == ticket.id else { return false }
        pending = nil
        return session == ticket.session && tail == ticket.message
    }
}
