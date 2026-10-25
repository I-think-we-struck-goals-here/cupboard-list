import Foundation

enum PlanningDay {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/London")!
        value.locale = Locale(identifier: "en_GB")
        value.firstWeekday = 2
        return value
    }
    static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard key.count == 10, parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              self.key(date) == key else { return nil }
        return date
    }
    static func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    static func add(_ days: Int, to key: String) -> String {
        guard let date = date(key), let result = calendar.date(byAdding: .day, value: days, to: date) else { return key }
        return self.key(result)
    }
    static func days(from start: String, through end: String) -> [String] {
        guard date(start) != nil, date(end) != nil, end >= start else { return [] }
        var keys: [String] = []
        var cursor = start
        while cursor <= end && keys.count < 740 {
            keys.append(cursor)
            cursor = add(1, to: cursor)
        }
        return keys
    }
    static func isoWeekday(_ key: String) -> Int {
        guard let date = date(key) else { return 0 }
        return (calendar.component(.weekday, from: date) + 5) % 7 + 1
    }
    static func short(_ key: String, year: Bool = false) -> String {
        guard let date = date(key) else { return key }
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = calendar.timeZone
        f.dateFormat = year ? "d MMM yyyy" : "d MMM"
        return f.string(from: date)
    }
    static func number(_ days: Double) -> String {
        days == days.rounded() ? String(format: "%.0f", days) : String(format: "%.1f", days)
    }
}

struct BankHolidayCatalog: Sendable {
    struct Event: Codable, Equatable, Sendable {
        var title: String
        var date: String
    }
    private struct Division: Decodable { var events: [Event] }
    var events: [String: [Event]]

    init(data: Data) throws {
        events = try JSONDecoder().decode([String: Division].self, from: data).mapValues(\.events)
    }
    init(events: [String: [Event]]) { self.events = events }
    static func bundled() -> Self {
        guard let url = Bundle.main.url(forResource: "bank-holidays", withExtension: "json"),
              let data = try? Data(contentsOf: url), let catalog = try? Self(data: data) else {
            return Self(events: [:])
        }
        return catalog
    }
    func dates(for region: BankHolidayRegion) -> Set<String> {
        Set((events[region.rawValue] ?? []).map(\.date))
    }
    func knows(year: Int, region: BankHolidayRegion) -> Bool {
        (events[region.rawValue] ?? []).contains { $0.date.hasPrefix("\(year)-") }
    }
    func next(region: BankHolidayRegion, from day: String) -> Event? {
        events[region.rawValue]?.filter { $0.date >= day }.min { $0.date < $1.date }
    }
}

struct LeaveYear: Equatable, Sendable {
    var start: String
    var end: String
    var next: String
    static func containing(_ day: String, settings: LeaveSettings, offset: Int = 0) -> Self {
        let calendarYear = Int(day.prefix(4)) ?? 2026
        let suffix = String(format: "-%02d-%02d", settings.yearStartMonth, settings.yearStartDay)
        let anchor = "\(calendarYear)\(suffix)"
        let year = calendarYear - (day < anchor ? 1 : 0) + offset
        let start = "\(year)\(suffix)"
        let next = "\(year + 1)\(suffix)"
        return Self(start: start, end: PlanningDay.add(-1, to: next), next: next)
    }
}

struct LeaveBalance: Sendable {
    var year: LeaveYear
    var allowance: Double
    var opening: LeaveOpeningBalance?
    var taken: Double
    var booked: Double
    var undated: Double
    var bankHolidays: Double
    var left: Double
    var estimated: Bool
    var warning: String?
    var allowanceNote: String?
}

enum LeaveCalculator {
    static func chargedDays(_ booking: LeaveBooking, settings: LeaveSettings, holidays: BankHolidayCatalog) -> [String: Double] {
        guard let start = booking.startDate, let end = booking.endDate else { return [:] }
        let bankHolidays = holidays.dates(for: settings.bankHolidayRegion)
        return Dictionary(uniqueKeysWithValues: PlanningDay.days(from: start, through: end).compactMap { day in
            guard settings.workdays.contains(PlanningDay.isoWeekday(day)), !bankHolidays.contains(day) else { return nil }
            return (day, booking.halfDay ? 0.5 : 1.0)
        })
    }

    static func cost(_ booking: LeaveBooking, settings: LeaveSettings, holidays: BankHolidayCatalog) -> Double {
        if booking.isUndated { return booking.reservedDays ?? 0 }
        return chargedDays(booking, settings: settings, holidays: holidays).values.reduce(0, +)
    }

    static func warning(from start: String, through end: String, settings: LeaveSettings, holidays: BankHolidayCatalog) -> String? {
        guard let first = Int(start.prefix(4)), let last = Int(end.prefix(4)), last >= first else { return nil }
        let missing = (first...last).filter { !holidays.knows(year: $0, region: settings.bankHolidayRegion) }
        return missing.isEmpty ? nil : "Bank holidays for \(missing.map(String.init).joined(separator: ", ")) are not published here yet. Days may change."
    }

    static func balance(settings: LeaveSettings, bookings: [LeaveBooking], asOf: String,
                        offset: Int = 0, holidays: BankHolidayCatalog) -> LeaveBalance {
        let year = LeaveYear.containing(asOf, settings: settings, offset: offset)
        let override = settings.allowanceOverrides.last { $0.yearStart == year.start }
        let allowance = override?.days ?? settings.annualDays
        let opening = settings.openingBalances.filter {
            $0.asOf >= year.start && $0.asOf <= year.end && $0.asOf <= asOf
        }.max { $0.asOf < $1.asOf }
        let countFrom = opening?.asOf ?? year.start
        var union: [String: Double] = [:]
        var undated = 0.0
        for booking in bookings where booking.people.contains(settings.person) {
            if booking.isUndated, booking.reservedYearStart == year.start {
                undated += booking.reservedDays ?? 0
            }
            for (day, amount) in chargedDays(booking, settings: settings, holidays: holidays)
                where day >= countFrom && day <= year.end {
                union[day] = max(union[day] ?? 0, amount)
            }
        }
        let taken = union.filter { $0.key < asOf }.values.reduce(0, +)
        let booked = union.filter { $0.key >= asOf }.values.reduce(0, +)
        let bank = settings.bankHolidaysExtra ? 0 : Double(holidays.dates(for: settings.bankHolidayRegion).filter {
            $0 >= countFrom && $0 <= year.end && settings.workdays.contains(PlanningDay.isoWeekday($0))
        }.count)
        let warning = warning(from: year.start, through: year.end, settings: settings, holidays: holidays)
        return LeaveBalance(year: year, allowance: allowance, opening: opening, taken: taken, booked: booked,
                            undated: undated, bankHolidays: bank,
                            left: (opening.map { $0.days + ($0.bookedDaysIncluded ?? 0) } ?? allowance) - taken - booked - undated - bank,
                            estimated: override?.estimated == true || opening?.estimated == true || warning != nil,
                            warning: warning, allowanceNote: override?.note)
    }
}
