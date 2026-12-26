import SwiftUI
import UIKit

/// A display policy only. The transcript, indexed content, model input and
/// text copied to the pasteboard keep the original string.
enum PsycheTextBudget {
    static func needsReader(_ text: String) -> Bool {
        let length = text.utf8.count
        guard length >= 3_072 else { return false }
        if length > 64 * 1024 { return true }
        var run = 0, line = 0
        for byte in text.utf8 {
            if byte == 10 || byte == 13 { line = 0 } else { line += 1 }
            // CJK has natural break opportunities. Count uninterrupted
            // ASCII separately from the total size of a single line.
            if byte > 32 && byte < 127 { run += 1 } else { run = 0 }
            if run >= 3_072 || line >= 12 * 1024 { return true }
        }
        return false
    }

    static func parsed(_ text: String) -> MarkdownContent? {
        needsReader(text) ? nil : MarkdownContent(prepareMarkdownForRender(text))
    }

    static func preview(_ text: String) -> String {
        let start = text.prefix(240).trimmingCharacters(in: .whitespacesAndNewlines)
        let end = text.suffix(80).trimmingCharacters(in: .whitespacesAndNewlines)
        return start + "\n…\n" + end
    }

    static func sections(_ text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(start, offsetBy: 1_536, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex, let newline = text[start..<end].suffix(256).lastIndex(of: "\n") {
                end = text.index(after: newline)
            }
            result.append(start..<end)
            start = end
        }
        return result
    }
}

struct PsycheLongMessage: View {
    let text: String
    var outgoing = false
    private struct ReadingCopy: Identifiable {
        let id = UUID()
        let text: String
    }
    @State private var reading: ReadingCopy?
    @Environment(\.chatSnapshotRendering) private var exporting

    var body: some View {
        if exporting {
            // Export all sections without constructing a single large TextKit run.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(PsycheTextBudget.sections(text), id: \.lowerBound) { range in
                    Text(verbatim: String(text[range]))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                Text(verbatim: PsycheTextBudget.preview(text))
                    .font(.system(.callout, design: .monospaced)).lineLimit(6)
                    .truncationMode(.middle)
                Button {
                    reading = ReadingCopy(text: text)
                } label: {
                    HStack(spacing: 6) {
                        PsycheIconView(systemName: "doc.text", size: 15)
                        Text("Read full message").font(.callout.weight(.medium))
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))
                            .font(.caption).monospacedDigit()
                        PsycheIconView(systemName: "chevron.right", size: 11)
                    }
                    .foregroundStyle(outgoing ? Color.white : ChatColors.accent)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sheet(item: $reading) { PsycheMessageReader(text: $0.text) }
            }
        }
    }
}

private struct PsycheMessageReader: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var sections: [Range<String.Index>] = []
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if sections.isEmpty {
                    ProgressView().padding()
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.lowerBound) { range in
                            Text(verbatim: String(text[range]))
                                .textSelection(.enabled)
                                .font(.system(.body, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Full message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        PsycheIconView(systemName: copied ? "checkmark" : "doc.on.doc", size: 18)
                    }
                    .accessibilityLabel(copied ? Text("Copied") : Text("Copy full message"))
                }
            }
            .task {
                let source = text
                let pages = await Task.detached(priority: .userInitiated) {
                    PsycheTextBudget.sections(source)
                }.value
                if !Task.isCancelled { sections = pages }
            }
        }
    }
}
