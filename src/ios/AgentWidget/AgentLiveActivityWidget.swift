import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@available(iOSApplicationExtension 16.2, *)
struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            AgentLockScreenView(attributes: context.attributes, state: context.state)
                .widgetURL(activityURL(for: context.state))
                .activityBackgroundTint(Color(uiColor: .secondarySystemBackground).opacity(0.94))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityIdentity(state: context.state, avatarSize: 26)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        ActivityCount(state: context.state)
                        if context.state.isAudioLoaded {
                            AudioTogglePill(isPlaying: context.state.isAudioPlaying)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 9) {
                        if context.state.sessions.isEmpty {
                            ActivityAudioLine(state: context.state)
                        } else {
                            ForEach(Array(context.state.sessions.prefix(2)), id: \.sessionId) { session in
                                ActivityTaskRow(session: session, state: context.state,
                                                fallbackStart: context.attributes.startDate,
                                                showsStatus: true)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 5)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                ActivityAvatar(state: context.state, size: 22)
            } compactTrailing: {
                ActivityCompactTrailing(state: context.state, fallbackStart: context.attributes.startDate)
            } minimal: {
                ActivityAvatar(state: context.state, size: 22)
            }
            .widgetURL(activityURL(for: context.state))
        }
    }
}

/// The supplied PNG is already a small, transparent portrait. Keep its
/// silhouette against the system surface, including in the minimal island.
@available(iOSApplicationExtension 16.2, *)
private struct ActivityAvatar: View {
    let state: AgentActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if !state.privacyMode, let data = state.botAvatarPNG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                WidgetPsycheIconView(systemName: "sparkles", size: size)
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityIdentity: View {
    let state: AgentActivityAttributes.ContentState
    let avatarSize: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            ActivityAvatar(state: state, size: avatarSize)
            Text(verbatim: identityName(state))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func identityName(_ state: AgentActivityAttributes.ContentState) -> String {
    if !state.privacyMode, let name = state.botName, !name.isEmpty { return name }
    return state.soulName.isEmpty ? "Psyche" : state.soulName
}

@available(iOSApplicationExtension 16.2, *)
private func activityURL(for state: AgentActivityAttributes.ContentState) -> URL? {
    guard let session = state.sessions.first else { return nil }
    return sessionURL(session, privateMode: state.privacyMode || session.isRedacted == true)
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityCount: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if state.allCompleted {
            Text(doneSummary(state.totalSessionCount ?? state.sessions.count))
                .foregroundStyle(.secondary)
        } else if state.sessions.isEmpty, state.isAudioLoaded {
            Text("Audio").foregroundStyle(.secondary)
        } else {
            Text(taskCount(state.activeSessionCount))
                .foregroundStyle(.secondary)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func taskCount(_ count: Int) -> String {
    if count == 1 {
        return String(localized: "live_activity.tasks.one", defaultValue: "1 task",
                      comment: "One task in the Live Activity")
    }
    return String(localized: "live_activity.tasks.count", defaultValue: "\(count) tasks",
                  comment: "Number of tasks in the Live Activity")
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityCompactTrailing: View {
    let state: AgentActivityAttributes.ContentState
    let fallbackStart: Date

    var body: some View {
        Group {
            if state.allCompleted {
                if let end = state.finishedAt {
                    Text(verbatim: totalRunTime(from: fallbackStart, to: end))
                } else {
                    Image(systemName: "checkmark")
                }
            } else if state.activeSessionCount > 1 {
                Text(verbatim: "\(state.activeSessionCount)")
                    .font(.callout.weight(.semibold).monospacedDigit())
            } else if let session = state.sessions.first(where: { !$0.isCompleted }) {
                ActivityTaskClock(session: session, fallbackStart: fallbackStart,
                                  finishedAt: state.finishedAt)
            } else if state.isAudioLoaded {
                Image(systemName: state.isAudioPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.caption)
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityTaskRow: View {
    let session: LiveSessionSnapshot
    let state: AgentActivityAttributes.ContentState
    let fallbackStart: Date
    let showsStatus: Bool
    var showsGlyph = false

    var body: some View {
        let row = HStack(alignment: .top, spacing: 8) {
            if showsGlyph {
                Image(systemName: statusSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 16, height: 19)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isPrivate {
                        Text("Agent Task")
                    } else {
                        Text(verbatim: session.title)
                    }
                    if !isPrivate, let counter = session.runCounter, !counter.isEmpty {
                        Text(verbatim: counter)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                if showsStatus {
                    HStack(spacing: 5) {
                        if !showsGlyph {
                            Image(systemName: statusSymbol)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(statusColor)
                                .accessibilityHidden(true)
                        }
                        statusText
                        if !isPrivate, !session.isCompleted, !session.isScheduledWait, session.loopIteration > 0 {
                            Text("Loop \(session.loopIteration)")
                                .monospacedDigit()
                        }
                    }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isPrivate {
                ActivityTaskClock(session: session, fallbackStart: fallbackStart, finishedAt: state.finishedAt)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        if let url = sessionURL(session, privateMode: isPrivate) {
            Link(destination: url) { row }
                .buttonStyle(.plain)
        } else {
            row
        }
    }

    private var isPrivate: Bool { state.privacyMode || session.isRedacted == true }

    private var statusSymbol: String {
        if session.isCompleted { return "checkmark" }
        if !isPrivate && session.isScheduledWait { return "clock" }
        return "circle.fill"
    }

    private var statusColor: Color {
        if !isPrivate && session.isScheduledWait { return .orange.opacity(0.8) }
        return .secondary
    }

    @ViewBuilder
    private var statusText: some View {
        if session.isCompleted {
            if !isPrivate, !session.lastMessage.isEmpty {
                Text(verbatim: session.lastMessage)
            } else {
                Text("Completed")
            }
        } else if !isPrivate && session.isScheduledWait {
            Text("Waiting")
        } else if !isPrivate, !session.toolStatus.isEmpty {
            Text(verbatim: session.toolStatus)
        } else {
            Text("Working…")
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func sessionURL(_ session: LiveSessionSnapshot, privateMode: Bool) -> URL? {
    guard !privateMode, !session.sessionId.isEmpty else { return nil }
    var components = URLComponents()
    components.scheme = "psyche"
    components.host = "sessions"
    components.path = "/" + session.sessionId
    return components.url
}

/// System-rendered timers update without requiring per-second activity pushes.
@available(iOSApplicationExtension 16.2, *)
private struct ActivityTaskClock: View {
    let session: LiveSessionSnapshot
    let fallbackStart: Date
    let finishedAt: Date?

    var body: some View {
        if session.isCompleted {
            if let end = session.endedAt ?? finishedAt {
                Text(verbatim: totalRunTime(from: session.startedAt ?? fallbackStart, to: end))
            }
        } else if session.isScheduledWait {
            if let next = session.nextRunAt {
                Text(timerInterval: Date()...max(next, Date()), countsDown: true)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58, alignment: .trailing)
                    .minimumScaleFactor(0.75)
            } else {
                Image(systemName: "clock")
            }
        } else {
            Text(session.startedAt ?? fallbackStart, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 58, alignment: .trailing)
                .minimumScaleFactor(0.75)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct ActivityAudioLine: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if state.isAudioLoaded {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2")
                    .foregroundStyle(.secondary)
                if !state.privacyMode, !state.audioTitle.isEmpty {
                    Text(verbatim: state.audioTitle).lineLimit(1)
                } else {
                    Text("Audio").lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// Lock Screen activities have their own full-width layout. The system owns
/// the outer surface and clips it to the appropriate corner radius.
@available(iOSApplicationExtension 16.2, *)
struct AgentLockScreenView: View {
    let attributes: AgentActivityAttributes
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        ViewThatFits(in: .vertical) {
            lockContent(limit: 5, showsStatus: state.sessions.count <= 2)
            lockContent(limit: 3, showsStatus: false)
            lockContent(limit: 1, showsStatus: true)
            lockContent(limit: 1, showsStatus: false)
                .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxHeight: 160)
    }

    private func lockContent(limit: Int, showsStatus: Bool) -> some View {
        let shown = min(limit, state.sessions.count)
        let remaining = max(0, (state.totalSessionCount ?? state.sessions.count) - shown)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ActivityIdentity(state: state, avatarSize: 24)
                Spacer(minLength: 4)
                if state.isAudioLoaded {
                    AudioTogglePill(isPlaying: state.isAudioPlaying)
                }
                if remaining > 0 {
                    Text(verbatim: "+\(remaining)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ActivityCount(state: state)
                    .font(.caption.weight(.medium))
            }
            if state.sessions.isEmpty {
                ActivityAudioLine(state: state)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(state.sessions.prefix(limit)), id: \.sessionId) { session in
                        ActivityTaskRow(session: session, state: state,
                                        fallbackStart: attributes.startDate,
                                        showsStatus: showsStatus,
                                        showsGlyph: true)
                    }
                }
            }
        }
    }
}

// MARK: - Audio control

@available(iOSApplicationExtension 16.2, *)
struct AudioTogglePill: View {
    let isPlaying: Bool

    private var glyph: some View {
        WidgetPsycheIconView(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill")
            .foregroundStyle(.primary)
            .frame(width: 24, height: 24)
            .padding(3)
            .background(.primary.opacity(0.10), in: Capsule())
    }

    var body: some View {
        if #available(iOSApplicationExtension 17.0, *) {
            Button(intent: AudioTogglePlaybackIntent()) { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? Text("Pause") : Text("Play"))
        } else {
            glyph
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct WidgetPsycheIconView: View {
    let systemName: String
    let size: CGFloat

    init(systemName: String, size: CGFloat = 14) {
        self.systemName = systemName
        self.size = size
    }

    var body: some View {
        PsycheKeylineIconView(assetName: PsycheKeylineIcons.assetName(forSystemName: systemName), size: size)
    }
}

@available(iOS 16.2, *)
func totalRunTime(from start: Date, to end: Date) -> String {
    let formatter = DateComponentsFormatter()
    let interval = max(0, end.timeIntervalSince(start))
    formatter.allowedUnits = interval >= 3600 ? [.hour, .minute] : [.minute, .second]
    formatter.unitsStyle = .abbreviated
    return formatter.string(from: interval) ?? ""
}

@available(iOS 16.2, *)
private func doneSummary(_ count: Int) -> String {
    String(localized: "live_activity.status.done",
           defaultValue: "\(count) done",
           comment: "Lock Screen Live Activity badge: how many agent tasks finished.")
}
