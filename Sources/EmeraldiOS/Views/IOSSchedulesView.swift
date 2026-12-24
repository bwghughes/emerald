import SwiftUI
import UIKit
import EmeraldCore
import EmeraldUI

struct IOSSchedulesView: View {
    @Environment(AppState.self) private var appState
    let onOpenConversation: (UUID) -> Void

    @State private var newlyCreatedTask: ScheduledTask?

    var body: some View {
        NavigationStack {
            Group {
                if appState.scheduledTasks.isEmpty && appState.scheduledTaskRuns.isEmpty {
                    emptySchedulesView
                } else {
                    List {
                        Section {
                            if appState.scheduledTasks.isEmpty {
                                Text("No scheduled tasks yet. Tap + to add a custom schedule or preset template.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(appState.scheduledTasks) { task in
                                    NavigationLink {
                                        IOSScheduledTaskEditorView(
                                            task: task,
                                            onOpenConversation: onOpenConversation
                                        )
                                    } label: {
                                        taskRow(for: task)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            appState.deleteScheduledTask(id: task.id)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text("Scheduled Tasks")
                                Spacer()
                                Text("\(appState.enabledScheduledTaskCount) active")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !appState.scheduledTaskRuns.isEmpty {
                            Section {
                                ForEach(appState.scheduledTaskRuns.prefix(15)) { run in
                                    Button {
                                        if let convID = run.conversationID {
                                            appState.openConversationFromRun(run)
                                            onOpenConversation(convID)
                                        }
                                    } label: {
                                        IOSScheduledRunRow(run: run)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(run.conversationID == nil)
                                }
                            } header: {
                                HStack {
                                    Text("Recent Run History")
                                    Spacer()
                                    Button("Clear") {
                                        appState.clearScheduledTaskRunHistory()
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Schedules")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            let created = appState.upsertScheduledTask(
                                ScheduledTask(
                                    name: "Scheduled Prompt",
                                    botID: appState.activeBot.id,
                                    prompt: "",
                                    schedule: TaskSchedule(kind: .daily, hour: 9, minute: 0),
                                    isEnabled: true
                                )
                            )
                            newlyCreatedTask = created
                        } label: {
                            Label("New Custom Task", systemImage: "plus.circle")
                        }

                        Divider()

                        Section("1-Click Preset Templates") {
                            ForEach(ScheduledTaskPreset.allCases) { preset in
                                Button {
                                    let created = appState.addPresetScheduledTask(preset)
                                    newlyCreatedTask = created
                                } label: {
                                    Label(preset.title, systemImage: preset.iconName)
                                }
                            }
                        }
                    } label: {
                        Label("Add Schedule", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(item: $newlyCreatedTask) { task in
                IOSScheduledTaskEditorView(
                    task: task,
                    onOpenConversation: onOpenConversation
                )
            }
        }
    }

    // MARK: - Task Row

    private func taskRow(for task: ScheduledTask) -> some View {
        let bot = appState.settings.bots.first(where: { $0.id == task.botID })
        let isRunning = appState.runningScheduledTaskIDs.contains(task.id)

        return HStack(spacing: 12) {
            Image(systemName: bot?.iconName ?? "clock.fill")
                .font(.title3)
                .foregroundStyle(task.isEnabled ? Color.emeraldAccent : .secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(task.name)
                    .font(.headline)
                    .foregroundStyle(task.isEnabled ? .primary : .secondary)
                    .lineLimit(1)

                Text("\(bot?.name ?? "Bot") · \(task.schedule.humanSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let next = task.nextRunAt, task.isEnabled {
                    Text("Next: \(next.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if !task.isEnabled {
                    Text("Paused")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            if isRunning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    appState.runScheduledTaskNow(id: task.id)
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(
                            task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.secondary.opacity(0.35)
                                : Color.emeraldAccent
                        )
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderless)
                .disabled(task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Run \(task.name) now")
            }

            Toggle("", isOn: Binding(
                get: { task.isEnabled },
                set: { _ in
                    appState.toggleScheduledTaskEnabled(id: task.id)
                }
            ))
            .labelsHidden()
        }
        .padding(.vertical, 3)
    }

    // MARK: - Empty Welcome with 1-Click Presets

    private var emptySchedulesView: some View {
        ScrollView {
            VStack(spacing: 18) {
                ContentUnavailableView {
                    Label("No Scheduled Tasks", systemImage: "clock.badge.checkmark")
                } description: {
                    Text("Automate bots on a daily, weekday, weekly, interval, one-time, or cron cadence with safe read-only defaults.")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("1-Click Preset Templates")
                        .font(.headline)
                        .padding(.horizontal, 4)

                    ForEach(ScheduledTaskPreset.allCases) { preset in
                        Button {
                            let created = appState.addPresetScheduledTask(preset)
                            newlyCreatedTask = created
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: preset.iconName)
                                    .font(.title3)
                                    .foregroundStyle(Color.emeraldAccent)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(preset.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.emeraldAccent)
                            }
                            .padding(14)
                            .background(Color.emeraldCardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

// MARK: - Scheduled Task Run History Row

private struct IOSScheduledRunRow: View {
    let run: ScheduledTaskRun

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(run.taskName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 8) {
                    if run.wasManualTrigger {
                        Text("Manual")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color(uiColor: .secondarySystemFill))
                            .clipShape(Capsule())
                    }
                    if let duration = run.durationSeconds {
                        Text(String(format: "%.1fs", duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if run.toolCallCount > 0 {
                        Text("\(run.toolCallCount) tool\(run.toolCallCount == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if !run.summary.isEmpty {
                    Text(run.summary)
                        .font(.caption)
                        .foregroundStyle(run.status == .failed ? .red : .secondary)
                        .lineLimit(2)
                }
            }

            if run.conversationID != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var statusIcon: String {
        switch run.status {
        case .running: return "arrow.triangle.2.circlepath.circle.fill"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch run.status {
        case .running: return .orange
        case .succeeded: return Color.emeraldAccent
        case .failed: return .red
        }
    }
}

// MARK: - Native Form Scheduled Task Editor

struct IOSScheduledTaskEditorView: View {
    @Environment(AppState.self) private var appState
    let task: ScheduledTask
    let onOpenConversation: (UUID) -> Void

    @State private var name: String
    @State private var botID: UUID
    @State private var prompt: String
    @State private var isEnabled: Bool
    @State private var kind: TaskScheduleKind
    @State private var timeDate: Date
    @State private var selectedWeekdays: Set<Weekday>
    @State private var intervalMinutes: Int
    @State private var oneTimeDate: Date
    @State private var cronExpression: String
    @State private var toolPolicy: ScheduledTaskToolPolicy
    @State private var deliveryMode: ScheduledTaskDeliveryMode
    @State private var notifyOnCompletion: Bool
    @State private var runMissedOnLaunch: Bool
    @State private var saveHaptic: Int = 0
    @State private var showSavedFeedback: Bool = false

    init(task: ScheduledTask, onOpenConversation: @escaping (UUID) -> Void) {
        self.task = task
        self.onOpenConversation = onOpenConversation
        _name = State(initialValue: task.name)
        _botID = State(initialValue: task.botID)
        _prompt = State(initialValue: task.prompt)
        _isEnabled = State(initialValue: task.isEnabled)
        _kind = State(initialValue: task.schedule.kind)

        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = task.schedule.hour
        comps.minute = task.schedule.minute
        _timeDate = State(initialValue: Calendar.current.date(from: comps) ?? Date())

        _selectedWeekdays = State(initialValue: Set(task.schedule.weekdays))
        _intervalMinutes = State(initialValue: task.schedule.intervalMinutes)
        _oneTimeDate = State(initialValue: task.schedule.runAtDate)
        _cronExpression = State(initialValue: task.schedule.cronExpression)
        _toolPolicy = State(initialValue: task.toolPolicy)
        _deliveryMode = State(initialValue: task.deliveryMode)
        _notifyOnCompletion = State(initialValue: task.notifyOnCompletion)
        _runMissedOnLaunch = State(initialValue: task.runMissedOnLaunch)
    }

    var body: some View {
        let isRunning = appState.runningScheduledTaskIDs.contains(task.id)
        let currentTask = appState.scheduledTasks.first(where: { $0.id == task.id }) ?? task
        let taskRuns = appState.scheduledTaskRuns.filter { $0.taskID == task.id }
        let draftSchedule = buildSchedule()
        let cronError = kind == .cron ? ScheduleCalculator.validateCron(cronExpression) : nil
        let previewNext = isEnabled ? ScheduleCalculator.nextRunDate(
            for: draftSchedule,
            after: Date(),
            lastRunAt: currentTask.lastRunAt
        ) : nil

        Form {
            Section {
                Toggle("Enabled", isOn: $isEnabled)

                if let previewNext {
                    LabeledContent("Next Run") {
                        Text(previewNext.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                } else if isEnabled {
                    Label(cronError ?? "No upcoming run", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                Button {
                    saveChanges()
                    appState.runScheduledTaskNow(id: task.id)
                } label: {
                    HStack {
                        Spacer()
                        if isRunning {
                            ProgressView()
                                .controlSize(.small)
                            Text("Running...")
                        } else {
                            Label("Run Now", systemImage: "play.fill")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(isRunning || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("Task & Bot") {
                TextField("Task Name", text: $name)

                Picker("Assigned Bot", selection: $botID) {
                    ForEach(appState.settings.bots) { bot in
                        Text(bot.name).tag(bot.id)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Prompt to Run Automatically")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $prompt)
                        .font(.callout)
                        .frame(minHeight: 100)
                }
            }

            Section {
                Picker("Frequency", selection: $kind) {
                    ForEach(TaskScheduleKind.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                switch kind {
                case .daily, .weekdays:
                    DatePicker("Run Time", selection: $timeDate, displayedComponents: .hourAndMinute)

                case .weekly:
                    DatePicker("Run Time", selection: $timeDate, displayedComponents: .hourAndMinute)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Days of Week")
                            .font(.subheadline)
                        HStack(spacing: 6) {
                            ForEach(Weekday.allCases) { day in
                                let active = selectedWeekdays.contains(day)
                                Button {
                                    if active && selectedWeekdays.count > 1 {
                                        selectedWeekdays.remove(day)
                                    } else {
                                        selectedWeekdays.insert(day)
                                    }
                                } label: {
                                    Text(day.shortName)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(active ? Color.emeraldAccent : Color(uiColor: .secondarySystemFill))
                                        .foregroundStyle(active ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                case .interval:
                    Stepper("Every \(intervalMinutes) min", value: $intervalMinutes, in: 5...1440, step: 5)
                    HStack(spacing: 8) {
                        ForEach([15, 30, 60, 120, 240], id: \.self) { mins in
                            Button(mins >= 60 ? "\(mins / 60)h" : "\(mins)m") {
                                intervalMinutes = mins
                            }
                            .buttonStyle(.bordered)
                            .tint(intervalMinutes == mins ? Color.emeraldAccent : .secondary)
                            .controlSize(.small)
                        }
                    }

                case .once:
                    DatePicker(
                        "Run Once At",
                        selection: $oneTimeDate,
                        in: Date()...,
                        displayedComponents: [.date, .hourAndMinute]
                    )

                case .cron:
                    TextField("min hour dom month dow", text: $cronExpression)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let cronError {
                        Label(cronError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Label("Valid 5-field cron expression", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }
            } header: {
                Text("Schedule Cadence")
            } footer: {
                if kind == .cron {
                    Text("Example: `0 8 * * 1-5` runs at 08:00 Mon–Fri; `*/30 9-17 * * 1-5` runs every 30 min during work hours.")
                }
            }

            Section {
                Picker("Unattended Tool Policy", selection: $toolPolicy) {
                    ForEach(ScheduledTaskToolPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                Picker("Deliver Results To", selection: $deliveryMode) {
                    ForEach(ScheduledTaskDeliveryMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Toggle("Notify on Completion", isOn: $notifyOnCompletion)
                Toggle("Catch Up Missed Run on Open", isOn: $runMissedOnLaunch)
            } header: {
                Text("Unattended Safety & Delivery")
            } footer: {
                Text(toolPolicy.descriptionText)
            }

            if showSavedFeedback {
                Section {
                    Label("Schedule saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.emeraldAccent)
                }
            }

            Section("Run History (\(taskRuns.count))") {
                if taskRuns.isEmpty {
                    Text("No runs yet. Tap Run Now above to test this task.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(taskRuns.prefix(12)) { run in
                        Button {
                            if let convID = run.conversationID {
                                appState.openConversationFromRun(run)
                                onOpenConversation(convID)
                            }
                        } label: {
                            IOSScheduledRunRow(run: run)
                        }
                        .buttonStyle(.plain)
                        .disabled(run.conversationID == nil)
                    }
                }
            }
        }
        .navigationTitle(name.isEmpty ? "Schedule" : name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saveChanges()
                }
                .fontWeight(.semibold)
                .disabled(cronError != nil)
                .sensoryFeedback(.success, trigger: saveHaptic)
            }
        }
    }

    private func buildSchedule() -> TaskSchedule {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: timeDate)
        return TaskSchedule(
            kind: kind,
            hour: comps.hour ?? 8,
            minute: comps.minute ?? 0,
            weekdays: Array(selectedWeekdays).sorted(by: { $0.rawValue < $1.rawValue }),
            intervalMinutes: intervalMinutes,
            runAtDate: oneTimeDate,
            cronExpression: cronExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func saveChanges() {
        var updated = appState.scheduledTasks.first(where: { $0.id == task.id }) ?? task
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmedName.isEmpty ? "Scheduled Task" : trimmedName
        updated.botID = botID
        updated.prompt = prompt
        updated.isEnabled = isEnabled
        updated.schedule = buildSchedule()
        updated.toolPolicy = toolPolicy
        updated.deliveryMode = deliveryMode
        updated.notifyOnCompletion = notifyOnCompletion
        updated.runMissedOnLaunch = runMissedOnLaunch
        appState.upsertScheduledTask(updated)
        saveHaptic += 1
        showSavedFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            showSavedFeedback = false
        }
    }
}
