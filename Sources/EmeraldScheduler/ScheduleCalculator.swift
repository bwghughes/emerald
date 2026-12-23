import Foundation

// MARK: - Next-Fire Schedule & 5-Field Cron Calculator

public enum ScheduleCalculator {
    /// Computes the next fire date strictly after `referenceDate` in the specified calendar.
    /// Returns `nil` for expired one-time tasks or invalid cron expressions.
    public static func nextRunDate(
        for schedule: TaskSchedule,
        after referenceDate: Date,
        lastRunAt: Date? = nil,
        calendar: Calendar = .current
    ) -> Date? {
        switch schedule.kind {
        case .once:
            if let lastRunAt, lastRunAt >= schedule.runAtDate.addingTimeInterval(-60) {
                return nil
            }
            return schedule.runAtDate > referenceDate ? schedule.runAtDate : nil

        case .interval:
            let step = TimeInterval(max(5, schedule.intervalMinutes) * 60)
            if let last = lastRunAt {
                var candidate = last.addingTimeInterval(step)
                if candidate <= referenceDate {
                    let elapsed = referenceDate.timeIntervalSince(last)
                    let jumps = floor(elapsed / step) + 1
                    candidate = last.addingTimeInterval(jumps * step)
                }
                return candidate
            }
            return referenceDate.addingTimeInterval(step)

        case .daily:
            var comps = DateComponents()
            comps.hour = schedule.hour
            comps.minute = schedule.minute
            comps.second = 0
            return calendar.nextDate(
                after: referenceDate,
                matching: comps,
                matchingPolicy: .nextTime,
                direction: .forward
            )

        case .weekdays:
            let weekdaySet: Set<Int> = [2, 3, 4, 5, 6] // Mon...Fri
            return nextMatchingWeekdayDate(
                allowedCalendarWeekdays: weekdaySet,
                hour: schedule.hour,
                minute: schedule.minute,
                after: referenceDate,
                calendar: calendar
            )

        case .weekly:
            let allowed = Set(schedule.weekdays.map(\.rawValue))
            let effective = allowed.isEmpty ? Set([Weekday.monday.rawValue]) : allowed
            return nextMatchingWeekdayDate(
                allowedCalendarWeekdays: effective,
                hour: schedule.hour,
                minute: schedule.minute,
                after: referenceDate,
                calendar: calendar
            )

        case .cron:
            guard let parsed = try? CronExpression(schedule.cronExpression) else {
                return nil
            }
            return parsed.nextDate(after: referenceDate, calendar: calendar)
        }
    }

    public static func validateCron(_ expression: String) -> String? {
        do {
            _ = try CronExpression(expression)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func nextMatchingWeekdayDate(
        allowedCalendarWeekdays: Set<Int>,
        hour: Int,
        minute: Int,
        after referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        comps.second = 0

        var cursor = referenceDate
        for _ in 0..<14 {
            guard let candidate = calendar.nextDate(
                after: cursor,
                matching: comps,
                matchingPolicy: .nextTime,
                direction: .forward
            ) else {
                return nil
            }
            let dow = calendar.component(.weekday, from: candidate)
            if allowedCalendarWeekdays.contains(dow) {
                return candidate
            }
            cursor = candidate
        }
        return nil
    }
}

// MARK: - Standard 5-Field Cron Parser (minute hour day-of-month month day-of-week)

public struct CronExpression: Sendable {
    public enum ParseError: LocalizedError, Sendable {
        case invalidFieldCount(Int)
        case invalidField(String, String)

        public var errorDescription: String? {
            switch self {
            case .invalidFieldCount(let n):
                return "Cron expression must have exactly 5 fields (min hour day month weekday); found \(n)."
            case .invalidField(let field, let detail):
                return "Invalid cron field '\(field)': \(detail)"
            }
        }
    }

    public let minutes: Set<Int>       // 0...59
    public let hours: Set<Int>         // 0...23
    public let daysOfMonth: Set<Int>   // 1...31
    public let months: Set<Int>        // 1...12
    public let daysOfWeek: Set<Int>    // 0...6 (0 = Sunday)
    public let dayOfMonthWildcard: Bool
    public let dayOfWeekWildcard: Bool

    public init(_ expression: String) throws {
        let parts = expression
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard parts.count == 5 else {
            throw ParseError.invalidFieldCount(parts.count)
        }

        self.minutes = try Self.parseField(parts[0], min: 0, max: 59)
        self.hours = try Self.parseField(parts[1], min: 0, max: 23)
        self.daysOfMonth = try Self.parseField(parts[2], min: 1, max: 31)
        self.months = try Self.parseField(parts[3], min: 1, max: 12)
        // Accept 7 as Sunday alias and normalize to 0
        let rawDOW = try Self.parseField(parts[4], min: 0, max: 7)
        self.daysOfWeek = Set(rawDOW.map { $0 == 7 ? 0 : $0 })
        self.dayOfMonthWildcard = parts[2] == "*"
        self.dayOfWeekWildcard = parts[4] == "*"
    }

    public func matches(date: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        guard let min = c.minute, let hr = c.hour, let dom = c.day, let mon = c.month, let calDOW = c.weekday else {
            return false
        }
        guard minutes.contains(min), hours.contains(hr), months.contains(mon) else {
            return false
        }
        let cronDOW = calDOW - 1 // Calendar: 1=Sun..7=Sat -> Cron: 0=Sun..6=Sat
        let domMatch = daysOfMonth.contains(dom)
        let dowMatch = daysOfWeek.contains(cronDOW)
        if !dayOfMonthWildcard && !dayOfWeekWildcard {
            return domMatch || dowMatch
        }
        return domMatch && dowMatch
    }

    /// Finds the next date matching this cron expression strictly after `referenceDate` (searches up to 2 years).
    public func nextDate(after referenceDate: Date, calendar: Calendar = .current) -> Date? {
        // Start at the beginning of the next whole minute
        var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: referenceDate)
        comps.second = 0
        guard let base = calendar.date(from: comps),
              var candidate = calendar.date(byAdding: .minute, value: 1, to: base) else {
            return nil
        }

        let maxLimit = calendar.date(byAdding: .year, value: 2, to: referenceDate) ?? referenceDate.addingTimeInterval(86400 * 730)

        while candidate <= maxLimit {
            let cur = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: candidate)
            guard let mon = cur.month, let dom = cur.day, let hr = cur.hour, let min = cur.minute, let calDOW = cur.weekday else {
                return nil
            }

            // Fast-forward by month
            if !months.contains(mon) {
                var nextMonthComps = DateComponents(year: cur.year, month: mon + 1, day: 1, hour: 0, minute: 0, second: 0)
                if mon == 12 {
                    nextMonthComps.year = (cur.year ?? 2026) + 1
                    nextMonthComps.month = 1
                }
                guard let next = calendar.date(from: nextMonthComps) else { return nil }
                candidate = next
                continue
            }

            // Fast-forward by day
            let cronDOW = calDOW - 1
            let dayOK: Bool = {
                if !dayOfMonthWildcard && !dayOfWeekWildcard {
                    return daysOfMonth.contains(dom) || daysOfWeek.contains(cronDOW)
                }
                return daysOfMonth.contains(dom) && daysOfWeek.contains(cronDOW)
            }()
            if !dayOK {
                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: candidate)) else {
                    return nil
                }
                candidate = nextDay
                continue
            }

            // Fast-forward by hour
            if !hours.contains(hr) {
                guard let nextHour = calendar.date(byAdding: .hour, value: 1, to: candidate) else { return nil }
                var resetMin = calendar.dateComponents([.year, .month, .day, .hour], from: nextHour)
                resetMin.minute = 0
                resetMin.second = 0
                guard let aligned = calendar.date(from: resetMin) else { return nil }
                candidate = aligned
                continue
            }

            // Check minute
            if minutes.contains(min) {
                return candidate
            }

            guard let nextMinute = calendar.date(byAdding: .minute, value: 1, to: candidate) else { return nil }
            candidate = nextMinute
        }
        return nil
    }

    private static func parseField(_ field: String, min minVal: Int, max maxVal: Int) throws -> Set<Int> {
        var result: Set<Int> = []
        let segments = field.split(separator: ",").map(String.init)
        guard !segments.isEmpty else {
            throw ParseError.invalidField(field, "empty segment")
        }

        for seg in segments {
            let stepParts = seg.split(separator: "/", maxSplits: 1).map(String.init)
            let rangePart = stepParts[0]
            let step: Int
            if stepParts.count == 2 {
                guard let s = Int(stepParts[1]), s > 0 else {
                    throw ParseError.invalidField(field, "invalid step '\(stepParts[1])'")
                }
                step = s
            } else {
                step = 1
            }

            let start: Int
            let end: Int
            if rangePart == "*" {
                start = minVal
                end = maxVal
            } else if rangePart.contains("-") {
                let bounds = rangePart.split(separator: "-", maxSplits: 1).map(String.init)
                guard bounds.count == 2,
                      let a = Int(bounds[0]), let b = Int(bounds[1]),
                      a >= minVal, b <= maxVal, a <= b else {
                    throw ParseError.invalidField(field, "invalid range '\(rangePart)'")
                }
                start = a
                end = b
            } else {
                guard let single = Int(rangePart), single >= minVal, single <= maxVal else {
                    throw ParseError.invalidField(field, "value '\(rangePart)' out of bounds \(minVal)...\(maxVal)")
                }
                start = single
                end = stepParts.count == 2 ? maxVal : single
            }

            var v = start
            while v <= end {
                result.insert(v)
                v += step
            }
        }
        return result
    }
}
