//
//  BotSegmentsSheet.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Main Thread + Side Threads panel for a Bot. Main Thread stays open and
//  protected; Side Threads run in parallel with independent conversation
//  histories and can be archived when done.
//

import SwiftUI

typealias BotThreadsSheet = BotSegmentsSheet

struct BotSegmentsSheet: View {
    let bot: BotProfile
    let onOpenSegment: (ChatSession) -> Void
    /// Opens an existing open side thread in the floating panel instead of
    /// pushing a page onto the navigation stack.
    let onOpenSideThread: (ChatSession) -> Void
    let onCreateSideThread: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var activityTracker = SessionActivityTracker.shared
    @State private var threads: [ChatSession] = []
    @State private var hasLoaded = false
    @State private var showArchived = false
    /// Side thread awaiting the "still running" archive confirmation.
    @State private var pendingArchiveThread: ChatSession?

    private var archiveAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingArchiveThread != nil },
            set: { if !$0 { pendingArchiveThread = nil } }
        )
    }

    private var mainThreadId: String? {
        BotStore.shared.resolvedMainThreadId(for: bot.id, segments: threads)
    }

    private var mainThread: ChatSession? {
        guard let mainThreadId else { return nil }
        return threads.first(where: { $0.id == mainThreadId })
    }

    private var openSideThreads: [ChatSession] {
        threads.filter { !$0.isArchivedBotSegment && $0.id != mainThreadId }
    }

    private var archivedThreads: [ChatSession] {
        threads.filter { $0.isArchivedBotSegment && $0.id != mainThreadId }
    }

    var body: some View {
        NavigationStack {
            List {
                if !hasLoaded {
                    HStack {
                        Spacer(minLength: 0)
                        ProgressView()
                        Spacer(minLength: 0)
                    }
                    .listRowSeparator(.hidden)
                } else {
                    Section("Main Thread") {
                        if let mainThread {
                            mainThreadRow(mainThread)
                        } else {
                            Text("No Main thread yet")
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }

                    Section("Side Threads") {
                        if openSideThreads.isEmpty {
                            Text("Open a side thread to run a separate topic or parallel task while keeping Main clean.")
                                .font(.system(size: 13))
                                .foregroundStyle(PsycheColors.textSecondary)
                        } else {
                            ForEach(openSideThreads) { thread in
                                sideThreadRow(thread, isArchived: false)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            archive(thread)
                                        } label: {
                                            PsycheLabel("Archive", icon: .archiveBox)
                                        }
                                    }
                            }
                        }
                    }

                    if !archivedThreads.isEmpty {
                        Section {
                            Button {
                                withAnimation { showArchived.toggle() }
                            } label: {
                                HStack {
                                    Text("Archived (\(archivedThreads.count))")
                                        .font(PsycheTypography.labelLarge)
                                        .foregroundStyle(PsycheColors.textSecondary)
                                    Spacer(minLength: 0)
                                    PsycheIconView(showArchived ? .chevronUp : .chevronDown, size: 12)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showArchived {
                                ForEach(archivedThreads) { thread in
                                    sideThreadRow(thread, isArchived: true)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("\(bot.name) · Threads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("+ New Side Thread") {
                        onCreateSideThread()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                await reloadThreads()
            }
            // Same running-thread guard as the floating panel: archiving a
            // busy side thread must confirm, stop the in-flight work first, and
            // only then archive.
            .alert(AppLocalized("Archive Side Thread?"), isPresented: archiveAlertBinding) {
                Button(AppLocalized("Stop & Archive"), role: .destructive) {
                    confirmPendingArchive()
                }
                Button(AppLocalized("Cancel"), role: .cancel) {
                    pendingArchiveThread = nil
                }
            } message: {
                Text(AppLocalized("This side thread is still running. Archiving it will stop the current task."))
            }
        }
    }

    private func reloadThreads() async {
        threads = await BotStore.shared.listThreads(for: bot.id, includeArchived: true)
        hasLoaded = true
    }

    private func archive(_ thread: ChatSession) {
        if SideThreadActivity.isBusy(sessionId: thread.id) {
            pendingArchiveThread = thread
        } else {
            performArchive(thread)
        }
    }

    private func confirmPendingArchive() {
        guard let thread = pendingArchiveThread else { return }
        pendingArchiveThread = nil
        SideThreadActivity.stopRuntime(sessionId: thread.id)
        performArchive(thread)
    }

    private func performArchive(_ thread: ChatSession) {
        Task { @MainActor in
            if await BotStore.shared.archiveThread(sessionId: thread.id, botId: bot.id) {
                ViewModelCache.shared.remove(sessionId: thread.id)
                await reloadThreads()
            }
        }
    }

    private func mainDisplayTitle(_ thread: ChatSession) -> String {
        let trimmed = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty
            || trimmed == bot.name
            || trimmed == BotMainThread.untitledThread
            || trimmed == BotMainThread.untitledTask {
            return BotMainThread.mainThreadTitle
        }
        return trimmed
    }

    private func sideDisplayTitle(_ thread: ChatSession) -> String {
        let trimmed = thread.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if thread.effectiveSegmentIndex > 1 {
            return "Side Thread · Part \(thread.effectiveSegmentIndex)"
        }
        return "Side Thread"
    }

    private func isRunning(_ thread: ChatSession) -> Bool {
        LocalSwiftBotRuntime.shared.isRunning(sessionId: thread.id)
            || activityTracker.isActive(thread.id)
    }

    private func mainThreadRow(_ thread: ChatSession) -> some View {
        let running = isRunning(thread)
        let title = mainDisplayTitle(thread)
        return Button {
            onOpenSegment(thread)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        Text(verbatim: title)
                            .font(PsycheTypography.labelLarge)
                            .foregroundStyle(PsycheColors.textPrimary)

                        Text("Active")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PsycheColors.statusSuccessText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(PsycheColors.statusSuccessText.opacity(0.13)))

                        if running {
                            Circle()
                                .fill(PsycheColors.statusSuccessText)
                                .frame(width: 7, height: 7)
                                .accessibilityLabel(Text("Running"))
                        }
                    }

                    Text(verbatim: thread.lastMessage ?? AppLocalized("No messages yet"))
                        .font(.system(size: 13))
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                Text(verbatim: SessionRow.relativeDateImpl(thread.updatedAt))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PsycheColors.textTertiary)
                    .lineLimit(1)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: running ? AppLocalized("Active, Running") : AppLocalized("Active")))
    }

    @ViewBuilder
    private func sideThreadRow(_ thread: ChatSession, isArchived: Bool) -> some View {
        let running = isRunning(thread)
        let title = sideDisplayTitle(thread)
        if isArchived {
            // Archived threads are history only; side threads never push a page.
            sideThreadRowLabel(thread, title: title, running: running, isArchived: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(Text(verbatim: AppLocalized("Archived")))
        } else {
            Button {
                onOpenSideThread(thread)
                dismiss()
            } label: {
                sideThreadRowLabel(thread, title: title, running: running, isArchived: false)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: running ? AppLocalized("Running") : AppLocalized("Open")))
        }
    }

    private func sideThreadRowLabel(_ thread: ChatSession, title: String, running: Bool, isArchived: Bool) -> some View {
        HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(verbatim: title)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)

                    if thread.source == "bot-self-thread" {
                        Text("Bot")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PsycheColors.textAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(PsycheColors.textAccent.opacity(0.14)))
                    }

                    if isArchived {
                        Text("Archived")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PsycheColors.textTertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(PsycheColors.bgTertiary))
                    }

                    if running {
                        Circle()
                            .fill(PsycheColors.statusSuccessText)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel(Text("Running"))
                    }
                }

                Text(verbatim: thread.lastMessage ?? AppLocalized("No messages yet"))
                    .font(.system(size: 13))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)

            Text(verbatim: SessionRow.relativeDateImpl(thread.updatedAt))
                .font(.system(size: 11.5))
                .foregroundStyle(PsycheColors.textTertiary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
