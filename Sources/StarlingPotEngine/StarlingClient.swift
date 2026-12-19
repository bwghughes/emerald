import Foundation
import os

public enum StarlingClientError: LocalizedError, Sendable {
    case missingToken
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case noAccountsFound
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            return "Starling Bank API token is not configured. Add your Personal Access Token in Emerald → Banking Bot Settings."
        case .invalidURL(let url):
            return "Invalid Starling API URL: \(url)"
        case .httpError(let code, let message):
            if code == 401 || code == 403 {
                return "Starling API authorization failed (HTTP \(code)). Check your Personal Access Token and read scopes (\(message))."
            }
            return "Starling API returned HTTP \(code): \(message)"
        case .noAccountsFound:
            return "No Starling Bank accounts were returned for this token."
        case .decodingError(let msg):
            return "Failed to decode Starling API response: \(msg)"
        }
    }
}

/// Strictly read-only Starling Bank API v2 client (§3 Principle 1, §7.1, §12).
/// Never exposes any transfer, payment creation, or mandate modification endpoints.
public actor StarlingClient {
    private static let logger = Logger(subsystem: "com.emerald.starling", category: "api")

    public let baseURL: String
    private let tokenProvider: @Sendable () -> String?
    private let session: URLSession

    private var cachedSnapshot: (key: String, snapshot: StarlingSnapshot)?
    private let snapshotTTLSeconds: TimeInterval

    public init(
        baseURL: String = "https://api.starlingbank.com/api/v2",
        snapshotTTLSeconds: TimeInterval = 60,
        tokenProvider: @escaping @Sendable () -> String?
    ) {
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.snapshotTTLSeconds = snapshotTTLSeconds
        self.tokenProvider = tokenProvider

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg)
    }

    public func invalidateCache() {
        cachedSnapshot = nil
    }

    // MARK: - High-Level Snapshot (Rate-Limit Friendly)

    public func fetchFullSnapshot(
        watchedSpaceName: String = "Monthly Bills",
        lookbackDays: Int = 120,
        forceRefresh: Bool = false
    ) async throws -> StarlingSnapshot {
        let cacheKey = "\(watchedSpaceName.lowercased())::\(lookbackDays)"
        if !forceRefresh,
           let cached = cachedSnapshot,
           cached.key == cacheKey,
           Date().timeIntervalSince(cached.snapshot.fetchedAt) < snapshotTTLSeconds {
            return cached.snapshot
        }

        let accounts = try await fetchAccounts()
        guard let account = accounts.first(where: { $0.accountType.uppercased() == "PRIMARY" }) ?? accounts.first else {
            throw StarlingClientError.noAccountsFound
        }

        async let balanceTask = fetchBalance(accountUid: account.accountUid)
        async let spacesTask = fetchSpaces(accountUid: account.accountUid)
        async let mandatesTask = fetchMandates(accountUid: account.accountUid)

        let sinceDate = Calendar(identifier: .gregorian).date(byAdding: .day, value: -max(1, lookbackDays), to: Date()) ?? Date()
        async let mainFeedTask = fetchFeedChanges(
            accountUid: account.accountUid,
            categoryUid: account.defaultCategory,
            changesSince: sinceDate
        )

        let balance = try await balanceTask
        let spaces = try await spacesTask
        let mandates = (try? await mandatesTask) ?? []
        let mainFeed = try await mainFeedTask

        let watchedSpace = spaces.first {
            $0.name.localizedCaseInsensitiveCompare(watchedSpaceName) == .orderedSame
        } ?? spaces.first {
            $0.name.localizedCaseInsensitiveContains(watchedSpaceName)
        }

        var potFeed: [StarlingFeedItem] = []
        var potStandingOrders: [StarlingStandingOrder] = []

        if let pot = watchedSpace {
            async let pfTask = fetchFeedChanges(
                accountUid: account.accountUid,
                categoryUid: pot.uid,
                changesSince: sinceDate
            )
            async let soTask = fetchStandingOrders(
                accountUid: account.accountUid,
                categoryUid: pot.uid
            )
            potFeed = (try? await pfTask) ?? []
            potStandingOrders = (try? await soTask) ?? []
        }

        let snapshot = StarlingSnapshot(
            fetchedAt: Date(),
            account: account,
            mainBalance: balance,
            spaces: spaces,
            watchedSpace: watchedSpace,
            mainFeed: mainFeed,
            potFeed: potFeed,
            mandates: mandates,
            potStandingOrders: potStandingOrders
        )
        cachedSnapshot = (cacheKey, snapshot)

        Self.logger.info(
            "Fetched Starling snapshot: spaces=\(spaces.count) mainFeed=\(mainFeed.count) potFeed=\(potFeed.count) mandates=\(mandates.count)"
        )
        return snapshot
    }

    // MARK: - Individual Read-Only Endpoints

    public func fetchTokenIdentity() async -> StarlingTokenIdentity? {
        struct IdentityDTO: Decodable {
            var permissions: [String]?
            var expiresAt: String?
        }
        guard let dto: IdentityDTO = try? await getJSON(path: "/identity/token") else {
            return nil
        }
        return StarlingTokenIdentity(permissions: dto.permissions ?? [], expiresAt: dto.expiresAt)
    }

    public func fetchAccounts() async throws -> [StarlingAccount] {
        struct AccountsWrapper: Decodable {
            struct AccountDTO: Decodable {
                var accountUid: String
                var accountType: String?
                var defaultCategory: String
                var currency: String?
                var name: String?
            }
            var accounts: [AccountDTO]
        }
        let res: AccountsWrapper = try await getJSON(path: "/accounts")
        return res.accounts.map {
            StarlingAccount(
                accountUid: $0.accountUid,
                accountType: $0.accountType ?? "PRIMARY",
                defaultCategory: $0.defaultCategory,
                currency: $0.currency ?? "GBP",
                name: $0.name ?? "Main Account"
            )
        }
    }

    public func fetchBalance(accountUid: String) async throws -> StarlingBalance {
        struct BalanceDTO: Decodable {
            struct Amount: Decodable {
                var currency: String?
                var minorUnits: Int64
            }
            var clearedBalance: Amount
            var effectiveBalance: Amount
            var pendingTransactions: Amount?
        }
        let dto: BalanceDTO = try await getJSON(path: "/accounts/\(accountUid)/balance")
        return StarlingBalance(
            clearedMinor: dto.clearedBalance.minorUnits,
            effectiveMinor: dto.effectiveBalance.minorUnits,
            pendingMinor: dto.pendingTransactions?.minorUnits ?? 0,
            currency: dto.effectiveBalance.currency ?? dto.clearedBalance.currency ?? "GBP",
            asOf: Date()
        )
    }

    public func fetchSpaces(accountUid: String) async throws -> [StarlingSpace] {
        struct SpacesWrapper: Decodable {
            struct Amount: Decodable {
                var currency: String?
                var minorUnits: Int64
            }
            struct SavingsGoalDTO: Decodable {
                var savingsGoalUid: String
                var name: String
                var totalSaved: Amount
                var target: Amount?
            }
            struct SpendingSpaceDTO: Decodable {
                var spaceUid: String
                var name: String
                var balance: Amount
            }
            var savingsGoals: [SavingsGoalDTO]?
            var spendingSpaces: [SpendingSpaceDTO]?
        }

        // Try /account/{uid}/spaces first (covers both savingsGoals & spendingSpaces), fallback to /savings-goals
        if let wrapper: SpacesWrapper = try? await getJSON(path: "/account/\(accountUid)/spaces") {
            var spaces: [StarlingSpace] = []
            for g in wrapper.savingsGoals ?? [] {
                spaces.append(StarlingSpace(
                    uid: g.savingsGoalUid,
                    name: g.name,
                    kind: .savingsGoal,
                    balanceMinor: g.totalSaved.minorUnits,
                    targetMinor: g.target?.minorUnits,
                    currency: g.totalSaved.currency ?? "GBP"
                ))
            }
            for s in wrapper.spendingSpaces ?? [] {
                spaces.append(StarlingSpace(
                    uid: s.spaceUid,
                    name: s.name,
                    kind: .spendingSpace,
                    balanceMinor: s.balance.minorUnits,
                    currency: s.balance.currency ?? "GBP"
                ))
            }
            return spaces
        }

        struct SavingsGoalsOnly: Decodable {
            struct Amount: Decodable {
                var currency: String?
                var minorUnits: Int64
            }
            struct GoalDTO: Decodable {
                var savingsGoalUid: String
                var name: String
                var totalSaved: Amount
                var target: Amount?
            }
            var savingsGoalList: [GoalDTO]?
        }
        let goals: SavingsGoalsOnly = try await getJSON(path: "/account/\(accountUid)/savings-goals")
        return (goals.savingsGoalList ?? []).map {
            StarlingSpace(
                uid: $0.savingsGoalUid,
                name: $0.name,
                kind: .savingsGoal,
                balanceMinor: $0.totalSaved.minorUnits,
                targetMinor: $0.target?.minorUnits,
                currency: $0.totalSaved.currency ?? "GBP"
            )
        }
    }

    public func fetchFeedChanges(
        accountUid: String,
        categoryUid: String,
        changesSince: Date
    ) async throws -> [StarlingFeedItem] {
        let iso = Self.formatISO(changesSince)
        let encoded = iso.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? iso
        let path = "/feed/account/\(accountUid)/category/\(categoryUid)?changesSince=\(encoded)"
        return try await decodeFeed(path: path, fallbackCategoryUid: categoryUid)
    }

    public func fetchMandates(accountUid: String) async throws -> [StarlingMandate] {
        struct MandatesWrapper: Decodable {
            struct Amount: Decodable {
                var minorUnits: Int64
            }
            struct LastPayment: Decodable {
                var lastDate: String?
                var lastAmount: Amount?
            }
            struct MandateDTO: Decodable {
                var uid: String
                var reference: String?
                var status: String?
                var originatorName: String?
                var categoryUid: String?
                var created: String?
                var cancelled: String?
                var lastPayment: LastPayment?
            }
            var mandates: [MandateDTO]
        }

        let res: MandatesWrapper
        if let accountScoped: MandatesWrapper = try? await getJSON(path: "/direct-debit/mandates/account/\(accountUid)") {
            res = accountScoped
        } else {
            res = try await getJSON(path: "/direct-debit/mandates")
        }

        return res.mandates.map { m in
            StarlingMandate(
                uid: m.uid,
                reference: m.reference ?? "",
                originatorName: m.originatorName ?? "Unknown Originator",
                status: m.status ?? "UNKNOWN",
                categoryUid: m.categoryUid,
                created: m.created.flatMap(Self.parseISO),
                cancelled: m.cancelled.flatMap(Self.parseISO),
                lastDate: m.lastPayment?.lastDate.flatMap(LondonDate.init(isoString:)),
                lastAmountMinor: m.lastPayment?.lastAmount?.minorUnits
            )
        }
    }

    public func fetchStandingOrders(accountUid: String, categoryUid: String) async throws -> [StarlingStandingOrder] {
        struct StandingOrdersWrapper: Decodable {
            struct Amount: Decodable {
                var currency: String?
                var minorUnits: Int64
            }
            struct OrderDTO: Decodable {
                var paymentOrderUid: String
                var amount: Amount
                var reference: String?
                var payeeName: String?
                var nextDate: String?
                var cancelledAt: String?
            }
            var standingOrders: [OrderDTO]
        }

        let res: StandingOrdersWrapper = try await getJSON(
            path: "/payments/local/account/\(accountUid)/category/\(categoryUid)/standing-orders"
        )
        return res.standingOrders.map { o in
            StarlingStandingOrder(
                paymentOrderUid: o.paymentOrderUid,
                categoryUid: categoryUid,
                reference: o.reference ?? "",
                payeeName: o.payeeName ?? o.reference ?? "Standing Order",
                amountMinor: o.amount.minorUnits,
                currency: o.amount.currency ?? "GBP",
                nextDate: o.nextDate.flatMap(LondonDate.init(isoString:)),
                cancelledAt: o.cancelledAt.flatMap(Self.parseISO)
            )
        }
    }

    // MARK: - HTTP Execution with 429 Backoff

    private func decodeFeed(path: String, fallbackCategoryUid: String) async throws -> [StarlingFeedItem] {
        struct FeedWrapper: Decodable {
            struct Amount: Decodable {
                var currency: String?
                var minorUnits: Int64
            }
            struct ItemDTO: Decodable {
                var feedItemUid: String
                var categoryUid: String?
                var amount: Amount
                var direction: String?
                var status: String?
                var source: String?
                var counterPartyName: String?
                var reference: String?
                var spendingCategory: String?
                var transactionTime: String?
                var updatedAt: String?
            }
            var feedItems: [ItemDTO]
        }

        let wrapper: FeedWrapper = try await getJSON(path: path)
        return wrapper.feedItems.compactMap { item in
            let txDate = item.transactionTime.flatMap(Self.parseISO)
                ?? item.updatedAt.flatMap(Self.parseISO)
                ?? Date()
            return StarlingFeedItem(
                feedItemUid: item.feedItemUid,
                categoryUid: item.categoryUid ?? fallbackCategoryUid,
                direction: FeedDirection(raw: item.direction),
                amountMinor: item.amount.minorUnits,
                currency: item.amount.currency ?? "GBP",
                status: FeedItemStatus(raw: item.status),
                source: item.source ?? "UNKNOWN",
                counterPartyName: item.counterPartyName ?? item.reference ?? "Unknown",
                reference: item.reference ?? "",
                spendingCategory: item.spendingCategory ?? "",
                transactionTime: txDate,
                updatedAt: item.updatedAt.flatMap(Self.parseISO)
            )
        }
    }

    private func getJSON<T: Decodable>(path: String, attempt: Int = 0) async throws -> T {
        guard let rawToken = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawToken.isEmpty else {
            throw StarlingClientError.missingToken
        }

        let fullString = baseURL + (path.hasPrefix("/") ? path : "/" + path)
        guard let url = URL(string: fullString) else {
            throw StarlingClientError.invalidURL(fullString)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(rawToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Emerald-PotWatch/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StarlingClientError.decodingError("Non-HTTP response")
        }

        // Handle 429 rate-limit backoff (§7.1)
        if http.statusCode == 429 && attempt < 2 {
            let retryAfter = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "2") ?? 2.0
            let clamped = min(max(0.5, retryAfter), 10.0)
            Self.logger.warning("Starling HTTP 429 on \(path, privacy: .public); backing off \(clamped)s")
            try await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
            return try await getJSON(path: path, attempt: attempt + 1)
        }

        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw StarlingClientError.httpError(statusCode: http.statusCode, message: String(bodyText.prefix(240)))
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw StarlingClientError.decodingError(error.localizedDescription)
        }
    }

    private static func formatISO(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private static func parseISO(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}
