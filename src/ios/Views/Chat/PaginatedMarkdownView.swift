//
//  PaginatedMarkdownView.swift
//  Psyche
//

import SwiftUI
import UIKit

/// SwiftUI wrapper that paginates oversized markdown documents.
///
/// Behavior:
///   - `markdown.count <= paginationThreshold` → single-shot
///     `SelectableMarkdownView` inside a `ScrollView`. No segmentation
///     overhead.
///   - Otherwise → split into segments and render via `LazyVStack`.
///
/// Splitting runs once, on a background task during `.task`, so the
/// caller doesn't pay it on the main thread.
struct PaginatedMarkdownView: View {
    let markdown: String

    /// Above this character count the document is paginated.
    static let paginationThreshold: Int = 50_000

    /// Lower threshold for CJK-heavy documents.
    static let cjkPaginationThreshold: Int = 20_000

    /// CJK share above which `cjkPaginationThreshold` applies.
    static let cjkRatioTrigger: Double = 0.30

    /// The effective threshold for `text`, lowered when the document is CJK-heavy.
    static func effectiveThreshold(for text: String) -> Int {
        cjkRatio(of: text) > cjkRatioTrigger ? cjkPaginationThreshold : paginationThreshold
    }

    /// Fraction of `text` that is CJK, counted over the whole string.
    static func cjkRatio(of text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        var cjk = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v)
                || (0x3040...0x309F).contains(v)
                || (0x30A0...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
                || (0xFF00...0xFFEF).contains(v)
            {
                cjk += 1
            }
        }
        return total == 0 ? 0 : Double(cjk) / Double(total)
    }

    /// Target per-segment character count.
    static let segmentTargetSize: Int = 10_000

    @State private var segments: [Segment]? = nil

    var body: some View {
        Group {
            if markdown.count <= Self.effectiveThreshold(for: markdown) {
                ScrollView {
                    SelectableMarkdownView(markdown: markdown)
                        .padding()
                }
            } else if let segments {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(segments) { segment in
                            SelectableMarkdownView(markdown: segment.text)
                                .padding(.horizontal)
                                .padding(.vertical, 4)
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing large document…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: markdown) {
            let threshold = Self.effectiveThreshold(for: markdown)
            let ratio = Self.cjkRatio(of: markdown)
            AppLogger(category: "MarkdownPreview").info(
                "[Paginate] chars=\(markdown.count) cjk=\(String(format: "%.0f%%", ratio * 100)) "
                + "threshold=\(threshold) → \(markdown.count > threshold ? "PAGINATED" : "single-shot")"
            )
            guard markdown.count > threshold else { return }
            let target = Self.segmentTargetSize
            let split = await Task.detached(priority: .userInitiated) {
                splitMarkdownIntoSegments(markdown, targetSize: target)
                    .enumerated()
                    .map { Segment(index: $0.offset, text: $0.element) }
            }.value
            await MainActor.run {
                self.segments = split
            }
        }
    }

    /// One paginated chunk. `index` doubles as the stable identity for `ForEach` / LazyVStack reuse.
    struct Segment: Identifiable, Hashable {
        let index: Int
        let text: String
        var id: Int { index }
    }
}

// MARK: - Splitter

/// Split markdown into segments at paragraph boundaries (`\n\n`), keeping fenced code blocks (`` ``` ``
/// / `~~~`) intact even if the fence spans more than `targetSize` characters.
func splitMarkdownIntoSegments(_ markdown: String, targetSize: Int) -> [String] {
    guard markdown.count > targetSize else { return [markdown] }
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    var segments: [String] = []
    var current: [Substring] = []
    var currentLen = 0
    var inFence = false
    var fenceMarker = ""
    var sawBlankSinceContent = false

    func flush() {
        guard !current.isEmpty else { return }
        var joined = current.joined(separator: "\n")
        while joined.hasSuffix("\n") { joined.removeLast() }
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            segments.append(joined)
        }
        current = []
        currentLen = 0
        sawBlankSinceContent = false
    }

    for line in lines {
        let lineStr = String(line)
        let stripped = lineStr.drop(while: { $0 == " " || $0 == "\t" })
        if !inFence, (stripped.hasPrefix("```") || stripped.hasPrefix("~~~")) {
            inFence = true
            fenceMarker = String(stripped.prefix(3))
        } else if inFence,
                  stripped.hasPrefix(fenceMarker),
                  stripped.drop(while: { String($0) == String(fenceMarker.first!) })
                      .allSatisfy({ $0 == " " || $0 == "\t" }) {
            inFence = false
        }
        current.append(line)
        currentLen += lineStr.count + 1
        let isBlank = lineStr.allSatisfy { $0 == " " || $0 == "\t" }
        if isBlank && !inFence && !sawBlankSinceContent && currentLen >= targetSize {
            flush()
            continue
        }
        if isBlank {
            sawBlankSinceContent = true
        } else {
            sawBlankSinceContent = false
        }
    }
    flush()
    return segments
}
