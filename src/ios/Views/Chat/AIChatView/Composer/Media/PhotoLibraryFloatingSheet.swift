//
//  PhotoLibraryFloatingSheet.swift
//  Psyche - custom floating photo-library sheet (AIChatView composer)
//
//  Replaces the system PhotosPicker UI with a bottom-attached, full-width
//  sheet (rounded top corners, flush bottom): a Photos-framework grid
//  (PHAsset + PHCachingImageManager) sorted newest first, supporting images
//  and videos, multi-select up to 50 with numbered badges, video durations,
//  a "View All" height toggle (50% collapsed / 90% expanded), grabber-driven
//  drag-to-expand / collapse / dismiss, limited-library banner and explicit
//  permission states. Controls float over the edge-to-edge grid as native
//  Liquid Glass capsules and circles.
//
//  Selecting "Add (n)" hands the ordered PHAssets to `onAdd` (which feeds them
//  into the existing placeholder/finalize attachment pipeline) and dismisses.
//

import Combine
import Photos
import SwiftUI
import UIKit

// MARK: - View Model

@MainActor
final class PhotoLibraryViewModel: ObservableObject {
    static let maxSelectionCount = 50

    enum AccessState: Equatable {
        case requesting
        case authorized
        case limited
        case denied
        case restricted
    }

    @Published private(set) var accessState: AccessState = .requesting
    @Published private(set) var assets: [PHAsset] = []
    @Published private(set) var totalCount: Int = 0
    @Published private(set) var selectedAssets: [PHAsset] = []

    private let pageSize = 300
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let cachingManager = PHCachingImageManager()
    private let requestOptions: PHImageRequestOptions
    private let prefetchOptions: PHImageRequestOptions
    private let thumbnailPixelSize = CGSize(width: 360, height: 360)

    private var hasStarted = false
    private var hasRequestedAuthorization = false
    private var loadedLimited: Bool?
    private var fetchResult: PHFetchResult<PHAsset>?
    private var selectedOrder: [String: Int] = [:]
    private var prefetchRange: Range<Int>?
    private var prefetchBucket: Int?

    init() {
        let request = PHImageRequestOptions()
        request.isNetworkAccessAllowed = true
        request.deliveryMode = .opportunistic
        request.resizeMode = .fast
        request.version = .current
        request.isSynchronous = false
        requestOptions = request

        let prefetch = PHImageRequestOptions()
        prefetch.isNetworkAccessAllowed = false
        prefetch.deliveryMode = .fastFormat
        prefetch.resizeMode = .fast
        prefetch.version = .current
        prefetch.isSynchronous = false
        prefetchOptions = prefetch
    }

    // MARK: Lifecycle

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        refreshAuthorization(allowRequest: true)
    }

    /// Called when the app returns to the foreground (e.g. back from Settings).
    /// Always re-fetches the library: granting/revoking access or editing the
    /// Limited selection in Settings leaves the status (`.limited` /
    /// `.authorized`) unchanged, so only a forced reload picks up the change.
    func handleSceneActive() {
        guard hasStarted else { return }
        refreshAuthorization(allowRequest: false, forceReload: true)
    }

    func stop() {
        cachingManager.stopCachingImagesForAllAssets()
        prefetchRange = nil
        prefetchBucket = nil
    }

    // MARK: Authorization

    private func refreshAuthorization(allowRequest: Bool, forceReload: Bool = false) {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized:
            applyAuthorized(limited: false, forceReload: forceReload)
        case .limited:
            applyAuthorized(limited: true, forceReload: forceReload)
        case .denied:
            accessState = .denied
        case .restricted:
            accessState = .restricted
        case .notDetermined:
            if allowRequest, !hasRequestedAuthorization {
                requestAuthorization()
            } else {
                accessState = .requesting
            }
        @unknown default:
            accessState = .denied
        }
    }

    private func requestAuthorization() {
        hasRequestedAuthorization = true
        accessState = .requesting
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                switch status {
                case .authorized:
                    self.applyAuthorized(limited: false)
                case .limited:
                    self.applyAuthorized(limited: true)
                case .denied:
                    self.accessState = .denied
                case .restricted:
                    self.accessState = .restricted
                case .notDetermined:
                    self.accessState = .requesting
                @unknown default:
                    self.accessState = .denied
                }
            }
        }
    }

    private func applyAuthorized(limited: Bool, forceReload: Bool = false) {
        accessState = limited ? .limited : .authorized
        if forceReload || fetchResult == nil || loadedLimited != limited {
            reloadLibrary(limited: limited)
        }
    }

    // MARK: Library Paging

    private func reloadLibrary(limited: Bool) {
        loadedLimited = limited
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        let result = PHAsset.fetchAssets(with: options)
        fetchResult = result
        totalCount = result.count
        prefetchRange = nil
        prefetchBucket = nil
        assets = collectPage(from: result, start: 0, end: min(totalCount, pageSize))
    }

    private func loadNextPageIfNeeded(currentIndex: Int) {
        guard let result = fetchResult,
              assets.count < totalCount,
              currentIndex >= assets.count - 60 else { return }
        let start = assets.count
        let end = min(totalCount, start + pageSize)
        guard end > start else { return }
        assets.append(contentsOf: collectPage(from: result, start: start, end: end))
    }

    private func collectPage(from result: PHFetchResult<PHAsset>, start: Int, end: Int) -> [PHAsset] {
        guard end > start else { return [] }
        var page: [PHAsset] = []
        page.reserveCapacity(end - start)
        for index in start..<end {
            page.append(result.object(at: index))
        }
        return page
    }

    // MARK: Selection

    var isAtLimit: Bool {
        selectedAssets.count >= Self.maxSelectionCount
    }

    func selectionIndex(for asset: PHAsset) -> Int? {
        selectedOrder[asset.localIdentifier]
    }

    func toggleSelection(_ asset: PHAsset) {
        let id = asset.localIdentifier
        if let index = selectedAssets.firstIndex(where: { $0.localIdentifier == id }) {
            selectedAssets.remove(at: index)
            rebuildSelectionOrder()
        } else {
            guard selectedAssets.count < Self.maxSelectionCount else { return }
            selectedAssets.append(asset)
            selectedOrder[id] = selectedAssets.count
        }
    }

    private func rebuildSelectionOrder() {
        selectedOrder.removeAll(keepingCapacity: true)
        for (offset, asset) in selectedAssets.enumerated() {
            selectedOrder[asset.localIdentifier] = offset + 1
        }
    }

    // MARK: Thumbnails

    private func thumbnailCacheKey(for asset: PHAsset) -> NSString {
        "\(asset.localIdentifier)#thumb" as NSString
    }

    func cachedThumbnail(for asset: PHAsset) -> UIImage? {
        thumbnailCache.object(forKey: thumbnailCacheKey(for: asset))
    }

    @discardableResult
    func requestThumbnail(for asset: PHAsset, completion: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        if let cached = cachedThumbnail(for: asset) {
            completion(cached)
            return PHInvalidImageRequestID
        }
        let key = thumbnailCacheKey(for: asset) as String
        return cachingManager.requestImage(
            for: asset,
            targetSize: thumbnailPixelSize,
            contentMode: .aspectFill,
            options: requestOptions
        ) { [weak self] image, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if cancelled { return }
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let failed = info?[PHImageErrorKey] != nil
            Task { @MainActor in
                if let image {
                    if !degraded {
                        self?.storeThumbnail(image, forKey: key)
                    }
                    completion(image)
                } else if failed {
                    completion(nil)
                }
            }
        }
    }

    private func storeThumbnail(_ image: UIImage, forKey key: String) {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let cost = Int(max(0, pixelWidth * pixelHeight * 4))
        thumbnailCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func cancelThumbnailRequest(_ requestID: PHImageRequestID) {
        guard requestID != PHInvalidImageRequestID else { return }
        cachingManager.cancelImageRequest(requestID)
    }

    /// Keeps a local-only prefetch window around the visible cells and loads
    /// the next page as the grid nears the end of the loaded slice.
    func updatePrefetchWindow(centerIndex: Int) {
        loadNextPageIfNeeded(currentIndex: centerIndex)
        let bucket = (centerIndex / 12) * 12
        if prefetchBucket == bucket { return }
        prefetchBucket = bucket

        if let oldRange = prefetchRange {
            let oldAssets = assetsSlice(in: oldRange)
            if !oldAssets.isEmpty {
                cachingManager.stopCachingImages(
                    for: oldAssets,
                    targetSize: thumbnailPixelSize,
                    contentMode: .aspectFill,
                    options: prefetchOptions
                )
            }
        }
        let lower = max(0, bucket - 18)
        let upper = min(assets.count, bucket + 42)
        guard upper > lower else {
            prefetchRange = nil
            return
        }
        let range = lower..<upper
        let newAssets = assetsSlice(in: range)
        if !newAssets.isEmpty {
            cachingManager.startCachingImages(
                for: newAssets,
                targetSize: thumbnailPixelSize,
                contentMode: .aspectFill,
                options: prefetchOptions
            )
        }
        prefetchRange = range
    }

    private func assetsSlice(in range: Range<Int>) -> [PHAsset] {
        guard !assets.isEmpty else { return [] }
        let lower = max(0, min(range.lowerBound, assets.count))
        let upper = max(lower, min(range.upperBound, assets.count))
        guard upper > lower else { return [] }
        return Array(assets[lower..<upper])
    }
}

// MARK: - Sheet

struct PhotoLibraryFloatingSheet: View {
    let onAdd: ([PHAsset]) -> Void

    @StateObject private var viewModel = PhotoLibraryViewModel()
    @Environment(\.floatingSheetDismiss) private var dismissSheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.floatingSheetSafeAreaInsets) private var sheetSafeAreaInsets
    @State private var isExpanded = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: FloatingSheetMetrics.photoGridSpacing),
        GridItem(.flexible(), spacing: FloatingSheetMetrics.photoGridSpacing),
        GridItem(.flexible(), spacing: FloatingSheetMetrics.photoGridSpacing)
    ]

    var body: some View {
        GeometryReader { proxy in
            let margin = FloatingSheetMetrics.panelMargin
            let sideMargin = max(margin, max(sheetSafeAreaInsets.leading, sheetSafeAreaInsets.trailing))
            let topSafeArea = max(sheetSafeAreaInsets.top, proxy.safeAreaInsets.top)
            let availableHeight = FloatingSheetMetrics.availableHeight(
                windowSize: proxy.size,
                topSafeArea: topSafeArea,
                margin: margin
            )
            let heights = FloatingSheetMetrics.photoLibraryHeights(for: availableHeight)
            let cornerRadius = FloatingSheetMetrics.panelCornerRadius(margin: margin)
            let revision = UUID()

            PhotoSheetPanel(
                containerSize: proxy.size,
                panelWidth: max(1, proxy.size.width - sideMargin * 2),
                bottomMargin: margin,
                collapsedHeight: heights.collapsed,
                expandedHeight: heights.expanded,
                cornerRadius: cornerRadius,
                isExpanded: $isExpanded,
                reduceMotion: reduceMotion,
                onDismiss: { dismissSheet() }
            ) {
                PhotoSheetContentBox(revision: revision) {
                    sheetBody(
                        bottomPadding: FloatingSheetMetrics.panelControlBottomPadding,
                        leadingPadding: FloatingSheetMetrics.controlEdgeInset,
                        trailingPadding: FloatingSheetMetrics.controlEdgeInset
                    )
                }
                .equatable()
            }
        }
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            viewModel.handleSceneActive()
        }
    }

    // MARK: Sheet Chrome

    private func sheetBody(
        bottomPadding: CGFloat,
        leadingPadding: CGFloat,
        trailingPadding: CGFloat
    ) -> some View {
        contentArea(bottomPadding: bottomPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                VStack(spacing: PsycheSpacing.sm) {
                    notices
                    bottomControls
                }
                .padding(.leading, leadingPadding)
                .padding(.trailing, trailingPadding)
                .padding(.bottom, bottomPadding)
            }
    }

    private var bottomControls: some View {
        HStack(alignment: .center, spacing: PsycheSpacing.sm) {
            Button {
                dismissSheet()
            } label: {
                PsycheIconView(.close, size: 16)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(
                        width: FloatingSheetMetrics.controlVisualSize,
                        height: FloatingSheetMetrics.controlVisualSize
                    )
                    .floatingGlassControl(in: Circle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Close"))

            Spacer(minLength: PsycheSpacing.sm)

            trailingActionButton
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var trailingActionButton: some View {
        if canAdd {
            Button {
                confirmSelection()
            } label: {
                Text(addButtonTitle)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.xl)
                    .frame(minHeight: FloatingSheetMetrics.controlVisualSize)
                    .floatingGlassControl(in: Capsule(), style: .prominent)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text(addButtonTitle))
        } else if showsViewAllAction {
            Button {
                toggleExpanded()
            } label: {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(isExpanded ? .chevronDown : .expand, size: 13)
                    Text(isExpanded ? "Collapse" : "View All")
                        .font(PsycheTypography.labelLarge)
                        .lineLimit(1)
                }
                .foregroundStyle(PsycheColors.textPrimary)
                .padding(.horizontal, PsycheSpacing.lg)
                .frame(minHeight: FloatingSheetMetrics.controlVisualSize)
                .floatingGlassControl(in: Capsule())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text(isExpanded ? "Collapse" : "View All"))
        }
    }

    @ViewBuilder
    private var notices: some View {
        if viewModel.isAtLimit {
            Text("You can attach up to 50 items.")
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.statusWarningText)
                .padding(.horizontal, PsycheSpacing.mdPlus)
                .frame(minHeight: 36)
                .floatingGlassControl(in: Capsule(), interactive: false)
                .accessibilityElement(children: .combine)
        }
        if viewModel.accessState == .limited {
            limitedAccessBanner
        }
    }

    private var limitedAccessBanner: some View {
        HStack(spacing: PsycheSpacing.xsPlus) {
            Text("Limited photo access. You can only see the photos you've allowed.")
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: PsycheSpacing.xs)
            Button {
                openSettings()
            } label: {
                Text("Open Settings")
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(PsycheColors.textAccent)
                    .padding(.vertical, PsycheSpacing.xs)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.vertical, PsycheSpacing.sm)
        .floatingGlassControl(
            in: RoundedRectangle(cornerRadius: 18, style: .continuous),
            interactive: false
        )
    }

    // MARK: Content

    @ViewBuilder
    private func contentArea(bottomPadding: CGFloat) -> some View {
        switch viewModel.accessState {
        case .requesting:
            stateMessage(bottomPadding: bottomPadding) {
                ProgressView()
                    .controlSize(.regular)
                Text("Requesting photo access…")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
        case .denied:
            permissionStateView(
                icon: .photos,
                title: AppLocalized("Photo access is off"),
                message: AppLocalized("Allow access to your photos and videos in Settings to attach them."),
                showsSettingsButton: true,
                bottomPadding: bottomPadding
            )
        case .restricted:
            permissionStateView(
                icon: .photos,
                title: AppLocalized("Photo access is restricted"),
                message: AppLocalized("Photo access is restricted on this device."),
                showsSettingsButton: true,
                bottomPadding: bottomPadding
            )
        case .authorized, .limited:
            libraryContent(bottomPadding: bottomPadding)
        }
    }

    @ViewBuilder
    private func libraryContent(bottomPadding: CGFloat) -> some View {
        if viewModel.totalCount == 0 {
            stateMessage(bottomPadding: bottomPadding) {
                PsycheIconView(.photos, size: 30)
                    .foregroundStyle(PsycheColors.iconSecondary)
                Text("No photos or videos")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
        } else {
            photoGrid(bottomPadding: bottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Extra scroll clearance when the floating limit / limited-access notices
    /// stack above the bottom controls.
    private var noticeClearance: CGFloat {
        var extra: CGFloat = 0
        if viewModel.isAtLimit { extra += 44 }
        if viewModel.accessState == .limited { extra += 72 }
        return extra
    }

    private func photoGrid(bottomPadding: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: gridColumns, spacing: FloatingSheetMetrics.photoGridSpacing) {
                ForEach(viewModel.assets.indices, id: \.self) { index in
                    let asset = viewModel.assets[index]
                    PhotoLibraryGridCell(
                        asset: asset,
                        viewModel: viewModel,
                        selectionIndex: viewModel.selectionIndex(for: asset),
                        isVideo: asset.mediaType == .video,
                        duration: asset.duration,
                        onCellAppear: { viewModel.updatePrefetchWindow(centerIndex: index) },
                        onTap: { viewModel.toggleSelection(asset) }
                    )
                }
            }
            .padding(
                .bottom,
                bottomPadding
                    + FloatingSheetMetrics.controlVisualSize
                    + FloatingSheetMetrics.photoGridBottomClearance
                    + noticeClearance
            )
        }
    }

    private func stateMessage<Content: View>(
        bottomPadding: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: PsycheSpacing.md) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xxl)
        .padding(.top, PsycheSpacing.sm)
        .padding(.bottom, bottomPadding + FloatingSheetMetrics.controlVisualSize)
    }

    private func permissionStateView(
        icon: PsycheIcon,
        title: String,
        message: String,
        showsSettingsButton: Bool,
        bottomPadding: CGFloat
    ) -> some View {
        VStack(spacing: PsycheSpacing.md) {
            PsycheIconView(icon, size: 32)
                .foregroundStyle(PsycheColors.iconSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if showsSettingsButton {
                Button {
                    openSettings()
                } label: {
                    Text("Open Settings")
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, PsycheSpacing.xl)
                        .frame(minHeight: FloatingSheetMetrics.controlHitSize)
                        .floatingGlassControl(in: Capsule(), style: .prominent)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .padding(.top, PsycheSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xxl)
        .padding(.top, PsycheSpacing.sm)
        .padding(.bottom, bottomPadding + FloatingSheetMetrics.controlVisualSize)
    }

    // MARK: State

    private var canAdd: Bool {
        !viewModel.selectedAssets.isEmpty
    }

    private var showsViewAllAction: Bool {
        switch viewModel.accessState {
        case .authorized, .limited:
            return viewModel.totalCount > 0
        default:
            return false
        }
    }

    private var addButtonTitle: String {
        String(format: AppLocalized("Add (%lld)"), viewModel.selectedAssets.count)
    }

    // MARK: Actions

    private func toggleExpanded() {
        withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func confirmSelection() {
        let selected = viewModel.selectedAssets
        guard !selected.isEmpty else { return }
        onAdd(selected)
        dismissSheet()
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Floating Panel

/// Freezes the sheet's grid/chrome body while the top handle is dragged. The
/// parent mints a new revision whenever it re-evaluates (assets, selection,
/// expansion); drag frames reuse the same revision, so SwiftUI skips
/// re-evaluating the grid and its cells.
private struct PhotoSheetContentBox<Content: View>: View, Equatable {
    let revision: UUID
    let content: Content

    init(revision: UUID, @ViewBuilder content: () -> Content) {
        self.revision = revision
        self.content = content()
    }

    static func == (lhs: PhotoSheetContentBox<Content>, rhs: PhotoSheetContentBox<Content>) -> Bool {
        lhs.revision == rhs.revision
    }

    var body: some View { content }
}

/// Owns the drag-expansion state in its own small view so dragging the top
/// handle only changes this panel's frame; the boxed photo grid is not
/// re-evaluated per frame.
private struct PhotoSheetPanel<Content: View>: View {
    let containerSize: CGSize
    let panelWidth: CGFloat
    let bottomMargin: CGFloat
    let collapsedHeight: CGFloat
    let expandedHeight: CGFloat
    let cornerRadius: CGFloat
    @Binding var isExpanded: Bool
    let reduceMotion: Bool
    let onDismiss: () -> Void
    let content: Content

    @State private var dragTranslation: CGFloat = 0

    init(
        containerSize: CGSize,
        panelWidth: CGFloat,
        bottomMargin: CGFloat,
        collapsedHeight: CGFloat,
        expandedHeight: CGFloat,
        cornerRadius: CGFloat,
        isExpanded: Binding<Bool>,
        reduceMotion: Bool,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.containerSize = containerSize
        self.panelWidth = panelWidth
        self.bottomMargin = bottomMargin
        self.collapsedHeight = collapsedHeight
        self.expandedHeight = expandedHeight
        self.cornerRadius = cornerRadius
        self._isExpanded = isExpanded
        self.reduceMotion = reduceMotion
        self.onDismiss = onDismiss
        self.content = content()
    }

    private var minimumDragHeight: CGFloat {
        isExpanded ? collapsedHeight : min(180, collapsedHeight)
    }

    private var panelHeight: CGFloat {
        let base = isExpanded ? expandedHeight : collapsedHeight
        return min(expandedHeight, max(minimumDragHeight, base - dragTranslation))
    }

    var body: some View {
        let height = panelHeight
        let shape = FloatingSheetMetrics.panelShape(cornerRadius: min(cornerRadius, height / 2))
        ZStack(alignment: .bottom) {
            content
                .frame(width: panelWidth, height: height, alignment: .top)
                .psycheFloatingGlassSheet(in: shape, showsShadow: true)
                .overlay(alignment: .top) { grabber }
                .padding(.bottom, bottomMargin)
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .bottom)
    }

    private var grabber: some View {
        FloatingSheetGrabber(style: .surface)
            .padding(.top, 8)
            .frame(width: 160, height: 44, alignment: .top)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .accessibilityHidden(true)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                dragTranslation = value.translation.height
            }
            .onEnded { value in
                let translation = value.translation.height
                let predicted = value.predictedEndTranslation.height
                let animation = PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)
                if isExpanded {
                    if translation > 70 || predicted > 180 {
                        withAnimation(animation) {
                            isExpanded = false
                            dragTranslation = 0
                        }
                    } else {
                        withAnimation(animation) { dragTranslation = 0 }
                    }
                } else if translation < -60 || predicted < -150 {
                    withAnimation(animation) {
                        isExpanded = true
                        dragTranslation = 0
                    }
                } else if translation > 70 || predicted > 170 {
                    withAnimation(animation) { dragTranslation = 0 }
                    onDismiss()
                } else {
                    withAnimation(animation) { dragTranslation = 0 }
                }
            }
    }
}

// MARK: - Grid Cell

private struct PhotoLibraryGridCell: View {
    let asset: PHAsset
    let viewModel: PhotoLibraryViewModel
    let selectionIndex: Int?
    let isVideo: Bool
    let duration: TimeInterval
    let onCellAppear: () -> Void
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    private var cellShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: FloatingSheetMetrics.photoGridCornerRadius, style: .continuous)
    }

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { thumbnail }
                .clipShape(cellShape)
                .overlay { selectionRing }
                .contentShape(cellShape)
        }
        .buttonStyle(.plain)
        .onAppear {
            onCellAppear()
            loadThumbnailIfNeeded()
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                viewModel.cancelThumbnailRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(isVideo ? "Video" : "Photo"))
        .accessibilityValue(Text(verbatim: selectionIndex.map { String($0) } ?? ""))
    }

    private var thumbnail: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(PsycheColors.bgTertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isVideo {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        HStack(spacing: 3) {
                            PsycheIconView(.play, size: 9)
                            Text(verbatim: MediaDurationFormatter.string(from: duration))
                                .font(PsycheTypography.labelSmall.monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        Spacer(minLength: 0)
                    }
                    .padding(PsycheSpacing.xs)
                }
            }

            selectionBadge
                .padding(PsycheSpacing.xs)
        }
    }

    @ViewBuilder
    private var selectionBadge: some View {
        if let selectionIndex {
            Text(verbatim: "\(selectionIndex)")
                .font(PsycheTypography.labelMedium.monospacedDigit())
                .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                .frame(width: 26, height: 26)
                .background(PsycheColors.interactivePrimaryBg, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 1.5)
                }
                .shadow(color: Color.black.opacity(0.25), radius: 2, y: 1)
        } else {
            Circle()
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
                .background(Circle().fill(Color.black.opacity(0.22)))
                .frame(width: 26, height: 26)
                .shadow(color: Color.black.opacity(0.2), radius: 2, y: 1)
        }
    }

    @ViewBuilder
    private var selectionRing: some View {
        if selectionIndex != nil {
            cellShape
                .strokeBorder(PsycheColors.interactivePrimaryBg, lineWidth: 3)
        }
    }

    private func loadThumbnailIfNeeded() {
        if let cached = viewModel.cachedThumbnail(for: asset) {
            image = cached
            return
        }
        guard requestID == PHInvalidImageRequestID else { return }
        requestID = viewModel.requestThumbnail(for: asset) { loaded in
            guard let loaded else { return }
            self.image = loaded
        }
    }
}
