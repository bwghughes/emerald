import SwiftUI
import AppKit
import EmeraldCore

struct SchedulesSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTaskID: UUID?

    var body: some View {
        HSplitView {
            // Left: Scheduled tasks list
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Scheduled Tasks")
                            .font(.headline)
                        Spacer()
                        Menu {
                            Button {
                                addCustomTask()
                            } label: {
                                Label("New Custom Task", systemImage: "plus.circle")
                            }
                            Divider()
                            Section("Quick Templates") {
                                ForEach(ScheduledTaskPreset.allCases) { preset in
                                    Button {
                                        let created = appState.addPresetScheduledTask(preset)
                                        selectedTaskID = created.id
                                    } label: {
                                        Label(preset.title, systemImage: preset.iconName)
                                    }
                                }
                            }
                        } label: {
                            Label("Add", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                    }

                    let activeCount = appState.enabledScheduledTaskCount
                    let runningCount = appState.runningScheduledTaskIDs.count
                    Text(runningCount > 0
                         ? "\(runningCount) running · \(activeCount) active"
                         : "\(activeCount) of \(appState.scheduledTasks.count) active · runs while Emerald is open")
                        .font(.caption2)
                        .foregroundStyle(runningCount > 0 ? Color.emeraldAccent : .secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                Divider()

                List(selection: $selectedTaskID) {
                    ForEach(appState.scheduledTasks) { task in
                        let bot = appState.settings.bots.first(where: { $0.id == task.botID })
                        let isRunning = appState.runningScheduledTaskIDs.contains(task.id)
                        HStack(spacing: 8) {
                            Image(systemName: bot?.iconName ?? "clock.fill")
                                .font(.callout)
                                .foregroundStyle(task.isEnabled ? Color.emeraldAccent : .secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.name)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(task.isEnabled ? .primary : .secondary)
                                    .lineLimit(1)
                                Text("\(bot?.name ?? "Bot") · \(task.schedule.humanSummary)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if isRunning {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Circle()
                                    .fill(taskDotColor(task))
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(task.id)
                    }
                }
                .listStyle(.inset)

                Divider()

                HStack(spacing: 8) {
                    Button {
                        addCustomTask()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New Custom Scheduled Task")

                    Button {
                        if let id = selectedTaskID {
                            appState.deleteScheduledTask(id: id)
                            selectedTaskID = appState.scheduledTasks.first?.id
                        }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(selectedTaskID == nil)
                    .help("Delete Selected Task")

                    Spacer()

                    if !appState.scheduledTaskRuns.isEmpty {
                        Button("Clear History") {
                            appState.clearScheduledTaskRunHistory()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(minWidth: 225, idealWidth: 250, maxWidth: 285)

            // Right: Editor or preset launcher
            if let task = selectedTask {
                ScheduledTaskEditorView(task: task)
                    .id(task.id)
            } else {
                emptyWelcomeView
            }
        }
        .onAppear {
            if selectedTaskID == nil {
                selectedTaskID = appState.scheduledTasks.first?.id
            }
        }
    }

    private var selectedTask: ScheduledTask? {
        guard let id = selectedTaskID else { return nil }
        return appState.scheduledTasks.first(where: { $0.id == id })
    }

    private func taskDotColor(_ task: ScheduledTask) -> Color {
        guard task.isEnabled else { return .secondary.opacity(0.35) }
        if task.lastRunStatus == .failed { return .red }
        return Color.emeraldAccent
    }

    private func addCustomTask() {
        let task = ScheduledTask(
            name: "Scheduled Prompt",
            botID: appState.activeBot.id,
            prompt: "",
            schedule: TaskSchedule(kind: .daily, hour: 9, minute: 0),
            isEnabled: true
        )
        let saved = appState.upsertScheduledTask(task)
        selectedTaskID = saved.id
    }

    private var emptyWelcomeView: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "clock.badge.checkmark")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.emeraldAccent)
                Text("Automate Bots & MCP Workflows")
                    .font(.headline)
                Text("Schedule any Bot (Banking, Mail, General, or Custom Bots) to run prompts automatically on a daily, weekday, weekly, interval, one-time, or cron schedule with safe read-only MCP defaults.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(ScheduledTaskPreset.allCases) { preset in
                        Button {
                            let created = appState.addPresetScheduledTask(preset)
                            selectedTaskID = created.id
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: preset.iconName)
                                    .font(.title3)
                                    .foregroundStyle(Color.emeraldAccent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.title)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    Text(preset.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 500)

                Button {
                    addCustomTask()
                } label: {
                    Label("Create Custom Scheduled Task", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.emeraldAccent)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Modal Sheet Wrapper (Opened from Sidebar or ⌘T)

struct SchedulesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Scheduled Tasks", systemImage: "clock.badge.checkmark")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            SchedulesSettingsView()
        }
        .frame(width: 840, height: 610)
    }
}

// MARK: - Task Detail Editor & Run History

private struct ScheduledTaskEditorView: View {
    @Environment(AppState.self) private var appState
    let task: ScheduledTask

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
    @State private var savedNotice: String?

    init(task: ScheduledTask) {
        self.task = task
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
        let previewNext = isEnabled ? ScheduleCalculator.nextRunDate(for: draftSchedule, after: Date(), lastRunAt: currentTask.lastRunAt) : nil

        Form {
            // Status & Quick Run Bar
            Section {
                HStack(spacing: 12) {
                    Toggle("Enabled", isOn: $isEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: isEnabled) { _, _ in saveChanges() }

                    Spacer()

                    if let previewNext {
                        Label("Next: \(Self.formatDateTime(previewNext))", systemImage: "calendar.badge.clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if isEnabled {
                        Text(cronError ?? "No upcoming run")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text("Paused")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        saveChanges()
                        appState.runScheduledTaskNow(id: task.id)
                    } label: {
                        if isRunning {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Run Now", systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(isRunning || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            // Task Identity & Prompt
            Section("Task & Bot") {
                TextField("Task Name", text: $name)

                Picker("Assigned Bot", selection: $botID) {
                    ForEach(appState.settings.bots) { bot in
                        Text("\(bot.name) — \(bot.subtitle)").tag(bot.id)
                    }
                }

                if let assignedBot = appState.settings.bots.first(where: { $0.id == botID }) {
                    let gmailAccounts = appState.authorizedGmailAccounts(for: assignedBot)
                    if assignedBot.gmailAccess.enabled && !gmailAccounts.isEmpty {
                        let names = gmailAccounts.map(\.label).joined(separator: ", ")
                        Label("Bot Gmail access: \(names)", systemImage: "envelope.fill")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Prompt to Run Automatically")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $prompt)
                        .font(.callout)
                        .frame(height: 92)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                }
            }

            // Cadence
            Section("Schedule Cadence") {
                Picker("Frequency", selection: $kind) {
                    ForEach(TaskScheduleKind.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                switch kind {
                case .daily, .weekdays:
                    DatePicker("Run Time (Local)", selection: $timeDate, displayedComponents: .hourAndMinute)

                case .weekly:
                    DatePicker("Run Time (Local)", selection: $timeDate, displayedComponents: .hourAndMinute)
                    HStack(spacing: 6) {
                        Text("Days")
                            .font(.callout)
                        Spacer()
                        ForEach(Weekday.allCases) { day in
                            let active = selectedWeekdays.contains(day)
                            Button(day.shortName) {
                                if active && selectedWeekdays.count > 1 {
                                    selectedWeekdays.remove(day)
                                } else {
                                    selectedWeekdays.insert(day)
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(active ? Color.emeraldAccent : .secondary)
                            .controlSize(.small)
                        }
                    }

                case .interval:
                    Stepper("Repeat every \(intervalMinutes) minutes", value: $intervalMinutes, in: 5...1440, step: 5)
                    HStack(spacing: 6) {
                        Text("Quick presets:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach([15, 30, 60, 120, 240], id: \.self) { mins in
                            Button(mins >= 60 ? "\(mins / 60)h" : "\(mins)m") {
                                intervalMinutes = mins
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                case .once:
                    DatePicker("Run Once At", selection: $oneTimeDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])

                case .cron:
                    TextField("5-field cron (min hour dom month dow)", text: $cronExpression)
                        .font(.body.monospaced())
                    if let cronError {
                        Label(cronError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("Format: `minute hour day-of-month month day-of-week` (e.g. `0 8 * * 1-5` = 08:00 Mon–Fri, `*/30 9-17 * * 1-5` = every 30 min during work hours).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Safety & Output Delivery
            Section("Safety, Delivery & Notifications") {
                Picker("Unattended MCP Tool Policy", selection: $toolPolicy) {
                    ForEach(ScheduledTaskToolPolicy.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                Text(toolPolicy.descriptionText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Picker("Deliver Results To", selection: $deliveryMode) {
                    ForEach(ScheduledTaskDeliveryMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle("Send macOS Notification when task finishes", isOn: $notifyOnCompletion)
                Toggle("Catch up missed run if Mac was asleep or Emerald was closed", isOn: $runMissedOnLaunch)

                HStack {
                    if let savedNotice {
                        Label(savedNotice, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.emeraldAccent)
                    }
                    Spacer()
                    Button("Save Schedule") {
                        saveChanges()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.emeraldAccent)
                    .disabled(cronError != nil)
                }
            }

            // Recent Run History
            Section("Recent Runs (\(taskRuns.count))") {
                if taskRuns.isEmpty {
                    Text("No runs yet. Click **Run Now** above to test this scheduled task immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(taskRuns.prefix(12)) { run in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Image(systemName: runStatusIcon(run.status))
                                    .foregroundStyle(runStatusColor(run.status))
                                Text(Self.formatDateTime(run.startedAt))
                                    .font(.callout.weight(.medium))
                                if run.wasManualTrigger {
                                    Text("Manual")
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.08))
                                        .clipShape(Capsule())
                                }
                                if let dur = run.durationSeconds {
                                    Text(String(format: "%.1fs", dur))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if run.toolCallCount > 0 {
                                    Text("\(run.toolCallCount) tool\(run.toolCallCount == 1 ? "" : "s")")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if run.conversationID != nil {
                                    Button("Open Chat") {
                                        appState.openConversationFromRun(run)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                            if !run.summary.isEmpty {
                                Text(run.summary)
                                    .font(.caption)
                                    .foregroundStyle(run.status == .failed ? .red : .secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .formStyle(.grouped)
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
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Scheduled Task" : name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.botID = botID
        updated.prompt = prompt
        updated.isEnabled = isEnabled
        updated.schedule = buildSchedule()
        updated.toolPolicy = toolPolicy
        updated.deliveryMode = deliveryMode
        updated.notifyOnCompletion = notifyOnCompletion
        updated.runMissedOnLaunch = runMissedOnLaunch
        appState.upsertScheduledTask(updated)
        savedNotice = "Saved"
    }

    private func runStatusIcon(_ status: ScheduledRunStatus) -> String {
        switch status {
        case .running: return "arrow.triangle.2.circlepath.circle.fill"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func runStatusColor(_ status: ScheduledRunStatus) -> Color {
        switch status {
        case .running: return .orange
        case .succeeded: return Color.emeraldAccent
        case .failed: return .red
        }
    }

    private static func formatDateTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateStyle = .short
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }
}
