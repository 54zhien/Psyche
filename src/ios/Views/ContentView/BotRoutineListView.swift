//
//  BotRoutineListView.swift
//  Psyche - Bot routines management (list, enable/pause, run now, delete, create)
//

import SwiftUI

struct BotRoutineListView: View {
    let botId: String
    let botName: String

    @Environment(\.dismiss) private var dismiss
    @State private var routines: [BotRoutine] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var busyIds: Set<String> = []
    @State private var isPresentingCreate = false
    @State private var routineToDelete: BotRoutine?

    private var engine: BotRoutineEngine { BotAppServices.shared.routineEngine }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsOutlinedListRows()
                }

                if isLoading {
                    Section {
                        HStack {
                            Spacer(minLength: 0)
                            ProgressView()
                            Spacer(minLength: 0)
                        }
                        .listRowSeparator(.hidden)
                    }
                    .settingsOutlinedListRows()
                } else if routines.isEmpty {
                    Section {
                        emptyState
                    }
                    .settingsOutlinedListRows()
                } else {
                    Section {
                        ForEach(routines) { routine in
                            routineRow(routine)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        routineToDelete = routine
                                    } label: {
                                        Text("Delete")
                                    }
                                }
                        }
                    } header: {
                        Text("Routines").settingsSectionHeading()
                    } footer: {
                        Text("Routines run this Bot on a schedule, even when you are not in the chat.").settingsSectionFooter()
                    }
                    .settingsOutlinedListRows()
                }
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("Routines"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isPresentingCreate = true
                    } label: {
                        PsycheLabel("New", systemName: "plus")
                    }
                }
            }
            .task { await reload() }
            .refreshable { await reload(showSpinner: false) }
            .sheet(isPresented: $isPresentingCreate) {
                BotRoutineCreateSheet(botId: botId, botName: botName) {
                    Task { await reload(showSpinner: false) }
                }
            }
            .confirmationDialog(
                "Delete routine?",
                isPresented: Binding(
                    get: { routineToDelete != nil },
                    set: { if !$0 { routineToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let routine = routineToDelete {
                    Button("Delete routine", role: .destructive) {
                        routineToDelete = nil
                        Task { await deleteRoutine(routine) }
                    }
                }
                Button("Cancel", role: .cancel) { routineToDelete = nil }
            } message: {
                if let routine = routineToDelete {
                    Text("This removes \(routine.name) and stops its upcoming runs.")
                }
            }
        }
    }

    // MARK: - Rows

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            Text("No routines yet")
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textPrimary)
            Text("Create a routine to have this Bot check or do something on a schedule.")
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                isPresentingCreate = true
            } label: {
                PsycheLabel("Create a routine", systemName: "plus")
            }
            .buttonStyle(PsycheSecondaryActionStyle())
            .padding(.top, PsycheSpacing.xxs)
        }
        .padding(.vertical, PsycheSpacing.sm)
    }

    private func routineRow(_ routine: BotRoutine) -> some View {
        let isBusy = busyIds.contains(routine.id)
        return VStack(alignment: .leading, spacing: PsycheSpacing.xsPlus) {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                Text(verbatim: routine.name)
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                statusBadge(routine)
            }

            if !routine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: routine.prompt)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(2)
            }

            Text(verbatim: scheduleText(routine.schedule))
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textTertiary)

            if routine.enabled, !routine.isPaused, let nextRunAt = routine.nextRunAt {
                Text(AppLocalized("Next run: \(nextRunAt.formatted(date: .abbreviated, time: .shortened))"))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }

            if let pause = routine.pause,
               let reason = pause.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reason.isEmpty {
                Text(verbatim: reason)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .lineLimit(2)
            }

            HStack(spacing: PsycheSpacing.sm) {
                Toggle("Enabled", isOn: Binding(
                    get: { routine.enabled },
                    set: { newValue in
                        Task { await setEnabled(routine, enabled: newValue) }
                    }
                ))
                .font(PsycheTypography.labelSmall)
                .fixedSize()
                .disabled(isBusy)

                Spacer(minLength: 0)

                if isBusy {
                    ProgressView()
                } else {
                    Button("Run Now") {
                        Task { await runNow(routine) }
                    }
                    .buttonStyle(.borderless)
                    .font(PsycheTypography.labelSmall)

                    if routine.isPaused {
                        Button("Resume") {
                            Task { await togglePause(routine) }
                        }
                        .buttonStyle(.borderless)
                        .font(PsycheTypography.labelSmall)
                    } else {
                        Button("Pause") {
                            Task { await togglePause(routine) }
                        }
                        .buttonStyle(.borderless)
                        .font(PsycheTypography.labelSmall)
                    }
                }
            }
            .padding(.top, PsycheSpacing.xxs)
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    private func statusBadge(_ routine: BotRoutine) -> some View {
        let label: String
        let color: Color
        if routine.isPaused {
            label = AppLocalized("Paused")
            color = PsycheColors.statusWarningText
        } else if !routine.enabled {
            label = AppLocalized("Disabled")
            color = PsycheColors.textTertiary
        } else {
            label = AppLocalized("Active")
            color = PsycheColors.textAccent
        }
        return Text(verbatim: label)
            .font(PsycheTypography.labelSmall)
            .foregroundStyle(color)
    }

    private func scheduleText(_ schedule: BotRoutineSchedule) -> String {
        switch schedule {
        case .once(let at):
            return AppLocalized("Once at \(at.formatted(date: .abbreviated, time: .shortened))")
        case .interval(let everyMinutes, _, let weekdays, _, _):
            let base = AppLocalized("Every \(everyMinutes) minutes")
            if weekdays.isEmpty { return base }
            return "\(base) · \(weekdayList(weekdays))"
        case .daily(let time, let weekdays):
            let base = AppLocalized("Daily at \(time.text)")
            if weekdays.isEmpty { return base }
            return "\(base) · \(weekdayList(weekdays))"
        case .weekly(let time, let weekdays):
            let base = AppLocalized("Weekly at \(time.text)")
            if weekdays.isEmpty { return base }
            return "\(base) · \(weekdayList(weekdays))"
        case .cron(let expr, _):
            return AppLocalized("Cron: \(expr)")
        }
    }

    private func weekdayList(_ weekdays: [Int]) -> String {
        weekdays.sorted().map { weekdayName($0) }.joined(separator: ", ")
    }

    private func weekdayName(_ day: Int) -> String {
        switch day {
        case 0: return AppLocalized("Sun")
        case 1: return AppLocalized("Mon")
        case 2: return AppLocalized("Tue")
        case 3: return AppLocalized("Wed")
        case 4: return AppLocalized("Thu")
        case 5: return AppLocalized("Fri")
        default: return AppLocalized("Sat")
        }
    }

    // MARK: - Actions

    private func reload(showSpinner: Bool = true) async {
        if showSpinner { isLoading = true }
        let loaded = await engine.listRoutines(botId: botId)
        routines = loaded
        isLoading = false
    }

    private func setEnabled(_ routine: BotRoutine, enabled: Bool) async {
        busyIds.insert(routine.id)
        defer { busyIds.remove(routine.id) }
        var updated = routine
        updated.enabled = enabled
        do {
            _ = try await engine.updateRoutine(updated)
            errorMessage = nil
            await reload(showSpinner: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runNow(_ routine: BotRoutine) async {
        busyIds.insert(routine.id)
        defer { busyIds.remove(routine.id) }
        do {
            _ = try await engine.runNow(routineId: routine.id)
            errorMessage = nil
            await reload(showSpinner: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func togglePause(_ routine: BotRoutine) async {
        busyIds.insert(routine.id)
        defer { busyIds.remove(routine.id) }
        do {
            if routine.isPaused {
                _ = try await engine.resume(routineId: routine.id)
            } else {
                _ = try await engine.pause(routineId: routine.id)
            }
            errorMessage = nil
            await reload(showSpinner: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteRoutine(_ routine: BotRoutine) async {
        busyIds.insert(routine.id)
        defer { busyIds.remove(routine.id) }
        do {
            _ = try await engine.removeRoutine(id: routine.id)
            errorMessage = nil
            await reload(showSpinner: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Create sheet

private struct BotRoutineCreateSheet: View {
    let botId: String
    let botName: String
    let onCreated: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var prompt = ""
    @State private var scheduleKind: ScheduleKind = .daily
    @State private var timeOfDay: Date = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var weekdays: Set<Int> = [1]
    @State private var intervalMinutes = 60
    @State private var onceDate: Date = Date().addingTimeInterval(3600)
    @State private var isSaving = false
    @State private var errorMessage: String?

    private enum ScheduleKind: String, CaseIterable, Identifiable, Hashable {
        case daily
        case weekly
        case interval
        case once

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .daily: return "Daily"
            case .weekly: return "Weekly"
            case .interval: return "Interval"
            case .once: return "Once"
            }
        }
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (scheduleKind != .weekly || !weekdays.isEmpty)
            && !isSaving
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsOutlinedListRows()
                }

                Section {
                    TextField("Name", text: $name)
                    TextField("Prompt", text: $prompt, axis: .vertical)
                        .lineLimit(3...6)
                } header: {
                    Text("Routine").settingsSectionHeading()
                } footer: {
                    Text("The prompt is what \(botName) receives each time this routine runs.").settingsSectionFooter()
                }
                .settingsOutlinedListRows()

                Section {
                    Picker("Schedule", selection: $scheduleKind) {
                        ForEach(ScheduleKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    switch scheduleKind {
                    case .daily:
                        DatePicker("Time", selection: $timeOfDay, displayedComponents: .hourAndMinute)
                    case .weekly:
                        DatePicker("Time", selection: $timeOfDay, displayedComponents: .hourAndMinute)
                        weekdayPicker
                    case .interval:
                        Stepper(
                            value: $intervalMinutes,
                            in: BotRoutineLimits.minIntervalMinutes...BotRoutineLimits.maxIntervalMinutes,
                            step: 5
                        ) {
                            Text(AppLocalized("Every \(intervalMinutes) minutes"))
                        }
                    case .once:
                        DatePicker("Run at", selection: $onceDate, in: Date()...)
                    }
                } header: {
                    Text("Schedule").settingsSectionHeading()
                } footer: {
                    scheduleFooter
                }
                .settingsOutlinedListRows()
            }
            .psycheSettingsFlatListCanvas()
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .navigationTitle(Text("New Routine"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await create() }
                    }
                    .disabled(!canCreate)
                }
            }
        }
    }

    private var weekdayPicker: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            Text("Days")
                .font(PsycheTypography.labelSmall)
                .foregroundStyle(PsycheColors.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.xs) {
                    ForEach(0..<7, id: \.self) { day in
                        Button {
                            if weekdays.contains(day) {
                                weekdays.remove(day)
                            } else {
                                weekdays.insert(day)
                            }
                        } label: {
                            Text(weekdayName(day))
                                .font(PsycheTypography.labelSmall.weight(weekdays.contains(day) ? .semibold : .regular))
                                .foregroundStyle(weekdays.contains(day) ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                                .padding(.horizontal, PsycheSpacing.sm)
                                .padding(.vertical, PsycheSpacing.xs)
                                .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(weekdays.contains(day) ? .isSelected : [])
                    }
                }
                .padding(.vertical, PsycheSpacing.xxs)
            }
        }
    }

    private func weekdayName(_ day: Int) -> LocalizedStringKey {
        switch day {
        case 0: return "Sun"
        case 1: return "Mon"
        case 2: return "Tue"
        case 3: return "Wed"
        case 4: return "Thu"
        case 5: return "Fri"
        default: return "Sat"
        }
    }

    @ViewBuilder
    private var scheduleFooter: some View {
        switch scheduleKind {
        case .daily:
            Text("Runs every day at this time.")
        case .weekly:
            Text("Runs on the selected days at this time. Pick at least one day.")
        case .interval:
            Text("Runs repeatedly at this interval, starting when you create it.")
        case .once:
            Text("Runs once at the selected time.")
        }
    }

    private func timeOfDayValue() -> BotRoutineTimeOfDay {
        let components = Calendar.current.dateComponents([.hour, .minute], from: timeOfDay)
        return BotRoutineTimeOfDay(hour: components.hour ?? 9, minute: components.minute ?? 0)
    }

    private func makeSchedule() -> BotRoutineSchedule {
        switch scheduleKind {
        case .daily:
            return .daily(time: timeOfDayValue(), weekdays: [])
        case .weekly:
            return .weekly(time: timeOfDayValue(), weekdays: weekdays.sorted())
        case .interval:
            return .interval(
                everyMinutes: intervalMinutes,
                anchorAt: Date(),
                weekdays: [],
                window: nil,
                endsAt: nil
            )
        case .once:
            return .once(at: onceDate)
        }
    }

    private func create() async {
        guard canCreate else { return }
        isSaving = true
        defer { isSaving = false }
        let routine = BotRoutine(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            target: BotRoutineTarget(kind: .bot, botId: botId),
            botId: botId,
            schedule: makeSchedule()
        )
        do {
            _ = try await BotAppServices.shared.routineEngine.createRoutine(routine)
            onCreated()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
