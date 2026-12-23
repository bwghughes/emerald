import Foundation

// MARK: - Schedule Specification

public enum Weekday: Int, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case sunday = 1
    case monday = 2
    case tuesday = 3
    case wednesday = 4
    case thursday = 5
    case friday = 6
    case saturday = 7

    public var id: Int { rawValue }

    public var shortName: String {
        switch self {
        case .sunday: return "Sun"
        case .monday: return "Mon"
        case .tuesday: return "Tue"
        case .wednesday: return "Wed"
        case .thursday: return "Thu"
        case .friday: return "Fri"
        case .saturday: return "Sat"
        }
    }

    public var fullName: String {
        switch self {
        case .sunday: return "Sunday"
        case .monday: return "Monday"
        case .tuesday: return "Tuesday"
        case .wednesday: return "Wednesday"
        case .thursday: return "Thursday"
        case .friday: return "Friday"
        case .saturday: return "Saturday"
        }
    }

    /// Standard cron weekday number (0 = Sunday ... 6 = Saturday)
    public var cronValue: Int { rawValue - 1 }
}

public enum TaskScheduleKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case daily
    case weekdays
    case weekly
    case interval
    case once
    case cron

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekdays: return "Weekdays (Mon–Fri)"
        case .weekly: return "Weekly"
        case .interval: return "Every N Minutes"
        case .once: return "One-Time"
        case .cron: return "Cron Expression"
        }
    }
}

public struct TaskSchedule: Codable, Hashable, Sendable {
    public var kind: TaskScheduleKind
    /// Hour in local time (0...23) for `.daily`, `.weekdays`, `.weekly`.
    public var hour: Int
    /// Minute in local time (0...59) for `.daily`, `.weekdays`, `.weekly`.
    public var minute: Int
    /// Selected weekdays for `.weekly` (1=Sun ... 7=Sat).
    public var weekdays: [Weekday]
    /// Interval in minutes (>= 5) for `.interval`.
    public var intervalMinutes: Int
    /// Target fire date for `.once`.
    public var runAtDate: Date
    /// Standard 5-field cron expression (`min hour dom month dow`) for `.cron`.
    public var cronExpression: String

    public init(
        kind: TaskScheduleKind = .daily,
        hour: Int = 8,
        minute: Int = 0,
        weekdays: [Weekday] = [.monday],
        intervalMinutes: Int = 60,
        runAtDate: Date = Date().addingTimeInterval(3600),
        cronExpression: String = "0 8 * * 1-5"
    ) {
        self.kind = kind
        self.hour = min(max(0, hour), 23)
        self.minute = min(max(0, minute), 59)
        self.weekdays = weekdays.isEmpty ? [.monday] : weekdays
        self.intervalMinutes = max(5, intervalMinutes)
        self.runAtDate = runAtDate
        self.cronExpression = cronExpression
    }

    public var humanSummary: String {
        let timeStr = String(format: "%02d:%02d", hour, minute)
        switch kind {
        case .daily:
            return "Daily at \(timeStr)"
        case .weekdays:
            return "Weekdays at \(timeStr)"
        case .weekly:
            let days = weekdays.sorted(by: { $0.rawValue < $1.rawValue }).map(\.shortName).joined(separator: ", ")
            return "Every \(days.isEmpty ? "Mon" : days) at \(timeStr)"
        case .interval:
            if intervalMinutes % 60 == 0 {
                let hrs = intervalMinutes / 60
                return hrs == 1 ? "Every hour" : "Every \(hrs) hours"
            }
            return "Every \(intervalMinutes) min"
        case .once:
            let fmt = DateFormatter()
            fmt.dateStyle = .medium
            fmt.timeStyle = .short
            return "Once on \(fmt.string(from: runAtDate))"
        case .cron:
            return "Cron: \(cronExpression)"
        }
    }
}

// MARK: - Unattended Tool Safety & Delivery Policies

public enum ScheduledTaskToolPolicy: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case readOnlyAutoApprove
    case allowDraftsAndReadOnly
    case allowAllBotTools

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnlyAutoApprove:
            return "Read-Only Tools Only (Recommended)"
        case .allowDraftsAndReadOnly:
            return "Read-Only + Gmail Drafts (Never Sends)"
        case .allowAllBotTools:
            return "All Bot Tools (Unattended)"
        }
    }

    public var descriptionText: String {
        switch self {
        case .readOnlyAutoApprove:
            return "Automatically runs read-only Starling & Gmail tools; blocks creating drafts, sending emails, or modifying labels while unattended."
        case .allowDraftsAndReadOnly:
            return "Runs read-only tools and allows saving unsent Gmail drafts, but still blocks sending emails or modifying labels."
        case .allowAllBotTools:
            return "Allows every MCP tool enabled on the assigned bot to run automatically without manual approval."
        }
    }
}

public enum ScheduledTaskDeliveryMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case dedicatedConversation
    case newConversationEachRun

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dedicatedConversation:
            return "Append to Dedicated Task Chat"
        case .newConversationEachRun:
            return "Create New Chat Per Run"
        }
    }
}

// MARK: - ScheduledTask & Run Records

public struct ScheduledTask: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var botID: UUID
    public var prompt: String
    public var schedule: TaskSchedule
    public var isEnabled: Bool
    public var toolPolicy: ScheduledTaskToolPolicy
    public var deliveryMode: ScheduledTaskDeliveryMode
    public var notifyOnCompletion: Bool
    public var runMissedOnLaunch: Bool
    /// Optional dedicated conversation ID reused when `deliveryMode == .dedicatedConversation`.
    public var dedicatedConversationID: UUID?
    public var createdAt: Date
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    public var lastRunStatus: ScheduledRunStatus?
    public var lastRunSummary: String?

    public init(
        id: UUID = UUID(),
        name: String,
        botID: UUID,
        prompt: String,
        schedule: TaskSchedule = TaskSchedule(),
        isEnabled: Bool = true,
        toolPolicy: ScheduledTaskToolPolicy = .readOnlyAutoApprove,
        deliveryMode: ScheduledTaskDeliveryMode = .dedicatedConversation,
        notifyOnCompletion: Bool = true,
        runMissedOnLaunch: Bool = false,
        dedicatedConversationID: UUID? = nil,
        createdAt: Date = Date(),
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil,
        lastRunStatus: ScheduledRunStatus? = nil,
        lastRunSummary: String? = nil
    ) {
        self.id = id
        self.name = name
        self.botID = botID
        self.prompt = prompt
        self.schedule = schedule
        self.isEnabled = isEnabled
        self.toolPolicy = toolPolicy
        self.deliveryMode = deliveryMode
        self.notifyOnCompletion = notifyOnCompletion
        self.runMissedOnLaunch = runMissedOnLaunch
        self.dedicatedConversationID = dedicatedConversationID
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.lastRunStatus = lastRunStatus
        self.lastRunSummary = lastRunSummary
    }
}

public enum ScheduledRunStatus: String, Codable, Hashable, Sendable {
    case running
    case succeeded
    case failed
}

public struct ScheduledTaskRun: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var taskID: UUID
    public var taskName: String
    public var botID: UUID
    public var startedAt: Date
    public var finishedAt: Date?
    public var status: ScheduledRunStatus
    public var modelUsed: String?
    public var toolCallCount: Int
    public var summary: String
    public var errorMessage: String?
    public var conversationID: UUID?
    public var wasManualTrigger: Bool

    public init(
        id: UUID = UUID(),
        taskID: UUID,
        taskName: String,
        botID: UUID,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        status: ScheduledRunStatus = .running,
        modelUsed: String? = nil,
        toolCallCount: Int = 0,
        summary: String = "",
        errorMessage: String? = nil,
        conversationID: UUID? = nil,
        wasManualTrigger: Bool = false
    ) {
        self.id = id
        self.taskID = taskID
        self.taskName = taskName
        self.botID = botID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.modelUsed = modelUsed
        self.toolCallCount = toolCallCount
        self.summary = summary
        self.errorMessage = errorMessage
        self.conversationID = conversationID
        self.wasManualTrigger = wasManualTrigger
    }

    public var durationSeconds: Double? {
        guard let end = finishedAt else { return nil }
        return max(0, end.timeIntervalSince(startedAt))
    }
}
