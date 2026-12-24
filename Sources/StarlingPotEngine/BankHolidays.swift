import Foundation

/// England & Wales bank holiday calendar backed by https://www.gov.uk/bank-holidays.json
/// with daily disk caching and a bundled 2025–2028 fallback list (§7.2 & §10).
public actor BankHolidayProvider {
    public static let govUKURL = URL(string: "https://www.gov.uk/bank-holidays.json")!

    /// Bundled England & Wales bank holidays (2025–2028) so payday/DD rolls work offline.
    public static let bundledEnglandWalesHolidays: Set<LondonDate> = {
        let isoDates = [
            // 2025
            "2025-01-01", "2025-04-18", "2025-04-21", "2025-05-05",
            "2025-05-26", "2025-08-25", "2025-12-25", "2025-12-26",
            // 2026
            "2026-01-01", "2026-04-03", "2026-04-06", "2026-05-04",
            "2026-05-25", "2026-08-31", "2026-12-25", "2026-12-28",
            // 2027
            "2027-01-01", "2027-03-26", "2027-03-29", "2027-05-03",
            "2027-05-31", "2027-08-30", "2027-12-27", "2027-12-28",
            // 2028
            "2028-01-03", "2028-04-14", "2028-04-17", "2028-05-01",
            "2028-05-29", "2028-08-28", "2028-12-25", "2028-12-26"
        ]
        return Set(isoDates.compactMap(LondonDate.init(isoString:)))
    }()

    private struct DiskCache: Codable {
        var fetchedAt: Date
        var dates: [String]
    }

    private struct GovUKPayload: Decodable {
        struct Division: Decodable {
            struct Event: Decodable {
                var date: String
            }
            var events: [Event]
        }
        var englandAndWales: Division

        enum CodingKeys: String, CodingKey {
            case englandAndWales = "england-and-wales"
        }
    }

    private let cacheURL: URL
    private let session: URLSession
    private var cachedSet: Set<LondonDate>?
    private var lastLoadedAt: Date?

    public init(cacheDirectory: URL? = nil) {
        let dir = cacheDirectory ?? {
            #if os(macOS)
            let fallbackDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            #else
            let fallbackDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            #endif
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fallbackDir
            return appSupport.appendingPathComponent("Emerald", isDirectory: true)
        }()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheURL = dir.appendingPathComponent("bank_holidays_ew.json")

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: cfg)
    }

    public func holidays() async -> Set<LondonDate> {
        if let cached = cachedSet, let at = lastLoadedAt, Date().timeIntervalSince(at) < 86_400 {
            return cached
        }

        // Check daily disk cache
        if let data = try? Data(contentsOf: cacheURL),
           let disk = try? JSONDecoder().decode(DiskCache.self, from: data),
           Date().timeIntervalSince(disk.fetchedAt) < 86_400 {
            let parsed = Set(disk.dates.compactMap(LondonDate.init(isoString:)))
            let merged = Self.bundledEnglandWalesHolidays.union(parsed)
            cachedSet = merged
            lastLoadedAt = disk.fetchedAt
            return merged
        }

        // Refresh from gov.uk with graceful fallback to bundled list
        do {
            let (data, response) = try await session.data(from: Self.govUKURL)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                let payload = try JSONDecoder().decode(GovUKPayload.self, from: data)
                let dates = payload.englandAndWales.events.map(\.date)
                let parsed = Set(dates.compactMap(LondonDate.init(isoString:)))
                let merged = Self.bundledEnglandWalesHolidays.union(parsed)
                let disk = DiskCache(fetchedAt: Date(), dates: dates)
                if let encoded = try? JSONEncoder().encode(disk) {
                    try? encoded.write(to: cacheURL, options: .atomic)
                }
                cachedSet = merged
                lastLoadedAt = Date()
                return merged
            }
        } catch {
            // Fall back silently to bundled bank holidays
        }

        cachedSet = Self.bundledEnglandWalesHolidays
        lastLoadedAt = Date()
        return Self.bundledEnglandWalesHolidays
    }
}

// MARK: - Working Day & Payday Pure Helpers

public enum UKCalendarRules {
    public static func isWorkingDay(_ date: LondonDate, holidays: Set<LondonDate>) -> Bool {
        !date.isWeekend && !holidays.contains(date)
    }

    public static func previousWorkingDay(onOrBefore date: LondonDate, holidays: Set<LondonDate>) -> LondonDate {
        var cur = date
        var guardCount = 0
        while !isWorkingDay(cur, holidays: holidays) && guardCount < 14 {
            cur = cur.addingDays(-1)
            guardCount += 1
        }
        return cur
    }

    public static func nextWorkingDay(onOrAfter date: LondonDate, holidays: Set<LondonDate>) -> LondonDate {
        var cur = date
        var guardCount = 0
        while !isWorkingDay(cur, holidays: holidays) && guardCount < 14 {
            cur = cur.addingDays(1)
            guardCount += 1
        }
        return cur
    }

    /// §10 Step 1: Take `paydayDay` (default 26) of this month. If weekend or England & Wales bank holiday,
    /// roll back to previous working day. If that date <= today, repeat for next month.
    public static func nextPayday(
        from today: LondonDate,
        paydayDay: Int = 26,
        holidays: Set<LondonDate>,
        override: LondonDate? = nil
    ) -> LondonDate {
        if let override, override > today {
            return override
        }
        let clampedThisMonth = LondonDate.clamped(year: today.year, month: today.month, day: paydayDay)
        let rolledThisMonth = previousWorkingDay(onOrBefore: clampedThisMonth, holidays: holidays)
        if rolledThisMonth > today {
            return rolledThisMonth
        }
        let (nextY, nextM) = today.nextMonth()
        let clampedNextMonth = LondonDate.clamped(year: nextY, month: nextM, day: paydayDay)
        return previousWorkingDay(onOrBefore: clampedNextMonth, holidays: holidays)
    }
}
