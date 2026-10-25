import Foundation

enum PlanningPerson: String, Codable, CaseIterable, Identifiable, Sendable {
    case zac, adiba
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum ReminderPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case high, normal, low
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum ReminderAssignee: String, CaseIterable, Identifiable, Sendable {
    case zac, adiba, both
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct PlanningReminder: Codable, Equatable, Sendable {
    var title: String
    var person: PlanningPerson
    var priority: ReminderPriority
    var completed: Bool
    var dueDate: String?
    var shared: Bool

    var assignee: ReminderAssignee {
        get { shared ? .both : (person == .zac ? .zac : .adiba) }
        set {
            switch newValue {
            case .both:
                shared = true
            case .zac:
                person = .zac
                shared = false
            case .adiba:
                person = .adiba
                shared = false
            }
        }
    }

    func isVisible(to person: PlanningPerson) -> Bool { shared || self.person == person }

    init(title: String, person: PlanningPerson, priority: ReminderPriority, completed: Bool,
         dueDate: String? = nil, shared: Bool = false) {
        self.title = title
        self.person = person
        self.priority = priority
        self.completed = completed
        self.dueDate = dueDate
        self.shared = shared
    }

    private enum CodingKeys: String, CodingKey { case title, person, priority, completed, dueDate, shared }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        person = try c.decode(PlanningPerson.self, forKey: .person)
        priority = try c.decode(ReminderPriority.self, forKey: .priority)
        completed = try c.decode(Bool.self, forKey: .completed)
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(person, forKey: .person)
        try c.encode(priority, forKey: .priority)
        try c.encode(completed, forKey: .completed)
        try c.encode(dueDate, forKey: .dueDate)
        try c.encode(shared, forKey: .shared)
    }
}

enum BankHolidayRegion: String, Codable, CaseIterable, Identifiable, Sendable {
    case englandAndWales = "england-and-wales"
    case scotland
    case northernIreland = "northern-ireland"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .englandAndWales: "England & Wales"
        case .scotland: "Scotland"
        case .northernIreland: "Northern Ireland"
        }
    }
}

struct LeaveAllowanceOverride: Codable, Equatable, Sendable {
    var yearStart: String
    var days: Double
    var estimated: Bool
    var note: String?
}

struct LeaveOpeningBalance: Codable, Equatable, Sendable {
    var asOf: String
    var days: Double
    var estimated: Bool
    var bookedDaysIncluded: Double?
}

struct LeaveSettings: Codable, Equatable, Sendable {
    var person: PlanningPerson
    var employer: String
    var annualDays: Double
    var yearStartMonth: Int
    var yearStartDay: Int
    var workdays: [Int]
    var bankHolidayRegion: BankHolidayRegion
    var bankHolidaysExtra: Bool
    var allowanceOverrides: [LeaveAllowanceOverride]
    var openingBalances: [LeaveOpeningBalance]

    static func empty(for person: PlanningPerson) -> Self {
        Self(person: person, employer: "", annualDays: 0, yearStartMonth: 1, yearStartDay: 1,
             workdays: [1, 2, 3, 4, 5], bankHolidayRegion: .englandAndWales,
             bankHolidaysExtra: true, allowanceOverrides: [], openingBalances: [])
    }
}

struct LeaveBooking: Codable, Equatable, Sendable {
    var title: String
    var people: [PlanningPerson]
    var startDate: String?
    var endDate: String?
    var halfDay: Bool
    var reservedDays: Double?
    var reservedYearStart: String?
    var isUndated: Bool { startDate == nil }

    private enum CodingKeys: String, CodingKey {
        case title, people, startDate, endDate, halfDay, reservedDays, reservedYearStart
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(people, forKey: .people)
        try c.encode(startDate, forKey: .startDate)
        try c.encode(endDate, forKey: .endDate)
        try c.encode(halfDay, forKey: .halfDay)
        try c.encode(reservedDays, forKey: .reservedDays)
        try c.encode(reservedYearStart, forKey: .reservedYearStart)
    }
}

enum PlanningRecordKind: String, Codable, Sendable {
    case reminder, leaveSettings, leaveBooking
}

enum PlanningPayload: Equatable, Sendable {
    case reminder(PlanningReminder)
    case settings(LeaveSettings)
    case booking(LeaveBooking)

    var kind: PlanningRecordKind {
        switch self {
        case .reminder: .reminder
        case .settings: .leaveSettings
        case .booking: .leaveBooking
        }
    }

    init(kind: PlanningRecordKind, from decoder: Decoder) throws {
        switch kind {
        case .reminder: self = .reminder(try PlanningReminder(from: decoder))
        case .leaveSettings: self = .settings(try LeaveSettings(from: decoder))
        case .leaveBooking: self = .booking(try LeaveBooking(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .reminder(let value): try value.encode(to: encoder)
        case .settings(let value): try value.encode(to: encoder)
        case .booking(let value): try value.encode(to: encoder)
        }
    }

    var summary: String {
        switch self {
        case .reminder(let value): "\(value.title) · \(value.assignee.title) · \(value.completed ? "Completed" : value.priority.title)"
        case .settings(let value): "\(value.person.title) · \(PlanningDay.number(value.annualDays)) days a year"
        case .booking(let value): "\(value.title.isEmpty ? "Time off" : value.title) · \(value.people.map(\.title).joined(separator: " & ")) · \(value.startDate.map { PlanningDay.short($0) } ?? "Dates to decide")"
        }
    }

    var reviewDetails: String {
        switch self {
        case .reminder(let value):
            return [value.title, "\(value.assignee.title) · \(value.priority.title) priority",
                    value.completed ? "Completed" : "Not completed",
                    value.dueDate.map { "Due \(PlanningDay.short($0, year: true))" } ?? "No due date"].joined(separator: "\n")
        case .booking(let value):
            var lines = [value.title.isEmpty ? "Time off" : value.title, value.people.map(\.title).joined(separator: " & ")]
            if let start = value.startDate, let end = value.endDate {
                lines.append("\(PlanningDay.short(start, year: true)) to \(PlanningDay.short(end, year: true))")
                lines.append(value.halfDay ? "Half day" : "Full days")
            } else {
                lines.append("\(PlanningDay.number(value.reservedDays ?? 0)) days reserved, dates to decide")
                if let year = value.reservedYearStart { lines.append("Leave year from \(PlanningDay.short(year, year: true))") }
            }
            return lines.joined(separator: "\n")
        case .settings(let value):
            var lines = ["\(value.person.title)\(value.employer.isEmpty ? "" : " · \(value.employer)")",
                         "\(PlanningDay.number(value.annualDays)) annual days · year starts \(value.yearStartDay)/\(value.yearStartMonth)",
                         "Working days: \(value.workdays.sorted().map { ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][max(0, min($0 - 1, 6))] }.joined(separator: ", "))",
                         "\(value.bankHolidayRegion.title) · bank holidays \(value.bankHolidaysExtra ? "on top" : "included")"]
            lines += value.allowanceOverrides.map { "From \(PlanningDay.short($0.yearStart, year: true)): \(PlanningDay.number($0.days)) days\($0.estimated ? " (estimated)" : "")\($0.note.map { " · \($0)" } ?? "")" }
            lines += value.openingBalances.map { "At \(PlanningDay.short($0.asOf, year: true)): \(PlanningDay.number($0.days)) remaining\($0.estimated ? " (estimated)" : ""), \(PlanningDay.number($0.bookedDaysIncluded ?? 0)) already-booked days included" }
            return lines.joined(separator: "\n")
        }
    }
}

struct PlanningRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var kind: PlanningRecordKind
    var payload: PlanningPayload
    var revision: Int
    var deleted: Bool

    init(id: String, payload: PlanningPayload, revision: Int = 0, deleted: Bool = false) {
        self.id = id
        kind = payload.kind
        self.payload = payload
        self.revision = revision
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey { case id, kind, payload, revision, deleted }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(PlanningRecordKind.self, forKey: .kind)
        payload = try PlanningPayload(kind: kind, from: container.superDecoder(forKey: .payload))
        revision = try container.decode(Int.self, forKey: .revision)
        deleted = try container.decode(Bool.self, forKey: .deleted)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try payload.encode(to: container.superEncoder(forKey: .payload))
        try container.encode(revision, forKey: .revision)
        try container.encode(deleted, forKey: .deleted)
    }
}

enum PlanningCommandKind: String, Codable, Sendable { case put, delete }

struct PlanningCommand: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var deviceId: String
    var deviceName: String
    var kind: PlanningCommandKind
    var recordId: String
    var recordKind: PlanningRecordKind
    var payload: PlanningPayload?
    var baseRevision: Int?
    var createdAt: String

    init(deviceId: String, deviceName: String, kind: PlanningCommandKind = .put,
         recordId: String, recordKind: PlanningRecordKind, payload: PlanningPayload?, baseRevision: Int?) {
        id = UUID().uuidString.lowercased()
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.kind = kind
        self.recordId = recordId
        self.recordKind = recordKind
        self.payload = payload
        self.baseRevision = baseRevision
        createdAt = ISO8601DateFormatter().string(from: Date())
    }

    private enum CodingKeys: String, CodingKey {
        case id, deviceId, deviceName, kind, recordId, recordKind, payload, baseRevision, createdAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        deviceId = try c.decode(String.self, forKey: .deviceId)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        kind = try c.decode(PlanningCommandKind.self, forKey: .kind)
        recordId = try c.decode(String.self, forKey: .recordId)
        recordKind = try c.decode(PlanningRecordKind.self, forKey: .recordKind)
        if c.contains(.payload), try !c.decodeNil(forKey: .payload) {
            payload = try PlanningPayload(kind: recordKind, from: c.superDecoder(forKey: .payload))
        } else { payload = nil }
        baseRevision = try c.decodeIfPresent(Int.self, forKey: .baseRevision)
        createdAt = try c.decode(String.self, forKey: .createdAt)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(deviceId, forKey: .deviceId)
        try c.encode(deviceName, forKey: .deviceName)
        try c.encode(kind, forKey: .kind)
        try c.encode(recordId, forKey: .recordId)
        try c.encode(recordKind, forKey: .recordKind)
        if let payload { try payload.encode(to: c.superEncoder(forKey: .payload)) }
        try c.encodeIfPresent(baseRevision, forKey: .baseRevision)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

struct PlanningSnapshot: Codable, Sendable {
    var revision: Int
    var records: [PlanningRecord]
    var serverTime: String
}

struct PlanningCommandResult: Codable, Sendable {
    enum Status: String, Codable, Sendable { case accepted, conflict }
    var status: Status
    var revision: Int
    var record: PlanningRecord?
}

enum PlanningError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}
