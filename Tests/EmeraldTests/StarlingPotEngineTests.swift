import Foundation
import Testing
@testable import EmeraldCore
@testable import StarlingPotEngine

@Suite("Starling PotEngine & MCP Server Tests")
struct StarlingPotEngineTests {

    @Test("PRD §10 14 Dec 2026 fixture matches to the exact penny (including RETRYING fix)")
    func prd14Dec2026FixtureExactPenny() {
        let holidays = BankHolidayProvider.bundledEnglandWalesHolidays
        let today = LondonDate(year: 2026, month: 12, day: 14)

        // Verify Christmas payday roll: 26 Dec 2026 is Sat, 25 Dec is Christmas Day -> Thu 24 Dec 2026
        let payday = UKCalendarRules.nextPayday(from: today, paydayDay: 26, holidays: holidays)
        #expect(payday == LondonDate(year: 2026, month: 12, day: 24))

        let potUid = "space-monthly-bills"
        let mainUid = "cat-main"

        let feed: [StarlingFeedItem] = [
            // RETRYING Plusnet £31.99 originally from 11 Dec -> must be firm & due TODAY (14 Dec)
            StarlingFeedItem(
                feedItemUid: "fi-plusnet-retrying",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 3199,
                status: .retrying,
                source: "DIRECT_DEBIT",
                counterPartyName: "Plusnet",
                transactionTime: LondonDate(year: 2026, month: 12, day: 11).startOfDayUTC
            ),
            // UPCOMING Halifax £40.97 on Mon 14 Dec
            StarlingFeedItem(
                feedItemUid: "fi-halifax",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 4097,
                status: .upcoming,
                source: "DIRECT_DEBIT",
                counterPartyName: "Halifax",
                transactionTime: LondonDate(year: 2026, month: 12, day: 14).startOfDayUTC
            ),
            // UPCOMING Budget Insurance £27.31 on Thu 17 Dec
            StarlingFeedItem(
                feedItemUid: "fi-budget",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 2731,
                status: .upcoming,
                source: "DIRECT_DEBIT",
                counterPartyName: "Budget Insurance",
                transactionTime: LondonDate(year: 2026, month: 12, day: 17).startOfDayUTC
            ),
            // Arrears: Secure Trust Bank £79.11 bounced 25 Nov
            StarlingFeedItem(
                feedItemUid: "fi-secure-trust",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 7911,
                status: .declined,
                source: "DIRECT_DEBIT",
                counterPartyName: "Secure Trust Bank",
                transactionTime: LondonDate(year: 2026, month: 11, day: 25).startOfDayUTC
            ),
            // Arrears: Practice Plan £23.49 bounced 8 Dec
            StarlingFeedItem(
                feedItemUid: "fi-practice-plan",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 2349,
                status: .declined,
                source: "DIRECT_DEBIT",
                counterPartyName: "Practice Plan",
                transactionTime: LondonDate(year: 2026, month: 12, day: 8).startOfDayUTC
            ),
            // ACCOUNT_CHECK must be ignored
            StarlingFeedItem(
                feedItemUid: "fi-check",
                categoryUid: potUid,
                direction: .outbound,
                amountMinor: 100,
                status: .accountCheck,
                source: "MASTER_CARD",
                counterPartyName: "Verification",
                transactionTime: LondonDate(year: 2026, month: 12, day: 14).startOfDayUTC
            )
        ]

        let rules: [BillRule] = [
            // Plusnet rule should be suppressed by the RETRYING item above (no double counting!)
            BillRule(
                id: "rule-plusnet",
                payee: "Plusnet",
                matchRegex: "Plusnet",
                type: .dd,
                fallbackAmountMinor: 3199,
                days: [14]
            ),
            // Admiral £36.64 on payday (24 Dec) -> excluded from base, included in downside
            BillRule(
                id: "rule-admiral",
                payee: "Admiral",
                matchRegex: "Admiral",
                type: .dd,
                fallbackAmountMinor: 3664,
                days: [24]
            ),
            // Butternut Box £67.19 possible early attempt on 24th -> worst case only
            BillRule(
                id: "rule-butternut",
                payee: "Butternut Box",
                matchRegex: "Butternut",
                type: .card,
                fallbackAmountMinor: 6719,
                days: [28],
                shift: .none,
                earliestDay: 24
            )
        ]

        let forecast = PotEngine.buildForecast(
            today: today,
            paydayDay: 26,
            watchedSpaceName: "Monthly Bills",
            watchedSpaceUid: potUid,
            mainCategoryUid: mainUid,
            potBalanceMinor: 450, // £4.50
            potFeed: feed,
            mandates: [],
            potStandingOrders: [],
            rules: rules,
            holidays: holidays
        )

        #expect(forecast.payday == LondonDate(year: 2026, month: 12, day: 24))
        // Firm before payday: Plusnet £31.99 + Halifax £40.97 + Budget Insurance £27.31 = £100.27 (10027p)
        #expect(forecast.firmBeforePaydayMinor == 10027)
        // Base = £4.50 - £100.27 = -£95.77 (-9577p)
        #expect(forecast.baseMinor == -9577)
        #expect(forecast.totalGap.baseMinor == 9577)

        // First bounce is TODAY (14 Dec) needing £68.46 (6846p = 3199 + 4097 - 450)
        #expect(forecast.firstBounce?.date == today)
        #expect(forecast.firstBounce?.isToday == true)
        #expect(forecast.firstBounce?.amountNeededMinor == 6846)

        // Payday firm (£36.64), Possible (£67.19), Arrears (£79.11 + £23.49 = £102.60)
        #expect(forecast.firmOnPaydayMinor == 3664)
        #expect(forecast.possibleMinor == 6719)
        #expect(forecast.arrearsMinor == 10260)
        // Worst case gap: 9577 + 3664 + 6719 + 10260 = 30220 (£302.20)
        #expect(forecast.totalGap.worstMinor == 30220)
        #expect(forecast.adviceLine.contains("£68.46"))
        #expect(forecast.adviceLine.contains("£302.20"))
    }

    @Test("Watch-list detects repeat bouncers, non-LIVE mandates, moved mandates, and duplicates")
    func watchListDetection() {
        let today = LondonDate(year: 2026, month: 12, day: 14)
        let potUid = "space-pot"
        let mainUid = "cat-main"

        let feed: [StarlingFeedItem] = [
            StarlingFeedItem(feedItemUid: "d1", categoryUid: potUid, direction: .outbound, amountMinor: 1499, status: .declined, source: "DIRECT_DEBIT", counterPartyName: "Experian", transactionTime: LondonDate(year: 2026, month: 9, day: 10).startOfDayUTC),
            StarlingFeedItem(feedItemUid: "d2", categoryUid: potUid, direction: .outbound, amountMinor: 1499, status: .declined, source: "DIRECT_DEBIT", counterPartyName: "Experian", transactionTime: LondonDate(year: 2026, month: 10, day: 10).startOfDayUTC),
            StarlingFeedItem(feedItemUid: "d3", categoryUid: potUid, direction: .outbound, amountMinor: 1499, status: .declined, source: "DIRECT_DEBIT", counterPartyName: "Experian", transactionTime: LondonDate(year: 2026, month: 11, day: 10).startOfDayUTC)
        ]

        let mandates: [StarlingMandate] = [
            StarlingMandate(uid: "m1", reference: "REF1", originatorName: "OldGym", status: "CANCELLED", categoryUid: potUid, cancelled: LondonDate(year: 2026, month: 12, day: 1).startOfDayUTC),
            StarlingMandate(uid: "m2", reference: "REF2", originatorName: "MovedUtility", status: "LIVE", categoryUid: mainUid),
            StarlingMandate(uid: "m3", reference: "DUP-A", originatorName: "BroadbandCo", status: "LIVE", categoryUid: potUid),
            StarlingMandate(uid: "m4", reference: "DUP-B", originatorName: "BroadbandCo", status: "LIVE", categoryUid: potUid)
        ]

        let rules: [BillRule] = [
            BillRule(payee: "OldGym", matchRegex: "OldGym", type: .dd, fallbackAmountMinor: 3500, days: [15]),
            BillRule(payee: "MovedUtility", matchRegex: "MovedUtility", type: .dd, fallbackAmountMinor: 8000, days: [20])
        ]

        let report = PotEngine.buildWatchList(
            today: today,
            watchedSpaceUid: potUid,
            mainCategoryUid: mainUid,
            potFeed: feed,
            mandates: mandates,
            rules: rules
        )

        #expect(report.repeatBouncers.count == 1)
        #expect(report.repeatBouncers.first?.payee == "Experian")
        #expect(report.mandateIssues.count == 2)
        #expect(report.recentMandateChanges.count == 1)
        #expect(report.possibleDuplicates.count == 1)
        #expect(report.possibleDuplicates.first?.payee == "BroadbandCo")
    }

    @Test("MoneyFormat formats GBP minor units cleanly without floats")
    func moneyFormatting() {
        #expect(MoneyFormat.gbp(0) == "£0.00")
        #expect(MoneyFormat.gbp(9577) == "£95.77")
        #expect(MoneyFormat.gbp(-6846) == "-£68.46")
        #expect(MoneyFormat.gbp(500000, signed: true) == "+£5,000.00")
    }

    @Test("Live StarlingMCPServer (Swift MCP SDK 1.0 + Generable) responds over stdio to Emerald MCPClient")
    func starlingMCPServerLiveHandshakeAndTools() async throws {
        let fm = FileManager.default
        let candidates = [
            "/Users/ben/code/emerald/.build/debug/StarlingMCPServer",
            "/Users/ben/code/emerald/.build/release/StarlingMCPServer",
            "/Users/ben/code/emerald/dist/Emerald.app/Contents/MacOS/StarlingMCPServer"
        ]
        guard let binary = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            // Skip only if binary hasn't been compiled yet
            return
        }

        let tmpRules = fm.temporaryDirectory.appendingPathComponent("starling-test-rules-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tmpRules) }

        let config = MCPServerConfig(
            name: "starling-banking",
            enabled: true,
            transport: .stdio,
            command: binary,
            args: [],
            env: [
                "STARLING_RULES_PATH": tmpRules.path,
                "STARLING_WATCHED_SPACE": "Monthly Bills"
            ]
        )

        let client = MCPClient(config: config) { _ in }
        let summary = try await client.connectAndDiscover()

        #expect(summary.serverName == "starling-pot-watch")
        #expect(summary.tools.count == 10)
        #expect(summary.tools.contains(where: { $0.name == "get_pot_forecast" }))
        #expect(summary.tools.contains(where: { $0.name == "get_daily_digest" }))
        #expect(summary.tools.contains(where: { $0.name == "get_declined_and_retrying" }))
        #expect(summary.resources.count == 3)
        #expect(summary.prompts.count == 3)

        // Invoke Generable tool `manage_bill_rules` (upsert + list) end-to-end!
        let upsertRes = try await client.callTool(
            name: "manage_bill_rules",
            arguments: .object([
                "action": .string("upsert"),
                "payee": .string("Plusnet"),
                "amountPence": .integer(3199),
                "dayOfMonth": .integer(14),
                "paymentType": .string("DD")
            ])
        )
        #expect(!upsertRes.isError)
        #expect(upsertRes.text.contains("Plusnet"))
        #expect(upsertRes.text.contains("£31.99"))

        let listRes = try await client.callTool(
            name: "manage_bill_rules",
            arguments: .object(["action": .string("list")])
        )
        #expect(!listRes.isError)
        #expect(listRes.text.contains("Plusnet"))

        let promptMsgs = try await client.getPrompt(name: "am_i_short_before_payday", arguments: [:])
        #expect(promptMsgs.first?.text.contains("get_pot_forecast") == true)

        await client.disconnect()
    }
}
