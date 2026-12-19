import Foundation
import FoundationModels
import MCP
import StarlingPotEngine

@main
struct StarlingMCPServerMain {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let baseURL = env["STARLING_API_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = (baseURL?.isEmpty == false) ? baseURL! : "https://api.starlingbank.com/api/v2"
        let watchedSpace = env["STARLING_WATCHED_SPACE"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedWatched = (watchedSpace?.isEmpty == false) ? watchedSpace! : "Monthly Bills"
        let paydayDay = env["STARLING_PAYDAY_DAY"].flatMap(Int.init) ?? 26
        let paydayOverride = env["STARLING_PAYDAY_OVERRIDE"].flatMap(LondonDate.init(isoString:))
        let rulesURL = env["STARLING_RULES_PATH"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }

        let client = StarlingClient(baseURL: resolvedBase) {
            ProcessInfo.processInfo.environment["STARLING_ACCESS_TOKEN"]
        }
        let holidays = BankHolidayProvider()
        let rulesStore = BillRulesStore(fileURL: rulesURL)

        let ctx = StarlingMCPContext(
            client: client,
            holidays: holidays,
            rulesStore: rulesStore,
            defaultWatchedSpace: resolvedWatched,
            defaultPaydayDay: min(max(1, paydayDay), 31),
            defaultPaydayOverride: paydayOverride
        )

        let server = Server(
            name: "starling-pot-watch",
            version: "1.0.0"
        )

        do {
            if #available(macOS 26.0, *) {
                let readOnlyStarling: MCP.Tool.Annotations = [.readOnly, .idempotent, .openWorld]
                let localConfigWrite: MCP.Tool.Annotations = [.readOnly(false), .nonDestructive, .idempotent, .closedWorld]

                try await server.addTool(
                    GetPotForecastTool(ctx: ctx),
                    title: "Forecast Bills Pot to Payday",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    GetDailyDigestTool(ctx: ctx),
                    title: "15-Second Daily Digest",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    GetPotsOverviewTool(ctx: ctx),
                    title: "Starling Pots & Balances Overview",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    GetDeclinedAndRetryingTool(ctx: ctx),
                    title: "Declined & Retrying Payments",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    GetBillsCalendarTool(ctx: ctx),
                    title: "Bills-Out Calendar",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    GetWatchListTool(ctx: ctx),
                    title: "Weekly Banking Watch-List",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    ListTransactionsTool(ctx: ctx),
                    title: "List Starling Transactions",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    ListMandatesAndStandingOrdersTool(ctx: ctx),
                    title: "Direct Debits & Standing Orders",
                    annotations: readOnlyStarling
                )
                try await server.addTool(
                    ManageBillRulesTool(ctx: ctx),
                    title: "Manage Recurring Bill Rules",
                    annotations: localConfigWrite
                )
                try await server.addTool(
                    CheckStarlingConnectionTool(ctx: ctx),
                    title: "Check Starling Connection",
                    annotations: readOnlyStarling
                )

                // MCP Resources
                await server.addResource(
                    Resource(
                        name: "daily-digest",
                        uri: "starling://digest/today",
                        title: "Today's Pot Watch Digest",
                        description: "Live 15-second Pot Watch digest with headline, priority actions, and pot balances.",
                        mimeType: "text/markdown"
                    )
                ) { _ in
                    let tool = GetDailyDigestTool(ctx: ctx)
                    let report = try await tool.call(arguments: try .init(GeneratedContent(properties: [:])))
                    return [.text(report.summaryMarkdown, uri: "starling://digest/today", mimeType: "text/markdown")]
                }

                await server.addResource(
                    Resource(
                        name: "pots-overview",
                        uri: "starling://pots/overview",
                        title: "Starling Pots & Spaces Overview",
                        description: "Current main account and all Starling Spaces balances.",
                        mimeType: "text/markdown"
                    )
                ) { _ in
                    let tool = GetPotsOverviewTool(ctx: ctx)
                    let report = try await tool.call(arguments: try .init(GeneratedContent(properties: [:])))
                    return [.text(report.summaryMarkdown, uri: "starling://pots/overview", mimeType: "text/markdown")]
                }

                await server.addResource(
                    Resource(
                        name: "bill-rules",
                        uri: "starling://rules/current",
                        title: "Current Recurring Bill Rules",
                        description: "JSON list of local recurring-bill rules used for forecasting.",
                        mimeType: "application/json"
                    )
                ) { _ in
                    let rules = await rulesStore.loadRules()
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let data = (try? enc.encode(rules)) ?? Data("[]".utf8)
                    let str = String(data: data, encoding: .utf8) ?? "[]"
                    return [.text(str, uri: "starling://rules/current", mimeType: "application/json")]
                }
            }

            // MCP Prompts (matching PRD §5 & §6 Siri/Quick-Check intents)
            await server.addPrompt(
                MCP.Prompt(
                    name: "am_i_short_before_payday",
                    title: "Am I short before payday?",
                    description: "Check whether Monthly Bills will last to payday, with exact first-bounce date, payee, and top-up amount."
                )
            ) { _, _ in
                GetPrompt.Result(
                    messages: [
                        .user(.text("Am I short before payday? Call get_pot_forecast and give me the plain-English top-up advice line first, followed by the exact base vs worst-case breakdown and any RETRYING items due today."))
                    ],
                    description: "Shortfall check to next payday"
                )
            }

            await server.addPrompt(
                MCP.Prompt(
                    name: "whats_going_out_this_week",
                    title: "What's going out this week?",
                    description: "Show day-by-day pot outgoings over the next 7 days and running balance."
                )
            ) { _, _ in
                GetPrompt.Result(
                    messages: [
                        .user(.text("What's going out from my Monthly Bills pot this week? Call get_bills_calendar and list each day's total, payees, and running balance."))
                    ],
                    description: "Next 7 days bills-out schedule"
                )
            }

            await server.addPrompt(
                MCP.Prompt(
                    name: "weekly_watch_list_review",
                    title: "Weekly Watch-List Review",
                    description: "Audit repeat bouncers, Direct Debit mandates, and declined/retrying payments."
                )
            ) { _, _ in
                GetPrompt.Result(
                    messages: [
                        .user(.text("Run my weekly Starling Banking check: call get_watch_list and get_declined_and_retrying, then summarize repeat bouncers, mandate changes, arrears, and anything needing attention."))
                    ],
                    description: "Weekly watch-list and arrears audit"
                )
            }

            try await server.start(transport: StdioTransport())
            try await server.waitUntilFinished()
        } catch {
            FileHandle.standardError.write(Data("StarlingMCPServer error: \(error)\n".utf8))
            exit(1)
        }
    }
}
