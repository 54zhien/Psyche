//
//  QueuedCandidateSpacing.swift
//  Psyche
//

import CoreGraphics

/// Which message the running turn is writing into.
enum LiveTail {
    /// Index of the last row that is not a queued candidate. nil when there is none (no rows, or nothing
    /// but candidates).
    static func index<Row>(in rows: [Row], isQueuedCandidate: (Row) -> Bool) -> Int? {
        rows.lastIndex { !isQueuedCandidate($0) }
    }
}

/// The vertical gap the list puts after one row.
enum MessageRowGap {
    /// Parameters.
    static func after(height: CGFloat, isLast: Bool, nextIsHuggingFooter: Bool,
                      gapWithheldBefore: Bool, spacing: CGFloat) -> CGFloat {
        if isLast || nextIsHuggingFooter { return 0 }
        if height > 0 { return spacing }
        return gapWithheldBefore ? spacing : 0
    }
}
