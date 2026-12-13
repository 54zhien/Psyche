//
//  BotHandoffBanner.swift
//  Psyche - Live Bot-to-Bot Handoff Collaboration Banner & Detail Sheet
//

import SwiftUI

private let handoffPsycheViolet = Color(red: 0.45, green: 0.34, blue: 0.96)

struct BotHandoffBanner: View {
    let sessionId: String

    @ObservedObject private var coordinator = BotHandoffCoordinator.shared
    @ObservedObject private var botStore = BotStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var handoffs: [BotHandoffRecord] = []
    @State private var showDetailSheet = false
    @State private var isPulsing = false

    private var activeHandoffs: [BotHandoffRecord] {
        handoffs.filter { !$0.status.isTerminal }
    }

    private var needsInputHandoffs: [BotHandoffRecord] {
        activeHandoffs.filter { $0.status == .needsInput }
    }

    private var bannerLabel: String {
        if !needsInputHandoffs.isEmpty {
            return AppLocalized("Waiting for input · \(needsInputHandoffs.count)")
        }
        if activeHandoffs.count == 1, let first = activeHandoffs.first {
            let name = botStore.bot(id: first.assigneeBotId)?.name ?? first.assigneeBotId
            return AppLocalized("Coordinating with @\(name)…")
        }
        return AppLocalized("Coordinating · \(activeHandoffs.count) active")
    }

    private var dotColor: Color {
        needsInputHandoffs.isEmpty ? handoffPsycheViolet : .orange
    }

    var body: some View {
        Group {
            if !activeHandoffs.isEmpty {
                Button {
                    showDetailSheet = true
                } label: {
                    HStack(spacing: PsycheSpacing.sm) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 8, height: 8)
                            .scaleEffect(isPulsing ? 1.25 : 0.85)
                            .opacity(isPulsing ? 0.7 : 1.0)

                        Text(verbatim: bannerLabel)
                            .font(PsycheTypography.labelMedium)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .lineLimit(1)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .padding(.horizontal, PsycheSpacing.mdPlus)
                    .padding(.vertical, PsycheSpacing.sm)
                    .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
                }
                .buttonStyle(PsychePressableButtonStyle())
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .onAppear {
                    startPulsingIfNeeded()
                }
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: activeHandoffs.isEmpty)
        .task(id: "\(sessionId):\(coordinator.changeRevision)") {
            await refreshHandoffs()
        }
        .onReceive(NotificationCenter.default.publisher(for: .botHandoffsDidChange)) { _ in
            Task { await refreshHandoffs() }
        }
        .sheet(isPresented: $showDetailSheet) {
            BotHandoffDetailSheet(sessionId: sessionId, initialHandoffs: handoffs)
        }
    }

    private func startPulsingIfNeeded() {
        guard !reduceMotion, !isPulsing else { return }
        withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
            isPulsing = true
        }
    }

    private func refreshHandoffs() async {
        handoffs = await Self.loadThreadHandoffs(sessionId: sessionId)
    }

    static func loadThreadHandoffs(sessionId: String) async -> [BotHandoffRecord] {
        let raw = await ChatStore.shared.listHandoffsInThread(sessionId, openOnly: false)
        // Exclude synthetic parent root trackers where a bot tracks its own turn.
        let delegated = raw.filter {
            $0.parentId != nil
                || $0.requesterBotId != $0.assigneeBotId
                || $0.requesterThreadId != $0.assigneeThreadId
        }
        return delegated.sorted { lhs, rhs in
            if lhs.status.isTerminal != rhs.status.isTerminal {
                return !lhs.status.isTerminal
            }
            return lhs.createdAt > rhs.createdAt
        }
    }
}

// MARK: - Detail Sheet

struct BotHandoffDetailSheet: View {
    let sessionId: String
    let initialHandoffs: [BotHandoffRecord]

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var coordinator = BotHandoffCoordinator.shared
    @ObservedObject private var botStore = BotStore.shared

    @State private var handoffs: [BotHandoffRecord]

    init(sessionId: String, initialHandoffs: [BotHandoffRecord]) {
        self.sessionId = sessionId
        self.initialHandoffs = initialHandoffs
        _handoffs = State(initialValue: initialHandoffs)
    }

    private var hasActiveHandoffs: Bool {
        handoffs.contains { !$0.status.isTerminal }
    }

    var body: some View {
        NavigationStack {
            Group {
                if handoffs.isEmpty {
                    VStack(spacing: PsycheSpacing.sm) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 28))
                            .foregroundStyle(PsycheColors.textTertiary)
                        Text("No handoffs in this thread")
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PsycheColors.bgCanvas)
                } else {
                    TimelineView(.periodic(from: .now, by: hasActiveHandoffs ? 1 : 60)) { context in
                        ScrollView {
                            LazyVStack(spacing: PsycheSpacing.md) {
                                ForEach(handoffs) { record in
                                    BotHandoffRowCard(
                                        record: record,
                                        bot: botStore.bot(id: record.assigneeBotId),
                                        now: context.date.timeIntervalSince1970
                                    )
                                }
                            }
                            .padding(PsycheSpacing.lg)
                        }
                        .background(PsycheColors.bgCanvas)
                    }
                }
            }
            .navigationTitle("Bot Collaboration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: "\(sessionId):\(coordinator.changeRevision)") {
                handoffs = await BotHandoffBanner.loadThreadHandoffs(sessionId: sessionId)
            }
            .onReceive(NotificationCenter.default.publisher(for: .botHandoffsDidChange)) { _ in
                Task {
                    handoffs = await BotHandoffBanner.loadThreadHandoffs(sessionId: sessionId)
                }
            }
        }
    }
}

private struct BotHandoffRowCard: View {
    let record: BotHandoffRecord
    let bot: BotProfile?
    let now: TimeInterval

    private var botName: String {
        bot?.name ?? record.assigneeBotId
    }

    private var statusDisplay: (label: String, fg: Color, bg: Color) {
        switch record.status {
        case .queued:
            return (AppLocalized("Queued"), PsycheColors.textSecondary, PsycheColors.bgTertiary)
        case .running:
            return (AppLocalized("Running"), handoffPsycheViolet, handoffPsycheViolet.opacity(0.14))
        case .waiting:
            return (AppLocalized("Waiting"), PsycheColors.textSecondary, PsycheColors.bgTertiary)
        case .needsInput:
            return (AppLocalized("Needs Input"), PsycheColors.statusWarningText, PsycheColors.statusWarningBg)
        case .resume:
            return (AppLocalized("Resuming"), handoffPsycheViolet, handoffPsycheViolet.opacity(0.14))
        case .completed:
            return (AppLocalized("Completed"), PsycheColors.statusSuccessText, PsycheColors.statusSuccessBg)
        case .failed:
            return (AppLocalized("Failed"), PsycheColors.statusErrorText, PsycheColors.statusErrorBg)
        case .cancelled:
            return (AppLocalized("Cancelled"), PsycheColors.textSecondary, PsycheColors.bgTertiary)
        }
    }

    private var elapsedText: String {
        let start = record.startedAt ?? record.createdAt
        let end = record.finishedAt ?? now
        let seconds = max(0, Int(end - start))
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        let remSeconds = seconds % 60
        if minutes < 60 {
            return remSeconds > 0 ? "\(minutes)m \(remSeconds)s" : "\(minutes)m"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes > 0 ? "\(hours)h \(remMinutes)m" : "\(hours)h"
    }

    private var detailSnippet: String? {
        if record.status == .needsInput, let question = record.question, !question.isEmpty {
            return question
        }
        let trimmedResult = record.result.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedResult.isEmpty {
            return trimmedResult
        }
        if let outcomeDetail = record.outcomeDetail?.trimmingCharacters(in: .whitespacesAndNewlines),
           !outcomeDetail.isEmpty {
            return outcomeDetail
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            HStack(spacing: PsycheSpacing.smPlus) {
                SoulIconView(icon: bot?.displayIcon ?? "🤖", size: 28)
                    .frame(width: 34, height: 34)
                    .background(PsycheColors.bgListIcon, in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "@\(botName)")
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(verbatim: elapsedText)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                }

                Spacer(minLength: 0)

                Text(verbatim: statusDisplay.label)
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(statusDisplay.fg)
                    .padding(.horizontal, PsycheSpacing.smPlus)
                    .padding(.vertical, PsycheSpacing.xs)
                    .background(statusDisplay.bg, in: Capsule())
            }

            if !record.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: record.brief)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(3)
            }

            if let detailSnippet {
                Text(verbatim: detailSnippet)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(record.status == .failed ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                    .lineLimit(4)
                    .padding(PsycheSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PsycheColors.bgSecondary.opacity(0.6), in: RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
            }
        }
        .padding(PsycheSpacing.md)
        .modifier(PsycheSurfaceModifier(radius: PsycheRadius.surface))
    }
}
