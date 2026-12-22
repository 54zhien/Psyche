//
//  ISHTerminalView.swift
//  Psyche
//

import SwiftUI
import UIKit

struct ISHTerminalView: View {
    var sessionId: String? = nil
    var showCloseButton: Bool = false
    var initCommand: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ISHTerminalViewModel()
    @State private var showFileBrowser = false
    @State private var showRootfsManagement = false
    @State private var ctrlActive = false
    @State private var keyboardActive = true
    /// Whether the software keyboard is currently visible (separate from first responder state).
    @State private var softwareKeyboardVisible = false
    /// URL captured from an OSC `PsycheOpenURL` marker emitted by /usr/local/bin/psyche-open - presented in
    /// an in-app WKWebView sheet.
    @State private var linkPreviewURL: URL?
    /// Track whether a sheet is presented so the implementation can resign first responder and stop
    /// fighting with text fields inside the sheet.
    private var isSheetPresented: Bool { showFileBrowser || showRootfsManagement }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                TerminalCanvasView(
                    emulator: viewModel.emulator,
                    onResize: { cols, rows in
                        viewModel.handleResize(cols: cols, rows: rows)
                    },
                    onPaste: { data in
                        viewModel.sendInput(data)
                    },
                    onTap: {
                        if softwareKeyboardVisible {
                            keyboardActive = false
                        } else if keyboardActive {
                            keyboardActive = false
                            DispatchQueue.main.async { keyboardActive = true }
                        } else {
                            keyboardActive = true
                        }
                    },
                    onDoubleTap: {
                        viewModel.sendInput(Data([0x09]))
                    }
                )

                TerminalInputView(
                    onInput: { data in viewModel.sendInput(data) },
                    applicationCursorKeys: viewModel.emulator.applicationCursorKeys,
                    isActive: $keyboardActive,
                    ctrlActive: $ctrlActive,
                    isTerminalVisible: !isSheetPresented
                )
                .frame(width: 1, height: 1)
                .opacity(0)
            }
            .ignoresSafeArea(.keyboard)

            TerminalKeyboardAccessory(
                onInput: { data in viewModel.sendInput(data) },
                ctrlActive: $ctrlActive,
                onShowFileBrowser: { showFileBrowser = true },
                onShowRootfsManagement: { showRootfsManagement = true },
                keyboardActive: $keyboardActive,
                softwareKeyboardVisible: softwareKeyboardVisible,
                onPaste: {
                    guard let text = UIPasteboard.general.string, !text.isEmpty,
                          let data = text.data(using: .utf8) else { return }
                    viewModel.sendInput(data)
                }
            )
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark")
                            .foregroundStyle(Color.white)
                    }
                    .environment(\.colorScheme, .dark)
                }
            }
            ToolbarItem(placement: .principal) {
                Text("Psyche Shell")
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
                    .environment(\.colorScheme, .dark)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    viewModel.clearScreen()
                } label: {
                    PsycheIconView(systemName: "paintbrush")
                        .foregroundStyle(Color.white)
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear {
            viewModel.startShell(sessionId: sessionId, initCommand: initCommand)
            PsycheOpenURLBroker.shared.terminalVisible = true
        }
        .onDisappear {
            PsycheOpenURLBroker.shared.terminalVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            TerminalRedrawLog.log("keyboardWillShow endFrame=\(end) active=\(keyboardActive)")
            softwareKeyboardVisible = true
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            TerminalRedrawLog.log("keyboardWillHide active=\(keyboardActive)")
            softwareKeyboardVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                FileBrowserView()
            }
        }
        .sheet(isPresented: $showRootfsManagement) {
            NavigationStack {
                RootfsManagementView()
            }
        }
        .onReceive(PsycheOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            if PsycheOpenURLBroker.isWebScheme(url.scheme),
               linkPreviewURL?.absoluteString != url.absoluteString {
                linkPreviewURL = url
            }
            PsycheOpenURLBroker.shared.consume()
        }
        .sheet(item: $linkPreviewURL) { url in
            PsycheLinkPreviewView(url: url, browserPool: nil)
        }
    }
}

// MARK: - View Model

/// Shell startup runs parts of its work in a detached task; every mutation of this view model still
/// happens on the main actor, which the detached task reaches through `MainActor.run`.
class ISHTerminalViewModel: ObservableObject, @unchecked Sendable {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminalViewModel")

    private var isShellStarted = false

    /// Monotonic token used to detect whether the currently installed global outputCallback still belongs
    /// to this VM instance.
    private static var generationCounter: Int = 0
    private static let generationLock = NSLock()
    private static var currentOwnerGeneration: Int = 0
    /// The generation this VM installed when it last called setupOutputCallback.
    private var myGeneration: Int = 0

    init() {
    }

    deinit {
        Self.generationLock.lock()
        let owner = Self.currentOwnerGeneration
        Self.generationLock.unlock()
        if owner == myGeneration && myGeneration != 0 {
            ISHKernel.shared.outputCallback = nil
        }
    }

    private func setupOutputCallback() {
        let emulator = self.emulator
        Self.generationLock.lock()
        Self.generationCounter += 1
        let gen = Self.generationCounter
        Self.currentOwnerGeneration = gen
        Self.generationLock.unlock()
        myGeneration = gen

        let pendingLock = NSLock()
        var pendingData = Data()
        let maxPendingBytes = 4 << 20
        ISHKernel.shared.outputCallback = { (data: Data) in
            pendingLock.lock()
            let wasEmpty = pendingData.isEmpty
            if pendingData.count + data.count > maxPendingBytes {
                let overflow = pendingData.count + data.count - maxPendingBytes
                if overflow >= pendingData.count {
                    pendingData.removeAll(keepingCapacity: true)
                    pendingData.append(contentsOf: data.suffix(maxPendingBytes))
                } else {
                    pendingData.removeFirst(overflow)
                    pendingData.append(data)
                }
            } else {
                pendingData.append(data)
            }
            pendingLock.unlock()
            guard wasEmpty else { return }
            DispatchQueue.main.async {
                pendingLock.lock()
                let drained = pendingData
                pendingData = Data()
                pendingLock.unlock()
                guard !drained.isEmpty else { return }
                emulator.feed(drained)
            }
        }
        emulator.onResponse = { [weak self] data in
            self?.sendInput(data)
        }
    }

    func startShell(sessionId: String? = nil, initCommand: String? = nil) {
        setupOutputCallback()

        guard !isShellStarted else { return }
        isShellStarted = true

        let totalStart = CFAbsoluteTimeGetCurrent()
        var stepStart = totalStart

        if ISHKernel.shared.isBooted && RootfsManager.shared.didResetWhileBooted {
            isShellStarted = false
            logger.warning("[StartShell] rootfs was reset this session; refusing to reuse stale kernel mount")
            let msg = "\r\n" + AppLocalized("The Linux environment was reset. Please restart the app to reinstall it before using the terminal.") + "\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        if !ISHKernel.shared.isBooted {
            do {
                stepStart = CFAbsoluteTimeGetCurrent()
                try RootfsManager.shared.installIfNeeded()
                logger.info("[StartShell] installIfNeeded: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            } catch {
                let msg = "Failed to install rootfs: \(error.localizedDescription)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }

            stepStart = CFAbsoluteTimeGetCurrent()
            let rootPath = RootfsManager.shared.rootfsPath.path
            let err = ISHKernel.shared.boot(withRootPath: rootPath)
            logger.info("[StartShell] boot: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            if err < 0 {
                let msg = "Failed to boot kernel: \(err)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }
        } else {
            logger.info("[StartShell] kernel already booted, skipping install+boot")
        }

        stepStart = CFAbsoluteTimeGetCurrent()
        RootfsManager.shared.applyDefaultMountOverlay()
        logger.info("[StartShell] applyDefaultMountOverlay: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")

        Task { @MainActor in MirrorSpeedTestViewModel.shared.autoDetectOnceIfNeeded() }

        if let sid = sessionId {
            let mountStart = CFAbsoluteTimeGetCurrent()
            logger.info("[StartShell] mountForSession dispatched (async) for \(sid)")
            Task.detached { [weak self] in
                await ISHExecutionCoordinator.shared.mountForSession(sid)
                await MainActor.run {
                    guard let self else { return }
                    self.logger.info("[StartShell] mountForSession: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - mountStart) * 1000))ms")
                    self.finishStartShell(totalStart: totalStart,
                                          sessionId: sessionId,
                                          initCommand: initCommand)
                }
            }
            return
        }

        finishStartShell(totalStart: totalStart, sessionId: sessionId, initCommand: initCommand)
    }

    /// The half of `startShell` that must run AFTER the session mount is in place: env vars, the login
    /// shell itself, and the initial input.
    private func finishStartShell(totalStart: CFAbsoluteTime,
                                  sessionId: String?,
                                  initCommand: String?) {
        var stepStart = CFAbsoluteTimeGetCurrent()

        stepStart = CFAbsoluteTimeGetCurrent()
        let customEnv = EnvVarStore.allAsDict()
        ISHKernel.shared.customEnvironment = customEnv
        logger.info("[StartShell] envVars: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms (\(customEnv.count) vars)")

        stepStart = CFAbsoluteTimeGetCurrent()
        let err = ISHKernel.shared.executeCommand(["/bin/sh", "-l"])
        logger.info("[StartShell] executeCommand(/bin/sh -l): \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
        if err < 0 {
            let msg = "Failed to start shell: \(err)\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        logger.info("[StartShell] TOTAL: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - totalStart) * 1000))ms (sessionId=\(sessionId ?? "nil"))")

        if sessionId != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = "cd /var/psyche && clear\n".data(using: .utf8) {
                    self?.sendInput(data)
                }
                if let cmd = initCommand, !cmd.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let data = cmd.data(using: .utf8) {
                            self?.sendInput(data)
                        }
                    }
                }
            }
        } else if let cmd = initCommand, !cmd.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = cmd.data(using: .utf8) {
                    self?.sendInput(data)
                }
            }
        }
    }

    /// Serial queue for sending input to the kernel TTY. tty_input() acquires a pthread mutex that can
    /// block when the kernel is busy, so the implementation must never call it on the main thread.
    private let inputQueue = DispatchQueue(label: "com.psyche.terminal.input")

    func sendInput(_ data: Data) {
        let tEnq = TerminalRedrawLog.nowMs()
        let size = data.count
        inputQueue.async {
            let tDeq = TerminalRedrawLog.nowMs()
            ISHKernel.shared.sendInput(data)
            let tWrite = TerminalRedrawLog.nowMs()
            TerminalRedrawLog.log(String(format: "sendInput bytes=%d enq->deq=%.1fms write=%.1fms",
                size, tDeq - tEnq, tWrite - tDeq))
        }
    }

    func clearScreen() {
        if let data = "clear\n".data(using: .utf8) {
            sendInput(data)
        }
        emulator.activeBuffer.clearScrollback()
    }

    func handleResize(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        ISHKernel.shared.setTerminalSize(Int32(cols), rows: Int32(rows))
    }
}

// MARK: - Quick Command Button

struct QuickCommandButton: View {
    let label: String
    let icon: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                PsycheIconView(systemName: icon, size: 12, fallbackWeight: .semibold)
                Text(label)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Color.white : Color(red: 0.56, green: 0.94, blue: 0.68))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
            .modifier(QuickCommandCapsuleSurface(isActive: isActive))
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

private struct QuickCommandCapsuleSurface: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(isActive ? .regular.tint(.blue).interactive() : .regular.interactive(), in: .capsule)
                .contentShape(Capsule())
        } else {
            content
                .background {
                    if reduceTransparency {
                        Capsule().fill(isActive ? Color.blue : Color(white: 0.22))
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay {
                                Capsule().fill(isActive ? Color.blue.opacity(0.65) : Color.white.opacity(0.08))
                            }
                    }
                }
                .overlay {
                    Capsule()
                        .strokeBorder(isActive ? Color.blue.opacity(0.75) : Color.white.opacity(0.18), lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                .contentShape(Capsule())
        }
    }
}

#Preview {
    NavigationStack {
        ISHTerminalView()
    }
}
