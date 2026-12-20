import AVKit
import Combine
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

let pasteLog = AppLogger(category: "PastableTV")
/// [T-ios-context-usage-hint] Diagnostic trail for the usage line: every
/// hand-off point logs, so a missing line can be placed on a timeline.
let hintLog = AppLogger(category: "ContextUsageHint")

private let psycheLogger = AppLogger(category: "PsycheURL")
struct SwipeToSendHint: View {
    let progress: CGFloat
    let armFraction: CGFloat
    let location: CGPoint
    /// When true, the capsule advertises "Release to queue" instead of
    /// "Release to send" — used while the agent is mid-stream and the
    /// gesture will be routed through `performEnqueue()`.
    var isEnqueue: Bool = false

    var body: some View {
        if progress > 0 {
            // Capsule full opacity at `armFraction` (default 0.8). Linear
            // from `armFraction - 0.4` → `armFraction`.
            let capsuleStart = max(0, armFraction - 0.4)
            let capsuleSpan = max(0.0001, armFraction - capsuleStart)
            let capsuleAlpha = max(0, min(1, (progress - capsuleStart) / capsuleSpan))
            // `ChatColors.sendButton == UIColor.label` (auto-inverts:
            // black in light, white in dark). For this floating hint we
            // need a clearly-contrasting *glyph on top of the circle* and
            // *text on top of the capsule* — both must use the inverse
            // (`UIColor.systemBackground`), otherwise dark mode renders
            // white-on-white and the indicator vanishes (bug 2026-05-18).
            let chipBg = ChatColors.sendButton
            let chipFg = Color(UIColor.systemBackground)
            HStack(spacing: 8) {
                PsycheIconView(.arrowUpCircleFilled, size: 34)
                    .foregroundStyle(chipBg)
                    .background(Circle().fill(chipFg).padding(4))
                    .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
                Text(isEnqueue
                     ? AppLocalized("Release to queue")
                     : AppLocalized("Release to send"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(chipFg)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Capsule().fill(chipBg))
                    .shadow(color: Color.black.opacity(0.15), radius: 5, y: 2)
                    .opacity(Double(capsuleAlpha))
            }
            .opacity(Double(min(1, progress * 1.4)))
            .scaleEffect(0.9 + 0.18 * progress, anchor: .leading)
            // Anchor the HStack's top-leading corner so the arrow's *center*
            // lands at (finger.x, finger.y - 60). Arrow glyph ~34pt, half
            // = 17pt. ~60pt above the fingertip ≈ one thumb-tip away.
            .offset(x: location.x - 17, y: location.y - 60 - 17)
            .allowsHitTesting(false)
            .animation(.interactiveSpring(response: 0.18,
                                           dampingFraction: 0.85),
                       value: progress >= armFraction)
        }
    }
}

// MARK: - Flow Layout

/// A custom Layout that arranges subviews in a wrapping horizontal flow.
private struct FlowLayout: Layout {
    var hSpacing: CGFloat = 8
    var vSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        // Use the full proposed width so the layout fills its container.
        return CGSize(width: proposal.width ?? result.size.width, height: result.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        let containerWidth = bounds.width
        for (index, position) in result.positions.enumerated() {
            let xOffset: CGFloat
            if alignment == .trailing {
                let rowWidth = result.rowWidths[result.rowIndices[index]]
                xOffset = containerWidth - rowWidth + position.x
            } else {
                xOffset = position.x
            }
            subviews[index].place(
                at: CGPoint(x: bounds.minX + xOffset, y: bounds.minY + position.y),
                proposal: ProposedViewSize(result.sizes[index])
            )
        }
    }

    private struct ArrangeResult {
        var positions: [CGPoint]
        var sizes: [CGSize]
        var size: CGSize
        var rowWidths: [CGFloat]
        var rowIndices: [Int]
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> ArrangeResult {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var sizes: [CGSize] = []
        var rowIndices: [Int] = []
        var rowWidths: [CGFloat] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var currentRowStart = 0
        var currentRow = 0

        for (i, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                // Finish current row
                rowWidths.append(x - hSpacing)
                currentRow += 1
                x = 0
                y += rowHeight + vSpacing
                rowHeight = 0
                currentRowStart = i
            }
            positions.append(CGPoint(x: x, y: y))
            sizes.append(size)
            rowIndices.append(currentRow)
            rowHeight = max(rowHeight, size.height)
            x += size.width + hSpacing
            totalWidth = max(totalWidth, x - hSpacing)
        }
        // Last row
        if !subviews.isEmpty {
            rowWidths.append(x - hSpacing)
        }

        return ArrangeResult(
            positions: positions,
            sizes: sizes,
            size: CGSize(width: totalWidth, height: y + rowHeight),
            rowWidths: rowWidths,
            rowIndices: rowIndices
        )
    }
}

// MARK: - Input Attachment Grid

struct AttachmentGridHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct TranscriptHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct InputAttachmentGridView: View {
    let attachments: [InputAttachment]
    var loadingVideoCount: Int = 0
    let onRemove: (InputAttachment) -> Void
    var onMove: ((_ fromID: UUID, _ toID: UUID) -> Void)?

    @State private var draggingID: UUID?
    /// [T-input-attachment-preview-index] The attachment whose preview is open.
    /// One sheet for the whole strip, keyed by the tapped attachment's id:
    /// each chip used to own a `.sheet(isPresented:)`, and with one sheet per
    /// sibling the preview reported opening on the LAST chip regardless of
    /// which one was tapped.
    @State private var previewTarget: AttachmentPreviewTarget?

    var body: some View {
        FlowLayout(hSpacing: PsycheSpacing.sm, vSpacing: PsycheSpacing.sm) {
            ForEach(attachments) { attachment in
                AttachmentChip(attachment: attachment, onRemove: {
                    onRemove(attachment)
                }, onPreview: {
                    previewTarget = AttachmentPreviewTarget(id: attachment.id)
                })
                .opacity(draggingID == attachment.id ? 0.4 : 1)
                .onDrag {
                    draggingID = attachment.id
                    return NSItemProvider(object: attachment.id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: AttachmentDropDelegate(
                    targetID: attachment.id,
                    draggingID: $draggingID,
                    onMove: onMove
                ))
            }
            ForEach(0..<loadingVideoCount, id: \.self) { _ in
                VideoLoadingChip()
            }
        }
        .padding(.horizontal, PsycheMetrics.Composer.paddingH)
        .padding(.top, PsycheSpacing.sm)  // room for the remove button (also clears the capsule's 38pt corner)
        .sheet(item: $previewTarget) { target in
            AttachmentPreviewSheet(
                attachments: attachments.filter { $0.loadState == .ready },
                initialID: target.id,
                onDone: { previewTarget = nil })
        }
    }
}

/// [T-input-attachment-preview-index] Which attachment the preview opens on.
struct AttachmentPreviewTarget: Identifiable, Equatable {
    let id: UUID
}

// MARK: - Attachment Drop Delegate

private struct AttachmentDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    var onMove: ((_ fromID: UUID, _ toID: UUID) -> Void)?

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let fromID = draggingID, fromID != targetID else { return }
        onMove?(fromID, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

// MARK: - Video Loading Placeholder

private struct ComposerAttachmentTileSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        content
            .background(shape.fill(PsycheColors.bgTertiary))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }
}

private struct ComposerAttachmentRemoveButton: View {
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PsycheIconView(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: PsycheSpacing.xl, height: PsycheSpacing.xl)
                .background(Circle().fill(PsycheColors.bgElevatedPrimary))
                .overlay {
                    Circle().strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle().inset(by: -PsycheSpacing.xs))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(label)
        .offset(x: PsycheSpacing.xs, y: -PsycheSpacing.xs)
    }
}

private struct VideoLoadingChip: View {
    var body: some View {
        VStack(spacing: 4) {
            ProgressView()
                .controlSize(.small)

            Text("Loading…")
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
        .modifier(ComposerAttachmentTileSurface())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading video"))
    }
}

// MARK: - Attachment Chip

private struct AttachmentChip: View {
    let attachment: InputAttachment
    let onRemove: () -> Void
    /// [T-input-attachment-preview-index] Tap on a loaded chip; the grid
    /// presents the preview.
    let onPreview: () -> Void
    @State private var cachedImage: UIImage? = nil

    var body: some View {
        Group {
            switch attachment.loadState {
            case .loading:
                loadingChip
            case .failed:
                failedChip
            case .ready:
                readyChip
            }
        }
    }

    /// A normal, loaded attachment (image / video thumbnail or file chip).
    @ViewBuilder
    private var readyChip: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if attachment.kind == .image {
                    thumbnailChip(image: cachedImage)
                } else if attachment.kind == .video {
                    thumbnailChip(image: cachedImage, isVideo: true)
                } else {
                    fileChip
                }
            }
            .onAppear { loadThumbnailIfNeeded() }
            .contentShape(RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
            .onTapGesture { onPreview() }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("Preview attachment: \(attachment.fileName)"))
            .accessibilityAction { onPreview() }

            removeButton
        }
        .fixedSize()
    }

    /// [T-ios-photo-pick-placeholder] Loading placeholder shown while the picked
    /// photo's bytes load concurrently. No remove button — it resolves shortly.
    private var loadingChip: some View {
        ProgressView()
            .controlSize(.small)
            .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
            .modifier(ComposerAttachmentTileSurface())
            .accessibilityLabel(Text("Loading attachment: \(attachment.fileName)"))
    }

    /// [T-ios-photo-pick-placeholder] Error chip for a photo that failed to load.
    /// Tappable × removes just this one; successfully-loaded siblings are kept.
    private var failedChip: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(PsycheColors.statusWarningText)
                Text("Failed")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
            .modifier(ComposerAttachmentTileSurface())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Attachment failed: \(attachment.fileName)"))

            removeButton
        }
        .fixedSize()
    }

    /// Thumbnail chip for images and videos.
    @ViewBuilder
    private func thumbnailChip(image: UIImage?, isVideo: Bool = false) -> some View {
        if let uiImage = image {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
                .modifier(ComposerAttachmentTileSurface())
                .overlay(alignment: .bottomLeading) {
                    if isVideo {
                        PsycheIconView(.play, size: 11)
                            .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                            .padding(PsycheSpacing.xs)
                            .background(Circle().fill(PsycheColors.interactivePrimaryBg))
                            .padding(PsycheSpacing.xs)
                    }
                }
        } else {
            fileChip
        }
    }

    private static func loadImage(from url: URL) -> UIImage? {
        downsampleImage(fileURL: url, maxPixelSize: 256)
    }

    /// URL-based downsample: lets ImageIO stream the source from disk, so
    /// thumbnailing a very large image file (Files app allows 100MB+ picks)
    /// never loads the full bytes into memory the way `Data(contentsOf:)` +
    /// the data-based `downsampleImage` would.
    nonisolated private static func downsampleImage(fileURL: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            // Fallback for formats ImageIO can't thumbnail directly.
            return UIImage(contentsOfFile: fileURL.path)
        }
        return UIImage(cgImage: cgImage)
    }

    nonisolated private static func generateVideoThumbnail(from url: URL) -> UIImage? {
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 256, height: 256)
        if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }

    private func loadThumbnailIfNeeded() {
        let key = attachment.cacheURL.path
        if let cached = PsycheMediaCache.shared.thumbnail(for: key) {
            cachedImage = cached
            return
        }
        Task.detached(priority: .userInitiated) {
            let image: UIImage?
            if attachment.kind == .video {
                image = Self.generateVideoThumbnail(from: attachment.cacheURL)
            } else {
                image = Self.downsampleImage(fileURL: attachment.cacheURL, maxPixelSize: 256)
            }
            if let image {
                PsycheMediaCache.shared.setThumbnail(image, for: key)
                await MainActor.run { cachedImage = image }
            }
        }
    }

    /// Non-image attachment: colorful file-type icon on top, filename on bottom.
    private var fileChip: some View {
        VStack(spacing: PsycheSpacing.xxs) {
            PsycheFileTypeIconView(fileName: attachment.fileName, size: 24)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(true)

            Text(attachment.fileName)
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, PsycheSpacing.xs)
        .padding(.vertical, PsycheSpacing.xsPlus)
        .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
        .modifier(ComposerAttachmentTileSurface())
    }

    private var removeButton: some View {
        ComposerAttachmentRemoveButton(
            label: Text("Remove attachment: \(attachment.fileName)"),
            action: onRemove
        )
    }

    private var fileIconName: String {
        let ext = attachment.cacheURL.pathExtension.lowercased()
        if ["pdf", "doc", "docx", "pages"].contains(ext) { return "doc.richtext" }
        if ["txt", "log", "csv"].contains(ext) { return "doc.text" }
        if ["md", "markdown"].contains(ext) { return "doc.text" }
        if ["mp4", "mov", "avi", "mkv"].contains(ext) { return "film" }
        if ["mp3", "wav", "m4a", "aac"].contains(ext) { return "waveform" }
        if ["zip", "tar", "gz", "7z"].contains(ext) { return "doc.zipper" }
        return "doc.fill"
    }
}

// MARK: - Pasted-text chips [T-paste-placeholder]

/// One row per stashed long paste: "📋 #N · chars · preview", with a remove
/// button that also strips the `[Pasted#N]` literal from the draft (the vm's
/// removePastedText does both). Tapping a chip opens a READ-ONLY full-text
/// preview — the stash is immutable by design (editing it would silently
/// change what an already-typed placeholder expands to), so the sheet is a
/// selectable Text, never an editor.
struct PastedTextChipRow: View {
    let pastedTexts: [PastedText]
    let onRemove: (Int) -> Void

    /// The entry whose full text is being previewed (sheet presentation).
    @State private var previewEntry: PastedText?

    var body: some View {
        // [T-paste-chip-square] Same 64x64 card as AttachmentChip.fileChip, in
        // the same horizontal scroller as the attachment grid, so a paste and a
        // file attachment read as the same kind of object in the composer. The
        // old full-width capsule made a paste look like a stray line of text.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pastedTexts) { entry in
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 2) {
                            PsycheIconView(systemName: "doc.text")
                                .font(.system(size: 20))
                                .foregroundStyle(PsycheColors.iconSecondary)
                                .frame(maxHeight: .infinity, alignment: .bottom)

                            Text("#\(entry.id)")
                                .font(PsycheTypography.labelMedium.monospacedDigit())
                                .foregroundStyle(PsycheColors.textPrimary)
                            Text(String(format: AppLocalized("%d chars"), entry.charCount))
                                .font(PsycheTypography.labelSmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxHeight: .infinity, alignment: .top)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                        .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
                        .modifier(ComposerAttachmentTileSurface())
                        .contentShape(RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
                        .onTapGesture { previewEntry = entry }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(Text("Preview pasted text #\(entry.id)"))
                        .accessibilityValue(Text(String(format: AppLocalized("%d chars"), entry.charCount)))
                        .accessibilityAction { previewEntry = entry }

                        ComposerAttachmentRemoveButton(label: Text("Remove pasted text #\(entry.id)")) {
                            onRemove(entry.id)
                        }
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, PsycheMetrics.Composer.paddingH)
            .padding(.top, PsycheSpacing.sm)
        }
        .sheet(item: $previewEntry) { entry in
            NavigationStack {
                ScrollView {
                    // Read-only by construction: selectable text (copyable),
                    // deliberately NOT a TextEditor.
                    //
                    // [T-ios-paste-preview-watchdog] Rendered in chunks rather
                    // than as one `Text(entry.text)`. A ScrollView does not
                    // virtualize, so a single Text forced the main thread to
                    // lay out the ENTIRE paste through CoreText in one pass,
                    // and that cost is super-linear: 80K chars already measured
                    // 9.4s, past the 5s watchdog, while a real 1.07M-char paste
                    // never finished. That was the FRONTBOARD SIGKILL users hit
                    // when tapping a "Pasted #N" chip.
                    LazyLongTextView(text: entry.text)
                        .padding()
                }
                .navigationTitle("Pasted#\(entry.id) · " + String(format: AppLocalized("%d chars"), entry.charCount))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(AppLocalized("Done")) { previewEntry = nil }
                    }
                }
            }
        }
    }
}

// MARK: - Attachment Preview (QuickLook)

/// [T-input-attachment-preview-index] Preview of the composer's attachments,
/// opened on the one that was tapped. Every loaded attachment is in the
/// preview, in strip order, so swiping moves to its neighbours; the title
/// follows the item on screen.
struct AttachmentPreviewSheet: View {
    let attachments: [InputAttachment]
    let initialID: UUID
    let onDone: () -> Void
    @State private var index: Int?

    // BEGIN previewStartIndex
    /// Position of the tapped attachment in the previewed list; 0 when it is
    /// gone (removed while the sheet was opening).
    static func previewStartIndex(of id: UUID, in ids: [UUID]) -> Int {
        ids.firstIndex(of: id) ?? 0
    }
    // END previewStartIndex

    var body: some View {
        let start = Self.previewStartIndex(of: initialID, in: attachments.map(\.id))
        let shown = index ?? start
        NavigationStack {
            AttachmentPreviewView(urls: attachments.map(\.cacheURL), initialIndex: start,
                                  onIndexChange: { index = $0 })
                .navigationTitle(attachments.indices.contains(shown) ? attachments[shown].fileName : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { onDone() }
                    }
                }
        }
    }
}

private struct AttachmentPreviewView: UIViewControllerRepresentable {
    let urls: [URL]
    let initialIndex: Int
    let onIndexChange: (Int) -> Void

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        // Set before the controller is shown, so it opens on the tapped item.
        controller.currentPreviewItemIndex = initialIndex
        context.coordinator.observe(controller)
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.onIndexChange = onIndexChange
    }

    func makeCoordinator() -> Coordinator { Coordinator(urls: urls, onIndexChange: onIndexChange) }

    class Coordinator: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]
        var onIndexChange: (Int) -> Void
        private var indexObservation: NSKeyValueObservation?

        init(urls: [URL], onIndexChange: @escaping (Int) -> Void) {
            self.urls = urls
            self.onIndexChange = onIndexChange
        }

        /// Swiping changes `currentPreviewItemIndex`; report it so the title
        /// follows the item on screen.
        func observe(_ controller: QLPreviewController) {
            indexObservation = controller.observe(\.currentPreviewItemIndex, options: [.new]) { [weak self] controller, _ in
                let index = controller.currentPreviewItemIndex
                DispatchQueue.main.async { self?.onIndexChange(index) }
            }
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }
}

// MARK: - Video File Transferable (for PhotosPicker video export)

struct VideoFileTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            // Copy to a temp location so the file outlives the picker callback
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString.prefix(8) + "_" + received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: tmp)
            return Self(url: tmp)
        }
    }
}

// MARK: - Camera Picker (UIImagePickerController wrapper)

struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let cameraAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)
        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        psycheLogger.info("[QuickAction] CameraPicker.makeUIViewController cameraAvailable=\(cameraAvailable) authStatus=\(authStatus.rawValue)")
        let picker = UIImagePickerController()
        if cameraAvailable {
            picker.sourceType = .camera
        } else {
            psycheLogger.warning("[QuickAction] CameraPicker — .camera source unavailable, falling back to .photoLibrary")
            picker.sourceType = .photoLibrary
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - Code Block Copy Button

private struct CodeBlockCopyButton: View {
    let content: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = content
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                copied = false
            }
        } label: {
            PsycheIconView(systemName: copied ? "checkmark" : "doc.on.doc", size: 12, fallbackWeight: .medium)
                .foregroundStyle(copied ? .green : .white.opacity(0.5))
                .animation(.easeInOut(duration: 0.2), value: copied)
        }
        .buttonStyle(.plain)
    }
}

/// [T-ios-user-attach-estimate-mismatch] Single source of truth for the user
/// bubble's attachment-tile geometry.
///
/// These used to live only inside `UserAttachmentList` while
/// `measureUserBubbleHeight` / `estimateItemHeight` carried their own
/// hard-coded `70`, so the height estimate for every image-attachment bubble
/// was ~6pt per row too tall and the cell visibly shrank when the real measure
/// landed. Both sides now read the same numbers; changing a tile's size here
/// updates the estimator by construction.
enum UserAttachmentTileMetrics {
    /// Rendered tile edge length (square).
    static let tile: CGFloat = 64
    /// FlowLayout hSpacing / vSpacing between tiles.
    static let gap: CGFloat = 6
    /// Spacing between the tile block and the text bubble in `userRow`'s VStack.
    static let vStackSpacing: CGFloat = 6

    /// How many tiles fit per row for a given collection-view width.
    /// Mirrors FlowLayout packing: N tiles need N*tile + (N-1)*gap, i.e. the
    /// LAST tile carries no trailing gap — which is why this is
    /// `(avail + gap) / (tile + gap)` and not `avail / (tile + gap)`.
    static func tilesPerRow(availableWidth: CGFloat) -> Int {
        max(1, Int((availableWidth + gap) / (tile + gap)))
    }

    /// Total height of the tile block (excluding the text bubble), including
    /// the VStack spacing that separates it from the bubble.
    static func blockHeight(count: Int, availableWidth: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        let perRow = tilesPerRow(availableWidth: availableWidth)
        let rows = ceil(CGFloat(count) / CGFloat(perRow))
        return rows * tile + (rows - 1) * gap + vStackSpacing
    }
}

struct UserAttachmentList: View {
    let attachments: [AttachmentMeta]
    /// [T-in-chat-search] The message these tiles belong to, so a file name
    /// can carry search highlights; nil where search does not apply.
    var searchMessageId: UUID? = nil
    @Environment(\.openURL) private var openURL
    @Environment(\.openImageGallery) private var openImageGallery

    private let tileSize: CGFloat = UserAttachmentTileMetrics.tile

    /// All image attachments in this message, in original order. Used to
    /// populate the paged gallery when the user taps any single image tile.
    private var imageAttachments: [AttachmentMeta] {
        attachments.filter { $0.isImage }
    }

    var body: some View {
        FlowLayout(hSpacing: UserAttachmentTileMetrics.gap, vSpacing: UserAttachmentTileMetrics.gap, alignment: .trailing) {
            ForEach(attachments) { meta in
                if meta.isImage {
                    AsyncImageTile(meta: meta, tileSize: tileSize) {
                        openGallery(startingAt: meta)
                    }
                } else if meta.isVideo {
                    AsyncVideoTile(meta: meta, tileSize: tileSize)
                } else if meta.pastedId != nil {
                    pastedTile(meta)
                } else {
                    fileTile(meta, searchKey: searchMessageId.flatMap { mid in
                        attachments.firstIndex(where: { $0.id == meta.id }).map {
                            ChatSearchUnitKey(messageId: mid, blockId: nil, field: .attachmentName($0))
                        }
                    })
                }
            }
        }
    }

    /// Build a `[GalleryItem]` from this message's image attachments and
    /// present it with `tapped` as the starting page.
    private func openGallery(startingAt tapped: AttachmentMeta) {
        let all = imageAttachments
        guard let start = all.firstIndex(where: { $0.psycheURL == tapped.psycheURL }) else {
            return
        }
        let items: [GalleryItem] = all.map { meta in
            // Fingerprint-keyed id so if the underlying file is rewritten
            // between two opens of the gallery, TabView treats it as a
            // different page and doesn't reuse the cached state/bitmap.
            let fpKey = psycheMediaCacheKey(for: meta.psycheURL)
            return GalleryItem(
                id: fpKey,
                title: meta.fileName,
                load: {
                    // Route through the shared NSCache using the same
                    // fingerprint key so repeated paging doesn't re-decode
                    // an unchanged file.
                    let cacheKey = "gallery:\(fpKey)"
                    if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
                        return cached
                    }
                    guard let url = URL(string: meta.psycheURL),
                          let fileURL = resolvePsycheFileURLCached(url: url),
                          let data = try? Data(contentsOf: fileURL),
                          let img = downsampleImageData(data, maxPixelSize: 2048)
                    else { return nil }
                    NativeMediaImageCache.shared.set(img, for: cacheKey)
                    return img
                },
                // [T-image-save-original] Save / Copy / Share read the file itself.
                source: .markdown(meta.psycheURL)
            )
        }
        openImageGallery(GalleryPresentation(items: items, startIndex: start))
    }

    /// [T-paste-live-bubble-card] Pasted-text reference card: same visual
    /// language as the composer's PastedTextChipRow ("#N · n chars"), NOT the
    /// generic file tile — a paste is a content reference the user should be
    /// able to match to the `[Pasted#N]` marker in the bubble text, not a
    /// file named by its storage UUID. Tap opens the stored text preview.
    private func pastedTile(_ meta: AttachmentMeta) -> some View {
        Button {
            if let url = URL(string: meta.psycheURL) { openURL(url) }
        } label: {
            VStack(spacing: 2) {
                PsycheIconView(systemName: "doc.text")
                    .font(.system(size: 20))
                    .foregroundStyle(ChatColors.secondaryText)
                    .frame(maxHeight: .infinity, alignment: .bottom)

                Text("#\(meta.pastedId ?? 0)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ChatColors.primaryText)
                Text(String(format: AppLocalized("%d chars"), meta.pastedCharCount ?? meta.size))
                    .font(.system(size: 8))
                    .foregroundStyle(ChatColors.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(width: tileSize, height: tileSize)
            .background(ChatColors.secondaryBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private func fileTile(_ meta: AttachmentMeta, searchKey: ChatSearchUnitKey? = nil) -> some View {
        Button {
            if let url = URL(string: meta.psycheURL) { openURL(url) }
        } label: {
            VStack(spacing: 2) {
                PsycheFileTypeIconView(fileName: meta.fileName, size: 24)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .accessibilityHidden(true)

                SearchHighlightText(meta.fileName, key: searchKey)
                    .font(.system(size: 9))
                    .foregroundStyle(ChatColors.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(width: tileSize, height: tileSize)
            .background(ChatColors.secondaryBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        // WebApp entry point — only for .html / .htm. Long-press → context
        // menu → "Add to Home Screen". The sheet resolves the psyche://
        // URL to a host URL via resolvePsycheFileURLCached and hands off
        // to WebAppAddToHomeSheet for classification, icon extraction, and
        // persistence.
        .modifier(WebAppAddToHomeMenuModifier(meta: meta))
    }

    private func fileIconName(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ["pdf", "doc", "docx", "pages"].contains(ext) { return "doc.richtext" }
        if ["txt", "log", "csv"].contains(ext) { return "doc.text" }
        if ["md", "markdown"].contains(ext) { return "doc.text" }
        if ["mp4", "mov", "avi", "mkv"].contains(ext) { return "film" }
        if ["mp3", "wav", "m4a", "aac"].contains(ext) { return "waveform" }
        if ["zip", "tar", "gz", "7z"].contains(ext) { return "doc.zipper" }
        return "doc.fill"
    }
}

/// Adds the WebApp "Add to Home Screen" long-press menu to a chat-rendered
/// attachment file tile. Inert for non-HTML attachments. Resolves the
/// psyche:// URL to a host URL on tap and presents `WebAppAddToHomeSheet`.
private struct WebAppAddToHomeMenuModifier: ViewModifier {
    let meta: AttachmentMeta
    @State private var showAddSheet = false
    @State private var resolvedHostURL: URL?

    private var isHTML: Bool {
        let ext = (meta.fileName as NSString).pathExtension.lowercased()
        return ext == "html" || ext == "htm"
    }

    func body(content: Content) -> some View {
        if isHTML {
            content
                .contextMenu {
                    Button {
                        guard let url = URL(string: meta.psycheURL),
                              let host = resolvePsycheFileURLCached(url: url) else {
                            return
                        }
                        resolvedHostURL = host
                        showAddSheet = true
                    } label: {
                        PsycheLabel("Add to Home Screen", systemName: "rectangle.stack.badge.plus")
                    }
                }
                .sheet(isPresented: $showAddSheet) {
                    if let host = resolvedHostURL {
                        WebAppAddToHomeSheet(htmlURL: host,
                                          sourceSessionId: AIChatViewModel.activeSessionId)
                    }
                }
        } else {
            content
        }
    }
}

/// Async image tile — loads and decodes off the main thread, caches via NativeMediaImageCache.
struct QueuedAttachmentPreview: View {
    let attachments: [InputAttachment]

    private let tileSize: CGFloat = UserAttachmentTileMetrics.tile

    var body: some View {
        FlowLayout(hSpacing: UserAttachmentTileMetrics.gap, vSpacing: UserAttachmentTileMetrics.gap, alignment: .trailing) {
            ForEach(attachments) { attachment in
                switch attachment.kind {
                case .image:
                    AsyncCacheURLImageTile(cacheURL: attachment.cacheURL, tileSize: tileSize)
                        .opacity(0.7)
                case .video:
                    placeholderTile(icon: "film", fileName: attachment.fileName)
                case .document:
                    placeholderTile(icon: "doc.fill", fileName: attachment.fileName)
                }
            }
        }
    }

    private func placeholderTile(icon: String, fileName: String) -> some View {
        VStack(spacing: 4) {
            PsycheIconView(systemName: icon, size: 20)
                .foregroundStyle(.secondary)
            Text(fileName)
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(width: tileSize, height: tileSize)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.systemGray5)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .opacity(0.7)
    }
}
