import PDFKit
import SwiftUI
import UIKit

struct PsychePDFPreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PsychePDFCanvas(url: url)
                .navigationTitle(url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItemGroup(placement: .primaryAction) {
                        PsycheRecognitionLink(url: url)
                        ShareLink(item: url)
                    }
                }
        }
    }
}

private struct PsychePDFCanvas: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}

struct PsycheRecognitionLink: View {
    let url: URL

    var body: some View {
        NavigationLink {
            PsycheRecognitionView(url: url)
        } label: {
            Text("Recognize PDF")
        }
    }
}

// Keep one batch in memory. Reopening a previous range re-runs that range locally.
private struct PsycheRecognitionView: View {
    let url: URL
    @State private var selection = ""
    @State private var result: PsycheDocumentRecognition.Result?
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var activeID: UUID?
    @State private var copied = false
    @State private var progress = ""
    @State private var batchID = UUID()
    @State private var copying = false
    @FocusState private var editing: Bool

    var body: some View {
        List {
            Section {
                TextField("All pages or 1-3,5", text: $selection)
                    .focused($editing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(work != nil)
                    .onSubmit { run(selection) }
                if work != nil {
                    HStack {
                        ProgressView()
                        Text("Recognizing on device…").font(.subheadline)
                        Text(verbatim: progress).font(.caption.monospacedDigit())
                        Spacer()
                        Button("Cancel") { cancel() }
                    }
                } else {
                    Button("Recognize PDF") { run(selection) }
                }
            } footer: {
                Text("Text and tables are recognized on this device, up to 32 pages at a time.")
            }
            if let error {
                Text(verbatim: error).font(.callout).foregroundStyle(.red)
            }
            if let result {
                Section {
                    Button {
                        copyJSON(result)
                    } label: {
                        if copying { ProgressView() }
                        else if copied { Text("Copied") }
                        else { Text("Copy structured JSON") }
                    }
                    .disabled(copying || work != nil)
                    if let remaining = result.remainingPages {
                        Button("Recognize next pages") { run(remaining) }.disabled(work != nil)
                    }
                }
                ForEach(result.pages, id: \.number) { page in
                    PsycheRecognizedPage(page: page, total: result.pageCount)
                        .id(PageKey(batch: batchID, number: page.number))
                }
            }
        }
        .navigationTitle("Document recognition")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { cancel() }
    }

    private struct PageKey: Hashable {
        let batch: UUID
        let number: Int
    }

    private func copyJSON(_ result: PsycheDocumentRecognition.Result) {
        let id = batchID
        copying = true
        Task { @MainActor in
            defer { copying = false }
            do {
                let json = try await Task.detached(priority: .userInitiated) {
                    let encoder = JSONEncoder()
                    encoder.keyEncodingStrategy = .convertToSnakeCase
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                    return String(decoding: try encoder.encode(result), as: UTF8.self)
                }.value
                guard id == batchID, work == nil else { return }
                UIPasteboard.general.string = json
                copied = true
            } catch {
                if id == batchID { self.error = error.localizedDescription }
            }
        }
    }

    private func cancel() {
        batchID = UUID()
        activeID = nil
        work?.cancel()
        work = nil
    }

    private func run(_ pages: String) {
        guard work == nil else { return }
        editing = false
        progress = ""
        error = nil
        copied = false
        let id = UUID()
        activeID = id
        work = Task { @MainActor in
            defer {
                if activeID == id { activeID = nil; work = nil }
            }
            do {
                let batch = try await PsycheDocumentRecognition.recognize(url: url, options: .init(pages: pages)) { current, total in
                    if activeID == id { progress = "\(current) / \(total)" }
                }
                guard !Task.isCancelled, activeID == id else { return }
                selection = pages
                batchID = id
                result = batch
            } catch {
                if !Task.isCancelled && activeID == id { self.error = error.localizedDescription }
            }
        }
    }
}

private struct PsycheRecognizedPage: View {
    let page: PsycheDocumentRecognition.Page
    let total: Int
    @State private var copiedTable: Int?
    @State private var copiedText = false

    var body: some View {
        Section {
            if let failure = page.error {
                Text(verbatim: failure).foregroundStyle(.secondary).font(.caption)
            }
            if page.truncated {
                Text("This page exceeds the recognition limit. Check the original for omitted content.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !page.text.isEmpty {
                DisclosureGroup {
                    if PsycheTextBudget.needsReader(page.text) {
                        PsycheLongMessage(text: page.text)
                    } else {
                        Text(verbatim: page.text).font(.callout).textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.string = page.text
                        copiedText = true
                    } label: {
                        if copiedText { Text("Copied") } else { Text("Copy page text") }
                    }
                } label: {
                    Text("Page text")
                }
            } else if page.tables.isEmpty && page.error == nil {
                Text("No text detected").foregroundStyle(.secondary)
            }
            ForEach(page.tables.indices, id: \.self) { index in
                let table = page.tables[index]
                DisclosureGroup {
                    PsycheRecognizedTable(table: table)
                    Button {
                        UIPasteboard.general.string = PsycheRecognizedTable.tabSeparated(table)
                        copiedTable = index
                    } label: {
                        if copiedTable == index { Text("Copied") } else { Text("Copy table for spreadsheet") }
                    }
                } label: {
                    HStack {
                        if table.inferred { Text("Inferred table") } else { Text("Table") }
                        Text(verbatim: "\(index + 1) · \(table.rows) × \(table.columns)")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                Text("Page")
                Text(verbatim: "\(page.number) / \(total)")
            }
        }
    }
}

private struct PsycheRecognizedTable: View {
    let table: PsycheDocumentRecognition.Table

    var body: some View {
        let rows = Dictionary(grouping: table.cells, by: \.row)
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(rows.keys.sorted(), id: \.self) { row in
                    ZStack(alignment: .topLeading) {
                        ForEach((rows[row] ?? []).sorted { $0.column < $1.column }, id: \.column) { cell in
                            Text(verbatim: cell.text)
                                .font(.caption)
                                .lineLimit(4)
                                .padding(6)
                                .frame(width: 132 * CGFloat(min(cell.columnSpan, 12)), alignment: .leading)
                                .background(ChatColors.secondaryBg)
                                .textSelection(.enabled)
                                .offset(x: CGFloat(cell.column) * 133)
                        }
                    }
                    .frame(width: CGFloat(table.columns) * 133, alignment: .leading)
                }
            }
        }
        .frame(height: min(260, CGFloat(max(table.rows, 1)) * 52))
    }

    static func tabSeparated(_ table: PsycheDocumentRecognition.Table) -> String {
        let rows = Dictionary(grouping: table.cells, by: \.row)
        return rows.keys.sorted().map { row in
            var line = Array(repeating: "", count: table.columns)
            for cell in rows[row] ?? [] where line.indices.contains(cell.column) {
                line[cell.column] = cell.text.components(separatedBy: .newlines).joined(separator: " ")
                    .replacingOccurrences(of: "\t", with: " ")
            }
            return line.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}
