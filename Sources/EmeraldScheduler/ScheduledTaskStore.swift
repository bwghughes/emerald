import Foundation

// MARK: - Persistence Store Protocol & File Implementation

public protocol ScheduledTaskStore: Sendable {
    func loadTasks() -> [ScheduledTask]
    func saveTasks(_ tasks: [ScheduledTask]) throws
    func loadRunHistory() -> [ScheduledTaskRun]
    func saveRunHistory(_ runs: [ScheduledTaskRun]) throws
}

public final class FileScheduledTaskStore: ScheduledTaskStore, @unchecked Sendable {
    public let tasksFileURL: URL
    public let historyFileURL: URL
    private let maxHistoryEntries: Int

    public init(directory: URL, maxHistoryEntries: Int = 200) {
        self.tasksFileURL = directory.appendingPathComponent("scheduled_tasks.json")
        self.historyFileURL = directory.appendingPathComponent("scheduled_task_runs.json")
        self.maxHistoryEntries = max(20, maxHistoryEntries)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func loadTasks() -> [ScheduledTask] {
        guard let data = try? Data(contentsOf: tasksFileURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([ScheduledTask].self, from: data)) ?? []
    }

    public func saveTasks(_ tasks: [ScheduledTask]) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(tasks)
        try data.write(to: tasksFileURL, options: [.atomic])
    }

    public func loadRunHistory() -> [ScheduledTaskRun] {
        guard let data = try? Data(contentsOf: historyFileURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([ScheduledTaskRun].self, from: data)) ?? []
    }

    public func saveRunHistory(_ runs: [ScheduledTaskRun]) throws {
        let trimmed = Array(runs.prefix(maxHistoryEntries))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(trimmed)
        try data.write(to: historyFileURL, options: [.atomic])
    }
}
