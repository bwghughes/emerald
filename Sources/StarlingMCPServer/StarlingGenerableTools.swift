import Foundation
import FoundationModels
import MCP
import StarlingPotEngine

// MARK: - Shared Server Context

public struct StarlingMCPContext: Sendable {
    public let client: StarlingClient
    public let holidays: BankHolidayProvider
    public let rulesStore: BillRulesStore
    public let defaultWatchedSpace: String
    public let defaultPaydayDay: Int
    public let defaultPaydayOverride: LondonDate?

    public init(
        client: StarlingClient,
        holidays: BankHolidayProvider,
        rulesStore: BillRulesStore,
        defaultWatchedSpace: String,
        defaultPaydayDay: Int,
        defaultPaydayOverride: LondonDate?
    ) {
        self.client = client
        self.holidays = holidays
        self.rulesStore = rulesStore
        self.defaultWatchedSpace = defaultWatchedSpace
        self.defaultPaydayDay = defaultPaydayDay
        self.defaultPaydayOverride = defaultPaydayOverride
    }

    public func computeForecast(
        watchedSpaceName: String?,
        paydayDay: Int?,
        paydayOverrideISO: String?,
        forceRefresh: Bool
    ) async throws -> (snapshot: StarlingSnapshot, forecast: PotForecast, rules: [BillRule]) {
        let spaceName = (watchedSpaceName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? watchedSpaceName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : defaultWatchedSpace

        let snapshot = try await client.fetchFullSnapshot(
            watchedSpaceName: spaceName,
            lookbackDays: 120,
            forceRefresh: forceRefresh
        )
        let holidaySet = await holidays.holidays()
        let rules = await rulesStore.loadRules()
        let overrideDate = paydayOverrideISO.flatMap(LondonDate.init(isoString:)) ?? defaultPaydayOverride

        let forecast = PotEngine.buildForecast(
            today: LondonDate.today,
            paydayDay: paydayDay ?? defaultPaydayDay,
            paydayOverride: overrideDate,
            watchedSpaceName: snapshot.watchedSpace?.name ?? spaceName,
            watchedSpaceUid: snapshot.watchedSpace?.uid,
            mainCategoryUid: snapshot.account.defaultCategory,
            potBalanceMinor: snapshot.watchedSpace?.balanceMinor ?? 0,
            potFeed: snapshot.potFeed,
            mandates: snapshot.mandates,
            potStandingOrders: snapshot.potStandingOrders,
            rules: rules,
            holidays: holidaySet,
            asOf: snapshot.fetchedAt
        )
        return (snapshot, forecast, rules)
    }
}

// MARK: - Reusable Generable Output Wrapper

/// Structured `FoundationModels.Generable` report returned by Starling MCP tools.
/// Swift MCP SDK 1.0 automatically exports both `structuredContent` and text fallback from `Generable` outputs.
@available(macOS 26.0, *)
public struct BankingToolReport: FoundationModels.Generable, Sendable {
    public var headline: String
    public var adviceLine: String
    public var summaryMarkdown: String
    public var jsonPayload: String

    public init(headline: String, adviceLine: String, summaryMarkdown: String, jsonPayload: String) {
        self.headline = headline
        self.adviceLine = adviceLine
        self.summaryMarkdown = summaryMarkdown
        self.jsonPayload = jsonPayload
    }

    public static var generationSchema: GenerationSchema {
        GenerationSchema(
            type: Self.self,
            description: "Structured penny-accurate Starling Bank Pot Watch report with human-readable advice and JSON data.",
            properties: [
                GenerationSchema.Property(name: "headline", description: "One-line status headline", type: String.self),
                GenerationSchema.Property(name: "adviceLine", description: "Plain-English actionable advice line", type: String.self),
                GenerationSchema.Property(name: "summaryMarkdown", description: "Detailed Markdown breakdown with working", type: String.self),
                GenerationSchema.Property(name: "jsonPayload", description: "Exact JSON figures in integer minor units (pence)", type: String.self)
            ]
        )
    }

    public init(_ content: GeneratedContent) throws {
        self.headline = try content.value(String.self, forProperty: "headline")
        self.adviceLine = try content.value(String.self, forProperty: "adviceLine")
        self.summaryMarkdown = try content.value(String.self, forProperty: "summaryMarkdown")
        self.jsonPayload = try content.value(String.self, forProperty: "jsonPayload")
    }

    public var generatedContent: GeneratedContent {
        GeneratedContent(properties: [
            "headline": headline,
            "adviceLine": adviceLine,
            "summaryMarkdown": summaryMarkdown,
            "jsonPayload": jsonPayload
        ])
    }
}

// MARK: - Tool 1: get_pot_forecast (F1, F2, F14)

@available(macOS 26.0, *)
public struct GetPotForecastTool: FoundationModels.Tool, Sendable {
    public let name = "get_pot_forecast"
    public let description = "Forecast the watched Starling Bills Space day-by-day until next payday. Returns base and worst-case shortfalls, first bounce date/payee/amount, plain-English top-up advice, and full 'What is this based on?' itemized working including RETRYING items due now, UPCOMING items, standing orders, expected rules, possible early attempts, and arrears."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var watchedSpaceName: String?
        public var paydayDay: Int?
        public var paydayOverride: String?
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for forecasting the Starling Bills pot until next payday.",
                properties: [
                    GenerationSchema.Property(
                        name: "watchedSpaceName",
                        description: "Name of the Starling Space/pot to forecast (defaults to configured watched pot, e.g. 'Monthly Bills')",
                        type: String?.self
                    ),
                    GenerationSchema.Property(
                        name: "paydayDay",
                        description: "Usual payday day-of-month (1-31, defaults to 26)",
                        type: Int?.self,
                        guides: [.range(1...31)]
                    ),
                    GenerationSchema.Property(
                        name: "paydayOverride",
                        description: "Optional explicit next payday date in YYYY-MM-DD format",
                        type: String?.self
                    ),
                    GenerationSchema.Property(
                        name: "forceRefresh",
                        description: "Set true to bypass the 60-second Starling API snapshot cache",
                        type: Bool?.self
                    )
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.watchedSpaceName = try content.value(String?.self, forProperty: "watchedSpaceName")
            self.paydayDay = try content.value(Int?.self, forProperty: "paydayDay")
            self.paydayOverride = try content.value(String?.self, forProperty: "paydayOverride")
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "watchedSpaceName": watchedSpaceName,
                "paydayDay": paydayDay,
                "paydayOverride": paydayOverride,
                "forceRefresh": forceRefresh
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let (_, forecast, _) = try await ctx.computeForecast(
            watchedSpaceName: arguments.watchedSpaceName,
            paydayDay: arguments.paydayDay,
            paydayOverrideISO: arguments.paydayOverride,
            forceRefresh: arguments.forceRefresh ?? false
        )
        return Self.formatForecastReport(forecast)
    }

    public static func formatForecastReport(_ f: PotForecast) -> BankingToolReport {
        let headline: String
        if let bounce = f.firstBounce {
            headline = "\(MoneyFormat.gbp(f.totalGap.baseMinor)) short (base) · first bounce \(bounce.date.shortDisplayString()) (\(bounce.payee), needs \(MoneyFormat.gbp(bounce.amountNeededMinor)))"
        } else {
            headline = "\(MoneyFormat.gbp(f.baseMinor)) spare until payday (\(f.payday.shortDisplayString()))"
        }

        var md: [String] = []
        md.append("### \(f.watchedSpaceName) Forecast (\(f.today.shortDisplayString()) → Payday \(f.payday.shortDisplayString()))")
        md.append("**Advice:** \(f.adviceLine)")
        md.append("")
        md.append("| Metric | Amount |")
        md.append("| --- | ---: |")
        md.append("| Current Pot Balance | \(MoneyFormat.gbp(f.potBalanceMinor)) |")
        md.append("| Firm Outgoings Before Payday | -\(MoneyFormat.gbp(f.firmBeforePaydayMinor)) |")
        md.append("| **Base Forecast (Before Payday)** | **\(MoneyFormat.gbp(f.baseMinor, signed: true))** |")
        md.append("| Firm Outgoings On Payday | -\(MoneyFormat.gbp(f.firmOnPaydayMinor)) |")
        md.append("| Possible Early Items | -\(MoneyFormat.gbp(f.possibleMinor)) |")
        md.append("| Arrears (Uncollected Declined DDs) | -\(MoneyFormat.gbp(f.arrearsMinor)) |")
        md.append("| **Worst-Case Downside** | **\(MoneyFormat.gbp(f.downsideMinor, signed: true))** |")
        md.append("")

        if !f.days.isEmpty {
            md.append("#### Day-by-Day Running Balance (Firm)")
            md.append("| Date | Out | Running Balance | Payees |")
            md.append("| --- | ---: | ---: | --- |")
            for d in f.days {
                let tag = d.isPayday ? " (Payday)" : ""
                md.append("| \(d.date.shortDisplayString())\(tag) | \(MoneyFormat.gbp(d.outMinor)) | \(MoneyFormat.gbp(d.runningMinor, signed: true)) | \(d.payees.joined(separator: ", ")) |")
            }
            md.append("")
        }

        md.append("#### What's This Based On?")
        for basis in [ForecastBasis.retrying, .scheduled, .expected, .possible, .arrears] {
            let group = f.items.filter { $0.basis == basis }
            if group.isEmpty { continue }
            md.append("**\(basis.rawValue.uppercased()) (\(group.count))**")
            for item in group {
                let dateStr = item.date?.shortDisplayString() ?? "undated"
                let noteStr = item.note.map { " — \($0)" } ?? ""
                md.append("- \(dateStr): **\(item.payee)** \(MoneyFormat.gbp(item.amountMinor)) [\(item.type.rawValue)]\(noteStr)")
            }
        }

        return BankingToolReport(
            headline: headline,
            adviceLine: f.adviceLine,
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(f)
        )
    }
}

// MARK: - Tool 2: get_daily_digest (F13)

@available(macOS 26.0, *)
public struct GetDailyDigestTool: FoundationModels.Tool, Sendable {
    public let name = "get_daily_digest"
    public let description = "Generate the 15-second morning Pot Watch digest: headline status, up to 3 prioritized plain-English actions, next 7 days of pot outgoings, declined/retrying alerts, and all Space balances."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var watchedSpaceName: String?
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for generating the daily banking digest.",
                properties: [
                    GenerationSchema.Property(name: "watchedSpaceName", description: "Optional watched Space name", type: String?.self),
                    GenerationSchema.Property(name: "forceRefresh", description: "Bypass cache and fetch live Starling data", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.watchedSpaceName = try content.value(String?.self, forProperty: "watchedSpaceName")
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "watchedSpaceName": watchedSpaceName,
                "forceRefresh": forceRefresh
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let (snapshot, forecast, rules) = try await ctx.computeForecast(
            watchedSpaceName: arguments.watchedSpaceName,
            paydayDay: nil,
            paydayOverrideISO: nil,
            forceRefresh: arguments.forceRefresh ?? false
        )

        let declined = PotEngine.buildDeclinedAndRetryingReport(
            today: forecast.today,
            potFeed: snapshot.potFeed,
            mainFeed: snapshot.mainFeed,
            rules: rules
        )

        var actions: [String] = []
        if forecast.firstBounce != nil {
            actions.append(forecast.adviceLine)
        }
        if !declined.potRetrying.isEmpty {
            let summary = declined.potRetrying.map { "\($0.payee) \(MoneyFormat.gbp($0.amountMinor))" }.joined(separator: ", ")
            actions.append("Retrying now on pot: \(summary) — Starling will collect as soon as funds arrive.")
        }
        if !declined.potArrears.isEmpty {
            let summary = declined.potArrears.map { "\($0.payee) \(MoneyFormat.gbp($0.amountMinor))" }.joined(separator: ", ")
            actions.append("Uncollected pot arrears: \(summary) — check if payee needs direct payment.")
        }
        if actions.isEmpty {
            actions.append("No action needed today — \(forecast.watchedSpaceName) covers all firm bills to payday (\(forecast.payday.shortDisplayString())).")
        }
        let topActions = Array(actions.prefix(3))

        let sevenDaysEnd = forecast.today.addingDays(7)
        let next7Days = forecast.days.filter { $0.date >= forecast.today && $0.date <= sevenDaysEnd }

        let headline = forecast.firstBounce != nil
            ? "\(MoneyFormat.gbp(forecast.totalGap.baseMinor)) short before payday · Pot \(MoneyFormat.gbp(forecast.potBalanceMinor))"
            : "\(MoneyFormat.gbp(forecast.baseMinor)) spare to payday (\(forecast.payday.shortDisplayString())) · Pot \(MoneyFormat.gbp(forecast.potBalanceMinor))"

        var md: [String] = []
        md.append("### Daily Digest — \(forecast.today.shortDisplayString())")
        md.append("**\(headline)**")
        md.append("")
        md.append("#### Priority Actions")
        for (i, act) in topActions.enumerated() {
            md.append("\(i + 1). \(act)")
        }
        md.append("")
        md.append("#### Next 7 Days Outgoings")
        if next7Days.isEmpty {
            md.append("_No firm bills due in the next 7 days._")
        } else {
            for d in next7Days {
                md.append("- **\(d.date.shortDisplayString())**: \(MoneyFormat.gbp(d.outMinor)) (\(d.payees.joined(separator: ", "))) → balance \(MoneyFormat.gbp(d.runningMinor, signed: true))")
            }
        }
        md.append("")
        md.append("#### Pots Snapshot")
        md.append("- **Main (\(snapshot.account.name))**: \(MoneyFormat.gbp(snapshot.mainBalance.effectiveMinor)) effective (\(MoneyFormat.gbp(snapshot.mainBalance.clearedMinor)) cleared)")
        let sortedSpaces = snapshot.spaces.sorted { a, b in
            let aWatched = a.uid == snapshot.watchedSpace?.uid
            let bWatched = b.uid == snapshot.watchedSpace?.uid
            if aWatched != bWatched { return aWatched }
            return a.name < b.name
        }
        for sp in sortedSpaces {
            let star = sp.uid == snapshot.watchedSpace?.uid ? " ★" : ""
            md.append("- **\(sp.name)\(star)**: \(MoneyFormat.gbp(sp.balanceMinor))")
        }

        struct DigestJSON: Encodable {
            var headline: String
            var actions: [String]
            var forecast: PotForecast
            var declined: DeclinedAndRetryingReport
        }

        return BankingToolReport(
            headline: headline,
            adviceLine: forecast.adviceLine,
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(DigestJSON(headline: headline, actions: topActions, forecast: forecast, declined: declined))
        )
    }
}

// MARK: - Tool 3: get_pots_overview (F4)

@available(macOS 26.0, *)
public struct GetPotsOverviewTool: FoundationModels.Tool, Sendable {
    public let name = "get_pots_overview"
    public let description = "Return the Starling main account balance (cleared, effective, pending) and every Space / Savings Goal balance with the watched Bills pot pinned at the top."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for listing Starling account and Space balances.",
                properties: [
                    GenerationSchema.Property(name: "forceRefresh", description: "Set true to bypass the 60s cache", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: ["forceRefresh": forceRefresh])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let snapshot = try await ctx.client.fetchFullSnapshot(
            watchedSpaceName: ctx.defaultWatchedSpace,
            forceRefresh: arguments.forceRefresh ?? false
        )
        let sortedSpaces = snapshot.spaces.sorted { a, b in
            let aW = a.uid == snapshot.watchedSpace?.uid
            let bW = b.uid == snapshot.watchedSpace?.uid
            if aW != bW { return aW }
            return a.balanceMinor > b.balanceMinor
        }

        let totalSpaces = sortedSpaces.reduce(Int64(0)) { $0 + $1.balanceMinor }
        let totalAll = snapshot.mainBalance.effectiveMinor + totalSpaces

        var md: [String] = []
        md.append("### Starling Balances Overview")
        md.append("| Account / Space | Balance | Notes |")
        md.append("| --- | ---: | --- |")
        md.append("| **Main: \(snapshot.account.name)** | **\(MoneyFormat.gbp(snapshot.mainBalance.effectiveMinor))** | Cleared \(MoneyFormat.gbp(snapshot.mainBalance.clearedMinor)), Pending \(MoneyFormat.gbp(snapshot.mainBalance.pendingMinor)) |")
        for sp in sortedSpaces {
            let tag = sp.uid == snapshot.watchedSpace?.uid ? "Watched Bills Pot" : sp.kind.rawValue
            md.append("| \(sp.name) | \(MoneyFormat.gbp(sp.balanceMinor)) | \(tag) |")
        }
        md.append("| **Total Across Main + Spaces** | **\(MoneyFormat.gbp(totalAll))** | \(sortedSpaces.count) spaces |")

        struct OverviewJSON: Encodable {
            var account: StarlingAccount
            var mainBalance: StarlingBalance
            var spaces: [StarlingSpace]
            var totalSpacesMinor: Int64
            var totalCombinedMinor: Int64
        }

        let headline = "Main \(MoneyFormat.gbp(snapshot.mainBalance.effectiveMinor)) · \(snapshot.watchedSpace?.name ?? ctx.defaultWatchedSpace) \(MoneyFormat.gbp(snapshot.watchedSpace?.balanceMinor ?? 0)) · Total \(MoneyFormat.gbp(totalAll))"
        return BankingToolReport(
            headline: headline,
            adviceLine: "Read-only balance snapshot across main account and \(sortedSpaces.count) Spaces.",
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(OverviewJSON(
                account: snapshot.account,
                mainBalance: snapshot.mainBalance,
                spaces: sortedSpaces,
                totalSpacesMinor: totalSpaces,
                totalCombinedMinor: totalAll
            ))
        )
    }
}

// MARK: - Tool 4: get_declined_and_retrying (F3)

@available(macOS 26.0, *)
public struct GetDeclinedAndRetryingTool: FoundationModels.Tool, Sendable {
    public let name = "get_declined_and_retrying"
    public let description = "Detect all RETRYING pot payments (treated as due now), uncollected DECLINED pot direct debits in arrears (last 60 days), and recent main-account DD/SO or card declines."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var watchedSpaceName: String?
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for checking declined and retrying payments.",
                properties: [
                    GenerationSchema.Property(name: "watchedSpaceName", description: "Optional watched Space name", type: String?.self),
                    GenerationSchema.Property(name: "forceRefresh", description: "Bypass cache", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.watchedSpaceName = try content.value(String?.self, forProperty: "watchedSpaceName")
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "watchedSpaceName": watchedSpaceName,
                "forceRefresh": forceRefresh
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let space = arguments.watchedSpaceName ?? ctx.defaultWatchedSpace
        let snapshot = try await ctx.client.fetchFullSnapshot(
            watchedSpaceName: space,
            lookbackDays: 90,
            forceRefresh: arguments.forceRefresh ?? false
        )
        let rules = await ctx.rulesStore.loadRules()
        let report = PotEngine.buildDeclinedAndRetryingReport(
            today: LondonDate.today,
            potFeed: snapshot.potFeed,
            mainFeed: snapshot.mainFeed,
            rules: rules
        )

        var md: [String] = []
        md.append("### Declined & Retrying Payments (\(report.today.shortDisplayString()))")

        func appendSection(_ title: String, _ items: [DeclinedItemSummary]) {
            md.append("#### \(title) (\(items.count))")
            if items.isEmpty {
                md.append("_None._")
            } else {
                for it in items {
                    md.append("- **\(it.payee)** \(MoneyFormat.gbp(it.amountMinor)) (\(it.date.shortDisplayString()), \(it.status.rawValue)) — \(it.note)")
                }
            }
        }

        appendSection("Pot RETRYING (Due Now)", report.potRetrying)
        appendSection("Pot Arrears (Uncollected Declined DDs, 60d)", report.potArrears)
        appendSection("Main Account DD/SO Retrying or Declined (14d)", report.mainRetryingOrDeclinedDDSO)
        appendSection("Main Account Card Declines (14d)", report.mainCardDeclines)

        let retryingSum = report.potRetrying.reduce(Int64(0)) { $0 + $1.amountMinor }
        let arrearsSum = report.potArrears.reduce(Int64(0)) { $0 + $1.amountMinor }
        let headline = "Pot retrying: \(report.potRetrying.count) (\(MoneyFormat.gbp(retryingSum))) · Arrears: \(report.potArrears.count) (\(MoneyFormat.gbp(arrearsSum))) · Main declines: \(report.mainRetryingOrDeclinedDDSO.count + report.mainCardDeclines.count)"

        let advice = !report.potRetrying.isEmpty
            ? "Top up \(MoneyFormat.gbp(retryingSum)) now to cover retrying pot payments before Starling retries."
            : (report.potArrears.isEmpty ? "No retrying or arrears items on the pot." : "Review \(report.potArrears.count) uncollected arrears item(s) totalling \(MoneyFormat.gbp(arrearsSum)).")

        return BankingToolReport(
            headline: headline,
            adviceLine: advice,
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(report)
        )
    }
}

// MARK: - Tool 5: get_bills_calendar (F5)

@available(macOS 26.0, *)
public struct GetBillsCalendarTool: FoundationModels.Tool, Sendable {
    public let name = "get_bills_calendar"
    public let description = "Return a day-by-day bills-out calendar showing total outgoing amount, payment count, payees, and running pot balance up to payday."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var watchedSpaceName: String?
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for the bills-out calendar.",
                properties: [
                    GenerationSchema.Property(name: "watchedSpaceName", description: "Optional watched Space name", type: String?.self),
                    GenerationSchema.Property(name: "forceRefresh", description: "Bypass cache", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.watchedSpaceName = try content.value(String?.self, forProperty: "watchedSpaceName")
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "watchedSpaceName": watchedSpaceName,
                "forceRefresh": forceRefresh
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let (_, forecast, _) = try await ctx.computeForecast(
            watchedSpaceName: arguments.watchedSpaceName,
            paydayDay: nil,
            paydayOverrideISO: nil,
            forceRefresh: arguments.forceRefresh ?? false
        )

        var md: [String] = []
        md.append("### Bills-Out Calendar (\(forecast.today.shortDisplayString()) → \(forecast.payday.shortDisplayString()))")
        if forecast.days.isEmpty {
            md.append("_No firm bills scheduled before payday._")
        } else {
            for d in forecast.days {
                let tag = d.isPayday ? " · PAYDAY" : ""
                md.append("- **\(d.date.shortDisplayString())\(tag)**: \(MoneyFormat.gbp(d.outMinor)) · \(d.payees.count) payment\(d.payees.count == 1 ? "" : "s") (\(d.payees.joined(separator: ", "))) → Running \(MoneyFormat.gbp(d.runningMinor, signed: true))")
            }
        }

        return BankingToolReport(
            headline: "\(forecast.days.count) bill day(s) until payday \(forecast.payday.shortDisplayString())",
            adviceLine: forecast.adviceLine,
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(forecast.days)
        )
    }
}

// MARK: - Tool 6: get_watch_list (F6)

@available(macOS 26.0, *)
public struct GetWatchListTool: FoundationModels.Tool, Sendable {
    public let name = "get_watch_list"
    public let description = "Return the weekly Watch-List: repeat bouncers (declined in 3+ months over 120 days), active rules whose Direct Debit mandate is no longer LIVE or moved to main, newly created/cancelled mandates (30 days), and possible duplicate mandates."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var watchedSpaceName: String?
        public var forceRefresh: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for generating the watch-list report.",
                properties: [
                    GenerationSchema.Property(name: "watchedSpaceName", description: "Optional watched Space name", type: String?.self),
                    GenerationSchema.Property(name: "forceRefresh", description: "Bypass cache", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.watchedSpaceName = try content.value(String?.self, forProperty: "watchedSpaceName")
            self.forceRefresh = try content.value(Bool?.self, forProperty: "forceRefresh")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "watchedSpaceName": watchedSpaceName,
                "forceRefresh": forceRefresh
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let space = arguments.watchedSpaceName ?? ctx.defaultWatchedSpace
        let snapshot = try await ctx.client.fetchFullSnapshot(
            watchedSpaceName: space,
            lookbackDays: 120,
            forceRefresh: arguments.forceRefresh ?? false
        )
        let rules = await ctx.rulesStore.loadRules()
        let report = PotEngine.buildWatchList(
            today: LondonDate.today,
            watchedSpaceUid: snapshot.watchedSpace?.uid,
            mainCategoryUid: snapshot.account.defaultCategory,
            potFeed: snapshot.potFeed,
            mandates: snapshot.mandates,
            rules: rules
        )

        var md: [String] = []
        md.append("### Banking Watch-List (\(report.asOf.shortDisplayString()))")
        func addSec(_ title: String, _ entries: [WatchListEntry]) {
            md.append("#### \(title) (\(entries.count))")
            if entries.isEmpty { md.append("_None._") }
            for e in entries {
                md.append("- **\(e.payee)**: \(e.detail)")
            }
        }
        addSec("Repeat Bouncers (3+ months in 120d)", report.repeatBouncers)
        addSec("Mandate Status / Space Issues", report.mandateIssues)
        addSec("New or Cancelled Mandates (30d)", report.recentMandateChanges)
        addSec("Possible Duplicate Mandates", report.possibleDuplicates)

        let total = report.repeatBouncers.count + report.mandateIssues.count + report.recentMandateChanges.count + report.possibleDuplicates.count
        return BankingToolReport(
            headline: "\(total) watch-list item\(total == 1 ? "" : "s") flagged",
            adviceLine: total == 0 ? "Watch-list is clean." : "Review flagged mandates and repeat bouncers above.",
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(report)
        )
    }
}

// MARK: - Tool 7: list_transactions

@available(macOS 26.0, *)
public struct ListTransactionsTool: FoundationModels.Tool, Sendable {
    public let name = "list_transactions"
    public let description = "List Starling Bank transactions from either the main account or a named Space (e.g. 'Monthly Bills'), filtered by lookback days, direction, status, or payee name."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var spaceName: String?
        public var days: Int?
        public var direction: String?
        public var status: String?
        public var payeeFilter: String?
        public var limit: Int?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Filters for querying Starling feed items.",
                properties: [
                    GenerationSchema.Property(name: "spaceName", description: "Space name (e.g. 'Monthly Bills') or 'main' for main account. Defaults to watched Bills Space.", type: String?.self),
                    GenerationSchema.Property(name: "days", description: "Lookback window in days (1-180, default 30)", type: Int?.self, guides: [.range(1...180)]),
                    GenerationSchema.Property(name: "direction", description: "Filter by direction: 'all', 'in', or 'out'", type: String?.self, guides: [.anyOf(["all", "in", "out"])]),
                    GenerationSchema.Property(name: "status", description: "Optional status filter (e.g. SETTLED, UPCOMING, RETRYING, DECLINED, PENDING)", type: String?.self),
                    GenerationSchema.Property(name: "payeeFilter", description: "Case-insensitive substring match on payee or reference", type: String?.self),
                    GenerationSchema.Property(name: "limit", description: "Maximum number of transactions to return (1-100, default 40)", type: Int?.self, guides: [.range(1...100)])
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.spaceName = try content.value(String?.self, forProperty: "spaceName")
            self.days = try content.value(Int?.self, forProperty: "days")
            self.direction = try content.value(String?.self, forProperty: "direction")
            self.status = try content.value(String?.self, forProperty: "status")
            self.payeeFilter = try content.value(String?.self, forProperty: "payeeFilter")
            self.limit = try content.value(Int?.self, forProperty: "limit")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "spaceName": spaceName,
                "days": days,
                "direction": direction,
                "status": status,
                "payeeFilter": payeeFilter,
                "limit": limit
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let lookback = arguments.days ?? 30
        let targetName = arguments.spaceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ctx.defaultWatchedSpace
        let snapshot = try await ctx.client.fetchFullSnapshot(watchedSpaceName: ctx.defaultWatchedSpace, lookbackDays: max(lookback, 120))

        let feed: [StarlingFeedItem]
        let scopeLabel: String
        if targetName.lowercased() == "main" || targetName.lowercased() == snapshot.account.name.lowercased() {
            feed = snapshot.mainFeed
            scopeLabel = "Main (\(snapshot.account.name))"
        } else if let watched = snapshot.watchedSpace, watched.name.localizedCaseInsensitiveCompare(targetName) == .orderedSame {
            feed = snapshot.potFeed
            scopeLabel = watched.name
        } else if let otherSpace = snapshot.spaces.first(where: { $0.name.localizedCaseInsensitiveContains(targetName) }) {
            let since = Calendar(identifier: .gregorian).date(byAdding: .day, value: -lookback, to: Date()) ?? Date()
            feed = try await ctx.client.fetchFeedChanges(accountUid: snapshot.account.accountUid, categoryUid: otherSpace.uid, changesSince: since)
            scopeLabel = otherSpace.name
        } else {
            feed = snapshot.potFeed
            scopeLabel = snapshot.watchedSpace?.name ?? targetName
        }

        let cutoff = LondonDate.today.addingDays(-lookback)
        let dirFilter = (arguments.direction ?? "all").lowercased()
        let statusFilter = arguments.status?.uppercased()
        let payeeSub = arguments.payeeFilter?.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = feed
            .filter { item in
                if item.status == .accountCheck { return false }
                if item.londonDate < cutoff && item.status != .upcoming && item.status != .retrying { return false }
                if dirFilter == "in" && item.direction != .inbound { return false }
                if dirFilter == "out" && item.direction != .outbound { return false }
                if let sf = statusFilter, !sf.isEmpty, item.status.rawValue != sf { return false }
                if let pf = payeeSub, !pf.isEmpty {
                    let match = item.counterPartyName.localizedCaseInsensitiveContains(pf) || item.reference.localizedCaseInsensitiveContains(pf)
                    if !match { return false }
                }
                return true
            }
            .sorted { $0.transactionTime > $1.transactionTime }

        let cap = arguments.limit ?? 40
        let capped = Array(filtered.prefix(cap))

        var md: [String] = []
        md.append("### Transactions — \(scopeLabel) (last \(lookback)d, showing \(capped.count) of \(filtered.count))")
        if capped.isEmpty {
            md.append("_No matching transactions._")
        } else {
            md.append("| Date | Payee | Amount | Status | Source |")
            md.append("| --- | --- | ---: | --- | --- |")
            for tx in capped {
                let sign = tx.direction == .outbound ? "-" : "+"
                md.append("| \(tx.londonDate.shortDisplayString()) | \(tx.counterPartyName) | \(sign)\(MoneyFormat.gbp(tx.amountMinor)) | \(tx.status.rawValue) | \(tx.source) |")
            }
        }

        return BankingToolReport(
            headline: "\(filtered.count) transaction(s) in \(scopeLabel)",
            adviceLine: "Showing up to \(cap) most recent matching feed items.",
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(capped)
        )
    }
}

// MARK: - Tool 8: list_mandates_and_standing_orders

@available(macOS 26.0, *)
public struct ListMandatesAndStandingOrdersTool: FoundationModels.Tool, Sendable {
    public let name = "list_mandates_and_standing_orders"
    public let description = "List all Starling Direct Debit mandates (with LIVE/cancelled status and assigned Space) and Standing Orders on the watched Bills pot."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var liveOnly: Bool?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Arguments for listing mandates and standing orders.",
                properties: [
                    GenerationSchema.Property(name: "liveOnly", description: "If true, only include LIVE mandates and active standing orders (default true)", type: Bool?.self)
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.liveOnly = try content.value(Bool?.self, forProperty: "liveOnly")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: ["liveOnly": liveOnly])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let snapshot = try await ctx.client.fetchFullSnapshot(watchedSpaceName: ctx.defaultWatchedSpace)
        let onlyLive = arguments.liveOnly ?? true

        let spaceNames = Dictionary(uniqueKeysWithValues: snapshot.spaces.map { ($0.uid, $0.name) })
        let mandates = onlyLive ? snapshot.mandates.filter(\.isLive) : snapshot.mandates
        let orders = onlyLive ? snapshot.potStandingOrders.filter(\.isLive) : snapshot.potStandingOrders

        var md: [String] = []
        md.append("### Direct Debit Mandates (\(mandates.count))")
        for m in mandates.sorted(by: { $0.originatorName < $1.originatorName }) {
            let spaceLabel: String
            if let cat = m.categoryUid {
                spaceLabel = spaceNames[cat] ?? (cat == snapshot.account.defaultCategory ? "Main Account" : cat)
            } else {
                spaceLabel = "Unspecified"
            }
            let lastAmt = m.lastAmountMinor.map { " · last \(MoneyFormat.gbp($0))" } ?? ""
            md.append("- **\(m.originatorName)** [\(m.status)] · \(spaceLabel)\(lastAmt)")
        }

        md.append("")
        md.append("### Pot Standing Orders (\(orders.count))")
        if orders.isEmpty {
            md.append("_None._")
        } else {
            for so in orders {
                let nextStr = so.nextDate?.shortDisplayString() ?? "—"
                md.append("- **\(so.payeeName)** \(MoneyFormat.gbp(so.amountMinor)) · next \(nextStr) (ref: \(so.reference))")
            }
        }

        struct Payload: Encodable {
            var mandates: [StarlingMandate]
            var standingOrders: [StarlingStandingOrder]
        }

        return BankingToolReport(
            headline: "\(mandates.count) mandate(s) · \(orders.count) standing order(s)",
            adviceLine: "Read-only list of Starling mandates and pot standing orders.",
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(Payload(mandates: mandates, standingOrders: orders))
        )
    }
}

// MARK: - Tool 9: manage_bill_rules (F7 — local rules file only)

@available(macOS 26.0, *)
public struct ManageBillRulesTool: FoundationModels.Tool, Sendable {
    public let name = "manage_bill_rules"
    public let description = "View, toggle active, add, or import local recurring-bill forecasting rules (stored locally in starling_rules.json; never modifies anything in Starling)."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public var action: String
        public var ruleIdOrPayee: String?
        public var active: Bool?
        public var rulesJSON: String?
        public var payee: String?
        public var matchRegex: String?
        public var amountPence: Int?
        public var dayOfMonth: Int?
        public var paymentType: String?

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Actions for local recurring-bill forecasting rules.",
                properties: [
                    GenerationSchema.Property(name: "action", description: "Action: 'list', 'toggle', 'upsert', or 'import_json'", type: String.self, guides: [.anyOf(["list", "toggle", "upsert", "import_json"])]),
                    GenerationSchema.Property(name: "ruleIdOrPayee", description: "Rule ID or payee name for 'toggle'", type: String?.self),
                    GenerationSchema.Property(name: "active", description: "Active flag for 'toggle' or 'upsert'", type: Bool?.self),
                    GenerationSchema.Property(name: "rulesJSON", description: "Full JSON array or {\"rules\":[...]} for 'import_json'", type: String?.self),
                    GenerationSchema.Property(name: "payee", description: "Payee display name for 'upsert'", type: String?.self),
                    GenerationSchema.Property(name: "matchRegex", description: "Case-insensitive regex matching Starling counterPartyName for 'upsert'", type: String?.self),
                    GenerationSchema.Property(name: "amountPence", description: "Fallback amount in integer pence (e.g. 3199 for £31.99) for 'upsert'", type: Int?.self, guides: [.range(1...10_000_000)]),
                    GenerationSchema.Property(name: "dayOfMonth", description: "Usual billing day of month (1-31) for 'upsert'", type: Int?.self, guides: [.range(1...31)]),
                    GenerationSchema.Property(name: "paymentType", description: "Payment type: 'DD', 'SO', or 'Card'", type: String?.self, guides: [.anyOf(["DD", "SO", "Card"])])
                ]
            )
        }

        public init(_ content: GeneratedContent) throws {
            self.action = try content.value(String.self, forProperty: "action")
            self.ruleIdOrPayee = try content.value(String?.self, forProperty: "ruleIdOrPayee")
            self.active = try content.value(Bool?.self, forProperty: "active")
            self.rulesJSON = try content.value(String?.self, forProperty: "rulesJSON")
            self.payee = try content.value(String?.self, forProperty: "payee")
            self.matchRegex = try content.value(String?.self, forProperty: "matchRegex")
            self.amountPence = try content.value(Int?.self, forProperty: "amountPence")
            self.dayOfMonth = try content.value(Int?.self, forProperty: "dayOfMonth")
            self.paymentType = try content.value(String?.self, forProperty: "paymentType")
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: [
                "action": action,
                "ruleIdOrPayee": ruleIdOrPayee,
                "active": active,
                "rulesJSON": rulesJSON,
                "payee": payee,
                "matchRegex": matchRegex,
                "amountPence": amountPence,
                "dayOfMonth": dayOfMonth,
                "paymentType": paymentType
            ])
        }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        switch arguments.action.lowercased() {
        case "list":
            let rules = await ctx.rulesStore.loadRules()
            let md = rules.isEmpty
                ? "No recurring-bill rules configured yet. Use `manage_bill_rules` with `action: \"import_json\"` or `action: \"upsert\"`."
                : rules.map { r in
                    "- **\(r.displayName)** [\(r.active ? "active" : "paused")] · \(r.type.rawValue) · day \(r.days.map(String.init).joined(separator: ",")) · fallback \(MoneyFormat.gbp(r.fallbackAmountMinor))"
                }.joined(separator: "\n")
            return BankingToolReport(
                headline: "\(rules.count) recurring-bill rule(s) (\(rules.filter(\.active).count) active)",
                adviceLine: "Rules file: \(ctx.rulesStore.fileURL.path)",
                summaryMarkdown: md,
                jsonPayload: encodePrettyJSON(rules)
            )

        case "toggle":
            guard let target = arguments.ruleIdOrPayee, !target.isEmpty else {
                throw MCPError.invalidParams("ruleIdOrPayee is required for toggle")
            }
            let newState = arguments.active ?? false
            guard let updated = try await ctx.rulesStore.setRuleActive(idOrPayee: target, active: newState) else {
                throw MCPError.invalidParams("No rule matched '\(target)'")
            }
            return BankingToolReport(
                headline: "Updated rule '\(updated.displayName)' → \(updated.active ? "active" : "paused")",
                adviceLine: "Saved locally to starling_rules.json.",
                summaryMarkdown: "Rule **\(updated.displayName)** is now **\(updated.active ? "active" : "paused")**.",
                jsonPayload: encodePrettyJSON(updated)
            )

        case "upsert":
            guard let payee = arguments.payee, !payee.isEmpty,
                  let amountPence = arguments.amountPence,
                  let day = arguments.dayOfMonth else {
                throw MCPError.invalidParams("payee, amountPence, and dayOfMonth are required for upsert")
            }
            let pType = arguments.paymentType.flatMap(BillPaymentType.init(rawValue:)) ?? .dd
            let rule = BillRule(
                payee: payee,
                matchRegex: arguments.matchRegex ?? NSRegularExpression.escapedPattern(for: payee),
                type: pType,
                fallbackAmountMinor: Int64(amountPence),
                amountMode: .last,
                days: [day],
                shift: pType == .card ? .none : .nextWorkingDay,
                active: arguments.active ?? true
            )
            let all = try await ctx.rulesStore.upsertRule(rule)
            return BankingToolReport(
                headline: "Saved rule for \(rule.displayName) (\(MoneyFormat.gbp(rule.fallbackAmountMinor)) on day \(day))",
                adviceLine: "Total rules: \(all.count).",
                summaryMarkdown: "Saved **\(rule.displayName)** (\(pType.rawValue), \(MoneyFormat.gbp(rule.fallbackAmountMinor)), day \(day)).",
                jsonPayload: encodePrettyJSON(rule)
            )

        case "import_json":
            guard let json = arguments.rulesJSON, !json.isEmpty else {
                throw MCPError.invalidParams("rulesJSON is required for import_json")
            }
            let imported = try await ctx.rulesStore.importJSON(json)
            return BankingToolReport(
                headline: "Imported \(imported.count) recurring-bill rule(s)",
                adviceLine: "Rules saved locally and will be used in all forecasts.",
                summaryMarkdown: "Successfully imported **\(imported.count)** rules (\(imported.filter(\.active).count) active).",
                jsonPayload: encodePrettyJSON(imported)
            )

        default:
            throw MCPError.invalidParams("Unsupported action '\(arguments.action)'")
        }
    }
}

// MARK: - Tool 10: check_starling_connection

@available(macOS 26.0, *)
public struct CheckStarlingConnectionTool: FoundationModels.Tool, Sendable {
    public let name = "check_starling_connection"
    public let description = "Verify connectivity to Starling Bank API v2, confirm the configured watched Space exists, and report granted token scopes if exposed by Starling."
    public let ctx: StarlingMCPContext

    public struct Arguments: FoundationModels.Generable, Sendable {
        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "No required arguments; verifies current Starling PAT.",
                properties: []
            )
        }

        public init(_ content: GeneratedContent) throws {}
        public var generatedContent: GeneratedContent { GeneratedContent(properties: [:]) }
    }

    public func call(arguments: Arguments) async throws -> BankingToolReport {
        let accounts = try await ctx.client.fetchAccounts()
        let identity = await ctx.client.fetchTokenIdentity()
        let spaces: [StarlingSpace]
        if let primary = accounts.first {
            spaces = (try? await ctx.client.fetchSpaces(accountUid: primary.accountUid)) ?? []
        } else {
            spaces = []
        }
        let watchedFound = spaces.first { $0.name.localizedCaseInsensitiveContains(ctx.defaultWatchedSpace) }

        var md: [String] = []
        md.append("### Starling Connection Verified")
        md.append("- **Accounts**: \(accounts.map(\.name).joined(separator: ", "))")
        md.append("- **Spaces (\(spaces.count))**: \(spaces.map(\.name).joined(separator: ", "))")
        md.append("- **Watched Pot ('\(ctx.defaultWatchedSpace)')**: \(watchedFound != nil ? "Matched (\(watchedFound!.name))" : "Not found — update watched pot name in Banking Bot Settings")")
        if let id = identity, !id.permissions.isEmpty {
            md.append("- **Granted Scopes**: `\(id.permissions.joined(separator: "`, `"))`")
        }

        struct ConnJSON: Encodable {
            var connected: Bool
            var accounts: [StarlingAccount]
            var spacesCount: Int
            var watchedSpaceMatched: String?
            var permissions: [String]?
        }

        return BankingToolReport(
            headline: "Connected to Starling (\(accounts.count) account, \(spaces.count) spaces)",
            adviceLine: watchedFound != nil ? "Ready to forecast \(watchedFound!.name)." : "Check watched space name in Banking Bot Settings.",
            summaryMarkdown: md.joined(separator: "\n"),
            jsonPayload: encodePrettyJSON(ConnJSON(
                connected: true,
                accounts: accounts,
                spacesCount: spaces.count,
                watchedSpaceMatched: watchedFound?.name,
                permissions: identity?.permissions
            ))
        )
    }
}

// MARK: - JSON Encoding Helper

private func encodePrettyJSON<T: Encodable>(_ value: T) -> String {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    guard let data = try? enc.encode(value), let str = String(data: data, encoding: .utf8) else {
        return "{}"
    }
    return str
}
