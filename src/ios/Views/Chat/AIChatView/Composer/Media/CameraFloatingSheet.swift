//
//  CameraFloatingSheet.swift
//  Psyche - custom AVFoundation camera floating sheet (AIChatView composer)
//
//  Replaces the old full-screen `UIImagePickerController` camera with a
//  floating glass card: live `AVCaptureVideoPreviewLayer` preview, shutter,
//  front/back switch and cancel. Captures are handed back as `UIImage`s and the
//  sheet stays open for consecutive shots; the capture session only runs while
//  the sheet is visible and the app is active.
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
struct CameraVideoOrientation {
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
            do {
                try self.configureSessionIfNeeded(position: desiredPosition)
                activePosition = self.currentPosition
                canSwitch = Self.availableCameraPositions().count > 1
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
                self.resumeRunning()
            }
        }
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
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSwitchingCamera = false
                if failed {
                    self.captureError = AppLocalized("Couldn't switch cameras.")
                } else {
                    self.position = newPosition
                    self.canSwitchCamera = newCanSwitch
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

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: CameraPreviewUIView, context: Context) {
        if view.previewLayer.session !== session {
            view.previewLayer.session = session
        }
        view.previewLayer.videoGravity = .resizeAspectFill
        view.updateVideoOrientation()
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        previewLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateVideoOrientation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateVideoOrientation()
    }

    func updateVideoOrientation() {
        guard let connection = previewLayer.connection else { return }
        CameraVideoOrientation.current().apply(to: connection)
    }
}

// MARK: - Floating Sheet

/// Camera card shown by `ComposerMediaSheetsModifier`. Keeps the session alive
/// for consecutive captures and hands each photo to `onCapture` on the main
/// thread; dismiss through the environment action or the Cancel button.
struct CameraFloatingSheet: View {
    let onCapture: (UIImage) -> Void

    @StateObject private var controller = CameraSessionController()
    @Environment(\.floatingSheetDismiss) private var dismissSheet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flashOpacity: Double = 0

    private let controlsHeight: CGFloat = 96

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = min(
                max(0, proxy.size.width - 2 * FloatingSheetMetrics.horizontalMargin),
                FloatingSheetMetrics.maximumWidth
            )
            let maxCardHeight = max(220, proxy.size.height - 2 * FloatingSheetMetrics.verticalMargin)
            if controller.accessState == .ready {
                readyCard(width: cardWidth, maxHeight: maxCardHeight)
            } else {
                statusCard(width: cardWidth, maxHeight: maxCardHeight)
            }
        }
        .onAppear {
            controller.onCapture = onCapture
            controller.start()
        }
        .onDisappear {
            controller.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            controller.pauseForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            controller.handleAppBecameActive()
        }
    }

    // MARK: Ready Card

    private func readyCard(width: CGFloat, maxHeight: CGFloat) -> some View {
        let maxPreview = max(140, maxHeight - controlsHeight)
        let previewHeight = min(width * 4 / 3, maxPreview)
        let cardHeight = previewHeight + controlsHeight
        return VStack(spacing: 0) {
            ZStack {
                CameraPreviewRepresentable(session: controller.session)
                    .frame(width: width, height: previewHeight)
                    .accessibilityHidden(true)

                Color.white
                    .opacity(flashOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if let error = controller.captureError {
                    Text(error)
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, PsycheSpacing.md)
                        .padding(.vertical, PsycheSpacing.xsPlus)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .padding(.horizontal, PsycheSpacing.md)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, PsycheSpacing.sm)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: width, height: previewHeight)
            .clipped()

            controlsBar
        }
        .frame(width: width, height: cardHeight, alignment: .top)
        .psycheFloatingGlassSheet(cornerRadius: FloatingSheetMetrics.cornerRadius, showsShadow: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var controlsBar: some View {
        HStack(spacing: PsycheSpacing.sm) {
            Button {
                controller.stop()
                dismissSheet()
            } label: {
                Text("Cancel")
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(.white)
                    .frame(width: 84, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Cancel"))

            Spacer(minLength: 0)

            Button {
                capture()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 4)
                        .frame(width: 70, height: 70)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 56, height: 56)
                }
                .opacity(controller.isCapturing ? 0.55 : 1)
                .contentShape(Circle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(controller.isCapturing)
            .accessibilityLabel(Text("Take Photo"))

            Spacer(minLength: 0)

            Button {
                controller.switchCamera()
            } label: {
                PsycheIconView(systemName: "arrow.triangle.2.circlepath.camera", size: 24, fallbackWeight: .medium)
                    .foregroundStyle(.white)
                    .frame(width: 84, height: 44, alignment: .trailing)
                    .opacity(controller.canSwitchCamera && !controller.isSwitchingCamera ? 1 : 0.35)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(!controller.canSwitchCamera || controller.isSwitchingCamera || controller.isCapturing)
            .accessibilityLabel(Text("Switch Camera"))
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .frame(height: controlsHeight)
        .background(Color.black.opacity(0.78))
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

    // MARK: Status Card (permission / unavailable / failed)

    private func statusCard(width: CGFloat, maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: PsycheSpacing.sm) {
                Text("Camera")
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer(minLength: 0)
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
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.top, PsycheSpacing.md)
            .padding(.bottom, PsycheSpacing.sm)

            statusContent
        }
        .frame(width: width, height: min(maxHeight, 320), alignment: .top)
        .psycheFloatingGlassSheet(cornerRadius: FloatingSheetMetrics.cornerRadius, showsShadow: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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
                        .padding(.horizontal, PsycheSpacing.lg)
                        .frame(height: 40)
                        .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                        .contentShape(Capsule())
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
