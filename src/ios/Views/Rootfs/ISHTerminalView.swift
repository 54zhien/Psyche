//
//  ISHTerminalView.swift
//  PsycheApp
//
//  Terminal view for iSH shell interaction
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
    /// Whether the software keyboard is currently visible (separate from first
    /// responder state). On Mac Catalyst or iPad with external keyboard, the
    /// software keyboard can be hidden while the input view remains first
    /// responder and continues to receive hardware key events.
    @State private var softwareKeyboardVisible = false
    /// URL captured from an OSC `PsycheOpenURL` marker emitted by
    /// /usr/local/bin/psyche-open — presented in an in-app WKWebView sheet.
    @State private var linkPreviewURL: URL?
    /// Track whether a sheet is presented so we can resign first responder
    /// and stop fighting with text fields inside the sheet.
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
                        // Toggle the keyboard. Mirrors TerminalKeyboardAccessory's
                        // Show/Hide button: if visible, hide; if hidden but input
                        // view is still first responder (external keyboard / user
                        // swiped it away), toggle off-then-on to force a fresh
                        // becomeFirstResponder cycle; otherwise just activate.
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

                // Invisible keyboard input capture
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
            // Terminal fills behind the keyboard so bounds changes never trigger SIGWINCH.
            .ignoresSafeArea(.keyboard)

            // Shortcut capsules float directly over the terminal canvas without a backing bar.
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
            // Claim the broker so AIChatView (which sits beneath our
            // fullScreenCover) stops presenting web URLs on top — otherwise
            // its .sheet(item: $safariURL) tries to present while the
            // fullScreenCover is up, SwiftUI dismisses the terminal to make
            // room for the sheet, and the user sees "terminal closes,
            // browser opens, loading forever". Cleared in .onDisappear.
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
            // Do NOT set keyboardActive = false here. On Mac Catalyst and
            // iPad with external keyboard, the software keyboard is hidden
            // but the TerminalKeyInputView must remain first responder to
            // receive hardware key events. Resigning first responder here
            // would break all keyboard input for interactive programs like
            // `gh auth login`, `read`, vim, etc.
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
        // In-app WKWebView preview for URLs emitted by `psyche-open` via
        // the OSC 1337 PsycheOpenURL marker. `TerminalEmulator` parses the
        // marker and forwards the URL through `PsycheOpenURLBroker`.
        // `.dropFirst()` skips the broker's current value on first attach
        // so a stale URL from an earlier session isn't re-presented.
        .onReceive(PsycheOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            // Only web schemes are routed here — psyche:// resource
            // previews need AIChatView's `handlePsycheURLTap` and aren't
            // reachable from the standalone terminal. Consume either way
            // so the broker doesn't leak a stale pendingURL back to chat
            // on next attach.
            if PsycheOpenURLBroker.isWebScheme(url.scheme),
               linkPreviewURL?.absoluteString != url.absoluteString {
                linkPreviewURL = url
            }
            PsycheOpenURLBroker.shared.consume()
        }
        .sheet(item: $linkPreviewURL) { url in
            // Reuse the exact same preview the AIChat markdown-link tap
            // uses — `PsycheLinkPreviewView` with its toolbar (reload /
            // stop / Safari / share / expand to fullscreen). The underlying
            // `WebViewHolder` reads the user's Browser Settings UA and
            // shares the global process pool, so cookies / HSTS state /
            // user agent match the rest of the app. `browserPool: nil`
            // is fine — the preview view doesn't actually use it.
            PsycheLinkPreviewView(url: url, browserPool: nil)
        }
    }
}

// MARK: - View Model

/// [T-swift6-unchecked-sendable] Shell startup runs parts of its work in a
/// detached task; every mutation of this view model still happens on the main
/// actor, which the detached task reaches through `MainActor.run`.
class ISHTerminalViewModel: ObservableObject, @unchecked Sendable {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminalViewModel")

    private var isShellStarted = false

    /// Monotonic token used to detect whether the currently installed global
    /// outputCallback still belongs to this VM instance. See `installedCallbackGeneration`.
    private static var generationCounter: Int = 0
    private static let generationLock = NSLock()
    private static var currentOwnerGeneration: Int = 0
    /// The generation this VM installed when it last called setupOutputCallback.
    /// Used by deinit to avoid clobbering a newer VM's callback during async teardown.
    private var myGeneration: Int = 0

    init() {
        // NOTE: Do NOT install outputCallback here. On iOS 16, SwiftUI may init
        // a provisional @StateObject that it later discards (e.g. during a
        // fullScreenCover body re-evaluation). If we captured self in the C
        // callback here, the captured [weak self] goes nil once SwiftUI drops
        // the provisional VM, and all TTY output is silently discarded — the
        // terminal stays black forever. Install from startShell() (onAppear)
        // instead, by which point @StateObject has committed to storage.
    }

    deinit {
        // Only clear the global callback if WE are the current owner. A newer
        // VM may have taken ownership already — in that case clearing it would
        // strand the new VM with no callback and cause the "second open hangs"
        // bug. Swift ARC runs deinit asynchronously, so it is common for an
        // old VM's deinit to land AFTER a new VM has already installed its
        // own callback in startShell().
        Self.generationLock.lock()
        let owner = Self.currentOwnerGeneration
        Self.generationLock.unlock()
        if owner == myGeneration && myGeneration != 0 {
            ISHKernel.shared.outputCallback = nil
        }
    }

    private func setupOutputCallback() {
        // Capture the emulator strongly — NOT self. The closure stays valid
        // independent of VM lifetime; deinit clears it only if we still own
        // the global slot.
        let emulator = self.emulator
        Self.generationLock.lock()
        Self.generationCounter += 1
        let gen = Self.generationCounter
        Self.currentOwnerGeneration = gen
        Self.generationLock.unlock()
        myGeneration = gen

        // Coalesce TTY output bursts. ISHKernel fires outputCallback thousands
        // of times per millisecond with tiny (4–24 byte) chunks during commands
        // like `ls`. Dispatching each chunk to the main queue floods it and
        // starves touch/keyboard events. Instead: append to a pending buffer
        // under a lock, and schedule a single main.async only on the
        // empty→non-empty transition. The main block drains whatever has
        // accumulated by the time it runs — typically the entire burst.
        let pendingLock = NSLock()
        var pendingData = Data()
        // [T-terminal-pending-bound] A guest that floods stdout faster than the
        // main queue drains (yes to /dev/zero, cat of a large binary) grew this
        // buffer without limit — 4 MiB is far above a normal burst (a whole
        // `ls -R` coalesces to a few hundred KB) while keeping the wait bounded.
        // On overflow the OLDEST bytes are dropped: the terminal is a rolling
        // view, so losing the start of a flood is preferable to unbounded memory
        // or to discarding the newest output the user is waiting for.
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
        // Wire up the terminal → TTY response path so the emulator can reply
        // to queries like DSR (ESC[6n → ESC[row;colR). Without this, programs
        // that query cursor position (e.g. Go's survey library used by gh) will
        // block forever waiting for the response.
        emulator.onResponse = { [weak self] data in
            self?.sendInput(data)
        }
    }

    func startShell(sessionId: String? = nil, initCommand: String? = nil) {
        // Always (re)install the output callback first. This is safe to call
        // multiple times — each call overwrites the previous global closure.
        // Doing it here instead of in init() avoids the iOS 16 @StateObject
        // churn problem where a provisional VM installs a callback that
        // immediately becomes orphaned when SwiftUI discards the VM.
        setupOutputCallback()

        guard !isShellStarted else { return }
        isShellStarted = true

        let totalStart = CFAbsoluteTimeGetCurrent()
        var stepStart = totalStart

        // [T-rootfs-reset-terminal-crash] If the rootfs was reset while the
        // kernel was already booted this session, the kernel's fakefs is mounted
        // against a deleted data/ + meta.db tree. It cannot be re-mounted or
        // un-booted in-process (become_first_process() is irreversible), so
        // reusing it here — the isBooted branch below skips install+boot — drives
        // executeCommand against freed/deleted state and crashes. Refuse to start
        // and tell the user to relaunch, which triggers a fresh install+boot.
        if ISHKernel.shared.isBooted && RootfsManager.shared.didResetWhileBooted {
            isShellStarted = false
            logger.warning("[StartShell] rootfs was reset this session; refusing to reuse stale kernel mount")
            let msg = "\r\n" + AppLocalized("The Linux environment was reset. Please restart the app to reinstall it before using the terminal.") + "\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        // Boot kernel if needed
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

        // Mount /var/psyche/* for this session BEFORE starting the shell — the
        // shell must see the mounts — but do it ASYNCHRONOUSLY.
        //
        // [T-terminal-mount-watchdog-crash] This used to block the main thread
        // on a DispatchSemaphore until the mount finished. `mountForSession` is
        // isolated to the `ISHExecutionCoordinator` actor and ends up taking
        // iSH's global `pids_lock`, so any guest process holding that lock
        // stalls the wait — and this runs from `.onAppear`, inside a
        // CATransaction commit. Field crash 2026-08-23 20:11: one hung
        // `ssh` left a parent in `do_wait` re-acquiring `pids_lock` every
        // second, `startShell` never got past this line, and the scene-update
        // watchdog killed the app after 10s (0x8BADF00D, 9% CPU — pure block,
        // not a busy loop).
        //
        // Nothing about this needs the main thread to wait. Returning lets the
        // frame commit; the rest of the startup resumes on the main actor once
        // the mount lands. If the kernel is wedged the terminal simply does not
        // open — which is a bad screen, not a terminated app.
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

    /// The half of `startShell` that must run AFTER the session mount is in
    /// place: env vars, the login shell itself, and the initial input.
    ///
    /// [T-terminal-mount-watchdog-crash] Split out so the mount can be awaited
    /// instead of blocked on.
    ///
    /// Callers must be on the main thread: both entry points satisfy that —
    /// `startShell` runs from `.onAppear`, and the async path hops through
    /// `MainActor.run` first. Not annotated `@MainActor` because the enclosing
    /// class is not, and annotating just this method would make the
    /// synchronous call from `startShell` illegal.
    private func finishStartShell(totalStart: CFAbsoluteTime,
                                  sessionId: String?,
                                  initCommand: String?) {
        var stepStart = CFAbsoluteTimeGetCurrent()

        // Inject user-defined environment variables
        stepStart = CFAbsoluteTimeGetCurrent()
        let customEnv = EnvVarStore.allAsDict()
        // [T-envvar-disable] Always assign, even when empty. With the old
        // `if !customEnv.isEmpty` guard, deleting or disabling the last
        // variable left the kernel holding the previous environment, so the
        // next terminal still received the variables the user turned off.
        ISHKernel.shared.customEnvironment = customEnv
        logger.info("[StartShell] envVars: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms (\(customEnv.count) vars)")

        // Start shell
        stepStart = CFAbsoluteTimeGetCurrent()
        // Start as login shell (-l) so /etc/profile and /etc/profile.d/*.sh
        // are sourced, enabling command history and line editing.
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

        // If opened from a session, cd to the session's shared directory
        if sessionId != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = "cd /var/psyche && clear\n".data(using: .utf8) {
                    self?.sendInput(data)
                }
                // Pre-fill init command (without newline) so the user can review before pressing Enter
                if let cmd = initCommand, !cmd.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let data = cmd.data(using: .utf8) {
                            self?.sendInput(data)
                        }
                    }
                }
            }
        } else if let cmd = initCommand, !cmd.isEmpty {
            // Pre-fill init command (without newline) after shell starts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = cmd.data(using: .utf8) {
                    self?.sendInput(data)
                }
            }
        }
    }

    /// Serial queue for sending input to the kernel TTY.
    /// tty_input() acquires a pthread mutex that can block when the kernel is busy,
    /// so we must never call it on the main thread.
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
        // Send "clear" command to the shell so it redraws the prompt
        if let data = "clear\n".data(using: .utf8) {
            sendInput(data)
        }
        // Clear scrollback buffer for a completely fresh view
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
            .foregroundStyle(isActive ? PsycheColors.interactiveSelectedLabel : Color(red: 0.56, green: 0.94, blue: 0.68))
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
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay {
                    if isActive {
                        Capsule().fill(PsycheColors.themeGold)
                        Capsule().strokeBorder(PsycheColors.themeGoldStroke, lineWidth: 1)
                    }
                }
                .contentShape(Capsule())
        } else {
            content
                .background {
                    if reduceTransparency {
                        Capsule().fill(isActive ? PsycheColors.themeGold : Color(white: 0.22))
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay {
                                Capsule().fill(isActive ? PsycheColors.themeGold : Color.white.opacity(0.08))
                            }
                    }
                }
                .overlay {
                    Capsule()
                        .strokeBorder(isActive ? PsycheColors.themeGoldStroke : Color.white.opacity(0.18), lineWidth: isActive ? 1 : PsycheSpacing.px)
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
