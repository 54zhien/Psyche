//
//  TableLayoutPlanning.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Table column width planner

// BEGIN TableColumnPlanner
/// Decides markdown table column widths from how much text each column holds.
enum TableColumnPlanner {
    struct Column: Equatable {
        /// Widest cell of the column on a single line, padding included.
        var natural: CGFloat
        /// Widest run that should not be split (longest Latin word), padding included.
        var minUnbreakable: CGFloat
    }

    enum Mode: String, Equatable { case natural, wrapped, scrolls }

    struct Plan: Equatable {
        var widths: [CGFloat]
        var tableWidth: CGFloat
        var mode: Mode
    }

    /// Narrowest column (the long-standing minimum).
    static let floorWidth: CGFloat = 80
    /// A prose column gets at least this share of the viewport before the table scrolls instead - so three
    /// prose columns never squeeze into one screen.
    static let comfortFraction: CGFloat = 0.35
    /// No column (and no unbreakable word) is wider than this share when the table scrolls.
    static let scrollCapFraction: CGFloat = 0.7
    /// Least visible width of the column crossing the right edge, the cue that the table scrolls.
    static let peekMin: CGFloat = 24

    static func plan(columns: [Column], availableWidth: CGFloat) -> Plan {
        let n = columns.count
        let w = max(availableWidth, 0)
        guard n > 0, w > 0 else { return Plan(widths: [], tableWidth: w, mode: .natural) }
        let floorW = min(floorWidth, w)
        let scrollCap = (w * scrollCapFraction).rounded(.down)
        let comfortW = (w * comfortFraction).rounded(.down)
        let natural = columns.map { max(floorW, $0.natural.rounded(.up)) }
        let hard = columns.indices.map { i in
            min(natural[i], max(floorW, min(columns[i].minUnbreakable.rounded(.up), scrollCap)))
        }
        let comfort = columns.indices.map { i in min(natural[i], max(hard[i], comfortW)) }
        let sumNatural = natural.reduce(0, +)
        let sumComfort = comfort.reduce(0, +)

        if sumNatural <= w {
            let widths = natural.map { $0 * w / sumNatural }
            return Plan(widths: widths, tableWidth: w, mode: .natural)
        }
        if sumComfort <= w {
            func widths(_ t: CGFloat) -> [CGFloat] {
                natural.indices.map { max(hard[$0], min(natural[$0], comfortW + (natural[$0] - comfortW) * t)) }
            }
            var lo: CGFloat = 0, hi: CGFloat = 1
            for _ in 0..<40 {
                let mid = (lo + hi) / 2
                if widths(mid).reduce(0, +) < w { lo = mid } else { hi = mid }
            }
            var result = widths(hi)
            if let i = result.indices.max(by: { natural[$0] < natural[$1] }) {
                result[i] += w - result.reduce(0, +)
            }
            return Plan(widths: result, tableWidth: w, mode: .wrapped)
        }
        var widths = natural.indices.map { max(comfort[$0], min(natural[$0], scrollCap)) }
        applyPeek(&widths, natural: natural, comfort: comfort, viewport: w)
        return Plan(widths: widths, tableWidth: max(widths.reduce(0, +), w), mode: .scrolls)
    }

    /// If a column boundary lands just inside the right edge, the next column shows as a sliver (or not at
    /// all) and the table reads as finished.
    static func applyPeek(_ widths: inout [CGFloat], natural: [CGFloat], comfort: [CGFloat], viewport w: CGFloat) {
        var x: CGFloat = 0
        for k in widths.indices {
            if x + widths[k] > w {
                let visible = w - x
                guard k >= 1, visible < peekMin else { return }
                let j = k - 1
                let lessText = widths.indices.filter { $0 != j && natural[$0] <= natural[j] }.map { widths[$0] }.max() ?? 0
                let give = min(peekMin - visible, widths[j] - max(comfort[j], lessText))
                if give > 0 { widths[j] -= give }
                return
            }
            x += widths[k]
        }
    }

    /// Streaming stability: column widths only grow while a table streams in (a later row cannot make an
    /// earlier column jump narrower).
    static func applyingStreamingFloor(_ plan: Plan, previous: [CGFloat]?, availableWidth: CGFloat) -> Plan {
        guard let previous, previous.count == plan.widths.count, !plan.widths.isEmpty else { return plan }
        var widths = zip(plan.widths, previous).map { max($0, $1) }
        if plan.mode != .scrolls {
            var over = widths.reduce(0, +) - max(availableWidth, plan.widths.reduce(0, +))
            while over >= 0.5 {
                guard let i = widths.indices.max(by: { (widths[$0] - plan.widths[$0]) < (widths[$1] - plan.widths[$1]) }),
                      widths[i] - plan.widths[i] > 0 else { break }
                let take = min(over, widths[i] - plan.widths[i])
                widths[i] -= take
                over -= take
            }
        }
        return Plan(widths: widths, tableWidth: max(widths.reduce(0, +), availableWidth), mode: plan.mode)
    }
}
// END TableColumnPlanner

// BEGIN TableLayoutWidthCache
/// When a table layout computed at one width may be served for another.
enum TableLayoutReuse {
    /// Widths differing by at most this much share a layout.
    static let tolerance: CGFloat = 2

    static func canReuse(layoutWidth: CGFloat, layoutTableWidth: CGFloat, for width: CGFloat) -> Bool {
        guard abs(layoutWidth - width) <= tolerance else { return false }
        let fitItsWidth = layoutTableWidth <= layoutWidth + 0.5
        return !(fitItsWidth && layoutTableWidth > width + 0.5)
    }
}

/// Layouts of one table at a few widths, oldest evicted first.
struct TableWidthCache<Value> {
    struct Entry {
        let width: CGFloat
        let tableWidth: CGFloat
        let value: Value
    }
    let capacity: Int
    private(set) var entries: [Entry] = []

    init(capacity: Int) { self.capacity = capacity }

    /// The entry closest to `width` that may be reused there.
    func lookup(_ width: CGFloat) -> Value? {
        entries
            .filter { TableLayoutReuse.canReuse(layoutWidth: $0.width, layoutTableWidth: $0.tableWidth, for: width) }
            .min { abs($0.width - width) < abs($1.width - width) }?
            .value
    }

    mutating func store(width: CGFloat, tableWidth: CGFloat, value: Value) {
        entries.removeAll { abs($0.width - width) < 0.5 }
        entries.append(Entry(width: width, tableWidth: tableWidth, value: value))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    mutating func removeAll() { entries.removeAll() }
}
// END TableLayoutWidthCache
