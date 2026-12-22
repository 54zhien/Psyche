import SwiftUI
import UIKit

// MARK: - Speech player control (read-replies TTS)

struct SpeechPlayerControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// GLOBAL read-replies state - this control is a single app-root instance that persists across chat →
    /// home (mounted in PsycheApp beside AudioPiPCapsule).
    @ObservedObject private var state = VoiceOutputState.shared
    /// Drives the "…" loading animation on the speaker while cloud TTS is synthesizing (network request in
    /// flight, nothing playing yet).
    @ObservedObject private var voicePlayer = VoiceOutputPlayer.shared
    /// Keyboard / scroll-button placement signals so the capsule never covers a tappable element.
    @ObservedObject private var placement = SpeechCapsulePlacement.shared
    /// Height reserved at the bottom (the control can be dragged DOWN until its bottom edge reaches just
    /// above this).
    var bottomReserve: CGFloat = 40

    /// Expand/compact - local to this single global control.
    @State private var expandedState = false
    @State private var idleCollapseToken = 0
    /// True for ~3 s after a synthesis failure → speaker icon flashes red.
    @State private var showFailureFlash = false
    @State private var showModelSelector = false
    @State private var modelLabel = ""
    /// Persistent drag offset applied to the whole control.
    @State private var dragOffset: CGSize = .zero
    /// Offset captured at drag start, so onChanged adds translation to a stable base.
    @State private var dragStart: CGSize = .zero
    /// The control's BASE (un-offset) global frame, measured once when not dragging.
    @State private var baseFrame: CGRect = .zero

    /// Auto-collapse after this idle period in expand mode.
    private static let idleCollapseSeconds: TimeInterval = 10
    /// Horizontal/vertical inset for the drag bounds - matched to the message content's distance from the
    /// screen edge (the chat list uses 16pt), so the capsule cannot be dragged past the message content's
    /// left/right margin.
    private static let edgeMargin = PsycheMetrics.Composer.outerMarginH

    private var expanded: Bool { expandedState }

    private var layoutAnimation: Animation? {
        PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)
    }

    private var appearanceAnimation: Animation? {
        PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)
    }

    /// Show whenever read-replies is ON (so it can be turned off from anywhere) or something is actively
    /// playing/synthesizing.
    private var isActive: Bool {
        state.isEnabled || state.isReadingAloud || state.speechPaused
            || voicePlayer.isPlaying || voicePlayer.isSynthesizing || voicePlayer.hasPendingAudio
    }

    /// Default gap from the screen's bottom safe-area edge for the resting capsule.
    private static let restingBottomGap = PsycheSpacing.md

    /// The avoidance offset currently applied (points the capsule is lifted up).
    @State private var avoidLift: CGFloat = 0

    /// clear the obstacle stack (keyboard + a tall voice panel) would push the capsule above the top limit.
    @State private var spaceInsufficient = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if isActive && expanded {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        VoiceLog.log("[capsule] tap-outside → collapse")
                        setExpanded(false)
                    }
            }
            if isActive {
                control
                    .padding(.trailing, Self.edgeMargin)
                    .padding(.bottom, Self.restingBottomGap)
                    .background(
                        GeometryReader { cg in
                            Color.clear
                                .onChange(of: cg.size) { s in capsuleSize = s; scheduleRecompute() }
                                .onAppear { capsuleSize = cg.size; scheduleRecompute() }
                        }
                    )
                    .offset(y: -avoidLift)
                    .animation(layoutAnimation, value: avoidLift)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .ignoresSafeArea(.keyboard)
        .animation(appearanceAnimation, value: isActive)
        .transaction { transaction in
            if reduceMotion { transaction.disablesAnimations = true }
        }
        .onReceive(placement.$protectedRects) { _ in scheduleRecompute() }
        .onChange(of: state.isEnabled) { enabled in
            if enabled { healPositionIfNeeded(reason: "enabled") }
        }
        .background(
            GeometryReader { geo in
                Color.clear.onChange(of: geo.size) { _ in scheduleReclamp() }
            }
        )
    }

    @State private var capsuleSize: CGSize = CGSize(width: 44, height: 44)
    @State private var recomputeTask: Task<Void, Never>?

    /// Resting (un-lifted) capsule frame in WINDOW coordinates, computed from UIScreen + UIKit safe-area
    /// insets - completely stable (no SwiftUI GeometryReader whose frame drifts during keyboard animation).
    private var restingFrame: CGRect {
        let screen = Self.windowBounds()
        let bottom = Self.safeAreaBottomInset()
        let w = capsuleSize.width, h = capsuleSize.height
        let maxY = screen.maxY - bottom - Self.restingBottomGap + dragOffset.height
        let maxX = screen.maxX - 16 + dragOffset.width
        return CGRect(x: maxX - w, y: maxY - h, width: w, height: h)
    }

    private func scheduleRecompute() {
        recomputeTask?.cancel()
        recomputeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            recompute()
        }
    }

    /// Pending settle-window descent; see the ratchet block at the end of `recompute`.
    @State private var descentTask: Task<Void, Never>?
    private static let descentSettleMillis = 1200

    private func recompute(allowDescent: Bool = false) {
        let rf = restingFrame
        guard rf.width > 0 else { return }
        let requiredLift = placement.requiredLift(forCapsule: rf)

        let topLimit = SpeechCapsuleGeometry.topLimit(safeTopInset: Self.safeAreaTopInset())
        let (newLift, cramped) = SpeechCapsuleGeometry.placement(
            requiredLift: requiredLift, restingTop: rf.minY, topLimit: topLimit,
            wasCramped: spaceInsufficient)
        if cramped != spaceInsufficient {
            VoiceLog.log("[capsule] space \(cramped ? "CRAMPED → compact, pinned at top limit" : "recovered") (required=\(Int(requiredLift)) capped=\(Int(newLift)) restingTop=\(Int(rf.minY)) topLimit=\(Int(topLimit)))")
            spaceInsufficient = cramped
            if cramped, expanded { setExpanded(false) }
        }

        let delta = newLift - avoidLift
        if delta > 6 {
            descentTask?.cancel()
            descentTask = nil
            VoiceLog.log("[capsule] APPLY lift \(Int(avoidLift)) → \(Int(newLift)) (rise); restingBottom=\(Int(rf.maxY)) → displayBottom=\(Int(rf.maxY - newLift))")
            avoidLift = newLift
        } else if delta < -6 {
            if allowDescent {
                descentTask = nil
                VoiceLog.log("[capsule] APPLY lift \(Int(avoidLift)) → \(Int(newLift)) (settled descent); restingBottom=\(Int(rf.maxY)) → displayBottom=\(Int(rf.maxY - newLift))")
                avoidLift = newLift
            } else if descentTask == nil {
                VoiceLog.log("[capsule] descent \(Int(avoidLift)) → \(Int(newLift)) ARMED — applying after \(Self.descentSettleMillis)ms of stability")
                descentTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(Self.descentSettleMillis))
                    guard !Task.isCancelled else { return }
                    descentTask = nil
                    recompute(allowDescent: true)
                }
            }
        } else {
            if let t = descentTask {
                t.cancel()
                descentTask = nil
                VoiceLog.log("[capsule] descent CANCELLED — obstacle returned (lift stays \(Int(avoidLift)))")
            }
        }
    }

    private var control: some View {
        ZStack(alignment: .bottomTrailing) {
            if expanded {
                expandedCapsule
                    .transition(reduceMotion ? .identity : .scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                compactButton
                    .transition(reduceMotion ? .identity : .scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear.onChange(of: geo.frame(in: .global)) { f in
                    if !isDragging { baseFrame = f; baseFrameOffset = dragOffset }
                    // Restore the saved offset HERE (not in .onAppear): a
                    // background→foreground cycle rebuilds this View, resetting the
                    // @State dragOffset to .zero AND clearing any one-shot restore
                    // guard — the capsule jumped back to the default corner. Driving
                    // restore off the base-frame measurement guarantees baseFrame is
                    // valid (so clampedOffset actually clamps) and re-runs whenever
                    // the frame re-measures. Gated on `hasUserDragged` so a live drag
                    // this session is never overwritten; idempotent otherwise.
                    if !isDragging { restoreSavedPositionIfNeeded() }
                }
                .onAppear {
                    baseFrame = geo.frame(in: .global); baseFrameOffset = dragOffset
                    restoreSavedPositionIfNeeded()
                }
            }
        )
        .offset(x: dragOffset.width, y: dragOffset.height)
        .onAppear {
            refreshModelLabel()
            if expanded { scheduleIdleCollapse() }
        }
        .onChange(of: state.isReadingAloud) { reading in
            if reading, expanded { setExpanded(false) }
        }
        .onChange(of: voicePlayer.activeModelLabel) { _ in refreshModelLabel() }
        .onChange(of: voicePlayer.synthFailureTick) { _ in
            showFailureFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { showFailureFlash = false }
        }
        .sheet(isPresented: $showModelSelector, onDismiss: { refreshModelLabel(); bumpIdle() }) {
            NavigationStack {
                UnifiedModelPicker(config: .voiceOutput())
            }
        }
    }

    @State private var isDragging = false
    /// True once the user has actively dragged this View instance's capsule.
    @State private var hasUserDragged = false
    /// The offset that was in effect when `baseFrame` was last measured.
    @State private var baseFrameOffset: CGSize = .zero

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if !isDragging { isDragging = true; dragStart = dragOffset }
                hasUserDragged = true
                let raw = CGSize(width: dragStart.width + value.translation.width,
                                 height: dragStart.height + value.translation.height)
                dragOffset = clampedOffset(raw)
            }
            .onEnded { _ in
                isDragging = false
                bumpIdle()
                VoiceOutputPreferences.capsuleAnchorOffset = dragOffset
                VoiceOutputPreferences.capsuleAnchorWindowHeight = Self.windowBounds().height
                VoiceLog.log("[capsule] saved anchor offset=(\(Int(dragOffset.width)),\(Int(dragOffset.height)))")
            }
    }

    /// Clamp a proposed offset so the control stays within bounds.
    private func clampedOffset(_ proposed: CGSize) -> CGSize {
        guard let b = offsetBounds() else { return proposed }
        return SpeechCapsuleGeometry.clamp(proposed, into: b)
    }

    /// Legal drag offsets for the current window.
    private func offsetBounds() -> SpeechCapsuleGeometry.Bounds? {
        guard baseFrame.width > 0 else { return nil }
        return SpeechCapsuleGeometry.offsetBounds(
            restLeft: baseFrame.minX - baseFrameOffset.width,
            restTop: baseFrame.minY - baseFrameOffset.height,
            size: baseFrame.size,
            window: Self.windowBounds(),
            topLimit: SpeechCapsuleGeometry.topLimit(safeTopInset: Self.safeAreaTopInset()),
            bottomReserve: bottomReserve,
            edgeMargin: Self.edgeMargin)
    }

    private static func safeAreaTopInset() -> CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets.top ?? 47
    }
    private static func safeAreaBottomInset() -> CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets.bottom ?? 34
    }

    /// The app WINDOW's bounds - not UIScreen.
    private static func windowBounds() -> CGRect {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.bounds ?? UIScreen.main.bounds
    }

    /// Restore the saved dragged offset.
    private func restoreSavedPositionIfNeeded() {
        guard !hasUserDragged, let saved = VoiceOutputPreferences.capsuleAnchorOffset else { return }
        guard let bounds = offsetBounds() else { return }
        let target: CGSize
        switch SpeechCapsuleGeometry.restoreDecision(
            saved: saved, savedWindowHeight: VoiceOutputPreferences.capsuleAnchorWindowHeight,
            window: Self.windowBounds(), bounds: bounds) {
        case .apply(let clamped):
            target = clamped
        case .discard(let reason):
            VoiceLog.log("[capsule] saved offset (\(Int(saved.width)),\(Int(saved.height))) DISCARDED (\(reason)) → resting corner")
            resetPositionToDefault()
            return
        }
        guard abs(target.width - dragOffset.width) > 0.5
                || abs(target.height - dragOffset.height) > 0.5 else { return }
        VoiceLog.log("[capsule] restore anchor offset (\(Int(dragOffset.width)),\(Int(dragOffset.height))) → (\(Int(target.width)),\(Int(target.height)))")
        dragOffset = target
        scheduleRecompute()
    }

    /// [GH#399] Back to the default bottom-trailing corner and forget the saved offset.
    private func resetPositionToDefault() {
        VoiceOutputPreferences.capsuleAnchorOffset = nil
        withAnimation(.easeInOut(duration: 0.25)) { dragOffset = .zero }
        scheduleRecompute()
    }

    /// [GH#399] Self-heal: if the current or saved position has no legal place in this window, return to
    /// the resting corner.
    private func healPositionIfNeeded(reason: String) {
        guard !isDragging, let bounds = offsetBounds() else { return }
        let saved = VoiceOutputPreferences.capsuleAnchorOffset ?? dragOffset
        if case .discard(let why) = SpeechCapsuleGeometry.restoreDecision(
            saved: saved, savedWindowHeight: VoiceOutputPreferences.capsuleAnchorWindowHeight,
            window: Self.windowBounds(), bounds: bounds) {
            VoiceLog.log("[capsule] heal (\(reason)): position unusable (\(why)) → resting corner")
            resetPositionToDefault()
            return
        }
        let clamped = SpeechCapsuleGeometry.clamp(dragOffset, into: bounds)
        if clamped != dragOffset {
            withAnimation(.easeInOut(duration: 0.2)) { dragOffset = clamped }
        }
        scheduleRecompute()
    }

    /// Debounced re-clamp of the current drag offset into the CURRENT window bounds - runs after rotation /
    /// Stage Manager resize (and after restore), once the base frame has re-measured.
    @State private var reclampTask: Task<Void, Never>?
    private func scheduleReclamp() {
        reclampTask?.cancel()
        reclampTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, !isDragging else { return }
            let clamped = clampedOffset(dragOffset)
            if abs(clamped.width - dragOffset.width) > 0.5 || abs(clamped.height - dragOffset.height) > 0.5 {
                VoiceLog.log("[capsule] window-resize reclamp offset (\(Int(dragOffset.width)),\(Int(dragOffset.height))) → (\(Int(clamped.width)),\(Int(clamped.height)))")
                withAnimation(.easeInOut(duration: 0.2)) { dragOffset = clamped }
            }
            scheduleRecompute()
        }
    }

    private func setExpanded(_ v: Bool) {
        guard expandedState != v else { return }
        VoiceLog.log("[capsule] expanded → \(v)")
        withAnimation(layoutAnimation) { expandedState = v }
    }

    // MARK: - Compact

    /// The speaker icon, with a rotating 75°-arc loading ring around it while cloud TTS is synthesizing,
    /// and a brief RED tint when synthesis fails.
    @ViewBuilder
    private func speakerGlyph(size: CGFloat, ring: CGFloat) -> some View {
        let tint = showFailureFlash
            ? PsycheColors.statusErrorText
            : (state.isMuted ? PsycheColors.iconSecondary : PsycheCategoryTint.blue.color)
        PsycheIconView(state.isMuted ? .speakerMuted : .speaker, size: size)
            .foregroundStyle(tint)
            .overlay {
                if voicePlayer.isSynthesizing && !state.isMuted && !showFailureFlash {
                    RotatingArc(diameter: ring)
                }
            }
            .animation(appearanceAnimation, value: showFailureFlash)
    }

    private var compactButton: some View {
        ZStack(alignment: .bottomTrailing) {
            speakerGlyph(size: 15, ring: PsycheControlHeight.md)
                .frame(width: PsycheControlHeight.md, height: PsycheControlHeight.md)
                .modifier(SpeechPlayerSurface(shape: Circle()))
            if state.speechSpeed > 1.0 {
                Text(Self.speedLabel(state.speechSpeed))
                    .font(PsycheTypography.labelSmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.xs)
                    .padding(.vertical, PsycheSpacing.px)
                    .background(Capsule().fill(PsycheColors.interactivePrimaryBg))
                    .offset(x: 6, y: 4)
            }
        }
        .contentShape(Circle().inset(by: -PsycheSpacing.xxs))
        .onTapGesture(count: 2) { state.isMuted.toggle() }
        .onTapGesture { setExpanded(true); bumpIdle() }
        .highPriorityGesture(dragGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Read-aloud controls"))
        .accessibilityAction { setExpanded(true); bumpIdle() }
    }

    // MARK: - Expanded

    /// Expanded = the read-aloud volume row on top of the controls capsule.
    private var expandedCapsule: some View {
        VStack(alignment: .trailing, spacing: 6) {
            volumeRow
            controlsCapsule
        }
    }

    /// Width of the volume row: room for icon + slider + "100%" while fitting a 320 pt screen with the 16
    /// pt edge margins.
    static let volumeRowWidth: CGFloat = 200

    private var volumeRow: some View {
        HStack(spacing: 8) {
            PsycheIconView(state.readAloudVolume <= 0 ? .speakerPlain : .speakerQuiet, size: 13)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheSpacing.lg)
                .accessibilityHidden(true)
            Slider(value: Binding(
                get: { Double(state.readAloudVolume) },
                set: { state.readAloudVolume = Float($0); bumpIdle() }
            ), in: 0...1, step: 0.05)
            .controlSize(.small)
            .tint(PsycheColors.interactivePrimaryBg)
            .accessibilityLabel(Text("Read-aloud volume"))
            .accessibilityValue(Text(verbatim: "\(ReadAloudVolume.percent(state.readAloudVolume))%"))
            Text(verbatim: "\(ReadAloudVolume.percent(state.readAloudVolume))%")
                .font(PsycheTypography.labelSmall.weight(.semibold).monospacedDigit())
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 34, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(width: Self.volumeRowWidth)
        .modifier(SpeechPlayerSurface(shape: Capsule()))
        .accessibilityElement(children: .contain)
    }

    private var controlsCapsule: some View {
        HStack(spacing: 10) {
            Button {
                state.isMuted.toggle(); bumpIdle()
            } label: {
                speakerGlyph(size: 15, ring: 28).frame(width: 28, height: 28)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(state.isMuted ? Text("Unmute read aloud") : Text("Mute read aloud"))

            Button {
                showModelSelector = true; bumpIdle()
            } label: {
                HStack(spacing: 4) {
                    PsycheIconView(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PsycheColors.iconSecondary)
                    Text(modelLabel.isEmpty ? "Voice" : modelLabel)
                        .font(PsycheTypography.labelMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    PsycheIconView(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(PsycheColors.iconDisclosure)
                }
                .frame(maxWidth: 130)
            }
            .buttonStyle(PsychePressableButtonStyle())

            Button {
                state.nextSpeed(); bumpIdle()
            } label: {
                Text(Self.speedLabel(state.speechSpeed))
                    .font(PsycheTypography.labelSmall.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .foregroundStyle(state.speechSpeed > 1.0 ? PsycheCategoryTint.blue.color : PsycheColors.textSecondary)
                    .frame(width: 34)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(PsycheColors.interactiveSecondaryBg))
            }
            .buttonStyle(PsychePressableButtonStyle())

            Button {
                state.disable()
            } label: {
                PsycheIconView(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .frame(width: PsycheSpacing.xxl, height: PsycheSpacing.xxl)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Turn read aloud off"))
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, 9)
        .modifier(SpeechPlayerSurface(shape: Capsule()))
        .highPriorityGesture(dragGesture)
    }

    // MARK: - Idle collapse

    private func bumpIdle() { scheduleIdleCollapse() }

    private func scheduleIdleCollapse() {
        idleCollapseToken &+= 1
        let token = idleCollapseToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleCollapseSeconds) {
            guard token == idleCollapseToken, expanded else { return }
            setExpanded(false)
        }
    }

    private func refreshModelLabel() {
        modelLabel = voicePlayer.activeModelLabel ?? VoiceProviderResolver.outputModelLabel()
    }

    static func speedLabel(_ s: Float) -> String {
        if s == 2.0 { return "2×" }
        return "\(String(format: "%g", s))×"
    }
}

// MARK: - Player surface

private struct SpeechPlayerSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    shape.fill(PsycheColors.bgElevatedPrimary)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay {
                shape.strokeBorder(PsycheColors.borderInput, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Synthesizing loading ring (rotating 75° arc)

/// A thin blue 75° arc traced on a `diameter`-wide circle, spinning continuously while cloud TTS audio
/// is being generated.
private struct RotatingArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let diameter: CGFloat
    /// Arc length as a fraction of the full circle - 75° / 360° ≈ 0.208.
    private let arcFraction: CGFloat = 75.0 / 360.0
    /// Seconds per full revolution.
    private let period: Double = 0.9

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let angle = Angle(degrees: (t / period).truncatingRemainder(dividingBy: 1) * 360)
            Circle()
                .trim(from: 0, to: arcFraction)
                .stroke(PsycheCategoryTint.blue.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: diameter, height: diameter)
                .rotationEffect(angle)
        }
    }
}

// BEGIN SpeechCapsuleGeometry
/// [GH#399] Where the read-replies capsule may sit, as pure math (CoreGraphics only) so
/// PsycheTests/Standalone/SpeechCapsuleGeometryTests.swift compiles it.
enum SpeechCapsuleGeometry {
    /// Clear gap the capsule's top keeps below the nav band.
    static let minStableHeadroom: CGFloat = 8
    /// Once cramped, extra room needed before counting as uncramped again.
    static let crampedHysteresis: CGFloat = 24
    /// Nav bar height + gap below it (matches the chat's navigation band).
    static let navBand: CGFloat = 44 + 8

    /// Highest point (smallest y) the capsule's top may reach.
    static func topLimit(safeTopInset: CGFloat) -> CGFloat {
        safeTopInset + navBand + minStableHeadroom
    }

    struct Bounds: Equatable {
        var minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat
        /// The window is too small to fit the capsule anywhere legal.
        var isEmpty: Bool { minX > maxX || minY > maxY }
    }

    /// Allowed drag offsets for a capsule whose un-offset top-left is (restLeft, restTop): inside the
    /// window's side margins, top at or below `topLimit`, bottom above `bottomReserve`.
    static func offsetBounds(restLeft: CGFloat, restTop: CGFloat, size: CGSize,
                             window: CGRect, topLimit: CGFloat,
                             bottomReserve: CGFloat, edgeMargin: CGFloat) -> Bounds {
        Bounds(minX: window.minX + edgeMargin - restLeft,
               maxX: window.maxX - edgeMargin - size.width - restLeft,
               minY: topLimit - restTop,
               maxY: window.maxY - bottomReserve - size.height - restTop)
    }

    /// Pull an offset inside `b`.
    static func clamp(_ o: CGSize, into b: Bounds) -> CGSize {
        let x = b.minX <= b.maxX ? min(max(o.width, b.minX), b.maxX) : 0
        let y = b.minY <= b.maxY ? min(max(o.height, b.minY), b.maxY) : 0
        return CGSize(width: x, height: y)
    }

    enum RestoreDecision: Equatable {
        /// Apply this (clamped) offset.
        case apply(CGSize)
        /// Delete the saved offset and use the resting corner.
        case discard(reason: String)
    }

    /// Decide what to do with a persisted offset.
    static func restoreDecision(saved: CGSize, savedWindowHeight: CGFloat?,
                                window: CGRect, bounds: Bounds,
                                tolerance: CGFloat = 1) -> RestoreDecision {
        guard saved.width.isFinite, saved.height.isFinite,
              abs(saved.width) <= window.width * 2, abs(saved.height) <= window.height * 2 else {
            return .discard(reason: "corrupt")
        }
        guard !bounds.isEmpty else { return .discard(reason: "no legal position in this window") }
        let sameWindow = savedWindowHeight.map { abs($0 - window.height) <= 1 } ?? true
        if sameWindow, saved.height < bounds.minY - tolerance {
            return .discard(reason: "above the top limit")
        }
        return .apply(clamp(saved, into: bounds))
    }

    /// How far to lift a capsule resting with its top at `restingTop` when the obstacles below need
    /// `requiredLift`.
    static func placement(requiredLift: CGFloat, restingTop: CGFloat,
                          topLimit: CGFloat, wasCramped: Bool) -> (lift: CGFloat, cramped: Bool) {
        let maxLift = max(0, restingTop - topLimit)
        let cramped = wasCramped
            ? requiredLift > maxLift - crampedHysteresis
            : requiredLift > maxLift
        return (min(requiredLift, maxLift), cramped)
    }
}
// END SpeechCapsuleGeometry
