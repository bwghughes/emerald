import Foundation

// MARK: - Money Formatting (Integer Minor Units / Pence Only — Never Floats)

public enum MoneyFormat {
    /// Formats integer minor units (pence) as GBP string, e.g. `9577` -> `"£95.77"`, `-6846` -> `"-£68.46"`.
    public static func gbp(_ minorUnits: Int64, signed: Bool = false) -> String {
        let isNegative = minorUnits < 0
        let absUnits = minorUnits == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(minorUnits))
        let pounds = absUnits / 100
        let pence = absUnits % 100

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        let poundsStr = formatter.string(from: NSNumber(value: pounds)) ?? "\(pounds)"
        let penceStr = pence < 10 ? "0\(pence)" : "\(pence)"

        let prefix: String
        if isNegative {
            prefix = "-£"
        } else if signed && minorUnits > 0 {
            prefix = "+£"
        } else {
            prefix = "£"
        }
        return "\(prefix)\(poundsStr).\(penceStr)"
    }
}

// MARK: - Europe/London Calendar Date

public struct LondonDate: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public static let londonTimeZone = TimeZone(identifier: "Europe/London") ?? .gmt

    public static var londonCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = londonTimeZone
        return cal
    }

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(from date: Date) {
        let comps = Self.londonCalendar.dateComponents([.year, .month, .day], from: date)
        self.year = comps.year ?? 2026
        self.month = comps.month ?? 1
        self.day = comps.day ?? 1
    }

    public init?(isoString: String) {
        let prefix = String(isoString.prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              (1...12).contains(m),
              (1...31).contains(d) else {
            return nil
        }
        self.year = y
        self.month = m
        self.day = d
    }

    public static var today: LondonDate {
        LondonDate(from: Date())
    }

    public var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { isoString }

    public var startOfDayUTC: Date {
        let comps = DateComponents(timeZone: Self.londonTimeZone, year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        return Self.londonCalendar.date(from: comps) ?? Date()
    }

    /// 1 = Sunday, 2 = Monday, ..., 7 = Saturday
    public var weekday: Int {
        Self.londonCalendar.component(.weekday, from: startOfDayUTC)
    }

    public var isWeekend: Bool {
        weekday == 1 || weekday == 7
    }

    public func addingDays(_ days: Int) -> LondonDate {
        guard let next = Self.londonCalendar.date(byAdding: .day, value: days, to: startOfDayUTC) else {
            return self
        }
        return LondonDate(from: next)
    }

    public func daysUntil(_ other: LondonDate) -> Int {
        let comps = Self.londonCalendar.dateComponents([.day], from: startOfDayUTC, to: other.startOfDayUTC)
        return comps.day ?? 0
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        let comps = DateComponents(timeZone: londonTimeZone, year: year, month: month, day: 1)
        guard let date = londonCalendar.date(from: comps),
              let range = londonCalendar.range(of: .day, in: .month, for: date) else {
            return 30
        }
        return range.count
    }

    public static func clamped(year: Int, month: Int, day: Int) -> LondonDate {
        let maxDay = daysInMonth(year: year, month: month)
        return LondonDate(year: year, month: month, day: min(max(1, day), maxDay))
    }

    public func nextMonth() -> (year: Int, month: Int) {
        month == 12 ? (year + 1, 1) : (year, month + 1)
    }

    public func shortDisplayString() -> String {
        let f = DateFormatter()
        f.calendar = Self.londonCalendar
        f.timeZone = Self.londonTimeZone
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM"
        return f.string(from: startOfDayUTC)
    }

    public static func < (lhs: LondonDate, rhs: LondonDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }
}

// MARK: - Starling Domain Models

public struct StarlingAccount: Codable, Hashable, Sendable {
    public var accountUid: String
    public var accountType: String
    public var defaultCategory: String
    public var currency: String
    public var name: String

    public init(accountUid: String, accountType: String = "PRIMARY", defaultCategory: String, currency: String = "GBP", name: String) {
        self.accountUid = accountUid
        self.accountType = accountType
        self.defaultCategory = defaultCategory
        self.currency = currency
        self.name = name
    }
}

public struct StarlingBalance: Codable, Hashable, Sendable {
    public var clearedMinor: Int64
    public var effectiveMinor: Int64
    public var pendingMinor: Int64
    public var currency: String
    public var asOf: Date

    public init(clearedMinor: Int64, effectiveMinor: Int64, pendingMinor: Int64, currency: String = "GBP", asOf: Date = Date()) {
        self.clearedMinor = clearedMinor
        self.effectiveMinor = effectiveMinor
        self.pendingMinor = pendingMinor
        self.currency = currency
        self.asOf = asOf
    }
}

public enum StarlingSpaceKind: String, Codable, Hashable, Sendable {
    case savingsGoal
    case spendingSpace
}

public struct StarlingSpace: Codable, Hashable, Sendable, Identifiable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var kind: StarlingSpaceKind
    public var balanceMinor: Int64
    public var targetMinor: Int64?
    public var currency: String

    public init(uid: String, name: String, kind: StarlingSpaceKind, balanceMinor: Int64, targetMinor: Int64? = nil, currency: String = "GBP") {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.balanceMinor = balanceMinor
        self.targetMinor = targetMinor
        self.currency = currency
    }
}

public enum FeedItemStatus: String, Codable, Hashable, Sendable {
    case upcoming = "UPCOMING"
    case pending = "PENDING"
    case reversed = "REVERSED"
    case settled = "SETTLED"
    case declined = "DECLINED"
    case refunded = "REFUNDED"
    case retrying = "RETRYING"
    case accountCheck = "ACCOUNT_CHECK"
    case unknown = "UNKNOWN"

    public init(raw: String?) {
        self = raw.flatMap { FeedItemStatus(rawValue: $0.uppercased()) } ?? .unknown
    }
}

public enum FeedDirection: String, Codable, Hashable, Sendable {
    case inbound = "IN"
    case outbound = "OUT"
    case unknown = "UNKNOWN"

    public init(raw: String?) {
        self = raw.flatMap { FeedDirection(rawValue: $0.uppercased()) } ?? .unknown
    }
}

public struct StarlingFeedItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { feedItemUid }
    public var feedItemUid: String
    public var categoryUid: String
    public var direction: FeedDirection
    public var amountMinor: Int64
    public var currency: String
    public var status: FeedItemStatus
    public var source: String
    public var counterPartyName: String
    public var reference: String
    public var spendingCategory: String
    public var transactionTime: Date
    public var updatedAt: Date?

    public init(
        feedItemUid: String,
        categoryUid: String,
        direction: FeedDirection,
        amountMinor: Int64,
        currency: String = "GBP",
        status: FeedItemStatus,
        source: String,
        counterPartyName: String,
        reference: String = "",
        spendingCategory: String = "",
        transactionTime: Date,
        updatedAt: Date? = nil
    ) {
        self.feedItemUid = feedItemUid
        self.categoryUid = categoryUid
        self.direction = direction
        self.amountMinor = amountMinor
        self.currency = currency
        self.status = status
        self.source = source
        self.counterPartyName = counterPartyName
        self.reference = reference
        self.spendingCategory = spendingCategory
        self.transactionTime = transactionTime
        self.updatedAt = updatedAt
    }

    public var londonDate: LondonDate {
        LondonDate(from: transactionTime)
    }

    public var isDirectDebit: Bool {
        source.uppercased().contains("DIRECT_DEBIT")
    }

    public var isStandingOrder: Bool {
        source.uppercased().contains("STANDING_ORDER")
    }

    public var isCardPayment: Bool {
        let s = source.uppercased()
        return s.contains("CARD") || s == "APPLE_PAY" || s == "GOOGLE_PAY"
    }
}

public struct StarlingMandate: Codable, Hashable, Sendable, Identifiable {
    public var id: String { uid }
    public var uid: String
    public var reference: String
    public var originatorName: String
    public var status: String
    public var categoryUid: String?
    public var created: Date?
    public var cancelled: Date?
    public var lastDate: LondonDate?
    public var lastAmountMinor: Int64?

    public init(
        uid: String,
        reference: String,
        originatorName: String,
        status: String,
        categoryUid: String? = nil,
        created: Date? = nil,
        cancelled: Date? = nil,
        lastDate: LondonDate? = nil,
        lastAmountMinor: Int64? = nil
    ) {
        self.uid = uid
        self.reference = reference
        self.originatorName = originatorName
        self.status = status
        self.categoryUid = categoryUid
        self.created = created
        self.cancelled = cancelled
        self.lastDate = lastDate
        self.lastAmountMinor = lastAmountMinor
    }

    public var isLive: Bool {
        status.uppercased() == "LIVE"
    }
}

public struct StarlingStandingOrder: Codable, Hashable, Sendable, Identifiable {
    public var id: String { paymentOrderUid }
    public var paymentOrderUid: String
    public var categoryUid: String
    public var reference: String
    public var payeeName: String
    public var amountMinor: Int64
    public var currency: String
    public var nextDate: LondonDate?
    public var cancelledAt: Date?

    public init(
        paymentOrderUid: String,
        categoryUid: String,
        reference: String,
        payeeName: String = "",
        amountMinor: Int64,
        currency: String = "GBP",
        nextDate: LondonDate?,
        cancelledAt: Date? = nil
    ) {
        self.paymentOrderUid = paymentOrderUid
        self.categoryUid = categoryUid
        self.reference = reference
        self.payeeName = payeeName
        self.amountMinor = amountMinor
        self.currency = currency
        self.nextDate = nextDate
        self.cancelledAt = cancelledAt
    }

    public var isLive: Bool {
        cancelledAt == nil
    }
}

public struct StarlingTokenIdentity: Codable, Hashable, Sendable {
    public var permissions: [String]
    public var expiresAt: String?

    public init(permissions: [String], expiresAt: String? = nil) {
        self.permissions = permissions
        self.expiresAt = expiresAt
    }
}

public struct StarlingSnapshot: Sendable {
    public var fetchedAt: Date
    public var account: StarlingAccount
    public var mainBalance: StarlingBalance
    public var spaces: [StarlingSpace]
    public var watchedSpace: StarlingSpace?
    public var mainFeed: [StarlingFeedItem]
    public var potFeed: [StarlingFeedItem]
    public var mandates: [StarlingMandate]
    public var potStandingOrders: [StarlingStandingOrder]

    public init(
        fetchedAt: Date = Date(),
        account: StarlingAccount,
        mainBalance: StarlingBalance,
        spaces: [StarlingSpace],
        watchedSpace: StarlingSpace?,
        mainFeed: [StarlingFeedItem],
        potFeed: [StarlingFeedItem],
        mandates: [StarlingMandate],
        potStandingOrders: [StarlingStandingOrder]
    ) {
        self.fetchedAt = fetchedAt
        self.account = account
        self.mainBalance = mainBalance
        self.spaces = spaces
        self.watchedSpace = watchedSpace
        self.mainFeed = mainFeed
        self.potFeed = potFeed
        self.mandates = mandates
        self.potStandingOrders = potStandingOrders
    }
}

// MARK: - Recurring Bill Rules (§9)

public enum BillPaymentType: String, Codable, Hashable, Sendable {
    case dd = "DD"
    case so = "SO"
    case card = "Card"
}

public enum BillAmountMode: String, Codable, Hashable, Sendable {
    case last
    case fixed
}

public enum WorkingDayShift: String, Codable, Hashable, Sendable {
    case nextWorkingDay
    case none
}

public struct BillRule: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var payee: String
    public var matchRegex: String
    public var refRegex: String?
    public var type: BillPaymentType
    public var fallbackAmountMinor: Int64
    public var amountMode: BillAmountMode
    public var days: [Int]
    public var shift: WorkingDayShift
    public var earliestDay: Int?
    public var months: [Int]?
    public var mandateRef: String?
    public var soRef: String?
    public var minAmountMinor: Int64?
    public var maxAmountMinor: Int64?
    public var active: Bool
    public var shortName: String?

    public init(
        id: String = UUID().uuidString,
        payee: String,
        matchRegex: String,
        refRegex: String? = nil,
        type: BillPaymentType = .dd,
        fallbackAmountMinor: Int64,
        amountMode: BillAmountMode = .last,
        days: [Int],
        shift: WorkingDayShift = .nextWorkingDay,
        earliestDay: Int? = nil,
        months: [Int]? = nil,
        mandateRef: String? = nil,
        soRef: String? = nil,
        minAmountMinor: Int64? = nil,
        maxAmountMinor: Int64? = nil,
        active: Bool = true,
        shortName: String? = nil
    ) {
        self.id = id
        self.payee = payee
        self.matchRegex = matchRegex
        self.refRegex = refRegex
        self.type = type
        self.fallbackAmountMinor = fallbackAmountMinor
        self.amountMode = amountMode
        self.days = days
        self.shift = shift
        self.earliestDay = earliestDay
        self.months = months
        self.mandateRef = mandateRef
        self.soRef = soRef
        self.minAmountMinor = minAmountMinor
        self.maxAmountMinor = maxAmountMinor
        self.active = active
        self.shortName = shortName
    }

    public var displayName: String {
        if let s = shortName, !s.isEmpty { return s }
        return payee
    }

    public func matches(counterParty: String, reference: String) -> Bool {
        guard let payeeRe = try? NSRegularExpression(pattern: matchRegex, options: [.caseInsensitive]) else {
            return counterParty.localizedCaseInsensitiveContains(payee)
        }
        let cpRange = NSRange(counterParty.startIndex..., in: counterParty)
        guard payeeRe.firstMatch(in: counterParty, range: cpRange) != nil else { return false }

        if let refPattern = refRegex, !refPattern.isEmpty {
            guard let refRe = try? NSRegularExpression(pattern: refPattern, options: [.caseInsensitive]) else {
                return reference.localizedCaseInsensitiveContains(refPattern)
            }
            let rRange = NSRange(reference.startIndex..., in: reference)
            return refRe.firstMatch(in: reference, range: rRange) != nil
        }
        return true
    }
}

// MARK: - Forecast & Report Output Models (§9 & §10)

public enum ForecastBasis: String, Codable, Hashable, Sendable {
    case retrying
    case scheduled
    case expected
    case possible
    case arrears
}

public struct ForecastItem: Codable, Hashable, Sendable {
    public var date: LondonDate?
    public var payee: String
    public var amountMinor: Int64
    public var type: BillPaymentType
    public var basis: ForecastBasis
    public var ruleId: String?
    public var firm: Bool
    public var onPayday: Bool
    public var note: String?

    public init(
        date: LondonDate?,
        payee: String,
        amountMinor: Int64,
        type: BillPaymentType,
        basis: ForecastBasis,
        ruleId: String? = nil,
        firm: Bool,
        onPayday: Bool = false,
        note: String? = nil
    ) {
        self.date = date
        self.payee = payee
        self.amountMinor = amountMinor
        self.type = type
        self.basis = basis
        self.ruleId = ruleId
        self.firm = firm
        self.onPayday = onPayday
        self.note = note
    }
}

public struct ForecastDay: Codable, Hashable, Sendable {
    public var date: LondonDate
    public var outMinor: Int64
    public var runningMinor: Int64
    public var payees: [String]
    public var isPayday: Bool

    public init(date: LondonDate, outMinor: Int64, runningMinor: Int64, payees: [String], isPayday: Bool) {
        self.date = date
        self.outMinor = outMinor
        self.runningMinor = runningMinor
        self.payees = payees
        self.isPayday = isPayday
    }
}

public struct FirstBounce: Codable, Hashable, Sendable {
    public var date: LondonDate
    public var payee: String
    public var amountNeededMinor: Int64
    public var isToday: Bool

    public init(date: LondonDate, payee: String, amountNeededMinor: Int64, isToday: Bool) {
        self.date = date
        self.payee = payee
        self.amountNeededMinor = amountNeededMinor
        self.isToday = isToday
    }
}

public struct TotalGap: Codable, Hashable, Sendable {
    public var baseMinor: Int64
    public var worstMinor: Int64

    public init(baseMinor: Int64, worstMinor: Int64) {
        self.baseMinor = baseMinor
        self.worstMinor = worstMinor
    }
}

public struct PotForecast: Codable, Hashable, Sendable {
    public var asOf: Date
    public var today: LondonDate
    public var payday: LondonDate
    public var watchedSpaceName: String
    public var potBalanceMinor: Int64
    public var items: [ForecastItem]
    public var days: [ForecastDay]
    public var firmBeforePaydayMinor: Int64
    public var firmOnPaydayMinor: Int64
    public var possibleMinor: Int64
    public var arrearsMinor: Int64
    public var baseMinor: Int64
    public var downsideMinor: Int64
    public var firstBounce: FirstBounce?
    public var totalGap: TotalGap
    public var adviceLine: String
    public var isStale: Bool

    public init(
        asOf: Date,
        today: LondonDate,
        payday: LondonDate,
        watchedSpaceName: String,
        potBalanceMinor: Int64,
        items: [ForecastItem],
        days: [ForecastDay],
        firmBeforePaydayMinor: Int64,
        firmOnPaydayMinor: Int64,
        possibleMinor: Int64,
        arrearsMinor: Int64,
        baseMinor: Int64,
        downsideMinor: Int64,
        firstBounce: FirstBounce?,
        totalGap: TotalGap,
        adviceLine: String,
        isStale: Bool = false
    ) {
        self.asOf = asOf
        self.today = today
        self.payday = payday
        self.watchedSpaceName = watchedSpaceName
        self.potBalanceMinor = potBalanceMinor
        self.items = items
        self.days = days
        self.firmBeforePaydayMinor = firmBeforePaydayMinor
        self.firmOnPaydayMinor = firmOnPaydayMinor
        self.possibleMinor = possibleMinor
        self.arrearsMinor = arrearsMinor
        self.baseMinor = baseMinor
        self.downsideMinor = downsideMinor
        self.firstBounce = firstBounce
        self.totalGap = totalGap
        self.adviceLine = adviceLine
        self.isStale = isStale
    }
}

public struct DeclinedItemSummary: Codable, Hashable, Sendable {
    public var feedItemUid: String
    public var date: LondonDate
    public var payee: String
    public var amountMinor: Int64
    public var status: FeedItemStatus
    public var source: String
    public var accountScope: String // "pot" or "main"
    public var isArrears: Bool
    public var note: String

    public init(
        feedItemUid: String,
        date: LondonDate,
        payee: String,
        amountMinor: Int64,
        status: FeedItemStatus,
        source: String,
        accountScope: String,
        isArrears: Bool,
        note: String
    ) {
        self.feedItemUid = feedItemUid
        self.date = date
        self.payee = payee
        self.amountMinor = amountMinor
        self.status = status
        self.source = source
        self.accountScope = accountScope
        self.isArrears = isArrears
        self.note = note
    }
}

public struct DeclinedAndRetryingReport: Codable, Hashable, Sendable {
    public var today: LondonDate
    public var potRetrying: [DeclinedItemSummary]
    public var potArrears: [DeclinedItemSummary]
    public var mainRetryingOrDeclinedDDSO: [DeclinedItemSummary]
    public var mainCardDeclines: [DeclinedItemSummary]

    public init(
        today: LondonDate,
        potRetrying: [DeclinedItemSummary],
        potArrears: [DeclinedItemSummary],
        mainRetryingOrDeclinedDDSO: [DeclinedItemSummary],
        mainCardDeclines: [DeclinedItemSummary]
    ) {
        self.today = today
        self.potRetrying = potRetrying
        self.potArrears = potArrears
        self.mainRetryingOrDeclinedDDSO = mainRetryingOrDeclinedDDSO
        self.mainCardDeclines = mainCardDeclines
    }
}

public struct WatchListEntry: Codable, Hashable, Sendable {
    public var category: String
    public var payee: String
    public var detail: String

    public init(category: String, payee: String, detail: String) {
        self.category = category
        self.payee = payee
        self.detail = detail
    }
}

public struct WatchListReport: Codable, Hashable, Sendable {
    public var asOf: LondonDate
    public var repeatBouncers: [WatchListEntry]
    public var mandateIssues: [WatchListEntry]
    public var recentMandateChanges: [WatchListEntry]
    public var possibleDuplicates: [WatchListEntry]

    public init(
        asOf: LondonDate,
        repeatBouncers: [WatchListEntry],
        mandateIssues: [WatchListEntry],
        recentMandateChanges: [WatchListEntry],
        possibleDuplicates: [WatchListEntry]
    ) {
        self.asOf = asOf
        self.repeatBouncers = repeatBouncers
        self.mandateIssues = mandateIssues
        self.recentMandateChanges = recentMandateChanges
        self.possibleDuplicates = possibleDuplicates
    }
}
