import Foundation

enum PlanningFixtures {
    // Synthetic UI examples. Production always starts from the shared server.
    static let today = "2026-10-25"
    static var settings: [LeaveSettings] {
        [LeaveSettings(person: .zac, employer: "Example employer", annualDays: 30, yearStartMonth: 9, yearStartDay: 1,
                       workdays: [1, 2, 3, 4, 5], bankHolidayRegion: .englandAndWales, bankHolidaysExtra: true,
                       allowanceOverrides: [LeaveAllowanceOverride(yearStart: "2026-09-01", days: 28, estimated: true)], openingBalances: []),
         LeaveSettings(person: .adiba, employer: "Example employer", annualDays: 26, yearStartMonth: 1, yearStartDay: 1,
                       workdays: [1, 2, 3, 4, 5], bankHolidayRegion: .englandAndWales, bankHolidaysExtra: true,
                       allowanceOverrides: [LeaveAllowanceOverride(yearStart: "2027-01-01", days: 29, estimated: false, note: "Includes 3 days carried over")],
                       openingBalances: [LeaveOpeningBalance(asOf: today, days: 6, estimated: false, bookedDaysIncluded: 5)])]
    }
    static var bookings: [LeaveBooking] {
        [LeaveBooking(title: "Winter break", people: [.zac, .adiba], startDate: "2026-12-07", endDate: "2026-12-11", halfDay: false),
         LeaveBooking(title: "Year-end trip", people: [.zac, .adiba], startDate: "2026-12-29", endDate: "2027-01-15", halfDay: false),
         LeaveBooking(title: "Summer event", people: [.zac, .adiba], startDate: "2027-06-23", endDate: "2027-06-25", halfDay: false),
         LeaveBooking(title: "Reserved day", people: [.zac], halfDay: false, reservedDays: 1, reservedYearStart: "2026-09-01")]
    }
    static var records: [PlanningRecord] {
        var records = settings.map { PlanningRecord(id: "settings-\($0.person.rawValue)", payload: .settings($0), revision: 1) }
        records += bookings.enumerated().map { PlanningRecord(id: "fixture-leave-\($0.offset)", payload: .booking($0.element), revision: 1) }
        let reminders: [PlanningReminder] = [
            .init(title: "Renew car insurance", person: .zac, priority: .high, completed: false, dueDate: "2026-10-26"),
            .init(title: "Book dentist", person: .zac, priority: .high, completed: false, dueDate: "2026-10-30"),
            .init(title: "Return parcel", person: .zac, priority: .normal, completed: false, dueDate: "2026-10-27"),
            .init(title: "Book haircut", person: .zac, priority: .normal, completed: false),
            .init(title: "Look at weekend breaks", person: .zac, priority: .low, completed: false),
            .init(title: "Pay window cleaner", person: .zac, priority: .normal, completed: true),
            .init(title: "Collect prescription", person: .adiba, priority: .high, completed: false, dueDate: "2026-10-26"),
            .init(title: "Book eye test", person: .adiba, priority: .normal, completed: false),
            .init(title: "Send birthday card", person: .adiba, priority: .normal, completed: false, dueDate: "2026-10-28"),
            .init(title: "Choose a book for holiday", person: .adiba, priority: .low, completed: false),
            .init(title: "Collect parcel", person: .adiba, priority: .normal, completed: true)
        ]
        records += reminders.enumerated().map { PlanningRecord(id: "fixture-reminder-\($0.offset)", payload: .reminder($0.element), revision: 1) }
        return records
    }
}

actor FixturePlanningAPI: PlanningAPI {
    private var records: [PlanningRecord]
    private var revision: Int
    private var results: [String: PlanningCommandResult] = [:]
    private let isOffline: Bool

    init(records: [PlanningRecord] = PlanningFixtures.records, isOffline: Bool = false) {
        self.records = records
        revision = records.map(\.revision).max() ?? 0
        self.isOffline = isOffline
    }
    func fetch() throws -> PlanningSnapshot {
        if isOffline { throw URLError(.notConnectedToInternet) }
        return PlanningSnapshot(revision: revision, records: records, serverTime: ISO8601DateFormatter().string(from: Date()))
    }
    func send(_ command: PlanningCommand) throws -> PlanningCommandResult {
        if isOffline { throw URLError(.notConnectedToInternet) }
        if let previous = results[command.id] { return previous }
        let current = records.first { $0.id == command.recordId }
        guard current?.revision == command.baseRevision, current?.deleted != true else {
            let result = PlanningCommandResult(status: .conflict, revision: revision, record: current)
            results[command.id] = result
            return result
        }
        revision += 1
        guard let payload = command.payload ?? current?.payload else { throw PlanningError.invalid("Missing planning content.") }
        let record = PlanningRecord(id: command.recordId, payload: payload, revision: revision, deleted: command.kind == .delete)
        records.removeAll { $0.id == record.id }
        records.append(record)
        let result = PlanningCommandResult(status: .accepted, revision: revision, record: record)
        results[command.id] = result
        return result
    }
}
