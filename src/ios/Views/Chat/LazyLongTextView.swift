import SwiftUI

/// Incremental renderer for arbitrarily large plain text.
struct LazyLongTextView: View {
    let text: String
    /// Font for the rendered chunks.
    var font: Font = .body

    /// Lines per chunk.
    private static let chunkLines = 40
    /// Chunks revealed initially, before any byte clamp.
    private static let initialChunks = 5
    /// Chunks added per "Load more" / scroll-to-bottom.
    private static let batchChunks = 5
    /// Byte ceiling for the first reveal.
    private static let initialByteCap = 16 * 1024
    /// Hard cap on a single rendered line.
    private static let maxRenderedLineLength = 2000
    /// Byte ceiling for one chunk, enforced alongside `chunkLines`.
    private static let maxChunkBytes = 8 * 1024

    @State private var revealed: Int = 0
    @State private var chunks: [Chunk] = []

    private struct Chunk: Identifiable {
        let id: Int
        let text: String
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(chunks.prefix(max(revealed, 1))) { chunk in
                Text(chunk.text)
                    .font(font)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if revealed < chunks.count {
                footer
            }
        }
        .onAppear(perform: prepare)
    }

    private var footer: some View {
        let remaining = chunks.count - revealed
        let next = min(Self.batchChunks, remaining)
        return VStack(spacing: 8) {
            Text(String(format: AppLocalized("%d more sections"), remaining))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Button {
                    revealed = min(revealed + Self.batchChunks, chunks.count)
                } label: {
                    PsycheLabel(
                        String(format: AppLocalized("Load %d more lines"), next * Self.chunkLines),
                        systemName: "chevron.down",
                        iconSize: 14
                    )
                    .font(.callout.weight(.medium))
                }
                Button(AppLocalized("Load All")) {
                    revealed = chunks.count
                }
                .font(.callout.weight(.medium))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .onAppear {
            revealed = min(revealed + Self.batchChunks, chunks.count)
        }
    }

    /// Split once, on first appearance.
    private func prepare() {
        guard chunks.isEmpty else { return }
        let built = Self.chunk(text)
        chunks = built
        revealed = Self.initialReveal(built)
    }

    private static func chunk(_ text: String) -> [Chunk] {
        var lines: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.count <= maxRenderedLineLength {
                lines.append(line)
            } else {
                var idx = line.startIndex
                while idx < line.endIndex {
                    let end = line.index(idx, offsetBy: maxRenderedLineLength, limitedBy: line.endIndex) ?? line.endIndex
                    lines.append(line[idx..<end])
                    idx = end
                }
            }
        }
        if lines.isEmpty { return [] }
        var result: [Chunk] = []
        var current: [Substring] = []
        var currentBytes = 0
        var chunkStart = 0
        for (offset, line) in lines.enumerated() {
            current.append(line)
            currentBytes += line.utf8.count + 1
            let full = current.count >= chunkLines || currentBytes >= maxChunkBytes
            if full || offset == lines.count - 1 {
                result.append(Chunk(id: chunkStart, text: current.joined(separator: "\n")))
                chunkStart = offset + 1
                current.removeAll(keepingCapacity: true)
                currentBytes = 0
            }
        }
        return result
    }

    private static func initialReveal(_ chunks: [Chunk]) -> Int {
        guard !chunks.isEmpty else { return 0 }
        var count = 0
        var bytes = 0
        for chunk in chunks.prefix(initialChunks) {
            bytes += chunk.text.utf8.count
            count += 1
            if bytes >= initialByteCap { break }
        }
        return max(1, count)
    }
}
