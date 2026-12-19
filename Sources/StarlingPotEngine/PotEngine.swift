import Foundation

/// Pure, deterministic, penny-accurate Pot Watch engine (§9 & §10 of banking_app_prd.pdf).
public enum PotEngine {

    // MARK: - §10 Forecasting Algorithm

    public static func buildForecast(
        today: LondonDate,
        paydayDay: Int = 26,
        paydayOverride: LondonDate? = nil,
        watchedSpaceName: String,
        watchedSpaceUid: String?,
        mainCategoryUid: String?,
        potBalanceMinor: Int64,
        potFeed: [StarlingFeedItem],
        mandates: [StarlingMandate],
        potStandingOrders: [StarlingStandingOrder],
        rules: [BillRule],
        holidays: Set<LondonDate>,
        asOf: Date = Date()
    ) -> PotForecast {
        // Step 1: Payday
        let payday = UKCalendarRules.nextPayday(
            from: today,
            paydayDay: paydayDay,
            holidays: holidays,
            override: paydayOverride
        )

        var items: [ForecastItem] = []

        // Filter out ACCOUNT_CHECK, REVERSED, REFUNDED for outbound matching
        let potOutFeed = potFeed.filter {
            $0.direction == .outbound && $0.status != .accountCheck
        }

        // Helper: find matching rule for a feed item / standing order
        func matchingRule(payee: String, reference: String) -> BillRule? {
            rules.first { $0.active && $0.matches(counterParty: payee, reference: reference) }
        }

        // Track scheduled/retrying items for rule deduplication (10-day tolerance)
        var firmByRuleAndDate: [(ruleId: String, date: LondonDate)] = []
        var retryingRuleIDs: Set<String> = []

        // Step 3 (computed before Step 4 so it suppresses expected rule occurrences):
        // RETRYING (the 14 Dec fix) — firm and due TODAY regardless of original date!
        for fi in potOutFeed where fi.status == .retrying {
            let rule = matchingRule(payee: fi.counterPartyName, reference: fi.reference)
            if let r = rule {
                retryingRuleIDs.insert(r.id)
                firmByRuleAndDate.append((r.id, today))
            }
            items.append(ForecastItem(
                date: today,
                payee: rule?.displayName ?? fi.counterPartyName,
                amountMinor: fi.amountMinor,
                type: paymentType(from: fi.source),
                basis: .retrying,
                ruleId: rule?.id,
                firm: true,
                onPayday: today == payday,
                note: "RETRYING (originally \(fi.londonDate.shortDisplayString())) — treated as due now"
            ))
        }

        // Step 2: Scheduled — UPCOMING pot feed items in [today, payday] + live standing orders in window
        for fi in potOutFeed where fi.status == .upcoming {
            let d = fi.londonDate
            guard d >= today && d <= payday else { continue }
            let rule = matchingRule(payee: fi.counterPartyName, reference: fi.reference)
            if let r = rule {
                firmByRuleAndDate.append((r.id, d))
            }
            items.append(ForecastItem(
                date: d,
                payee: rule?.displayName ?? fi.counterPartyName,
                amountMinor: fi.amountMinor,
                type: paymentType(from: fi.source),
                basis: .scheduled,
                ruleId: rule?.id,
                firm: true,
                onPayday: d == payday,
                note: "Starling UPCOMING feed item"
            ))
        }

        for so in potStandingOrders where so.isLive {
            guard let nextDate = so.nextDate, nextDate >= today && nextDate <= payday else { continue }
            let rule = rules.first { r in
                r.active && (
                    (r.soRef != nil && !r.soRef!.isEmpty && so.reference.localizedCaseInsensitiveContains(r.soRef!))
                    || r.matches(counterParty: so.payeeName, reference: so.reference)
                )
            }
            // Deduplicate against already scheduled UPCOMING feed items for the same rule within 10 days
            if let r = rule, firmByRuleAndDate.contains(where: { $0.ruleId == r.id && abs($0.date.daysUntil(nextDate)) <= 10 }) {
                continue
            }
            if let r = rule {
                firmByRuleAndDate.append((r.id, nextDate))
            }
            items.append(ForecastItem(
                date: nextDate,
                payee: rule?.displayName ?? (so.payeeName.isEmpty ? so.reference : so.payeeName),
                amountMinor: so.amountMinor,
                type: .so,
                basis: .scheduled,
                ruleId: rule?.id,
                firm: true,
                onPayday: nextDate == payday,
                note: "Live Standing Order"
            ))
        }

        // Step 4 & Step 5: Expected & Possible items from active recurring-bill rules
        let monthsToScan = candidateMonths(from: today, to: payday)

        for rule in rules where rule.active {
            // Skip if mandate is explicitly linked and is not LIVE or moved to main account
            if let m = linkedMandate(for: rule, mandates: mandates) {
                if !m.isLive { continue }
                if let mainUid = mainCategoryUid, let mCat = m.categoryUid, mCat == mainUid, mCat != watchedSpaceUid {
                    continue
                }
            }

            let resolvedAmount = resolveRuleAmount(rule: rule, potOutFeed: potOutFeed)

            // Step 4: Expected occurrences
            if !retryingRuleIDs.contains(rule.id) {
                for (year, month) in monthsToScan {
                    if let allowedMonths = rule.months, !allowedMonths.isEmpty, !allowedMonths.contains(month) {
                        continue
                    }
                    for rawDay in rule.days {
                        let baseDate = LondonDate.clamped(year: year, month: month, day: rawDay)
                        let dueDate: LondonDate
                        switch rule.shift {
                        case .nextWorkingDay:
                            dueDate = (rule.type == .dd || rule.type == .so)
                                ? UKCalendarRules.nextWorkingDay(onOrAfter: baseDate, holidays: holidays)
                                : baseDate
                        case .none:
                            dueDate = baseDate
                        }

                        guard dueDate >= today && dueDate <= payday else { continue }

                        // (a) Already scheduled or retrying within 10 days?
                        if firmByRuleAndDate.contains(where: { $0.ruleId == rule.id && abs($0.date.daysUntil(dueDate)) <= 10 }) {
                            continue
                        }

                        // (b) Matching payment settled or pending within 7 days before dueDate (inclusive)?
                        let alreadyPaid = potOutFeed.contains { fi in
                            (fi.status == .settled || fi.status == .pending)
                                && rule.matches(counterParty: fi.counterPartyName, reference: fi.reference)
                                && fi.londonDate <= dueDate
                                && fi.londonDate.daysUntil(dueDate) <= 7
                        }
                        if alreadyPaid { continue }

                        items.append(ForecastItem(
                            date: dueDate,
                            payee: rule.displayName,
                            amountMinor: resolvedAmount,
                            type: rule.type,
                            basis: .expected,
                            ruleId: rule.id,
                            firm: true,
                            onPayday: dueDate == payday,
                            note: "Expected via rule (\(rule.amountMode.rawValue))"
                        ))
                        firmByRuleAndDate.append((rule.id, dueDate))
                    }
                }
            }

            // Step 5: Possible early card attempts (earliestDay) — worst case only
            if let earlyDay = rule.earliestDay {
                for (year, month) in monthsToScan {
                    if let allowedMonths = rule.months, !allowedMonths.isEmpty, !allowedMonths.contains(month) {
                        continue
                    }
                    let earlyDate = LondonDate.clamped(year: year, month: month, day: earlyDay)
                    guard earlyDate >= today && earlyDate <= payday else { continue }
                    // Don't double-count if already firm in this window
                    if firmByRuleAndDate.contains(where: { $0.ruleId == rule.id && abs($0.date.daysUntil(earlyDate)) <= 10 }) {
                        continue
                    }
                    let alreadyPaid = potOutFeed.contains { fi in
                        (fi.status == .settled || fi.status == .pending)
                            && rule.matches(counterParty: fi.counterPartyName, reference: fi.reference)
                            && abs(fi.londonDate.daysUntil(earlyDate)) <= 7
                    }
                    if alreadyPaid { continue }

                    items.append(ForecastItem(
                        date: earlyDate,
                        payee: rule.displayName,
                        amountMinor: resolvedAmount,
                        type: rule.type,
                        basis: .possible,
                        ruleId: rule.id,
                        firm: false,
                        onPayday: earlyDate == payday,
                        note: "Possible early attempt (earliest day \(earlyDay))"
                    ))
                }
            }
        }

        // Step 6: Arrears — pot DDs DECLINED in last 60 days with no later settled/pending/upcoming/retrying for same payee/rule
        let arrearsCutoff = today.addingDays(-60)
        let declinedPotDDs = potOutFeed
            .filter { $0.status == .declined && $0.isDirectDebit && $0.londonDate >= arrearsCutoff }
            .sorted { $0.transactionTime > $1.transactionTime }

        var seenArrearsKeys: Set<String> = []
        for dec in declinedPotDDs {
            let rule = matchingRule(payee: dec.counterPartyName, reference: dec.reference)
            let key = rule?.id ?? dec.counterPartyName.lowercased()
            if seenArrearsKeys.contains(key) { continue }

            // Check if a later settled, pending, upcoming, or retrying item exists for the same rule/payee
            let hasLaterResolution = potOutFeed.contains { other in
                guard other.transactionTime > dec.transactionTime else { return false }
                guard other.status == .settled || other.status == .pending || other.status == .upcoming || other.status == .retrying else {
                    return false
                }
                if let r = rule {
                    return r.matches(counterParty: other.counterPartyName, reference: other.reference)
                }
                return other.counterPartyName.localizedCaseInsensitiveCompare(dec.counterPartyName) == .orderedSame
            }
            if hasLaterResolution { continue }

            // Also skip if already represented in retrying or scheduled items
            if let r = rule, retryingRuleIDs.contains(r.id) { continue }
            if let r = rule, firmByRuleAndDate.contains(where: { $0.ruleId == r.id }) { continue }

            seenArrearsKeys.insert(key)
            items.append(ForecastItem(
                date: nil,
                payee: rule?.displayName ?? dec.counterPartyName,
                amountMinor: dec.amountMinor,
                type: .dd,
                basis: .arrears,
                ruleId: rule?.id,
                firm: false,
                onPayday: false,
                note: "Declined on \(dec.londonDate.shortDisplayString()) with no later collection"
            ))
        }

        // Sort items cleanly: firm dated ascending (retrying first on today), then possible, then arrears
        items.sort { a, b in
            if a.firm != b.firm { return a.firm && !b.firm }
            switch (a.date, b.date) {
            case let (da?, db?):
                if da != db { return da < db }
                if a.basis == .retrying && b.basis != .retrying { return true }
                if a.basis != .retrying && b.basis == .retrying { return false }
                return a.payee < b.payee
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.payee < b.payee
            }
        }

        // Step 7: Day-by-day running balance (firm items)
        let firmItems = items.filter(\.firm)
        var firmByDate: [LondonDate: [ForecastItem]] = [:]
        for item in firmItems {
            if let d = item.date {
                firmByDate[d, default: []].append(item)
            }
        }

        var days: [ForecastDay] = []
        var running = potBalanceMinor
        var firstBounce: FirstBounce? = nil
        var lowestBeforePayday = potBalanceMinor

        let sortedFirmDates = firmByDate.keys.sorted()
        for date in sortedFirmDates {
            let dayItems = firmByDate[date] ?? []
            let dayOut = dayItems.reduce(Int64(0)) { $0 + $1.amountMinor }
            let isPayday = (date == payday)

            // Walk item-by-item within the day to identify the exact tipping payee
            var dayRunning = running
            var tippingPayee: String? = nil
            for item in dayItems {
                let prev = dayRunning
                dayRunning -= item.amountMinor
                if prev >= 0 && dayRunning < 0 && tippingPayee == nil {
                    tippingPayee = item.payee
                }
            }
            running = dayRunning

            if !isPayday {
                if running < lowestBeforePayday {
                    lowestBeforePayday = running
                }
                if firstBounce == nil && running < 0 {
                    firstBounce = FirstBounce(
                        date: date,
                        payee: tippingPayee ?? dayItems.first?.payee ?? "Unknown",
                        amountNeededMinor: -running,
                        isToday: date == today
                    )
                }
            }

            days.append(ForecastDay(
                date: date,
                outMinor: dayOut,
                runningMinor: running,
                payees: dayItems.map(\.payee),
                isPayday: isPayday
            ))
        }

        // Step 8: Outputs
        let firmBeforePaydayMinor = firmItems
            .filter { !$0.onPayday }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
        let firmOnPaydayMinor = firmItems
            .filter { $0.onPayday }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
        let possibleMinor = items
            .filter { $0.basis == .possible }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
        let arrearsMinor = items
            .filter { $0.basis == .arrears }
            .reduce(Int64(0)) { $0 + $1.amountMinor }

        let baseMinor = potBalanceMinor - firmBeforePaydayMinor
        let downsideMinor = baseMinor - firmOnPaydayMinor - possibleMinor - arrearsMinor

        let baseGap = max(Int64(0), -lowestBeforePayday, -baseMinor)
        let worstGap = max(Int64(0), -downsideMinor)
        let totalGap = TotalGap(baseMinor: baseGap, worstMinor: worstGap)

        // Step 9: Plain-English Advice Line
        let adviceLine: String
        if let bounce = firstBounce {
            let whenPhrase = bounce.isToday
                ? "now (today, \(bounce.date.shortDisplayString()))"
                : "before \(bounce.date.shortDisplayString())"
            if totalGap.worstMinor > bounce.amountNeededMinor {
                adviceLine = "Top up at least \(MoneyFormat.gbp(bounce.amountNeededMinor)) \(whenPhrase) (when \(bounce.payee) comes out), or about \(MoneyFormat.gbp(totalGap.worstMinor)) to clear the whole cycle (base gap \(MoneyFormat.gbp(totalGap.baseMinor)))."
            } else {
                adviceLine = "Top up at least \(MoneyFormat.gbp(bounce.amountNeededMinor)) \(whenPhrase) (when \(bounce.payee) comes out)."
            }
        } else if downsideMinor < 0 {
            adviceLine = "\(MoneyFormat.gbp(baseMinor)) spare on base forecast until payday (\(payday.shortDisplayString())), but worst case (including payday/possible/arrears) is \(MoneyFormat.gbp(-downsideMinor)) short."
        } else {
            adviceLine = "\(MoneyFormat.gbp(baseMinor)) spare until payday (\(payday.shortDisplayString())); worst case leaves \(MoneyFormat.gbp(downsideMinor)) spare."
        }

        return PotForecast(
            asOf: asOf,
            today: today,
            payday: payday,
            watchedSpaceName: watchedSpaceName,
            potBalanceMinor: potBalanceMinor,
            items: items,
            days: days,
            firmBeforePaydayMinor: firmBeforePaydayMinor,
            firmOnPaydayMinor: firmOnPaydayMinor,
            possibleMinor: possibleMinor,
            arrearsMinor: arrearsMinor,
            baseMinor: baseMinor,
            downsideMinor: downsideMinor,
            firstBounce: firstBounce,
            totalGap: totalGap,
            adviceLine: adviceLine
        )
    }

    // MARK: - F3: Declined & Retrying Detection

    public static func buildDeclinedAndRetryingReport(
        today: LondonDate,
        potFeed: [StarlingFeedItem],
        mainFeed: [StarlingFeedItem],
        rules: [BillRule]
    ) -> DeclinedAndRetryingReport {
        let cutoff60 = today.addingDays(-60)
        let cutoff14 = today.addingDays(-14)

        let potRetrying = potFeed
            .filter { $0.direction == .outbound && $0.status == .retrying }
            .map { fi in
                DeclinedItemSummary(
                    feedItemUid: fi.feedItemUid,
                    date: fi.londonDate,
                    payee: fi.counterPartyName,
                    amountMinor: fi.amountMinor,
                    status: fi.status,
                    source: fi.source,
                    accountScope: "pot",
                    isArrears: false,
                    note: "Due now — Starling will collect as soon as funds arrive"
                )
            }

        var potArrears: [DeclinedItemSummary] = []
        let declinedPot = potFeed
            .filter { $0.direction == .outbound && $0.status == .declined && $0.londonDate >= cutoff60 }
            .sorted { $0.transactionTime > $1.transactionTime }

        var seenPotArrears: Set<String> = []
        for dec in declinedPot {
            let rule = rules.first { $0.active && $0.matches(counterParty: dec.counterPartyName, reference: dec.reference) }
            let key = rule?.id ?? dec.counterPartyName.lowercased()
            if seenPotArrears.contains(key) { continue }

            let resolvedLater = potFeed.contains { other in
                other.transactionTime > dec.transactionTime
                    && (other.status == .settled || other.status == .pending || other.status == .upcoming || other.status == .retrying)
                    && (rule?.matches(counterParty: other.counterPartyName, reference: other.reference)
                        ?? (other.counterPartyName.localizedCaseInsensitiveCompare(dec.counterPartyName) == .orderedSame))
            }
            if resolvedLater { continue }
            seenPotArrears.insert(key)

            potArrears.append(DeclinedItemSummary(
                feedItemUid: dec.feedItemUid,
                date: dec.londonDate,
                payee: rule?.displayName ?? dec.counterPartyName,
                amountMinor: dec.amountMinor,
                status: dec.status,
                source: dec.source,
                accountScope: "pot",
                isArrears: true,
                note: "Bounced \(dec.londonDate.shortDisplayString()) with no later collection"
            ))
        }

        let mainDDSO = mainFeed
            .filter {
                $0.direction == .outbound
                    && ($0.status == .retrying || ($0.status == .declined && $0.londonDate >= cutoff14))
                    && ($0.isDirectDebit || $0.isStandingOrder)
            }
            .sorted { $0.transactionTime > $1.transactionTime }
            .map { fi in
                DeclinedItemSummary(
                    feedItemUid: fi.feedItemUid,
                    date: fi.londonDate,
                    payee: fi.counterPartyName,
                    amountMinor: fi.amountMinor,
                    status: fi.status,
                    source: fi.source,
                    accountScope: "main",
                    isArrears: fi.status == .declined,
                    note: "Main account \(fi.source) \(fi.status.rawValue)"
                )
            }

        let mainCards = mainFeed
            .filter {
                $0.direction == .outbound
                    && $0.status == .declined
                    && $0.isCardPayment
                    && $0.londonDate >= cutoff14
            }
            .sorted { $0.transactionTime > $1.transactionTime }
            .map { fi in
                DeclinedItemSummary(
                    feedItemUid: fi.feedItemUid,
                    date: fi.londonDate,
                    payee: fi.counterPartyName,
                    amountMinor: fi.amountMinor,
                    status: fi.status,
                    source: fi.source,
                    accountScope: "main",
                    isArrears: false,
                    note: "Main account card decline on \(fi.londonDate.shortDisplayString())"
                )
            }

        return DeclinedAndRetryingReport(
            today: today,
            potRetrying: potRetrying,
            potArrears: potArrears,
            mainRetryingOrDeclinedDDSO: mainDDSO,
            mainCardDeclines: mainCards
        )
    }

    // MARK: - F6: Watch-List

    public static func buildWatchList(
        today: LondonDate,
        watchedSpaceUid: String?,
        mainCategoryUid: String?,
        potFeed: [StarlingFeedItem],
        mandates: [StarlingMandate],
        rules: [BillRule]
    ) -> WatchListReport {
        // 1. Repeat bouncers (declined in 3+ distinct months within last 120 days)
        let cutoff120 = today.addingDays(-120)
        var declineMonthsByPayee: [String: Set<String>] = [:]
        var declineCountByPayee: [String: Int] = [:]

        for fi in potFeed where fi.direction == .outbound && fi.status == .declined && fi.londonDate >= cutoff120 {
            let d = fi.londonDate
            let ym = String(format: "%04d-%02d", d.year, d.month)
            declineMonthsByPayee[fi.counterPartyName, default: []].insert(ym)
            declineCountByPayee[fi.counterPartyName, default: 0] += 1
        }

        let repeatBouncers = declineMonthsByPayee
            .filter { $0.value.count >= 3 }
            .sorted { $0.value.count > $1.value.count }
            .map { payee, months in
                WatchListEntry(
                    category: "repeat_bouncer",
                    payee: payee,
                    detail: "Declined in \(months.count) distinct months (\(declineCountByPayee[payee] ?? months.count) times in last 120 days)"
                )
            }

        // 2. Mandate issues: active rule whose mandate is no longer LIVE or moved to main account
        var mandateIssues: [WatchListEntry] = []
        for rule in rules where rule.active && rule.type == .dd {
            if let m = linkedMandate(for: rule, mandates: mandates) {
                if !m.isLive {
                    mandateIssues.append(WatchListEntry(
                        category: "mandate_not_live",
                        payee: rule.displayName,
                        detail: "Direct Debit mandate (\(m.originatorName)) status is \(m.status) (not LIVE)"
                    ))
                } else if let mainUid = mainCategoryUid, let mCat = m.categoryUid, mCat == mainUid, mCat != watchedSpaceUid {
                    mandateIssues.append(WatchListEntry(
                        category: "mandate_on_main",
                        payee: rule.displayName,
                        detail: "Direct Debit mandate (\(m.originatorName)) is assigned to main account rather than watched pot"
                    ))
                }
            }
        }

        // 3. New or cancelled mandates in last 30 days
        let cutoff30Date = today.addingDays(-30).startOfDayUTC
        var recentChanges: [WatchListEntry] = []
        for m in mandates {
            if let cancelled = m.cancelled, cancelled >= cutoff30Date {
                recentChanges.append(WatchListEntry(
                    category: "mandate_cancelled",
                    payee: m.originatorName,
                    detail: "Cancelled on \(LondonDate(from: cancelled).shortDisplayString()) (ref: \(m.reference))"
                ))
            } else if let created = m.created, created >= cutoff30Date {
                recentChanges.append(WatchListEntry(
                    category: "mandate_created",
                    payee: m.originatorName,
                    detail: "New mandate created \(LondonDate(from: created).shortDisplayString()) — status \(m.status)"
                ))
            }
        }

        // 4. Possible duplicates: multiple LIVE mandates with same normalized originator
        var liveByOriginator: [String: [StarlingMandate]] = [:]
        for m in mandates where m.isLive {
            let norm = m.originatorName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            liveByOriginator[norm, default: []].append(m)
        }
        let duplicates = liveByOriginator
            .filter { $0.value.count > 1 }
            .map { _, group in
                WatchListEntry(
                    category: "possible_duplicate",
                    payee: group[0].originatorName,
                    detail: "\(group.count) LIVE Direct Debit mandates found (refs: \(group.map(\.reference).joined(separator: ", ")))"
                )
            }

        return WatchListReport(
            asOf: today,
            repeatBouncers: repeatBouncers,
            mandateIssues: mandateIssues,
            recentMandateChanges: recentChanges,
            possibleDuplicates: duplicates
        )
    }

    // MARK: - Private Helpers

    private static func paymentType(from source: String) -> BillPaymentType {
        let s = source.uppercased()
        if s.contains("DIRECT_DEBIT") { return .dd }
        if s.contains("STANDING_ORDER") { return .so }
        return .card
    }

    private static func candidateMonths(from start: LondonDate, to end: LondonDate) -> [(Int, Int)] {
        var result: [(Int, Int)] = []
        var y = start.year
        var m = start.month
        while y < end.year || (y == end.year && m <= end.month) {
            result.append((y, m))
            if m == 12 { y += 1; m = 1 } else { m += 1 }
        }
        return result
    }

    private static func linkedMandate(for rule: BillRule, mandates: [StarlingMandate]) -> StarlingMandate? {
        if let mRef = rule.mandateRef, !mRef.isEmpty {
            if let found = mandates.first(where: { $0.reference.localizedCaseInsensitiveCompare(mRef) == .orderedSame }) {
                return found
            }
        }
        return mandates.first { rule.matches(counterParty: $0.originatorName, reference: $0.reference) }
    }

    private static func resolveRuleAmount(rule: BillRule, potOutFeed: [StarlingFeedItem]) -> Int64 {
        guard rule.amountMode == .last else {
            return rule.fallbackAmountMinor
        }
        let latest = potOutFeed
            .filter { $0.status == .settled && rule.matches(counterParty: $0.counterPartyName, reference: $0.reference) }
            .sorted { $0.transactionTime > $1.transactionTime }
            .first
        guard let amount = latest?.amountMinor else {
            return rule.fallbackAmountMinor
        }
        if let minA = rule.minAmountMinor, amount < minA { return rule.fallbackAmountMinor }
        if let maxA = rule.maxAmountMinor, amount > maxA { return rule.fallbackAmountMinor }
        return amount
    }
}
