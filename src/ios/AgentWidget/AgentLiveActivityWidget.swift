import ActivityKit
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 16.2, *)
struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            AgentLockScreenView(
                attributes: context.attributes,
                state: context.state
            )
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 3) {
                        WidgetPsycheIconView(systemName: "sparkles", size: 11)
                        Text(context.state.soulName.isEmpty ? "Psyche" : context.state.soulName)
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.15), in: Capsule())
                    .padding(.leading, 8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.allCompleted {
                        HStack(spacing: 3) {
                            WidgetPsycheIconView(systemName: "checkmark.circle.fill", size: 12)
                                .foregroundStyle(.green)
                            Text("\(context.state.sessions.count)")
                                .font(.caption.bold())
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.green.opacity(0.18), in: Capsule())
                        .padding(.trailing, 8)
                    } else {
                        HStack(spacing: 3) {
                            Text("\(context.state.activeSessionCount)")
                                .font(.caption.bold())
                                .contentTransition(.numericText())
                            Text(context.state.activeSessionCount == 1 ? "session" : "sessions")
                                .font(.caption.bold())
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.15), in: Capsule())
                        .padding(.trailing, 8)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let session = context.state.currentSession {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 0) {
                                WidgetPsycheIconView(systemName: "bubble.left.fill", size: 13)
                                    .foregroundStyle(.blue)
                                    .padding(.trailing, 5)
                                Text(session.title)
                                    .font(.callout.bold())
                                    .lineLimit(1)
                                if context.state.activeSessionCount > 1 {
                                    Text("\(context.state.carouselIndex + 1)/\(context.state.activeSessionCount)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                        .padding(.leading, 4)
                                }
                                Spacer(minLength: 6)
                                if !session.isCompleted, session.showsRunClock {
                                    Text("00:00")
                                        .font(.caption2.monospacedDigit())
                                        .hidden()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .overlay {
                                            RunClock(session: session, startDate: context.attributes.startDate)
                                        }
                                        .background(.white.opacity(0.12), in: Capsule())
                                } else if let finishedAt = context.state.finishedAt {
                                    Text(totalRunTime(from: context.attributes.startDate, to: finishedAt))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.white.opacity(0.12), in: Capsule())
                                }
                            }
                            if session.isCompleted {
                                HStack(alignment: .top, spacing: 5) {
                                    WidgetPsycheIconView(systemName: "checkmark.circle.fill", size: 12)
                                        .foregroundStyle(.green)
                                    if !session.lastMessage.isEmpty {
                                        Text(session.lastMessage)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if !context.state.privacyMode {
                                        Text("Loop \(session.loopIteration)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            } else {
                                HStack(spacing: 5) {
                                    WidgetPsycheIconView(systemName: session.toolIcon, size: 13)
                                        .foregroundStyle(session.isScheduledWait ? .orange : .blue)
                                        .id(session.toolIcon)
                                        .transition(.opacity.animation(.easeInOut(duration: 0.35)))
                                    Text(session.toolStatus)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .contentTransition(.interpolate)
                                    Spacer()
                                    if !context.state.privacyMode, !session.isScheduledWait {
                                        Text("Loop \(session.loopIteration)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 8)
                        .padding(.top, 4)
                    }
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    WidgetPsycheIconView(systemName: "list.bullet.circle", size: 15)
                    Text("\(context.state.activeSessionCount)")
                        .font(.callout.bold())
                        .contentTransition(.numericText())
                }
            } compactTrailing: {
                CompactTrailingView(state: context.state)
            } minimal: {
                MinimalIconView(state: context.state)
            }
        }
    }
}

// MARK: - Audio Toggle Pill (T-ios-live-activity-audio-toggle)

/// Small capsule matching the Agent-identity pill's styling, showing the current play/pause state of
/// the app's audio narration.
@available(iOSApplicationExtension 16.2, *)
struct AudioTogglePill: View {
    let isPlaying: Bool

    private var glyph: some View {
        WidgetPsycheIconView(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill", size: 12)
            .foregroundStyle(.white)
            .frame(width: 20, height: 16)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.white.opacity(0.15), in: Capsule())
            .id(isPlaying)
            .transition(.opacity.animation(.easeInOut(duration: 0.2)))
    }

    var body: some View {
        if #available(iOSApplicationExtension 17.0, *) {
            Button(intent: AudioTogglePlaybackIntent()) {
                glyph
            }
            .buttonStyle(.plain)
        } else {
            glyph
        }
    }
}

// MARK: - Lock Screen View

@available(iOSApplicationExtension 16.2, *)
struct AgentLockScreenView: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 3) {
                    WidgetPsycheIconView(systemName: "sparkles", size: 11)
                    Text(state.soulName.isEmpty ? "Psyche" : state.soulName)
                        .font(.caption.bold())
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.white.opacity(0.15), in: Capsule())
                if state.isAudioLoaded {
                    AudioTogglePill(isPlaying: state.isAudioPlaying)
                }
                Spacer()
                if state.allCompleted {
                    Text(doneSummary(state.sessions.count))
                        .font(.caption.bold())
                        .contentTransition(.numericText())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.green.opacity(0.18), in: Capsule())
                } else {
                    Text(doingSummary(state.activeSessionCount))
                        .font(.caption.bold())
                        .contentTransition(.numericText())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.15), in: Capsule())
                }
            }

            if let session = state.currentSession {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        WidgetPsycheIconView(systemName: "bubble.left.fill", size: 13)
                            .foregroundStyle(.blue)
                        Text(session.title)
                            .font(.subheadline.bold())
                            .lineLimit(1)
                        if state.activeSessionCount > 1 {
                            Text("\(state.carouselIndex + 1)/\(state.activeSessionCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 6)
                        if !session.isCompleted, session.showsRunClock {
                            Text("00:00")
                                .font(.caption2.monospacedDigit())
                                .hidden()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .overlay {
                                    RunClock(session: session, startDate: attributes.startDate)
                                }
                                .background(.white.opacity(0.12), in: Capsule())
                        } else if let finishedAt = state.finishedAt {
                            Text(totalRunTime(from: attributes.startDate, to: finishedAt))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                    }
                    if session.isCompleted {
                        HStack(alignment: .top, spacing: 5) {
                            WidgetPsycheIconView(systemName: "checkmark.circle.fill", size: 12)
                                .foregroundStyle(.green)
                            if !session.lastMessage.isEmpty {
                                Text(session.lastMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    } else {
                        HStack(spacing: 5) {
                            WidgetPsycheIconView(systemName: session.toolIcon, size: 13)
                                .foregroundStyle(session.isScheduledWait ? .orange : .blue)
                                .id(session.toolIcon)
                                .transition(.opacity.animation(.easeInOut(duration: 0.35)))
                            Text(session.toolStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .contentTransition(.interpolate)
                            Spacer()
                            if !state.privacyMode, !session.isScheduledWait {
                                Text("Loop \(session.loopIteration)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .padding()
    }
}

// MARK: - Minimal Icon (multi-Activity collapsed state)

/// When several Live Activities collapse into per-app minimal dots, this is the single icon iOS shows
/// for ours.
@available(iOSApplicationExtension 16.2, *)
struct MinimalIconView: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if state.minimalShowsTool && !state.latestToolIcon.isEmpty {
            WidgetPsycheIconView(systemName: state.latestToolIcon, size: 13)
                .foregroundStyle(.blue)
                .id(state.latestToolIcon)
                .transition(.opacity.animation(.easeInOut(duration: 0.35)))
        } else {
            ZStack {
                WidgetPsycheIconView(systemName: "list.bullet.circle", size: 13)
                Text("\(state.activeSessionCount)")
                    .font(.system(size: 7, weight: .bold).monospacedDigit())
                    .offset(x: 6, y: -6)
            }
        }
    }
}

// MARK: - Compact Trailing

@available(iOSApplicationExtension 16.2, *)
struct CompactTrailingView: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        let icon = state.currentSession?.toolIcon ?? "ellipsis.circle"
        WidgetPsycheIconView(systemName: icon, size: 16)
            .foregroundStyle(.blue)
            .id(icon)
            .transition(.opacity.animation(.easeInOut(duration: 0.35)))
    }
}

/// Renders native SF Symbols in the widget extension.
@available(iOSApplicationExtension 16.2, *)
private struct WidgetPsycheIconView: View {
    let systemName: String
    let size: CGFloat

    init(systemName: String, size: CGFloat = 14) {
        self.systemName = systemName
        self.size = size
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size))
    }
}

// MARK: - Duration formatting

/// Static "total run time" string for the completed resting state (e.g. "3m 12s", "1h 5m").
@available(iOSApplicationExtension 16.2, *)
struct RunClock: View {
    let session: LiveSessionSnapshot
    let startDate: Date

    var body: some View {
        if session.isScheduledWait, let next = session.nextRunAt {
            Text(timerInterval: Date()...max(next, Date()), countsDown: true)
                .font(.caption2.monospacedDigit())
                .multilineTextAlignment(.center)
                .foregroundStyle(.orange)
        } else {
            Text(startDate, style: .timer)
                .font(.caption2.monospacedDigit())
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }
}

extension LiveSessionSnapshot {
    /// A card waiting on another task's completion has no time to show.
    var showsRunClock: Bool { !(isScheduledWait && nextRunAt == nil) }
}

@available(iOSApplicationExtension 16.2, *)
func totalRunTime(from start: Date, to end: Date) -> String {
    let formatter = DateComponentsFormatter()
    let interval = end.timeIntervalSince(start)
    formatter.allowedUnits = interval >= 3600 ? [.hour, .minute] : [.minute, .second]
    formatter.unitsStyle = .abbreviated
    return formatter.string(from: max(0, interval)) ?? ""
}

// MARK: - ContentState helpers

@available(iOS 16.2, *)
extension AgentActivityAttributes.ContentState {
    var currentSession: LiveSessionSnapshot? {
        guard !sessions.isEmpty else { return nil }
        let idx = carouselIndex % sessions.count
        return sessions[idx]
    }

    var distinctToolIcons: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for s in sessions {
            if seen.insert(s.toolIcon).inserted {
                result.append(s.toolIcon)
            }
        }
        return result
    }
}

// MARK: - Status summary text


/// "1 done" / "3 done" - English; "已完成 1" - Chinese.
@available(iOS 16.2, *)
private func doneSummary(_ count: Int) -> String {
    String(localized: "live_activity.status.done",
           defaultValue: "\(count) done",
           comment: "Lock Screen Live Activity badge: how many agent tasks finished. The number may be placed wherever the language needs it.")
}

/// "1 doing" / "2 doing" - English; "进行中 2" - Chinese.
@available(iOS 16.2, *)
private func doingSummary(_ count: Int) -> String {
    String(localized: "live_activity.status.doing",
           defaultValue: "\(count) doing",
           comment: "Lock Screen Live Activity badge: how many agent tasks are still running. The number may be placed wherever the language needs it.")
}
