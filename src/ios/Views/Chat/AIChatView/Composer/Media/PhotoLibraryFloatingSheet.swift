//
//  PhotoLibraryFloatingSheet.swift
//  Psyche - custom floating photo-library sheet (AIChatView composer)
//
//  Replaces the system PhotosPicker UI with an in-app floating glass sheet:
//  a Photos-framework grid (PHAsset + PHCachingImageManager) sorted newest
//  first, supporting images and videos, multi-select up to 50 with numbered
//  badges, video durations, "Expand / Collapse" height toggle, drag-to-expand /
//  drag-to-dismiss, limited-library banner and explicit permission states.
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
    @State private var isExpanded = false
    @State private var dragTranslation: CGFloat = 0

    private let gridColumns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2)
    ]

    var body: some View {
        GeometryReader { proxy in
            let width = min(
                max(0, proxy.size.width - 2 * FloatingSheetMetrics.horizontalMargin),
                FloatingSheetMetrics.maximumWidth
            )
            let availableHeight = max(220, proxy.size.height - 2 * FloatingSheetMetrics.verticalMargin)
            let collapsedHeight = min(availableHeight, max(300, proxy.size.height * 0.50))
            let expandedHeight = min(availableHeight, max(collapsedHeight, proxy.size.height * 0.90))
            let baseHeight = isExpanded ? expandedHeight : collapsedHeight
            let height = min(expandedHeight, max(180, baseHeight - dragTranslation))

            sheetBody(width: width, height: height)
                .frame(width: width, height: height, alignment: .top)
                .psycheFloatingGlassSheet(cornerRadius: FloatingSheetMetrics.cornerRadius, showsShadow: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            viewModel.handleSceneActive()
        }
    }

    // MARK: Chrome

    private func sheetBody(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            header
            if viewModel.accessState == .limited {
                limitedAccessBanner
            }
            contentArea
            if showsFooter {
                footer
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .background(Color.clear)
    }

    private var header: some View {
        VStack(spacing: PsycheSpacing.xs) {
            Capsule()
                .fill(PsycheColors.textTertiary.opacity(0.45))
                .frame(width: 36, height: 4)
                .padding(.top, PsycheSpacing.sm)
                .accessibilityHidden(true)

            HStack(spacing: PsycheSpacing.sm) {
                Button {
                    dismissSheet()
                } label: {
                    PsycheIconView(.close, size: 14)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .frame(width: 30, height: 30)
                        .background(PsycheColors.bgTertiary, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Close"))

                Text("Photo Library")
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: PsycheSpacing.xs)

                Button {
                    toggleExpanded()
                } label: {
                    HStack(spacing: PsycheSpacing.xxs) {
                        PsycheIconView(isExpanded ? .chevronDown : .chevronUp, size: 11)
                        Text(isExpanded ? "Collapse" : "Expand")
                            .font(PsycheTypography.labelMedium)
                    }
                    .foregroundStyle(PsycheColors.textAccent)
                    .padding(.horizontal, PsycheSpacing.smPlus)
                    .padding(.vertical, PsycheSpacing.xsPlus)
                    .background(PsycheColors.bgTertiary, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text(isExpanded ? "Collapse" : "Expand"))
            }
            .padding(.horizontal, PsycheSpacing.md)
        }
        .padding(.bottom, PsycheSpacing.sm)
        .contentShape(Rectangle())
        .gesture(headerDragGesture)
    }

    private var headerDragGesture: some Gesture {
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
                    dismissSheet()
                } else {
                    withAnimation(animation) { dragTranslation = 0 }
                }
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
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.vertical, PsycheSpacing.xsPlus)
        .background(
            PsycheColors.statusWarningBg.opacity(0.7),
            in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        )
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.bottom, PsycheSpacing.sm)
    }

    // MARK: Content

    @ViewBuilder
    private var contentArea: some View {
        switch viewModel.accessState {
        case .requesting:
            stateMessage {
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
                showsSettingsButton: true
            )
        case .restricted:
            permissionStateView(
                icon: .photos,
                title: AppLocalized("Photo access is restricted"),
                message: AppLocalized("Photo access is restricted on this device."),
                showsSettingsButton: true
            )
        case .authorized, .limited:
            libraryContent
        }
    }

    private var libraryContent: some View {
        Group {
            if viewModel.totalCount == 0 {
                stateMessage {
                    PsycheIconView(.photos, size: 30)
                        .foregroundStyle(PsycheColors.iconSecondary)
                    Text("No photos or videos")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                photoGrid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var photoGrid: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: gridColumns, spacing: 2) {
                ForEach(viewModel.assets.indices, id: \.self) { index in
                    let asset = viewModel.assets[index]
                    PhotoLibraryGridCell(
                        selectionIndex: viewModel.selectionIndex(for: asset),
                        isVideo: asset.mediaType == .video,
                        duration: asset.duration,
                        cachedThumbnail: { viewModel.cachedThumbnail(for: asset) },
                        requestThumbnail: { completion in
                            viewModel.requestThumbnail(for: asset, completion: completion)
                        },
                        cancelThumbnailRequest: { requestID in
                            viewModel.cancelThumbnailRequest(requestID)
                        },
                        onCellAppear: { viewModel.updatePrefetchWindow(centerIndex: index) },
                        onTap: { viewModel.toggleSelection(asset) }
                    )
                }
            }
            .padding(.horizontal, PsycheSpacing.xxs)
            .padding(.bottom, PsycheSpacing.sm)
        }
    }

    private func stateMessage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: PsycheSpacing.md) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(PsycheSpacing.xxl)
    }

    private func permissionStateView(
        icon: PsycheIcon,
        title: String,
        message: String,
        showsSettingsButton: Bool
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
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.smPlus)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .padding(.top, PsycheSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PsycheSpacing.xxl)
        .padding(.vertical, PsycheSpacing.lg)
    }

    // MARK: Footer

    private var showsFooter: Bool {
        switch viewModel.accessState {
        case .authorized, .limited: return true
        default: return false
        }
    }

    private var canAdd: Bool {
        !viewModel.selectedAssets.isEmpty
    }

    private var addButtonTitle: String {
        let count = viewModel.selectedAssets.count
        return count > 0
            ? String(format: AppLocalized("Add (%lld)"), count)
            : AppLocalized("Add")
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(PsycheColors.borderLight)
                .frame(height: PsycheSpacing.px)
            HStack(spacing: PsycheSpacing.md) {
                footerHint
                    .font(PsycheTypography.labelSmall)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 0)

                Button {
                    confirmSelection()
                } label: {
                    Text(addButtonTitle)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.sm)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                        .opacity(canAdd ? 1 : PsycheMotion.disabledOpacity)
                        .contentShape(Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(!canAdd)
                .accessibilityLabel(Text(addButtonTitle))
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
        }
    }

    @ViewBuilder
    private var footerHint: some View {
        if viewModel.isAtLimit {
            Text("You can attach up to 50 items.")
                .foregroundStyle(PsycheColors.statusWarningText)
        } else if viewModel.selectedAssets.isEmpty {
            Text("Select photos and videos")
                .foregroundStyle(PsycheColors.textSecondary)
        } else {
            Text(String(format: AppLocalized("%lld selected"), viewModel.selectedAssets.count))
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }

    // MARK: Actions

    private func toggleExpanded() {
        withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
            dragTranslation = 0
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

// MARK: - Grid Cell

private struct PhotoLibraryGridCell: View {
    let selectionIndex: Int?
    let isVideo: Bool
    let duration: TimeInterval
    let cachedThumbnail: () -> UIImage?
    let requestThumbnail: (@escaping (UIImage?) -> Void) -> PHImageRequestID
    let cancelThumbnailRequest: (PHImageRequestID) -> Void
    let onCellAppear: () -> Void
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { thumbnail }
                .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous))
                .overlay { selectionRing }
                .contentShape(RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .onAppear {
            onCellAppear()
            loadThumbnailIfNeeded()
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                cancelThumbnailRequest(requestID)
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
                .frame(width: 24, height: 24)
                .background(PsycheColors.interactivePrimaryBg, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                }
        } else {
            Circle()
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
                .background(Circle().fill(Color.black.opacity(0.22)))
                .frame(width: 24, height: 24)
        }
    }

    @ViewBuilder
    private var selectionRing: some View {
        if selectionIndex != nil {
            RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
                .strokeBorder(PsycheColors.interactivePrimaryBg, lineWidth: 3)
        }
    }

    private func loadThumbnailIfNeeded() {
        if let cached = cachedThumbnail() {
            image = cached
            return
        }
        guard requestID == PHInvalidImageRequestID else { return }
        requestID = requestThumbnail { loaded in
            guard let loaded else { return }
            self.image = loaded
        }
    }
}
