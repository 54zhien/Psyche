import Foundation
import UIKit
import SwiftUI

// MARK: - VoiceProviderResolver

/// In-memory voice model override - like an input method's current selection.
@MainActor
final class VoiceSelectionStore: ObservableObject {
    static let shared = VoiceSelectionStore()
    /// Selected ModelEntry id for ASR (nil = use configured group / System).
    @Published var inputEntryId: String?
    /// Selected ModelEntry id for TTS.
    @Published var outputEntryId: String?
    private init() {}
}

/// In-memory composer input-mode (voice vs text), shared across ALL chat sessions - like an input
/// method's current state.
@MainActor
final class VoiceModePreference: ObservableObject {
    static let shared = VoiceModePreference()
    /// True = composer is in inline-voice mode; false = text mode.
    @Published var isVoiceActive = false
    /// Whether the inline voice panel is expanded (vs compact).
    @Published var expanded = true
    /// One-shot: set true when the user switches text→voice, so the panel opens expanded that one time,
    /// then resumes the remembered state afterwards.
    var enteredFromText = false
    /// True while the mic is actively capturing (VAD running).
    @Published var isCapturing = false
    private init() {}
}

/// The actions a chat VM exposes so the GLOBAL voice capsule (which has no session vm) can drive
/// whichever session is currently reading aloud.
@MainActor
protocol SpeechControlling: AnyObject {
    func toggleSpeechPause()
    func stopSpeech()
    func nextSpeechSpeed()
    func disableSpeech(resetSpeed: Bool)
    /// External audio paused (true) or released (false) the cloud TTS player; mirror it in the read-aloud
    /// UI state.
    func reflectExternalPause(_ paused: Bool)
}

/// GLOBAL read-replies (TTS output) state - a single source of truth shared across ALL chat sessions
/// and the home screen.
@MainActor
final class VoiceOutputState: ObservableObject {
    static let shared = VoiceOutputState()

    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            VoiceLog.log("[VoiceOutputState] isEnabled \(oldValue) → \(isEnabled)")
            VoiceOutputPreferences.isEnabled = isEnabled
            if !isEnabled {
                VoiceOutputPlayer.shared.stopAll()
                activeController?.stopSpeech()
                isMuted = false
            }
        }
    }

    /// TEMPORARY mute - distinct from `isEnabled`.
    @Published var isMuted: Bool {
        didSet {
            guard oldValue != isMuted else { return }
            VoiceLog.log("[VoiceOutputState] isMuted \(oldValue) → \(isMuted)")
            VoiceOutputPreferences.isMuted = isMuted
            if isMuted {
                VoiceOutputPlayer.shared.stopAll()
                activeController?.stopSpeech()
            }
        }
    }

    /// Effective gate for producing reply audio: enabled AND not muted.
    var canPlay: Bool { isEnabled && !isMuted }

    @Published var isReadingAloud = false
    @Published var speechPaused = false
    @Published var speechSpeed: Float = VoiceOutputPreferences.speedMultiplier

    /// Read-aloud volume (0...1), bound to the capsule's slider.
    @Published var readAloudVolume: Float = VoiceOutputPreferences.readAloudVolume {
        didSet {
            let v = ReadAloudVolume.clamp(readAloudVolume)
            if v != readAloudVolume { readAloudVolume = v }
            guard oldValue != v else { return }
            VoiceOutputPreferences.readAloudVolume = v
            VoiceOutputPlayer.shared.setVolume(v)
            let settings = BackgroundKeepAliveManager.shared
            if settings.speechVolume != v { settings.speechVolume = v }
        }
    }

    /// The session currently reading aloud - global capsule actions forward here.
    weak var activeController: SpeechControlling?

    /// Called by a chat VM when it becomes the one reading aloud.
    func registerActive(_ controller: SpeechControlling) {
        activeController = controller
    }

    /// Push live state up from the active controller so the capsule reflects it.
    func syncState(reading: Bool, paused: Bool, speed: Float) {
        if isReadingAloud != reading { isReadingAloud = reading }
        if speechPaused != paused { speechPaused = paused }
        if speechSpeed != speed { speechSpeed = speed }
    }

    /// Route an external-audio pause/resume to the active reader so the capsule shows "paused" instead of
    /// spinning; with no session VM, mirror it directly (the capsule then drives the player).
    func reflectExternalPause(_ paused: Bool) {
        if let c = activeController { c.reflectExternalPause(paused); return }
        guard isReadingAloud else { return }
        syncState(reading: true, paused: paused, speed: speechSpeed)
    }

    // MARK: Global capsule actions (forward to the active controller; fall back to
    func togglePause() {
        if let c = activeController { c.toggleSpeechPause() }
        else { VoiceOutputPlayer.shared.isPaused ? VoiceOutputPlayer.shared.resume()
                                                 : VoiceOutputPlayer.shared.pause() }
    }
    func stop() {
        VoiceLog.log("[VoiceOutputState] stop() (isEnabled stays \(isEnabled))")
        if let c = activeController { c.stopSpeech() }
        else { VoiceOutputPlayer.shared.stopAll() }
        isReadingAloud = false; speechPaused = false
    }
    func nextSpeed() {
        activeController?.nextSpeechSpeed()
    }
    func disable() {
        VoiceLog.log("[VoiceOutputState] disable() → isEnabled=false")
        activeController?.disableSpeech(resetSpeed: true)
        isEnabled = false
    }

    private init() {
        self.isEnabled = VoiceOutputPreferences.isEnabled
        self.isMuted = VoiceOutputPreferences.isMuted
        registerLiveActivityToggleObserver()
    }

    /// Observe the Darwin notification the Live Activity play/pause button posts (from the widget process)
    /// and pause/resume read-aloud here in the app process.
    private func registerLiveActivityToggleObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center, observer,
            { _, _, _, _, _ in
                Task { @MainActor in
                    VoiceOutputState.shared.handleLiveActivityToggle()
                }
            },
            AudioTogglePlaybackBridge.darwinNotificationName as CFString,
            nil, .deliverImmediately
        )
    }

    /// Pause/resume read-aloud in response to the Live Activity button, then immediately push the audio
    /// state to the Live Activity so the icon flips without waiting for the next periodic refresh.
    func handleLiveActivityToggle() {
        VoiceLog.log("[VoiceOutputState] Live Activity toggle received — isReadingAloud=\(isReadingAloud) speechPaused=\(speechPaused)")
        guard isReadingAloud else { return }
        togglePause()
        BackgroundKeepAliveManager.shared.audioPlaybackStateChanged(
            source: AgentLiveActivityManager.userAudioToggleSource
        )
    }
}

/// Window-coordinate avoidance for the app-root speech capsule.
@MainActor
final class SpeechCapsulePlacement: ObservableObject {
    static let shared = SpeechCapsulePlacement()

    /// Protected frames in WINDOW coordinates, keyed by owner ("inputBar", "keyboard", "scrollButtons", …).
    @Published private(set) var protectedRects: [String: CGRect] = [:]

    /// Per-key debounce tasks for frame updates during keyboard animation.
    private var debounceTasks: [String: Task<Void, Never>] = [:]

    /// Debounced setRect - coalesces rapid frame changes (e.g. during keyboard animation or voice panel
    /// height growth) into a single update after 200ms of stability.
    func setRectDebounced(_ key: String, _ rect: CGRect?) {
        debounceTasks[key]?.cancel()
        debounceTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.setRect(key, rect)
        }
    }

    /// True if `r` looks like a real on-screen frame (not a layout/animation transient).
    private func isSaneRect(_ r: CGRect) -> Bool {
        let s = UIScreen.main.bounds
        guard r.width > 0.5, r.height > 0.5 else { return false }
        guard r.minX >= -2, r.maxX <= s.width + 2 else { return false }
        guard r.maxY > 0, r.minY < s.height + 2 else { return false }
        guard r.width <= s.width + 2, r.height <= s.height else { return false }
        return true
    }

    /// Register / update a protected region (window coords). nil/empty removes it.
    func setRect(_ key: String, _ rect: CGRect?) {
        if let r = rect, isSaneRect(r) {
            if protectedRects[key] != r {
                protectedRects[key] = r
                VoiceLog.log("[capsule-placement] setRect \(key) y=\(Int(r.minY))…\(Int(r.maxY)) x=\(Int(r.minX))…\(Int(r.maxX))")
            }
        } else if rect == nil, protectedRects[key] != nil {
            protectedRects[key] = nil
            VoiceLog.log("[capsule-placement] clearRect \(key)")
        } else if let r = rect {
            VoiceLog.log("[capsule-placement] REJECT \(key) y=\(Int(r.minY))…\(Int(r.maxY)) x=\(Int(r.minX))…\(Int(r.maxX)) (insane)")
        }
    }
    func clearRect(_ key: String) { setRect(key, nil) }

    /// How far UP the capsule must move from its resting window frame so it clears every protected rect it
    /// horizontally overlaps.
    func requiredLift(forCapsule capsule: CGRect, spacing: CGFloat = 8) -> CGFloat {
        guard capsule.width > 0 else { return 0 }

        var lift: CGFloat = 0
        var lastHit = ""
        var passes = 0
        var lines: [String] = []
        for pass in 0..<8 {
            passes = pass + 1
            let lifted = capsule.offsetBy(dx: 0, dy: -lift)
            var needed: CGFloat = 0
            var hitKey = ""
            for (k, r) in protectedRects {
                let xOverlap = r.maxX > lifted.minX && r.minX < lifted.maxX
                let yAmount = min(lifted.maxY, r.maxY) - max(lifted.minY, r.minY)
                let overlaps = xOverlap && yAmount > 4
                let n = overlaps ? max(0, lifted.maxY - (r.minY - spacing)) : 0
                if pass == 0 || overlaps {
                    lines.append("    p\(pass) \(k)[y\(Int(r.minY))…\(Int(r.maxY)) x\(Int(r.minX))…\(Int(r.maxX))] xOv=\(xOverlap) yOv=\(Int(yAmount)) overlap=\(overlaps) needLift=\(Int(n))")
                }
                if overlaps, n > needed { needed = n; hitKey = k }
            }
            guard needed > 0.5 else { break }
            lift += needed
            lastHit = hitKey
        }
        VoiceLog.log("[capsule-calc] capsule[y\(Int(capsule.minY))…\(Int(capsule.maxY)) x\(Int(capsule.minX))…\(Int(capsule.maxX))] rects=\(protectedRects.count) passes=\(passes) → lift=\(Int(lift)) by=\(lastHit.isEmpty ? "none" : lastHit)\n" + (lines.isEmpty ? "    (no protected rects)" : lines.joined(separator: "\n")))
        return lift
    }

    private init() {
        let nc = NotificationCenter.default
        let onKB: @Sendable (Notification) -> Void = { [weak self] note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            Task { @MainActor in
                let screenH = UIScreen.main.bounds.height
                let visible = end.minY < screenH - 1 && end.height > 1
                self?.setRectDebounced("keyboard", visible ? end : nil)
            }
        }
        nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main, using: onKB)
        nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main, using: onKB)
        nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            VoiceLog.log("[capsule-kbd] willHide → clear")
            Task { @MainActor in self?.setRectDebounced("keyboard", nil) }
        }
    }
}

/// Reports a view's window-coordinate frame to `SpeechCapsulePlacement` under a key, keeping it updated
/// as layout changes and clearing it on disappear.
struct CapsuleProtectedFrame: ViewModifier {
    let key: String
    private static func isSane(_ f: CGRect) -> Bool {
        let s = UIScreen.main.bounds
        return f.width > 0.5 && f.height > 0.5
            && f.minX >= -2 && f.maxX <= s.width + 2
            && f.maxY > 0 && f.minY < s.height + 2
    }
    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            let f = geo.frame(in: .global)
                            if Self.isSane(f) { SpeechCapsulePlacement.shared.setRectDebounced(key, f) }
                        }
                        .onChange(of: geo.frame(in: .global)) { f in
                            if Self.isSane(f) { SpeechCapsulePlacement.shared.setRectDebounced(key, f) }
                        }
                }
            )
            .onDisappear { SpeechCapsulePlacement.shared.setRectDebounced(key, nil) }
    }
}

extension View {
    /// Mark this view as a region the global speech capsule must not cover.
    func capsuleProtectedFrame(_ key: String) -> some View {
        modifier(CapsuleProtectedFrame(key: key))
    }
}

@MainActor
enum VoiceProviderResolver {

    private static let logger = AppLogger(category: "VoiceResolver")

    static let systemEntryId = SystemVoiceProvider.builtinProviderId

    /// Resolved ASR entry: in-memory override first, else the configured group.
    static func isSystemEntry(_ entryId: String?) -> Bool {
        guard let eid = entryId else { return false }
        return eid == systemEntryId || eid.hasPrefix(systemEntryId + "/")
    }

    /// The AVSpeechSynthesisVoice identifier the user picked for System TTS, if a SPECIFIC voice was chosen
    /// (composite id "<sentinel>/<voice.identifier>").
    static func selectedSystemVoiceId(_ entryId: String?) -> String? {
        guard let eid = entryId, eid.hasPrefix(systemEntryId + "/") else { return nil }
        let suffix = String(eid.dropFirst(systemEntryId.count + 1))
        return suffix.contains(".") ? suffix : nil
    }

    /// The System TTS voice identifier for the currently-resolved output selection (override → configured
    /// group member), or nil to auto-select by language.
    static func resolvedSystemOutputVoiceId() -> String? {
        if let vid = selectedSystemVoiceId(VoiceSelectionStore.shared.outputEntryId) {
            return vid
        }
        guard let gid = ProviderConfigStore.shared.voiceOutputGroupId,
              let group = ProviderConfigStore.shared.group(for: gid) else { return nil }
        for mid in group.memberEntryIds {
            if let vid = selectedSystemVoiceId(mid) { return vid }
        }
        return nil
    }

    /// Which System ASR variant the user selected.
    enum SystemInputMode { case auto, online, offline }

    /// Resolve the System ASR mode from the current input selection (override id first, else a System
    /// member pinned in the configured input group).
    static func resolvedSystemInputMode() -> SystemInputMode {
        func mode(_ id: String?) -> SystemInputMode? {
            guard let id else { return nil }
            if id.hasSuffix("/system-asr-online")  { return .online }
            if id.hasSuffix("/system-asr-offline") { return .offline }
            return nil
        }
        if let m = mode(VoiceSelectionStore.shared.inputEntryId) { return m }
        if let gid = ProviderConfigStore.shared.voiceInputGroupId,
           let group = ProviderConfigStore.shared.group(for: gid) {
            for mid in group.memberEntryIds { if let m = mode(mid) { return m } }
        }
        return .auto
    }

    static func resolvedInputEntry() -> ModelEntry? {
        let sel = VoiceSelectionStore.shared.inputEntryId
        if isSystemEntry(sel) { return nil }
        if let direct = usableEntry(sel, direction: .input) { return direct }
        let fallback = resolveEntry(groupId: ProviderConfigStore.shared.voiceInputGroupId, direction: .input)
        if sel != nil {
            logger.info("inputEntryId override '\(sel!)' not usable → fallback to \(fallback?.model.displayName ?? "System")")
        }
        return fallback
    }

    /// Resolved TTS entry: in-memory override first, else the configured group.
    static func resolvedOutputEntry() -> ModelEntry? {
        let sel = VoiceSelectionStore.shared.outputEntryId
        if isSystemEntry(sel) { return nil }
        return usableEntry(sel, direction: .output)
            ?? resolveEntry(groupId: ProviderConfigStore.shared.voiceOutputGroupId, direction: .output)
    }

    /// Display name of the currently-resolved ASR engine (for UI).
    static func inputModelLabel(includeInstance: Bool = true) -> String {
        label(for: resolvedInputEntry(), includeInstance: includeInstance)
    }

    /// Display name of the currently-resolved TTS engine (for UI).
    static func outputModelLabel(includeInstance: Bool = true) -> String {
        label(for: resolvedOutputEntry(), includeInstance: includeInstance)
    }

    /// Name of the group the resolved ASR entry belongs to (the configured voice input group), or nil when
    /// the offline System / a bare override is in use.
    static func inputGroupName() -> String? {
        let store = ProviderConfigStore.shared
        let sel = VoiceSelectionStore.shared.inputEntryId
        guard let gid = store.voiceInputGroupId,
              let g = store.group(for: gid) else { return nil }
        if sel == nil || sel == systemEntryId { return sel == nil ? g.name : nil }
        if g.memberEntryIds.contains(sel!) { return g.name }
        return nil
    }

    /// Resolve the voice INPUT (ASR) provider; offline System fallback.
    static func inputProvider() -> any VoiceInputCapable {
        provider(for: resolvedInputEntry(), capable: { $0.supportsVoiceInput }) ?? SystemVoiceProvider.shared
    }

    /// Resolve the voice OUTPUT (TTS) provider; offline System fallback.
    static func outputProvider() -> any VoiceOutputCapable {
        provider(for: resolvedOutputEntry(), capable: { $0.supportsVoiceOutput }) ?? SystemVoiceProvider.shared
    }

    // MARK: - Resolution

    private static func voiceCredentialOK(_ instance: ProviderInstance) -> Bool {
        if instance.id == SystemVoiceProvider.builtinProviderId { return true }
        return instance.hasAnyCredential
    }

    /// Validate a directly-selected entry id (override) for the direction.
    private static func usableEntry(_ entryId: String?, direction: VoiceDirection) -> ModelEntry? {
        let store = ProviderConfigStore.shared
        guard let entryId, let entry = store.entry(for: entryId),
              canServe(entry.model, direction: direction),
              let instance = store.instance(for: entry.providerInstanceId),
              instance.isEnabled, voiceCredentialOK(instance),
              VoiceProviderFactory.supportsVoice(for: instance) else { return nil }
        return entry
    }

    /// Whether `model` can serve `direction`: dedicated voice model OR multimodal with the required audio
    /// modality.
    private static func canServe(_ model: LLMModel, direction: VoiceDirection) -> Bool {
        switch direction {
        case .input:  return model.isVoiceInputCandidate
        case .output: return model.isVoiceOutputCandidate
        }
    }

    /// The first audio-capable member of `groupId` whose instance is usable for `direction`.
    private static func resolveEntry(groupId: String?, direction: VoiceDirection) -> ModelEntry? {
        resolveEntries(groupId: groupId, direction: direction).first
    }

    /// ALL audio-capable, usable members of `groupId` for `direction`, in group order.
    private static func resolveEntries(groupId: String?, direction: VoiceDirection) -> [ModelEntry] {
        let store = ProviderConfigStore.shared
        guard let groupId, let group = store.group(for: groupId) else { return [] }
        return group.memberEntryIds.compactMap { entryId -> ModelEntry? in
            guard let entry = store.entry(for: entryId),
                  canServe(entry.model, direction: direction),
                  let instance = store.instance(for: entry.providerInstanceId),
                  instance.isEnabled, voiceCredentialOK(instance),
                  VoiceProviderFactory.supportsVoice(for: instance) else { return nil }
            return entry
        }
    }

    /// Ordered ASR fail-over candidates: the in-memory override first (if usable), then every usable member
    /// of the configured input group, ordered per the group's routing strategy.
    static func resolvedInputCandidates(loadBalanceSeed: Int = 0) -> [ModelEntry] {
        let sel = VoiceSelectionStore.shared.inputEntryId
        if isSystemEntry(sel) { return [] }
        var out: [ModelEntry] = []
        if let override = usableEntry(sel, direction: .input) {
            out.append(override)
        }
        let store = ProviderConfigStore.shared
        var members = resolveEntries(groupId: store.voiceInputGroupId, direction: .input)
        if let gid = store.voiceInputGroupId, let g = store.group(for: gid),
           g.strategy == .loadBalance, members.count > 1 {
            let offset = abs(loadBalanceSeed) % members.count
            members = Array(members[offset...] + members[..<offset])
        }
        for e in members where !out.contains(where: { $0.id == e.id }) {
            out.append(e)
        }
        return out
    }

    /// Build the ASR provider for a specific candidate entry (nil if not usable).
    static func inputProvider(for entry: ModelEntry) -> (any VoiceInputCapable)? {
        guard let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId),
              let p = VoiceProviderFactory.make(for: instance), p.supportsVoiceInput else { return nil }
        return p
    }

    /// Ordered TTS fail-over candidates: the in-memory override first (if usable), then every usable member
    /// of the configured output group.
    static func resolvedOutputCandidates() -> [ModelEntry] {
        var out: [ModelEntry] = []
        if let override = usableEntry(VoiceSelectionStore.shared.outputEntryId, direction: .output) {
            out.append(override)
        }
        for e in resolveEntries(groupId: ProviderConfigStore.shared.voiceOutputGroupId, direction: .output)
        where !out.contains(where: { $0.id == e.id }) {
            out.append(e)
        }
        return out
    }

    /// Build the cloud TTS provider for a specific entry (nil if not usable / System).
    static func outputProvider(for entry: ModelEntry) -> (any VoiceOutputCapable)? {
        guard let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId),
              let p = VoiceProviderFactory.make(for: instance), p.supportsVoiceOutput else { return nil }
        return p
    }

    private static func provider(for entry: ModelEntry?,
                                 capable: (any VoiceProviderCapable) -> Bool) -> (any VoiceProviderCapable)? {
        guard let entry,
              let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId),
              let p = VoiceProviderFactory.make(for: instance), capable(p) else { return nil }
        logger.info("Resolved voice provider from entry \(entry.id)")
        return p
    }

    private static func label(for entry: ModelEntry?, includeInstance: Bool = true) -> String {
        guard let entry else {
            return AppLocalized("System", comment: "Built-in Apple speech engine")
        }
        if includeInstance,
           !isSystemEntry(entry.providerInstanceId),
           let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId) {
            return "\(entry.model.displayName) · \(inst.label)"
        }
        return entry.model.displayName
    }
}
