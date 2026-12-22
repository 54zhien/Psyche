//
//  FileBrowserView.swift
//  Psyche
//

import SwiftUI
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
    /// Show files whose name starts with `.` (and macOS-flagged hidden items).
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
    /// Lightweight "Copied" toast for Copy Absolute Path.
    @State private var copiedToast = false
    /// Filename to scroll to and briefly highlight after the first listing loads (downloads panel "Show in
    /// Files").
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

    private var standardBreadcrumb: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                ForEach(viewModel.pathComponents.indices, id: \.self) { index in
                    let isCurrent = index == viewModel.pathComponents.count - 1
                    Button(action: {
                        viewModel.navigateToPathComponent(at: index)
                    }) {
                        Text(viewModel.pathComponents[index])
                            .font(PsycheTypography.labelMedium)
                            .foregroundStyle(isCurrent ? PsycheColors.textPrimary : PsycheColors.textAccent)
                            .padding(.horizontal, PsycheSpacing.sm)
                            .padding(.vertical, PsycheSpacing.xs)
                            .background(
                                isCurrent ? PsycheColors.bgGroupedSurface : PsycheColors.bgSecondary,
                                in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                            )
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    if !isCurrent {
                        PsycheIconView(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PsycheColors.iconDisclosure)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.sm)
        }
        .background(PsycheColors.bgGrouped)
        .overlay(alignment: .bottom) {
            Divider().overlay(PsycheColors.separator)
        }
    }

    private var compactBreadcrumb: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    PsycheIconView(systemName: "folder")
                        .foregroundStyle(PsycheColors.iconTertiary)
                        .accessibilityHidden(true)
                    ForEach(viewModel.pathComponents.indices, id: \.self) { index in
                        let isCurrent = index == viewModel.pathComponents.count - 1
                        if isCurrent {
                            compactPathLabel(at: index, isCurrent: true)
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button {
                                viewModel.navigateToPathComponent(at: index)
                            } label: {
                                compactPathLabel(at: index, isCurrent: false)
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                            PsycheIconView(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(PsycheColors.iconTertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    Color.clear.frame(width: 0).id("path-end").accessibilityHidden(true)
                }
                .font(PsycheTypography.labelMedium)
                .padding(.horizontal, PsycheSpacing.lg)
            }
            .onChange(of: viewModel.pathComponents) { _ in proxy.scrollTo("path-end", anchor: .trailing) }
        }
        .padding(.top, 3)
        .padding(.bottom, 5)
    }

    private func compactPathLabel(at index: Int, isCurrent: Bool) -> some View {
        Text(verbatim: viewModel.pathComponents[index])
            .font(PsycheTypography.labelMedium.monospaced())
            .foregroundStyle(isCurrent ? PsycheColors.textPrimary : PsycheColors.textSecondary)
            .lineLimit(1)
            .fixedSize()
            .frame(minHeight: 36)
            .contentShape(Rectangle())
    }

    var body: some View {
        VStack(spacing: 0) {
            if usesCompactBreadcrumb {
                compactBreadcrumb
            } else {
                standardBreadcrumb
            }

            if viewModel.isLoading {
                Spacer()
                ProgressView("Loading...")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                Spacer()
            } else if viewModel.items.isEmpty {
                Spacer()
                VStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: "folder")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(PsycheColors.iconTertiary)
                        .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)
                        .background(
                            PsycheColors.bgListIcon,
                            in: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                                .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                                .allowsHitTesting(false)
                        }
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
                                if item.isDirectory {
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
                            .listRowBackground(
                                highlightActive && item.name == highlightFileName
                                    ? PsycheColors.bgProgressTrack
                                    : PsycheColors.bgCanvas
                            )
                            .listRowSeparatorTint(PsycheColors.separator)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(PsycheColors.bgCanvas)
                    .onAppear { locateHighlightTarget(proxy: proxy) }
                    .onChange(of: viewModel.items.map(\.name)) { _ in
                        locateHighlightTarget(proxy: proxy)
                    }
                }
            }
        }
        .background(PsycheColors.bgCanvas)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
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
            Text("\(itemToDelete?.formattedSize ?? "") · This action cannot be undone.")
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
    private func showCopiedToast() {
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedToast = false
        }
    }

    /// Scroll to `highlightFileName` once the listing contains it, then flash the row background and let it
    /// fade.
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
        if listingChanged {
            viewModel.loadItems()
        }
    }

    /// Trailing-toolbar `⋯` menu.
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
            PsycheIconView(systemName: "ellipsis.circle")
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
        let sessionId = PsycheURLScope.sessionId(containing: url, under: AIChatViewModel.psychePersistentBase)
        config.setURLSchemeHandler(PsycheURLSchemeHandler(sessionId: sessionId), forURLScheme: "psyche")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Plain text / source code preview

private struct TextFilePreview: View {
    let url: URL
    let item: FileItem
    @State private var loadState: MarkdownFilePreview.LoadState = .loading

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let msg):
                FileLoadErrorView(item: item, message: msg)
            case .loaded(let text):
                ScrollView(.vertical) {
                    Text(text.isEmpty ? " " : text)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PsycheSpacing.lg)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let url = self.url
        let result: MarkdownFilePreview.LoadState = await Task.detached(priority: .userInitiated) {
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 2 * 1024 * 1024) ?? Data()
                let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
                return .loaded(text)
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
        await MainActor.run { self.loadState = result }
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
                        .background(
                            PsycheColors.bgListIcon,
                            in: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                                .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                                .allowsHitTesting(false)
                        }
                        .accessibilityHidden(true)
                    Text("Preview not available")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, PsycheSpacing.xxl)
                .psycheGroupedRow()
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
                    .psycheGroupedRow()
                }
            } header: {
                Text("File Info")
                    .settingsSectionHeading()
            }
        }
        .psycheGroupedListCanvas()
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
    /// Called after the guest path is placed on the clipboard, so the parent can show the "Copied" toast.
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
                if !item.isDirectory {
                    Button { onExport() } label: {
                        PsycheLabel("Export", icon: .share)
                    }
                    if isHTML {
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
                WebAppAddToHomeSheet(htmlURL: item.url, sourceSessionId: nil)
            }
    }
}

// MARK: - File Item Row

struct FileItemRow: View {
    let item: FileItem
    let onTap: () -> Void
    let onExport: () -> Void

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            ZStack(alignment: .bottomLeading) {
                PsycheFileTypeIconView(fileName: item.name, isDirectory: item.isDirectory, size: 28)
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                if item.isSymlink {
                    PsycheIconView(.arrowTurnRightDown, size: 10)
                        .foregroundStyle(PsycheColors.statusWarningText)
                        .offset(x: -3, y: 2)
                        .accessibilityHidden(true)
                }
            }

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(item.name)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)

                HStack(spacing: PsycheSpacing.xsPlus) {
                    if !item.isDirectory {
                        Text(item.formattedSize)
                            .monospacedDigit()
                    }
                    if item.modificationDate != nil {
                        if !item.isDirectory {
                            Text("·")
                        }
                        Text(item.formattedDate)
                    }
                }
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
            }

            Spacer()

            if !item.isDirectory {
                Button(action: onExport) {
                    PsycheIconView(systemName: "square.and.arrow.up")
                        .foregroundStyle(PsycheColors.iconAccent)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Export"))
            }

            if item.isDirectory {
                PsycheIconView(systemName: "chevron.right")
                    .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
        .contentShape(Rectangle())
        .onTapGesture {
            onTap()
        }
    }
}

// MARK: - Document Export View

/// Presents the SYSTEM share sheet for a file, so the user chooses what to do (Save to Files, AirDrop,
/// open in another app, …) rather than being forced straight into the Files "save to" picker.
struct DocumentExportView: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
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
