import SwiftUI

/// BotRoomChatView puts the current speaker first, followed by the unique
/// members of the queue. The first portrait stays in the original glass pill.
struct RoomReplyIndicator: View {
    let participants: [BotProfile]
    let speakerID: String?
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var expanded = false

    private let pillHeight: CGFloat = 48
    private let gap: CGFloat = 8
    private var step: CGFloat { pillHeight + gap }
    private var spring: Animation { .spring(response: 0.38, dampingFraction: 0.86) }

    var body: some View {
        // Keep this view mounted when a round ends. Its previous content can
        // then finish the exit even if the queue has already been cleared.
        ZStack(alignment: .bottom) {
            if active {
                indicator
                    .transition(reduceMotion ? .identity :
                        .scale(scale: 0.86, anchor: .bottom)
                        .combined(with: .offset(y: 8))
                        .combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : spring, value: active)
        .onChange(of: active) { if !$0 { expanded = false } }
    }

    private var indicator: some View {
        let queue = expanded ? Array(participants.dropFirst()) : []
        let visible = min(queue.count, verticalSizeClass == .compact ? 1 : 3)
        return PsycheLiquidGlassContainer(spacing: 5) {
            ZStack(alignment: .bottom) {
                if expanded {
                    collapseButton
                        .offset(y: -step * CGFloat(visible + 1))
                        .transition(reduceMotion ? .identity : .scale(scale: 0.65).combined(with: .opacity))
                }
                // The scroll viewport travels behind the speaker. Clip its
                // lower edge here so long queues never slide over the input.
                ZStack(alignment: .bottom) {
                    if queue.count > visible {
                        scrollingQueue(queue, visible: visible)
                            .offset(y: -step)
                            .transition(reduceMotion ? .identity :
                                .offset(y: step * CGFloat(visible)).combined(with: .opacity))
                    }
                }
                .frame(height: pillHeight + step * CGFloat(visible), alignment: .bottom)
                .clipped()
                if queue.count <= visible {
                    ForEach(Array(queue.enumerated()), id: \.element.id) { index, bot in
                        queuedPill(bot)
                            .offset(y: -step * CGFloat(index + 1))
                            .transition(unfold(slot: index + 1, total: visible))
                    }
                }
                statusPill
                    .zIndex(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: pillHeight + (expanded ? step * CGFloat(visible + 1) : 0), alignment: .bottom)
        }
        .animation(reduceMotion ? nil : spring, value: participants.map(\.id))
        .animation(reduceMotion ? nil : spring, value: speakerID)
        .onChange(of: participants.isEmpty) { if $0 && active { expanded = false } }
    }

    // Cancel each pill's resting offset so it starts and ends at the speaker.
    // The farthest one leaves first and returns last to avoid crossing paths.
    private func unfold(slot: Int, total: Int) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let origin = AnyTransition.offset(y: step * CGFloat(slot))
            .combined(with: .scale(scale: 0.78))
            .combined(with: .opacity)
        return .asymmetric(
            insertion: origin.animation(spring.delay(Double(total - slot) * 0.035)),
            removal: origin.animation(spring.delay(Double(slot - 1) * 0.035))
        )
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            if !participants.isEmpty { portraits }
            if expanded, let first = participants.first {
                Text(verbatim: first.name)
                    .transition(.opacity)
            }
            if expanded, participants.first?.id != speakerID {
                Text("Queued").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Replying").layoutPriority(1)
            }
        }
        .font(PsycheTypography.labelLarge)
        .lineLimit(1)
        .foregroundStyle(PsycheColors.textPrimary)
        .padding(.leading, 13).padding(.trailing, 17)
        .frame(height: pillHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: PsycheMotion.longPressDuration, perform: toggle)
        .onTapGesture { if expanded { toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityHint(expanded ? Text("Collapse") : Text("Hold to see who's replying"))
        .accessibilityAction(named: expanded ? Text("Collapse") : Text("Show participants"), toggle)
        .accessibilityIdentifier("room.reply.status")
    }

    private func queuedPill(_ bot: BotProfile) -> some View {
        HStack(spacing: 8) {
            portrait(bot)
            Text(verbatim: bot.name).lineLimit(1)
            Text("Queued").font(.caption).foregroundStyle(.secondary).layoutPriority(1)
        }
        .font(PsycheTypography.labelLarge)
        .padding(.leading, 13).padding(.trailing, 17)
        .frame(height: pillHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("room.reply." + bot.id)
    }

    /// The next bot sits directly above the speaker. Only the waiting rows
    /// scroll, leaving both the speaker and the collapse control in place.
    private func scrollingQueue(_ queue: [BotProfile], visible: Int) -> some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                LazyVStack(spacing: gap) {
                    ForEach(queue.reversed()) { bot in
                        queuedPill(bot)
                    }
                }
            }
            .frame(height: step * CGFloat(visible) - gap)
            .onAppear {
                guard let next = queue.first else { return }
                withAnimation(nil) { reader.scrollTo(next.id, anchor: .bottom) }
            }
        }
    }

    private var collapseButton: some View {
        Button(action: toggle) {
            PsycheIconView(.chevronDown, size: 18)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 36, height: 36)
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), tint: PsycheColors.glassButtonTint))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Collapse"))
    }

    private func toggle() {
        guard !participants.isEmpty else { return }
        withAnimation(reduceMotion ? nil : spring) {
            expanded.toggle()
        }
    }

    private var portraits: some View {
        let visible = Array(participants.prefix(expanded ? 1 : 4))
        return HStack(spacing: -8) {
            ForEach(visible) { bot in
                // Erase the exact silhouette and its rim from earlier portraits
                // before drawing this one. The glass underneath stays visible.
                ZStack {
                    if bot.id != participants.first?.id {
                        portrait(bot, rim: 2.5).blendMode(.destinationOut)
                    }
                    portrait(bot)
                }
                .transition(reduceMotion ? .identity :
                    .scale(scale: 0.55).combined(with: .opacity))
            }
            if !expanded, participants.count > visible.count {
                Text(verbatim: "+\(participants.count - visible.count)")
                    .font(.caption.bold())
                    .padding(.leading, 10)
            }
        }
        .compositingGroup()
    }

    @ViewBuilder
    private func portrait(_ bot: BotProfile, rim: CGFloat = 0) -> some View {
        ZStack {
            if rim == 0 && bot.id == speakerID {
                BloubPillPortrait(bot: bot, size: 27, mode: .thinking)
                    .transition(.opacity)
            } else {
                BloubAvatar(name: bot.name, size: 27, botID: bot.id, ringColor: .black, ringWidth: rim,
                            live: false, shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
                    .transition(.opacity)
            }
        }
    }
}
