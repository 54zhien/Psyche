//
//  CameraFloatingSheet.swift
//  Psyche - custom AVFoundation camera bottom sheet (AIChatView composer)
//
//  Replaces the old full-screen `UIImagePickerController` camera with a
//  bottom-attached, full-width sheet (rounded top corners, flush bottom) whose
//  live `AVCaptureVideoPreviewLayer` preview fills the whole sheet. Floating
//  Liquid Glass controls sit over the preview: back chevron, large shutter and
//  an ellipsis that expands into a vertical flash / switch-camera / close stack
//  on the trailing side. Captures are handed back as `UIImage`s and the sheet
//  stays open for consecutive shots; the capture session only runs while the
//  sheet is visible and the app is active.
//
//  All `AVCaptureSession` work (`startRunning`, configuration, input swaps,
//  capture) happens on a dedicated serial queue so the main thread never blocks.
//  The photo output delegate is retained by the controller for the duration of
//  a capture and released on the main thread once the callback lands.
//

import AVFoundation
import SwiftUI
import UIKit

// MARK: - Orientation

/// Maps the interface orientation to an AVFoundation connection orientation.
/// Uses the iOS 17 rotation-angle API when available and falls back to the
/// deprecated `videoOrientation` setter on iOS 16.
struct CameraVideoOrientation: Equatable {
    enum InterfaceOrientation {
        case portrait
        case portraitUpsideDown
        case landscapeLeft
        case landscapeRight
    }

    let interface: InterfaceOrientation

    @MainActor
    static func current() -> CameraVideoOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        switch scene?.interfaceOrientation ?? .portrait {
        case .portraitUpsideDown:
            return CameraVideoOrientation(interface: .portraitUpsideDown)
        case .landscapeLeft:
            return CameraVideoOrientation(interface: .landscapeLeft)
        case .landscapeRight:
            return CameraVideoOrientation(interface: .landscapeRight)
        case .portrait, .unknown:
            return CameraVideoOrientation(interface: .portrait)
        @unknown default:
            return CameraVideoOrientation(interface: .portrait)
        }
    }

    var videoOrientation: AVCaptureVideoOrientation {
        switch interface {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }

    /// Rotation angle for `AVCaptureConnection.videoRotationAngle` (iOS 17+).
    var videoRotationAngle: CGFloat {
        switch interface {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        }
    }

    func apply(to connection: AVCaptureConnection) {
        if #available(iOS 17.0, *) {
            let angle = videoRotationAngle
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
                return
            }
        }
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = videoOrientation
        }
    }
}

// MARK: - Flash

/// Tri-state flash setting cycled by the camera sheet's flash button:
/// off -> auto -> on -> off (skipping modes the active camera does not support).
enum CameraFlashMode: CaseIterable, Equatable {
    case off
    case auto
    case on

    var deviceMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }

    /// SF Symbol base glyph. Auto adds the "A" badge in the view, which keeps
    /// the indicator reliable on every iOS 16+ system.
    var symbolName: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto, .on: return "bolt.fill"
        }
    }

    /// Localized accessibility value (`Flash Off` / `Flash Auto` / `Flash On`).
    var accessibilityTitle: String {
        switch self {
        case .off: return AppLocalized("Flash Off")
        case .auto: return AppLocalized("Flash Auto")
        case .on: return AppLocalized("Flash On")
        }
    }
}

// MARK: - Session Controller

private enum CameraConfigurationError: Error {
    case noDevice
    case cannotAddInput
    case cannotAddOutput
}

/// Owns the capture session and its serial queue. Methods called from SwiftUI
/// run on the main actor; session configuration and capture calls hop to
/// `sessionQueue`, and published state is only mutated on the main thread.
final class CameraSessionController: ObservableObject {
    enum AccessState: Equatable {
        case checking
        case requesting
        case ready
        case denied
        case restricted
        case unavailable
        case failed(String)
    }

    let session = AVCaptureSession()

    @Published private(set) var accessState: AccessState = .checking
    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var canSwitchCamera = false
    @Published private(set) var isCapturing = false
    @Published private(set) var isSwitchingCamera = false
    @Published private(set) var captureError: String?
    @Published private(set) var flashMode: CameraFlashMode = .off
    /// Flash modes the active camera supports, in cycle order; always contains `.off`.
    @Published private(set) var supportedFlashModes: [CameraFlashMode] = [.off]

    /// False for front cameras and cameras without a flash; the flash control is disabled.
    var canUseFlash: Bool {
        supportedFlashModes.count > 1
    }

    /// Invoked on the main actor for every successfully captured frame.
    var onCapture: ((UIImage) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.psyche.camera.session", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let processorLock = NSLock()
    private var processors: [UUID: CameraPhotoCaptureProcessor] = [:]

    // Main-thread flags.
    private var isStarted = false
    private var isSheetActive = false

    // sessionQueue-owned state.
    private var videoInput: AVCaptureDeviceInput?
    private var currentPosition: AVCaptureDevice.Position = .back
    private var isSessionConfigured = false
    private var isSessionRunning = false

    deinit {
        let session = self.session
        let queue = self.sessionQueue
        queue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    // MARK: Lifecycle

    @MainActor
    func start() {
        isStarted = true
        isSheetActive = true
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            prepareSession()
        case .notDetermined:
            accessState = .requesting
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.isStarted else { return }
                    if granted {
                        self.prepareSession()
                    } else {
                        self.accessState = .denied
                    }
                }
            }
        case .denied:
            accessState = .denied
        case .restricted:
            accessState = .restricted
        @unknown default:
            accessState = .denied
        }
    }

    @MainActor
    func stop() {
        isStarted = false
        isSheetActive = false
        isCapturing = false
        clearProcessors()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.isSessionRunning = false
            guard self.isSessionConfigured else { return }
            self.session.beginConfiguration()
            if let input = self.videoInput {
                for existing in self.session.inputs where existing === input {
                    self.session.removeInput(existing)
                    break
                }
            }
            for existing in self.session.outputs where existing === self.photoOutput {
                self.session.removeOutput(existing)
                break
            }
            self.session.commitConfiguration()
            self.videoInput = nil
            self.isSessionConfigured = false
        }
    }

    @MainActor
    func pauseForBackground() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.isSessionRunning = false
        }
    }

    @MainActor
    func handleAppBecameActive() {
        guard isStarted, isSheetActive else { return }
        if accessState == .denied || accessState == .restricted {
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                prepareSession()
            }
            return
        }
        guard accessState == .ready else { return }
        resumeRunning()
    }

    // MARK: Configuration

    @MainActor
    private func prepareSession() {
        if accessState != .ready {
            accessState = .checking
        }
        let desiredPosition = position
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let canSwitch: Bool
            let activePosition: AVCaptureDevice.Position
            let flashModes: [CameraFlashMode]
            do {
                try self.configureSessionIfNeeded(position: desiredPosition)
                activePosition = self.currentPosition
                canSwitch = Self.availableCameraPositions().count > 1
                flashModes = Self.supportedFlashModes(for: self.videoInput?.device)
            } catch {
                let state = Self.accessState(for: error)
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.accessState = state
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                self.accessState = .ready
                self.position = activePosition
                self.canSwitchCamera = canSwitch
                self.applyFlashSupport(flashModes)
                self.resumeRunning()
            }
        }
    }

    /// Cycle order is off -> auto -> on -> off, skipping modes the current
    /// camera does not support. Front cameras and devices without a flash keep
    /// only `.off`, which disables the flash control.
    private static func supportedFlashModes(for device: AVCaptureDevice?) -> [CameraFlashMode] {
        guard let device, device.hasFlash else { return [.off] }
        return CameraFlashMode.allCases.filter { mode in
            mode == .off || device.isFlashModeSupported(mode.deviceMode)
        }
    }

    /// Applies the active camera's flash capabilities and falls back to `.off`
    /// when the current selection is no longer supported (e.g. after switching
    /// to the front camera).
    @MainActor
    private func applyFlashSupport(_ modes: [CameraFlashMode]) {
        let resolved = modes.contains(.off) ? modes : [.off] + modes
        supportedFlashModes = resolved
        if !resolved.contains(flashMode) {
            flashMode = .off
        }
    }

    /// Advances the flash setting to the next mode supported by the active camera.
    @MainActor
    func cycleFlashMode() {
        let modes = supportedFlashModes
        guard modes.count > 1 else {
            flashMode = .off
            return
        }
        guard let currentIndex = modes.firstIndex(of: flashMode) else {
            flashMode = modes[0]
            return
        }
        flashMode = modes[(currentIndex + 1) % modes.count]
    }

    private func configureSessionIfNeeded(position: AVCaptureDevice.Position) throws {
        if isSessionConfigured { return }
        guard let device = Self.captureDevice(for: position) else {
            throw CameraConfigurationError.noDevice
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw CameraConfigurationError.cannotAddInput
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }
        guard session.canAddInput(input) else {
            throw CameraConfigurationError.cannotAddInput
        }
        session.addInput(input)
        guard session.canAddOutput(photoOutput) else {
            session.removeInput(input)
            throw CameraConfigurationError.cannotAddOutput
        }
        session.addOutput(photoOutput)
        videoInput = input
        currentPosition = device.position
        isSessionConfigured = true
    }

    private static func captureDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            return device
        }
        let deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInDualCamera,
            .builtInDualWideCamera,
            .builtInTripleCamera,
            .builtInTrueDepthCamera,
            .builtInWideAngleCamera
        ]
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: position
        ).devices.first
    }

    private static func availableCameraPositions() -> [AVCaptureDevice.Position] {
        var positions: [AVCaptureDevice.Position] = []
        if captureDevice(for: .back) != nil { positions.append(.back) }
        if captureDevice(for: .front) != nil { positions.append(.front) }
        return positions
    }

    private static func accessState(for error: Error) -> AccessState {
        switch error {
        case CameraConfigurationError.noDevice:
            return .unavailable
        case CameraConfigurationError.cannotAddInput, CameraConfigurationError.cannotAddOutput:
            return .failed(AppLocalized("Couldn't start the camera."))
        default:
            return .failed(AppLocalized("Couldn't start the camera."))
        }
    }

    @MainActor
    private func resumeRunning() {
        guard isStarted, isSheetActive, accessState == .ready else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        sessionQueue.async { [weak self] in
            self?.startSessionOnQueue()
        }
    }

    private func startSessionOnQueue() {
        guard isSessionConfigured, !session.isRunning else { return }
        session.startRunning()
        isSessionRunning = session.isRunning
    }

    // MARK: Switching

    @MainActor
    func switchCamera() {
        guard accessState == .ready, !isSwitchingCamera, !isCapturing else { return }
        let target: AVCaptureDevice.Position = position == .front ? .back : .front
        isSwitchingCamera = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            var failed = false
            do {
                try self.switchInputOnQueue(to: target)
            } catch {
                failed = true
            }
            let newPosition = self.currentPosition
            let newCanSwitch = Self.availableCameraPositions().count > 1
            let flashModes = Self.supportedFlashModes(for: self.videoInput?.device)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSwitchingCamera = false
                if failed {
                    self.captureError = AppLocalized("Couldn't switch cameras.")
                } else {
                    self.position = newPosition
                    self.canSwitchCamera = newCanSwitch
                    self.applyFlashSupport(flashModes)
                }
            }
        }
    }

    private func switchInputOnQueue(to target: AVCaptureDevice.Position) throws {
        guard isSessionConfigured, let oldInput = videoInput else {
            throw CameraConfigurationError.cannotAddInput
        }
        guard let device = Self.captureDevice(for: target) else {
            throw CameraConfigurationError.noDevice
        }
        let newInput: AVCaptureDeviceInput
        do {
            newInput = try AVCaptureDeviceInput(device: device)
        } catch {
            throw CameraConfigurationError.cannotAddInput
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.removeInput(oldInput)
        guard session.canAddInput(newInput) else {
            session.addInput(oldInput)
            throw CameraConfigurationError.cannotAddInput
        }
        session.addInput(newInput)
        videoInput = newInput
        currentPosition = device.position
    }

    // MARK: Capture

    @MainActor
    func capturePhoto() {
        guard accessState == .ready, !isCapturing, isStarted, isSheetActive else { return }
        let orientation = CameraVideoOrientation.current()
        let requestedFlash = flashMode
        isCapturing = true
        if captureError != nil {
            captureError = nil
        }
        let output = photoOutput
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.isSessionRunning, self.session.isRunning else {
                Task { @MainActor [weak self] in
                    self?.isCapturing = false
                    self?.captureError = AppLocalized("Camera is not ready. Please try again.")
                }
                return
            }
            let settings: AVCapturePhotoSettings
            if output.availablePhotoCodecTypes.contains(.jpeg) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            } else {
                settings = AVCapturePhotoSettings()
            }
            // Only apply a flash mode the active device actually supports;
            // front cameras / flashless devices always capture with `.off`.
            let device = self.videoInput?.device
            if let device, device.hasFlash, device.isFlashModeSupported(requestedFlash.deviceMode) {
                settings.flashMode = requestedFlash.deviceMode
            } else {
                settings.flashMode = .off
            }
            if let connection = output.connection(with: .video) {
                orientation.apply(to: connection)
            }
            let captureID = UUID()
            let processor = CameraPhotoCaptureProcessor { [weak self] data in
                Task { @MainActor in
                    self?.handleCaptureFinished(id: captureID, data: data)
                }
            }
            self.addProcessor(processor, for: captureID)
            output.capturePhoto(with: settings, delegate: processor)
        }
    }

    private func addProcessor(_ processor: CameraPhotoCaptureProcessor, for id: UUID) {
        processorLock.lock()
        processors[id] = processor
        processorLock.unlock()
    }

    private func removeProcessor(for id: UUID) {
        processorLock.lock()
        processors.removeValue(forKey: id)
        processorLock.unlock()
    }

    private func clearProcessors() {
        processorLock.lock()
        processors.removeAll()
        processorLock.unlock()
    }

    @MainActor
    private func handleCaptureFinished(id: UUID, data: Data?) {
        removeProcessor(for: id)
        guard isStarted, isSheetActive else { return }
        isCapturing = false
        guard let data, let image = UIImage(data: data) else {
            captureError = AppLocalized("Couldn't take the photo. Please try again.")
            return
        }
        captureError = nil
        onCapture?(image)
    }
}

// MARK: - Photo Capture Delegate

/// One-shot `AVCapturePhotoCaptureDelegate`. AVFoundation retains the delegate
/// for the capture; the controller also keeps it in `processors` until the main
/// thread handles the result, then releases it.
private final class CameraPhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate {
    private let lock = NSLock()
    private var finished = false
    private var data: Data?
    private let completion: (Data?) -> Void

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if error == nil, let payload = photo.fileDataRepresentation() {
            lock.lock()
            data = payload
            lock.unlock()
        }
        complete()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        // Success completes in `didFinishProcessingPhoto` once the bytes are
        // available; calling `complete()` here on a nil error could race ahead
        // of that callback and drop the capture. Only surface errors here.
        guard error != nil else { return }
        lock.lock()
        data = nil
        lock.unlock()
        complete()
    }

    private func complete() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let payload = data
        data = nil
        lock.unlock()
        completion(payload)
    }
}

// MARK: - Preview

private struct CameraPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    var cornerRadius: CGFloat = FloatingSheetMetrics.fallbackCornerRadius

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.cornerRadius = cornerRadius
        return view
    }

    func updateUIView(_ view: CameraPreviewUIView, context: Context) {
        if view.previewLayer.session !== session {
            view.previewLayer.session = session
        }
        view.previewLayer.videoGravity = .resizeAspectFill
        if view.cornerRadius != cornerRadius {
            view.cornerRadius = cornerRadius
        }
    }
}

@MainActor
final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // `layerClass` guarantees the backing layer type.
        layer as! AVCaptureVideoPreviewLayer
    }

    /// Mirrors the floating card's corner radius on the preview layer itself
    /// (in addition to the SwiftUI clip) so the hosted video layer cannot spill
    /// past the card corners.
    var cornerRadius: CGFloat = FloatingSheetMetrics.fallbackCornerRadius {
        didSet { applyCornerMask() }
    }

    private var appliedOrientation: CameraVideoOrientation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        previewLayer.videoGravity = .resizeAspectFill
        applyCornerMask()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyCornerMask() {
        layer.cornerCurve = .continuous
        layer.cornerRadius = cornerRadius
        layer.maskedCorners = [
            .layerMinXMinYCorner, .layerMaxXMinYCorner,
            .layerMinXMaxYCorner, .layerMaxXMaxYCorner
        ]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyCornerMask()
        updateVideoOrientation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateVideoOrientation()
    }

    func updateVideoOrientation() {
        guard let connection = previewLayer.connection else { return }
        let orientation = CameraVideoOrientation.current()
        // Only touch the connection when the interface orientation actually
        // changes; re-applying on every SwiftUI update churns the capture
        // pipeline.
        guard orientation != appliedOrientation else { return }
        appliedOrientation = orientation
        orientation.apply(to: connection)
    }
}

// MARK: - Floating Sheet

/// Camera bottom sheet shown by `ComposerMediaSheetsModifier`. Keeps the
/// session alive for consecutive captures and hands each photo to `onCapture`
/// on the main thread; dismiss through the environment action, the back
/// chevron or the expanded close button.
struct CameraFloatingSheet: View {
    let onCapture: (UIImage) -> Void

    @StateObject private var controller = CameraSessionController()
    @Environment(\.floatingSheetDismiss) private var dismissSheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.floatingSheetSafeAreaInsets) private var sheetSafeAreaInsets
    @State private var flashOpacity: Double = 0
    @State private var showsMoreControls = false

    private let controlSize = FloatingSheetMetrics.controlVisualSize
    private let shutterSize = FloatingSheetMetrics.cameraShutterOuterSize

    var body: some View {
        GeometryReader { proxy in
            let margin = FloatingSheetMetrics.panelMargin
            let topSafeArea = max(sheetSafeAreaInsets.top, proxy.safeAreaInsets.top)
            let availableHeight = FloatingSheetMetrics.availableHeight(
                windowSize: proxy.size,
                topSafeArea: topSafeArea,
                margin: margin
            )
            let height = FloatingSheetMetrics.cameraSheetHeight(for: availableHeight)
            let panelWidth = max(1, proxy.size.width - margin * 2)
            let cornerRadius = FloatingSheetMetrics.panelCornerRadius(margin: margin)
            let bottomPadding = FloatingSheetMetrics.cameraMinimumControlBottomPadding
            let leadingPadding = FloatingSheetMetrics.cameraControlEdgeInset
            let trailingPadding = FloatingSheetMetrics.cameraControlEdgeInset
            ZStack(alignment: .bottom) {
                Group {
                    if controller.accessState == .ready {
                        readySheet(
                            height: height,
                            cornerRadius: cornerRadius,
                            bottomPadding: bottomPadding,
                            leadingPadding: leadingPadding,
                            trailingPadding: trailingPadding
                        )
                    } else {
                        statusSheet(
                            height: height,
                            cornerRadius: cornerRadius,
                            bottomPadding: bottomPadding,
                            leadingPadding: leadingPadding,
                            trailingPadding: trailingPadding
                        )
                    }
                }
                .frame(width: panelWidth, height: height, alignment: .top)
                .padding(.bottom, margin)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
        }
        .onAppear {
            showsMoreControls = false
            controller.onCapture = onCapture
            controller.start()
        }
        .onDisappear {
            showsMoreControls = false
            controller.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            controller.pauseForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            controller.handleAppBecameActive()
        }
    }

    // MARK: Ready Sheet

    private func readySheet(
        height: CGFloat,
        cornerRadius: CGFloat,
        bottomPadding: CGFloat,
        leadingPadding: CGFloat,
        trailingPadding: CGFloat
    ) -> some View {
        ZStack {
            CameraPreviewRepresentable(
                session: controller.session,
                cornerRadius: cornerRadius
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)

            Color.white
                .opacity(flashOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            captureErrorToast
        }
        .frame(height: height)
        .clipShape(FloatingSheetMetrics.panelShape(cornerRadius: cornerRadius))
        .overlay(alignment: .bottom) {
            bottomControlRow(
                bottomPadding: bottomPadding,
                leadingPadding: leadingPadding,
                trailingPadding: trailingPadding
            )
        }
        .overlay(alignment: .bottomTrailing) {
            trailingControlsColumn
                .padding(.trailing, trailingPadding)
                .padding(.bottom, bottomPadding + (shutterSize - controlSize) / 2)
        }
    }

    @ViewBuilder
    private var captureErrorToast: some View {
        if let error = controller.captureError {
            Text(error)
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.vertical, PsycheSpacing.xsPlus)
                .background(Color.black.opacity(0.68), in: Capsule())
                .padding(.horizontal, PsycheSpacing.xxl)
                .padding(.top, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func bottomControlRow(
        bottomPadding: CGFloat,
        leadingPadding: CGFloat,
        trailingPadding: CGFloat
    ) -> some View {
        HStack(alignment: .center, spacing: 0) {
            backButton(style: .onMedia)
            Spacer(minLength: 0)
            shutterButton
            Spacer(minLength: 0)
            Color.clear
                .frame(width: controlSize, height: controlSize)
                .allowsHitTesting(false)
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .padding(.bottom, bottomPadding)
    }

    private var trailingControlsColumn: some View {
        VStack(spacing: FloatingSheetMetrics.cameraControlSpacing) {
            if showsMoreControls {
                flashButton
                    .transition(controlTransition)
                switchCameraButton
                    .transition(controlTransition)
                closeButton(style: .onMedia)
                    .transition(controlTransition)
            } else {
                moreButton
                    .transition(controlTransition)
            }
        }
    }

    private var controlTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.7, anchor: .bottom))
    }

    private var moreButton: some View {
        Button {
            withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
                showsMoreControls = true
            }
        } label: {
            glassCircleGlyph(PsycheIconView(.ellipsis, size: 18), style: .onMedia)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("More"))
    }

    private var flashButton: some View {
        let mode = controller.flashMode
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            controller.cycleFlashMode()
        } label: {
            glassCircleGlyph(flashGlyph(for: mode), style: .onMedia, disabled: !controller.canUseFlash)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(!controller.canUseFlash)
        .accessibilityLabel(Text("Flash"))
        .accessibilityValue(Text(mode.accessibilityTitle))
    }

    private func flashGlyph(for mode: CameraFlashMode) -> some View {
        ZStack(alignment: .bottomTrailing) {
            PsycheIconView(systemName: mode.symbolName, size: 20, fallbackWeight: .semibold)
            if mode == .auto {
                Text(verbatim: "A")
                    .font(.system(size: 8, weight: .heavy, design: .rounded))
                    .foregroundStyle(.black)
                    .frame(width: 12, height: 12)
                    .background(Color.white, in: Circle())
                    .offset(x: 5, y: 4)
                    .accessibilityHidden(true)
            }
        }
    }

    private var switchCameraButton: some View {
        let isDisabled = !controller.canSwitchCamera || controller.isSwitchingCamera || controller.isCapturing
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            controller.switchCamera()
        } label: {
            glassCircleGlyph(
                PsycheIconView(systemName: "arrow.triangle.2.circlepath.camera", size: 20, fallbackWeight: .semibold),
                style: .onMedia,
                disabled: isDisabled
            )
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(isDisabled)
        .accessibilityLabel(Text("Switch Camera"))
    }

    private func backButton(style: FloatingGlassControlStyle) -> some View {
        Button {
            dismissCamera()
        } label: {
            glassCircleGlyph(PsycheIconView(.chevronLeft, size: 18), style: style)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Back"))
    }

    /// The expanded column's X only collapses the column back to `...`; leaving
    /// the camera stays the job of the back chevron.
    private func closeButton(style: FloatingGlassControlStyle) -> some View {
        Button {
            withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
                showsMoreControls = false
            }
        } label: {
            glassCircleGlyph(PsycheIconView(.close, size: 17), style: style)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Collapse"))
    }

    private func glassCircleGlyph<Glyph: View>(
        _ glyph: Glyph,
        style: FloatingGlassControlStyle,
        disabled: Bool = false
    ) -> some View {
        glyph
            .foregroundStyle(style.foregroundColor)
            .shadow(color: style.glyphShadowColor, radius: 1.5, y: 0.5)
            .frame(width: controlSize, height: controlSize)
            .floatingGlassControl(in: Circle(), style: style)
            .opacity(disabled ? 0.35 : 1)
    }

    private var shutterButton: some View {
        Button {
            capture()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(
                        Color.white.opacity(0.95),
                        lineWidth: FloatingSheetMetrics.cameraShutterRingWidth
                    )
                    .frame(width: shutterSize, height: shutterSize)
                Circle()
                    .fill(Color.white)
                    .frame(
                        width: FloatingSheetMetrics.cameraShutterInnerSize,
                        height: FloatingSheetMetrics.cameraShutterInnerSize
                    )
            }
            .shadow(color: Color.black.opacity(0.24), radius: 6, y: 2)
            .opacity(controller.isCapturing ? 0.55 : 1)
            .scaleEffect(controller.isCapturing && !reduceMotion ? 0.94 : 1)
            .animation(
                PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion),
                value: controller.isCapturing
            )
            .contentShape(Circle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(controller.isCapturing)
        .accessibilityLabel(Text("Take Photo"))
    }

    private func capture() {
        guard !controller.isCapturing else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !reduceMotion {
            withAnimation(.easeOut(duration: 0.06)) {
                flashOpacity = 0.75
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                withAnimation(.easeIn(duration: 0.18)) {
                    flashOpacity = 0
                }
            }
        }
        controller.capturePhoto()
    }

    private func dismissCamera() {
        controller.stop()
        dismissSheet()
    }

    // MARK: Status Sheet (permission / unavailable / failed)

    private func statusSheet(
        height: CGFloat,
        cornerRadius: CGFloat,
        bottomPadding: CGFloat,
        leadingPadding: CGFloat,
        trailingPadding: CGFloat
    ) -> some View {
        ZStack {
            statusContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 44)
                .padding(.bottom, bottomPadding + controlSize + 16)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack {
                    backButton(style: .standard)
                    Spacer(minLength: 0)
                }
                .padding(.leading, leadingPadding)
                .padding(.trailing, trailingPadding)
                .padding(.bottom, bottomPadding)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: height)
        .psycheFloatingGlassSheet(
            in: FloatingSheetMetrics.panelShape(cornerRadius: cornerRadius),
            showsShadow: true
        )
    }

    @ViewBuilder
    private var statusContent: some View {
        switch controller.accessState {
        case .checking:
            statusMessage(
                icon: nil,
                title: AppLocalized("Starting camera…"),
                message: nil,
                showsProgress: true
            )
        case .requesting:
            statusMessage(
                icon: nil,
                title: AppLocalized("Requesting camera access…"),
                message: nil,
                showsProgress: true
            )
        case .denied:
            statusMessage(
                icon: .camera,
                title: AppLocalized("Camera access is off"),
                message: AppLocalized("Allow camera access in Settings to take photos."),
                showsOpenSettings: true
            )
        case .restricted:
            statusMessage(
                icon: .camera,
                title: AppLocalized("Camera access is restricted"),
                message: AppLocalized("Camera access is restricted on this device."),
                showsProgress: false
            )
        case .unavailable:
            statusMessage(
                icon: .camera,
                title: AppLocalized("No camera is available"),
                message: AppLocalized("No camera is available on this device."),
                showsProgress: false
            )
        case .failed(let message):
            statusMessage(
                icon: .warning,
                title: AppLocalized("Couldn't start the camera"),
                message: message,
                showsProgress: false
            )
        case .ready:
            EmptyView()
        }
    }

    private func statusMessage(
        icon: PsycheIcon?,
        title: String,
        message: String?,
        showsProgress: Bool = false,
        showsOpenSettings: Bool = false
    ) -> some View {
        VStack(spacing: PsycheSpacing.sm) {
            if showsProgress {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(PsycheColors.textSecondary)
            } else if let icon {
                PsycheIconView(icon, size: 28)
                    .foregroundStyle(PsycheColors.iconSecondary)
            }
            Text(title)
                .font(PsycheTypography.titleSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            if showsOpenSettings {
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
        .padding(.horizontal, PsycheSpacing.xl)
        .padding(.vertical, PsycheSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
