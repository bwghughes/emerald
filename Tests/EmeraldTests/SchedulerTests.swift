import Foundation
import Testing
@testable import EmeraldCore
@testable import EmeraldMCP
@testable import EmeraldScheduler
@testable import GmailEngine

@Suite("EmeraldScheduler & Multi-Account Gmail Tests")
struct SchedulerTests {
    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        let cal = utcCalendar()
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
    }

    @Test("ScheduleCalculator computes daily, weekday (skipping weekend), weekly, interval, and one-time next runs")
    func standardSchedules() throws {
        let cal = utcCalendar()
        // Friday 2026-12-25 10:00 UTC
        let friday10am = makeUTCDate(year: 2026, month: 12, day: 25, hour: 10, minute: 0)

        // Daily at 08:00 -> Saturday 2026-12-26 08:00
        let dailyNext = try #require(ScheduleCalculator.nextRunDate(
            for: TaskSchedule(kind: .daily, hour: 8, minute: 0),
            after: friday10am,
            calendar: cal
        ))
        #expect(dailyNext == makeUTCDate(year: 2026, month: 12, day: 26, hour: 8, minute: 0))

        // Weekdays at 08:30 -> skips Sat 26 & Sun 27 -> Monday 2026-12-28 08:30
        let weekdayNext = try #require(ScheduleCalculator.nextRunDate(
            for: TaskSchedule(kind: .weekdays, hour: 8, minute: 30),
            after: friday10am,
            calendar: cal
        ))
        #expect(weekdayNext == makeUTCDate(year: 2026, month: 12, day: 28, hour: 8, minute: 30))

        // Weekly on Wednesday at 09:15 -> Wednesday 2026-12-30 09:15
        let weeklyNext = try #require(ScheduleCalculator.nextRunDate(
            for: TaskSchedule(kind: .weekly, hour: 9, minute: 15, weekdays: [.wednesday]),
            after: friday10am,
            calendar: cal
        ))
        #expect(weeklyNext == makeUTCDate(year: 2026, month: 12, day: 30, hour: 9, minute: 15))

        // Interval 30 min -> 10:30
        let intervalNext = try #require(ScheduleCalculator.nextRunDate(
            for: TaskSchedule(kind: .interval, intervalMinutes: 30),
            after: friday10am,
            calendar: cal
        ))
        #expect(intervalNext == makeUTCDate(year: 2026, month: 12, day: 25, hour: 10, minute: 30))

        // One-time in future vs already ran
        let futureTarget = makeUTCDate(year: 2026, month: 12, day: 26, hour: 12, minute: 0)
        let onceSchedule = TaskSchedule(kind: .once, runAtDate: futureTarget)
        #expect(ScheduleCalculator.nextRunDate(for: onceSchedule, after: friday10am, calendar: cal) == futureTarget)
        #expect(ScheduleCalculator.nextRunDate(for: onceSchedule, after: friday10am, lastRunAt: futureTarget, calendar: cal) == nil)
    }

    @Test("CronExpression parses standard 5-field cron with steps, ranges, and weekday filters")
    func cronParsingAndNextDate() throws {
        let cal = utcCalendar()
        // Friday 2026-12-25 17:45 UTC
        let ref = makeUTCDate(year: 2026, month: 12, day: 25, hour: 17, minute: 45)

        // Every 15 min during 09:00-17:59 Mon-Fri -> next is Mon Dec 28 at 09:00
        let workCron = try CronExpression("*/15 9-17 * * 1-5")
        let nextWork = try #require(workCron.nextDate(after: ref, calendar: cal))
        #expect(nextWork == makeUTCDate(year: 2026, month: 12, day: 28, hour: 9, minute: 0))

        // Sunday alias 7 works cleanly
        let sundayCron = try CronExpression("0 10 * * 7")
        let nextSun = try #require(sundayCron.nextDate(after: ref, calendar: cal))
        #expect(nextSun == makeUTCDate(year: 2026, month: 12, day: 27, hour: 10, minute: 0))

        // Invalid expressions rejected
        #expect(ScheduleCalculator.validateCron("0 8 * *") != nil)
        #expect(ScheduleCalculator.validateCron("99 8 * * *") != nil)
        #expect(ScheduleCalculator.validateCron("0 8 * * 1-5") == nil)
    }

    @Test("FileScheduledTaskStore persists scheduled tasks and run history cleanly")
    func storeRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-sched-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = FileScheduledTaskStore(directory: tmpDir)
        let task = ScheduledTaskPreset.morningPotWatch.makeTask()
        try store.saveTasks([task])
        let loaded = store.loadTasks()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == task.id)
        #expect(loaded.first?.schedule.kind == .daily)

        let run = ScheduledTaskRun(
            taskID: task.id,
            taskName: task.name,
            botID: task.botID,
            finishedAt: Date(),
            status: .succeeded,
            modelUsed: "minillm",
            toolCallCount: 2,
            summary: "Monthly Bills is £120 ahead through payday."
        )
        try store.saveRunHistory([run])
        let loadedRuns = store.loadRunHistory()
        #expect(loadedRuns.count == 1)
        #expect(loadedRuns.first?.summary == run.summary)
    }

    @Test("Unattended scheduled task tool policy blocks writes by default and honors draft-only mode")
    @MainActor
    func unattendedToolSafetyPolicy() {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emerald-policy-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let state = AppState(store: PersistenceStore(baseDirectory: tmpDir))
        let searchTool = MCPTool(serverName: BotConfig.gmailMCPServerName, name: "search_gmail_messages", description: "", inputSchema: .object([:]))
        let draftTool = MCPTool(serverName: BotConfig.gmailMCPServerName, name: "create_gmail_draft", description: "", inputSchema: .object([:]))
        let sendTool = MCPTool(serverName: BotConfig.gmailMCPServerName, name: "send_gmail_message", description: "", inputSchema: .object([:]))
        let potTool = MCPTool(serverName: BotConfig.starlingMCPServerName, name: "get_pot_forecast", description: "", inputSchema: .object([:]))

        // Read-only default
        #expect(state.isToolAllowedUnattended(searchTool, policy: .readOnlyAutoApprove) == true)
        #expect(state.isToolAllowedUnattended(potTool, policy: .readOnlyAutoApprove) == true)
        #expect(state.isToolAllowedUnattended(draftTool, policy: .readOnlyAutoApprove) == false)
        #expect(state.isToolAllowedUnattended(sendTool, policy: .readOnlyAutoApprove) == false)

        // Read-only + Drafts
        #expect(state.isToolAllowedUnattended(draftTool, policy: .allowDraftsAndReadOnly) == true)
        #expect(state.isToolAllowedUnattended(sendTool, policy: .allowDraftsAndReadOnly) == false)

        // All bot tools
        #expect(state.isToolAllowedUnattended(sendTool, policy: .allowAllBotTools) == true)
    }

    @Test("Multi-account Gmail supports 3+ Personal & Workspace accounts simultaneously across different bots")
    func multiAccountRegistryThreeAccounts() async throws {
        let personal1 = GmailAccountConfig(label: "Personal", emailAddress: "ben@gmail.com", accountType: .personal)
        let work1 = GmailAccountConfig(label: "Acme Work", emailAddress: "ben@acme.com", accountType: .workspace, hostedDomain: "acme.com")
        let work2 = GmailAccountConfig(label: "Consulting", emailAddress: "ben@advisory.io", accountType: .workspace, hostedDomain: "advisory.io")
        let creds = GmailOAuthCredentials(clientID: "cid", refreshToken: "rt")

        let registry = GmailAccountRegistry(payloads: [
            GmailRuntimeAccountPayload(config: personal1, credentials: creds),
            GmailRuntimeAccountPayload(config: work1, credentials: creds),
            GmailRuntimeAccountPayload(config: work2, credentials: creds)
        ])

        // Mail bot: all 3 accounts
        let all = try await registry.resolveClientsForSearch(selector: "all")
        #expect(all.count == 3)

        // Workspace filter: returns both Workspace accounts, excludes Personal
        let workspaceOnly = try await registry.resolveClientsForSearch(selector: "workspace")
        #expect(workspaceOnly.count == 2)
        #expect(workspaceOnly.allSatisfy { $0.config.accountType == .workspace })

        // Consulting-only bot: strictly isolated to work2
        let consultingScoped = try await registry.resolveClientsForSearch(
            selector: "all",
            allowedAccountIDs: [work2.id]
        )
        #expect(consultingScoped.count == 1)
        #expect(consultingScoped.first?.config.emailAddress == "ben@advisory.io")
    }
}
