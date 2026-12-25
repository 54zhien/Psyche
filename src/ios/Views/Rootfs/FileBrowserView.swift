//
//  FileBrowserView.swift
//  PsycheApp
//
//  File browser for exploring and exporting files from the rootfs
//

import SwiftUI
import SwiftCSV
import UIKit
import QuickLook
import WebKit
import FileProvider

enum FileSortKey: String, CaseIterable, Identifiable {
    case name
    case modified
    case size
    case kind

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .name: return "Name"
        case .modified: return "Date Modified"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

struct FileBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var viewModel: FileBrowserViewModel
    @AppStorage("fileBrowser.sortKey") private var sortKeyRaw: String = FileSortKey.name.rawValue
    @AppStorage("fileBrowser.sortAscending") private var sortAscending: Bool = true
    @AppStorage("fileBrowser.foldersFirst") private var foldersFirst: Bool = true
    /// Show files whose name starts with `.` (and macOS-flagged hidden
    /// items). Off by default so the listing matches typical Unix `ls`
    /// behaviour; persisted across app launches via UserDefaults.
    /// (T-hidden-files 74b70818)
    @AppStorage("fileBrowser.showHidden") private var showHidden: Bool = false
    @State private var exportingFile: FileItem?
    @State private var showExportSheet = false
    @State private var previewingFile: FileItem?
    @State private var showImportPicker = false
    @State private var itemToDelete: FileItem?
    @State private var moveOrCopyItem: FileItem?
    @State private var moveOrCopyMode: MoveOrCopyMode = .move
    @State private var successMessage = ""
    @State private var showSuccess = false
    /// Lightweight "Copied" toast for Copy Absolute Path. Separate from
    /// `showSuccess` (which drives a blocking .alert for move/copy-to); this
    /// is a self-dismissing capsule. [T-ios-copy-abs-path-copied-toast]
    @State private var copiedToast = false
    /// [T-browser-download-ux-v2] Filename to scroll to and briefly highlight
    /// after the first listing loads (downloads panel "Show in Files").
    private let highlightFileName: String?
    private let showsCloseButton: Bool
    private let usesCompactBreadcrumb: Bool
    @State private var highlightActive = false
    @State private var didLocateHighlight = false

    enum MoveOrCopyMode { case move, copy }

    init(rootPath: URL? = nil, initialPath: URL? = nil, rootLabel: String? = nil,
         highlightFileName: String? = nil, showsCloseButton: Bool = true, usesCompactBreadcrumb: Bool = false) {
        let path = rootPath ?? RootfsManager.shared.rootfsPath
        self.highlightFileName = highlightFileName
        self.showsCloseButton = showsCloseButton
        self.usesCompactBreadcrumb = usesCompactBreadcrumb
        _viewModel = StateObject(wrappedValue: FileBrowserViewModel(rootPath: path, initialPath: initialPath, rootLabel: rootLabel))
    }

    private var breadcrumb: some View {
        FileBrowserBreadcrumb(
            components: viewModel.pathComponents,
            compact: usesCompactBreadcrumb,
            onNavigate: { viewModel.navigateToPathComponent(at: $0) },
            onBack: { viewModel.goBack() },
            onCopyPath: {
                UIPasteboard.general.string = viewModel.currentDisplayPath
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showCopiedToast()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // File list
            if viewModel.isLoading && viewModel.items.isEmpty {
                Spacer()
                ProgressView("Loading...")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                Spacer()
            } else if let failure = viewModel.loadFailure {
                FileBrowserLoadError(message: failure, retry: viewModel.loadItems)
            } else if viewModel.items.isEmpty {
                Spacer()
                VStack(spacing: PsycheSpacing.md) {
                    Image(systemName: "folder")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                    Text("Empty folder")
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .padding(.horizontal, PsycheSpacing.lg)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(viewModel.items) { item in
                            FileBrowserRow(item: item, viewModel: viewModel, itemToDelete: $itemToDelete) {
                                if item.isUnavailableLink {
                                    viewModel.errorMessage = AppLocalized("Link destination is unavailable.")
                                    viewModel.showError = true
                                } else if item.isDirectory {
                                    viewModel.navigateTo(item)
                                } else {
                                    previewingFile = item
                                }
                            } onExport: {
                                exportingFile = item
                                showExportSheet = true
                            } onMove: {
                                moveOrCopyItem = item
                                moveOrCopyMode = .move
                            } onCopy: {
                                moveOrCopyItem = item
                                moveOrCopyMode = .copy
                            } onCopiedPath: {
                                showCopiedToast()
                            }
                            .id(item.id)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .overlay {
                                if highlightActive && item.name == highlightFileName {
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .strokeBorder(PsycheColors.textAccent, lineWidth: 2)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(PsycheColors.bgCanvas)
                    // Keep the outgoing list mounted until the next folder is ready.
                    // Never allow its rows to act on the new directory.
                    .disabled(viewModel.isLoading)
                    .allowsHitTesting(!viewModel.isLoading)
                    .accessibilityHidden(viewModel.isLoading)
                    .overlay { if viewModel.isLoading { FileBrowserPendingIndicator() } }
                    .onAppear { locateHighlightTarget(proxy: proxy) }
                    .onChange(of: viewModel.items.map(\.name)) { _ in
                        locateHighlightTarget(proxy: proxy)
                    }
                }
            }
        }
        .background(PsycheColors.bgCanvas)
        .safeAreaInset(edge: .top, spacing: 0) { breadcrumb }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        // [T-ios-copy-abs-path-copied-toast] Self-dismissing "Copied" capsule.
        .overlay(alignment: .bottom) {
            if copiedToast {
                PsycheLabel(AppLocalized("Copied"), icon: .checkCircleFilled, iconSize: 16)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .padding(.bottom, PsycheSpacing.xxxl)
                    .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: copiedToast)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
            // T-hidden-files a3e7f1d0: trailing toolbar collapsed to a
            // single ⋯ menu. Previously surfaced Sort / Import (+) /
            // Parent-dir (up.doc) as three separate buttons; users
            // ignored the menu icon, accidentally tapped Import while
            // trying to switch sort, etc. All functional actions now live
            // under one entry point so the chrome stays consistent with
            // the rest of the app's "... overflow" pattern.
            ToolbarItem(placement: .navigationBarTrailing) {
                moreMenu
            }
        }
        .sheet(isPresented: $showExportSheet) {
            if let file = exportingFile {
                DocumentExportView(fileURL: file.url)
            }
        }
        .alert("Error", isPresented: $viewModel.showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage)
        }
        .alert(
            "Delete \"\(itemToDelete?.name ?? "")\"?",
            isPresented: Binding(
                get: { itemToDelete != nil },
                set: { if !$0 { itemToDelete = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let item = itemToDelete {
                    viewModel.deleteItem(item)
                    itemToDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { itemToDelete = nil }
        } message: {
            if itemToDelete?.isSymlink == true {
                Text("Only the link will be deleted. Its destination will be kept.")
            } else {
                Text("\(itemToDelete?.formattedSize ?? "") · This action cannot be undone.")
            }
        }
        .sheet(item: $previewingFile) { file in
            FilePreviewSheet(item: file)
        }
        .sheet(isPresented: $showImportPicker) {
            FileImportPicker { urls in
                viewModel.importFiles(urls)
            }
        }
        .sheet(item: $moveOrCopyItem) { item in
            let psychePath = viewModel.rootPath.appendingPathComponent("var/psyche")
            let initial = FileManager.default.fileExists(atPath: psychePath.path) ? psychePath : nil
            NavigationStack {
                DirectoryPickerView(
                    rootPath: viewModel.rootPath,
                    rootLabel: viewModel.rootLabel,
                    initialPath: initial,
                    excludedURL: item.url,
                    title: moveOrCopyMode == .move ? "Move to…" : "Copy to…"
                ) { destinationDir in
                    let destName = viewModel.displayPath(for: destinationDir)
                    if moveOrCopyMode == .move {
                        if viewModel.moveItem(item, to: destinationDir) {
                            successMessage = "Moved \"\(item.name)\" to \(destName)"
                            showSuccess = true
                        }
                    } else {
                        if viewModel.copyItem(item, to: destinationDir) {
                            successMessage = "Copied \"\(item.name)\" to \(destName)"
                            showSuccess = true
                        }
                    }
                    moveOrCopyItem = nil
                    viewModel.loadItems()
                }
            }
        }
        .alert("Done", isPresented: $showSuccess) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(successMessage)
        }
        .modifier(SortSyncModifier(
            sortKeyRaw: sortKeyRaw,
            sortAscending: sortAscending,
            foldersFirst: foldersFirst,
            showHidden: showHidden,
            apply: syncSort
        ))
    }

    private var currentSortKey: FileSortKey {
        FileSortKey(rawValue: sortKeyRaw) ?? .name
    }

    /// Show the "Copied" toast and auto-dismiss it after ~1.5s.
    /// [T-ios-copy-abs-path-copied-toast]
    private func showCopiedToast() {
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedToast = false
        }
    }

    /// [T-browser-download-ux-v2] Scroll to `highlightFileName` once the
    /// listing contains it, then flash the row background and let it fade.
    /// One-shot: later listing refreshes (sort changes, edits) don't re-jump.
    private func locateHighlightTarget(proxy: ScrollViewProxy) {
        guard let target = highlightFileName, !didLocateHighlight,
              let item = viewModel.items.first(where: { $0.name == target }) else { return }
        didLocateHighlight = true
        DispatchQueue.main.async {
            withAnimation(PsycheMotion.resolved(.easeInOut(duration: 0.3), reduceMotion: reduceMotion)) {
                proxy.scrollTo(item.id, anchor: .center)
                highlightActive = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                withAnimation(PsycheMotion.resolved(.easeOut(duration: 0.6), reduceMotion: reduceMotion)) { highlightActive = false }
            }
        }
    }

    private func syncSort() {
        let listingChanged = viewModel.showHidden != showHidden
        viewModel.showHidden = showHidden
        viewModel.updateSort(key: currentSortKey, ascending: sortAscending, foldersFirst: foldersFirst)
        // Toggling showHidden changes which entries appear in the listing,
        // not just the sort order — reload from disk so newly-included /
        // newly-excluded dotfiles surface immediately.
        if listingChanged {
            viewModel.loadItems()
        }
    }

    /// Trailing-toolbar `⋯` menu. Holds every functional action so the
    /// toolbar stays at one entry point. Order: navigation (go-to-parent
    /// when applicable) → create/import → display options (sort, hidden
    /// files). T-hidden-files a3e7f1d0.
    private var moreMenu: some View {
        Menu {
            if viewModel.canGoBack {
                Button {
                    viewModel.goBack()
                } label: {
                    PsycheLabel("Go to Parent Folder", icon: .docUpload)
                }
                Divider()
            }
            Button {
                showImportPicker = true
            } label: {
                PsycheLabel("Import File", icon: .plus)
            }
            Divider()
            Picker(selection: $sortKeyRaw) {
                ForEach(FileSortKey.allCases) { key in
                    Text(key.label).tag(key.rawValue)
                }
            } label: {
                Text("Sort By")
            }
            Button {
                sortAscending.toggle()
            } label: {
                PsycheLabel(
                    sortAscending ? "Ascending" : "Descending",
                    icon: sortAscending ? .arrowUp : .arrowDown
                )
            }
            Toggle(isOn: $foldersFirst) {
                PsycheLabel("Folders First", icon: .navFiles)
            }
            Toggle(isOn: $showHidden) {
                PsycheLabel(
                    showHidden ? "Hide Hidden Files" : "Show Hidden Files",
                    icon: showHidden ? .eyeSlash : .eye
                )
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
        }
        .accessibilityLabel(Text("More options"))
    }
}

private struct SortSyncModifier: ViewModifier {
    let sortKeyRaw: String
    let sortAscending: Bool
    let foldersFirst: Bool
    let showHidden: Bool
    let apply: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: apply)
            .onChange(of: sortKeyRaw) { _ in apply() }
            .onChange(of: sortAscending) { _ in apply() }
            .onChange(of: foldersFirst) { _ in apply() }
            .onChange(of: showHidden) { _ in apply() }
    }
}

// MARK: - File Preview

private enum RichPreviewKind {
    case markdown
    case html
    case text
    case quickLook
    case info
}

private func richPreviewKind(for item: FileItem) -> RichPreviewKind {
    if item.isDirectory { return .info }
    let url = item.isSymlink ? item.url.resolvingSymlinksInPath() : item.url
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "md", "markdown", "mdown", "mkd":
        return .markdown
    case "html", "htm", "xhtml":
        return .html
    case "txt", "log", "json", "xml", "yaml", "yml", "toml", "ini", "conf", "cfg",
         "sh", "bash", "zsh", "fish", "py", "rb", "js", "mjs", "cjs", "ts", "tsx",
         "jsx", "swift", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "m", "mm",
         "go", "rs", "java", "kt", "kts", "gradle", "groovy", "scala", "clj",
         "php", "pl", "lua", "r", "sql", "css", "scss", "less", "vue", "svelte",
         "dart", "ex", "exs", "erl", "hs", "ml", "fs", "fsx", "csv", "tsv",
         "env", "dockerfile", "makefile", "mk", "cmake", "patch", "diff":
        return .text
    default:
        // Files with no extension often are text (Dockerfile, Makefile, README, LICENSE).
        if ext.isEmpty {
            let name = url.lastPathComponent.lowercased()
            if ["dockerfile", "makefile", "readme", "license", "licence",
                "changelog", "authors", "copying", "notice", "todo"].contains(name) {
                return .text
            }
        }
        if QLPreviewController.canPreview(url as NSURL) {
            return .quickLook
        }
        return .info
    }
}

private struct FilePreviewSheet: View {
    let item: FileItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(item.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        let resolved = item.isSymlink ? item.url.resolvingSymlinksInPath() : item.url
        switch richPreviewKind(for: item) {
        case .markdown:
            MarkdownFilePreview(url: resolved, item: item)
        case .html:
            HTMLFilePreview(url: resolved)
        case .text:
            TextFilePreview(url: resolved, item: item)
        case .quickLook:
            QuickLookPreview(url: resolved)
        case .info:
            FileInfoView(item: item)
        }
    }
}

// MARK: - Markdown preview (reuses Chat's SelectableMarkdownView)

private struct MarkdownFilePreview: View {
    let url: URL
    let item: FileItem
    @State private var loadState: LoadState = .loading
    @State private var renderMode: Mode = .rendered

    enum Mode { case rendered, source }
    enum LoadState {
        case loading
        case loaded(String)
        case failed(String)
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                FileLoadErrorView(item: item, message: msg)
            case .loaded(let text):
                ScrollView {
                    Group {
                        if renderMode == .rendered {
                            SelectableMarkdownView(markdown: text)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                        } else {
                            Text(text)
                                .font(PsycheTypography.code)
                                .foregroundStyle(PsycheColors.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(PsycheSpacing.lg)
                        }
                    }
                }
            }
        }
        .toolbar {
            if case .loaded = loadState {
                ToolbarItem(placement: .topBarLeading) {
                    // Single toggle button, NOT a segmented Picker.
                    //
                    // A `.segmented` Picker asks for the width of all its
                    // segments, but a toolbar item on iOS 26's Liquid Glass
                    // bar is laid out as one round glass button. The control
                    // got squeezed into that circular slot and drew both
                    // segments on top of each other — the reported "two
                    // overlapping, distorted icons" (screenshot
                    // /tmp/md_preview_toggle_bug.jpg), not an animation stuck
                    // mid-transition.
                    //
                    // A plain Button showing ONE icon is what a toolbar slot
                    // is shaped for, and it matches the icon-swap toggles
                    // used elsewhere in the app. The icon shows the mode you
                    // will switch TO, which is the convention for a toggle
                    // that has no separate label.
                    Button {
                        renderMode = (renderMode == .rendered) ? .source : .rendered
                    } label: {
                        PsycheIconView(renderMode == .rendered ? .code : .docRichtext, size: 17)
                    }
                    .accessibilityLabel(renderMode == .rendered
                                        ? Text("Show Source")
                                        : Text("Show Rendered"))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let url = self.url
        let result: LoadState = await Task.detached(priority: .userInitiated) {
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
                return .loaded(text)
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
        if case .loaded(let text) = result {
            // Rough pre-render formula count so we can correlate the
            // MathRenderScheduler burst log below with a specific file
            // when triaging slow previews.
            let inlineDollars = text.reduce(0) { $0 + ($1 == "$" ? 1 : 0) }
            let blockMarkers = text.components(separatedBy: "$$").count / 2
            let inlineApprox = max(0, inlineDollars - blockMarkers * 2) / 2
            AppLogger(category: "MdFilePreview").info("[MdPreview] open file=\(url.lastPathComponent) bytes=\(text.utf8.count) ~inline=\(inlineApprox) ~block=\(blockMarkers)")
        }
        await MainActor.run { self.loadState = result }
    }
}

// MARK: - HTML preview (WKWebView loading the local file)

private struct HTMLFilePreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // [T-ios-psycheurl-cross-session-isolation] Bind psyche:// to the session
        // that owns the previewed file (when it lives under one); there is no
        // shared handler and no cross-session fallback any more.
        let sessionId = PsycheURLScope.sessionId(containing: url, under: AIChatViewModel.psychePersistentBase)
        config.setURLSchemeHandler(PsycheURLSchemeHandler(sessionId: sessionId), forURLScheme: "psyche")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Plain text / source code preview

private struct DelimitedTable {
    let rows: [[String]]
    let widths: [CGFloat]
    let partial: Bool

    static func parse(_ text: String, fileExtension ext: String, truncated: Bool) -> Self? {
        guard ext == "csv" || ext == "tsv", !text.isEmpty else { return nil }
        let columnLimit = 64
        let rowLimit = 1000
        guard let parsed = try? EnumeratedCSV(string: text, delimiter: ext == "tsv" ? .tab : .comma,
                                              loadColumns: false, rowLimit: rowLimit + 2) else { return nil }
        // Enumerated rows preserve duplicate/blank headings and source order.
        // A byte-limited read may end halfway through the last record.
        var rows = [parsed.header] + parsed.rows
        if truncated && rows.count <= rowLimit + 1 { rows.removeLast() }
        guard !rows.isEmpty, let widest = rows.map(\.count).max(), widest > 1 else { return nil }
        let partial = truncated || rows.count > rowLimit + 1 || widest > columnLimit
        rows = rows.prefix(rowLimit + 1).map { Array($0.prefix(columnLimit)) }
        var widths = [CGFloat](repeating: 88, count: min(widest, columnLimit))
        for row in rows.prefix(50) {
            for (column, value) in row.enumerated() {
                let units = value.unicodeScalars.prefix(28).reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
                widths[column] = max(widths[column], min(244, 24 + CGFloat(units) * 8))
            }
        }
        return Self(rows: rows, widths: widths, partial: partial)
    }
}

private struct DelimitedTablePreview: View {
    let table: DelimitedTable
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 42

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        row(0)
                            .background(Color(uiColor: .secondarySystemBackground))
                        Divider()
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(1..<table.rows.count, id: \.self) { index in
                                    row(index)
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(width: max(proxy.size.width, table.widths.reduce(0, +)),
                           height: proxy.size.height, alignment: .topLeading)
                }
            }
            if table.partial {
                Text("Showing a partial table")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    private func row(_ index: Int) -> some View {
        let values = table.rows[index]
        return HStack(spacing: 0) {
            ForEach(table.widths.indices, id: \.self) { column in
                let value = column < values.count ? values[column] : ""
                Text(verbatim: value)
                    .font(.subheadline.weight(index == 0 ? .semibold : .regular))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(width: table.widths[column], height: rowHeight, alignment: .leading)
                    .overlay(alignment: .trailing) { Divider() }
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Copy") { UIPasteboard.general.string = value }
                    } preview: {
                        Text(verbatim: String(value.prefix(1000))).padding().frame(maxWidth: 320)
                    }
            }
        }
    }
}

private struct TextFilePreview: View {
    let url: URL
    let item: FileItem
    @State private var loadState: LoadState = .loading
    @State private var showSource = false

    private enum LoadState {
        case loading
        case loaded(String, DelimitedTable?, truncated: Bool)
        case failed(String)
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                FileLoadErrorView(item: item, message: msg)
            case .loaded(let text, let table, let truncated):
                if let table, !showSource {
                    DelimitedTablePreview(table: table)
                } else {
                    ScrollView(.vertical) {
                        Text(text.isEmpty ? " " : text)
                            .font(PsycheTypography.code)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .textSelection(.enabled)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(PsycheSpacing.lg)
                        if truncated {
                            Text("Showing the first 2 MB").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .toolbar {
            if case .loaded(_, .some, _) = loadState {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSource.toggle() } label: {
                        PsycheIconView(systemName: showSource ? "tablecells" : "chevron.left.forwardslash.chevron.right")
                    }
                    .accessibilityLabel(showSource ? Text("Show Rendered") : Text("Show Source"))
                }
            }
        }
        .task(id: url) {
            let source = url
            let result = await Task.detached(priority: .userInitiated) { () -> LoadState in
                do {
                    let handle = try FileHandle(forReadingFrom: source)
                    defer { try? handle.close() }
                    let limit = 2 * 1024 * 1024
                    let data = try handle.read(upToCount: limit + 1) ?? Data()
                    let truncated = data.count > limit
                    let prefix = data.prefix(limit)
                    // A UTF-8 scalar can span the preview boundary.
                    let text = String(data: prefix, encoding: .utf8)
                        ?? (truncated ? String(decoding: prefix, as: UTF8.self) : String(data: prefix, encoding: .isoLatin1))
                        ?? ""
                    let table = DelimitedTable.parse(text, fileExtension: source.pathExtension.lowercased(), truncated: truncated)
                    return .loaded(text, table, truncated: truncated)
                } catch {
                    return .failed(error.localizedDescription)
                }
            }.value
            guard !Task.isCancelled else { return }
            showSource = false
            loadState = result
        }
    }
}

private struct FileLoadErrorView: View {
    let item: FileItem
    let message: String

    var body: some View {
        VStack(spacing: PsycheSpacing.md) {
            PsycheIconView(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)
            Text("Could not read file")
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
            Text(message)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, PsycheSpacing.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PsycheColors.bgCanvas)
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

private struct FileInfoView: View {
    let item: FileItem

    private var fileAttributes: [(String, String)] {
        let fm = FileManager.default
        var rows: [(String, String)] = []
        rows.append(("Name", item.name))
        rows.append(("Size", item.formattedSize))

        let ext = item.url.pathExtension
        if !ext.isEmpty {
            rows.append(("Type", ext.uppercased()))
        }

        if let attrs = try? fm.attributesOfItem(atPath: item.url.path) {
            if let created = attrs[.creationDate] as? Date {
                rows.append(("Created", Self.dateFormatter.string(from: created)))
            }
            if let modified = attrs[.modificationDate] as? Date {
                rows.append(("Modified", Self.dateFormatter.string(from: modified)))
            }
        }

        rows.append(("Path", item.url.path))
        return rows
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        List {
            Section {
                VStack(spacing: PsycheSpacing.md) {
                    PsycheFileTypeIconView(fileName: item.name, isDirectory: item.isDirectory, size: 36)
                        .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
                        .accessibilityHidden(true)
                    Text("Preview not available")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, PsycheSpacing.xxl)
                .sessionMenuRow()
            }

            Section {
                ForEach(fileAttributes, id: \.0) { key, value in
                    HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                        Text(key)
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .frame(width: 80, alignment: .leading)
                        Text(value)
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .textSelection(.enabled)
                    }
                    .sessionMenuRow()
                }
            } header: {
                Text("File Info")
                    .settingsSectionHeading()
            }
        }
        .sessionMenuCanvas()
    }
}

// MARK: - File browser navigation

/// Shared by the browser and destination picker so both retain the same
/// logical path, including paths that pass through a mounted folder.
struct FileBrowserBreadcrumb: View {
    let components: [String]
    var compact = false
    let onNavigate: (Int) -> Void
    let onBack: () -> Void
    var onCopyPath: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousDepth = 0
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: compact ? 11 : 13, style: .continuous)
    }

    var body: some View {
        HStack(spacing: 12) {
            if components.count > 1 {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 38)
                        .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: false))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PathPressStyle())
                .accessibilityLabel(Text("Go to Parent Folder"))
                .accessibilityIdentifier("files.path.back")
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(components.indices, id: \.self) { index in
                            segment(index)
                                .id(index)
                        }
                    }
                    .padding(.vertical, compact ? 3 : 6)
                    .padding(.horizontal, 3)
                }
                .onAppear {
                    previousDepth = components.count
                    if let last = components.indices.last { proxy.scrollTo(last, anchor: .trailing) }
                }
                .onChange(of: components.count) { depth in
                    defer { previousDepth = depth }
                    // Popping already clamps the scroll position. Re-targeting the
                    // outgoing glass surface in that transaction causes a flash.
                    guard depth > previousDepth, depth > 1 else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        proxy.scrollTo(depth - 1, anchor: .trailing)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    // The glass and scroll ID stay mounted as a parent becomes current.
    // Only parents navigate. Copying the current path requires a long press.
    private func segment(_ index: Int) -> some View {
        let current = index == components.count - 1
        let name = components[index]
        let label = HStack(spacing: 6) {
            if index == 0 {
                Image(systemName: "folder").accessibilityHidden(true)
            }
            Text(verbatim: name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220)
        }
        .font(PsycheTypography.labelMedium)
        .foregroundStyle(current ? PsycheColors.textPrimary : PsycheColors.textSecondary)
        .padding(.horizontal, 14)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())

        return ZStack {
            if current {
                label
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: name))
                    .accessibilityAddTraits([.isSelected, .isStaticText])
                    .accessibilityIdentifier("files.path.current")
                    .contextMenu {
                        if let onCopyPath {
                            Button(action: onCopyPath) { Label("Copy Absolute Path", systemImage: "doc.on.doc") }
                        }
                    }
                    .accessibilityActions {
                        if let onCopyPath { Button("Copy Absolute Path", action: onCopyPath) }
                    }
            } else {
                Button { onNavigate(index) } label: { label }
                    .buttonStyle(PathPressStyle())
                    .accessibilityLabel(Text(verbatim: name))
                    .accessibilityIdentifier("files.path.\(index)")
            }
        }
        .background {
            Color.clear
                .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: false))
                .padding(.vertical, 3)
        }
    }

    private struct PathPressStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        }
    }
}

struct FileBrowserPendingIndicator: View {
    @State private var visible = false
    var body: some View {
        ProgressView("Loading...")
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(visible ? 1 : 0)
            .task {
                do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
                visible = true
            }
    }
}

struct FileBrowserLoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)
            Text("Unable to load folder")
                .font(PsycheTypography.titleSmall)
            Text(verbatim: message)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
            Button(action: retry) {
                Text("Try Again")
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .modifier(PsycheFloatingGlassSurface(shape: Capsule(), tint: PsycheColors.glassButtonTint))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - File Browser Row (with per-row delete confirmation)

private struct FileBrowserRow: View {
    let item: FileItem
    @ObservedObject var viewModel: FileBrowserViewModel
    @Binding var itemToDelete: FileItem?
    let onTap: () -> Void
    let onExport: () -> Void
    let onMove: () -> Void
    let onCopy: () -> Void
    /// Called after the guest path is placed on the clipboard, so the parent
    /// can show the "Copied" toast. [T-ios-copy-abs-path-copied-toast]
    var onCopiedPath: () -> Void = {}

    @State private var showAddWebApp = false

    private var isHTML: Bool {
        guard !item.isDirectory else { return false }
        let ext = (item.name as NSString).pathExtension.lowercased()
        return ext == "html" || ext == "htm"
    }

    var body: some View {
        FileItemRow(item: item, onTap: onTap, onExport: onExport)
            .contextMenu {
                Button {
                    // [T-ios-file-context-copy-abs-path] Copy the file's guest
                    // absolute path (e.g. /var/psyche/workspace/.../L3_0001.png)
                    // to the system clipboard. displayPath() is the same
                    // host-URL → guest-path mapping the breadcrumb uses, so we
                    // reuse it instead of reconstructing the path by hand.
                    UIPasteboard.general.string = viewModel.displayPath(for: item.url)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onCopiedPath()
                } label: {
                    PsycheLabel(AppLocalized("Copy Absolute Path"), icon: .copy)
                }
                Button { onCopy() } label: {
                    PsycheLabel("Copy to…", icon: .copy)
                }
                Button { onMove() } label: {
                    PsycheLabel("Move to…", icon: .navFiles)
                }
                Divider()
                if !item.isDirectory && !item.isUnavailableLink {
                    Button { onExport() } label: {
                        PsycheLabel("Export", icon: .share)
                    }
                    if isHTML {
                        // WebApp entry point — file browser surfaces both
                        // shared and mounted folders, so this single hook
                        // covers two of the three required entry points.
                        Button {
                            showAddWebApp = true
                        } label: {
                            PsycheLabel("Add to Home Screen", icon: .rectangleStackBadgePlus)
                        }
                    }
                }
                Button(role: .destructive) {
                    itemToDelete = item
                } label: {
                    PsycheLabel("Delete", icon: .trash)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    itemToDelete = item
                } label: {
                    PsycheLabel("Delete", icon: .trash)
                }
            }
            .sheet(isPresented: $showAddWebApp) {
                // The browser exposes already-resolved host URLs via
                // FileItem.url, so we hand the URL straight to the sheet
                // without going through psyche:// resolution.
                WebAppAddToHomeSheet(htmlURL: item.url, sourceSessionId: nil)
            }
    }
}

// MARK: - File Item Row

struct FileItemRow: View {
    let item: FileItem
    let onTap: () -> Void
    let onExport: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var iconSize: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder" : item.iconName)
                        .font(.system(size: iconSize, weight: .regular))
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .frame(width: iconSize + 10)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.name)
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            if item.isSymlink {
                                if item.isUnavailableLink {
                                    HStack(spacing: 3) {
                                        Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                                        Text("Unavailable link")
                                    }
                                    .foregroundStyle(PsycheColors.statusWarningText)
                                } else {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.caption.weight(.medium))
                                        .accessibilityLabel(Text("Symbolic link"))
                                }
                            }
                            if !item.isDirectory {
                                Text(verbatim: item.formattedSize).monospacedDigit()
                            }
                            if item.modificationDate != nil {
                                Text(verbatim: item.formattedDate)
                            }
                        }
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if item.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PsycheColors.iconDisclosure)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !item.isDirectory && !item.isUnavailableLink {
                Button(action: onExport) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 18))
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Export"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(PsycheColors.borderDefault, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Document Export View

/// [T-file-browser-export-share-sheet] Presents the SYSTEM share sheet for a
/// file, so the user chooses what to do (Save to Files, AirDrop, open in
/// another app, …) rather than being forced straight into the Files "save to"
/// picker. Previously this used `UIDocumentPickerViewController(forExporting:)`,
/// which can ONLY save to Files — the reported "分享按钮实际是保存" behavior.
///
/// The source lives on the rootfs/fakefs, which isn't a stable URL the share
/// extensions can read, so we stage a copy in tmp first (mirrors the old
/// export path), then hand it to `UIActivityViewController` (reusing
/// `PsycheShareSheet.sanitizedShareURL` for the ShareKit UTI crash mitigation).
struct DocumentExportView: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        // Stage a stable copy in tmp so the share target can read it.
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent(fileURL.lastPathComponent)
        try? FileManager.default.removeItem(at: staged)
        try? FileManager.default.copyItem(at: fileURL, to: staged)
        let shareURL = PsycheShareSheet.sanitizedShareURL(staged) ?? staged
        return UIActivityViewController(activityItems: [shareURL], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#Preview {
    NavigationStack {
        FileBrowserView()
    }
}
