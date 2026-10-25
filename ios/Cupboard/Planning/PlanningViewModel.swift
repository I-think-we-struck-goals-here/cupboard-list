import Foundation
import SwiftUI

struct ReminderEditorContext: Identifiable {
    var id: String
    var value: PlanningReminder
    var baseRevision: Int?
    var isExisting: Bool
}

struct LeaveBookingEditorContext: Identifiable {
    var id: String
    var value: LeaveBooking
    var baseRevision: Int?
    var isExisting: Bool
}

struct LeaveSettingsEditorContext: Identifiable {
    var id: String
    var value: LeaveSettings
    var baseRevision: Int?
    var referenceDay: String?
}

@MainActor
final class PlanningViewModel: ObservableObject {
    @Published private(set) var records: [PlanningRecord] = []
    @Published private(set) var conflicts: [PlanningConflict] = []
    @Published private(set) var errorMessage: String?
    @Published var reminderEditor: ReminderEditorContext?
    @Published var bookingEditor: LeaveBookingEditorContext?
    @Published var settingsEditor: LeaveSettingsEditorContext?
    @Published var showsConflicts = false
    private var outbox: [QueuedPlanningCommand] = []
    private let store: PlanningStore
    private let syncEngine: PlanningSyncEngine
    private let deviceId: String
    private let deviceName: String
    private let isUITesting: Bool
    private var running = false
    private var saveSyncTask: Task<Void, Never>?
    let holidays: BankHolidayCatalog

    init(environment: AppEnvironment) {
        store = environment.planningStore
        syncEngine = environment.planningSyncEngine
        deviceId = environment.deviceId
        deviceName = environment.deviceName
        isUITesting = environment.isUITesting
        holidays = .bundled()
    }

    deinit { saveSyncTask?.cancel() }

    var today: String { isUITesting ? PlanningFixtures.today : PlanningDay.key(Date()) }
    func reminderRecords(for person: PlanningPerson) -> [PlanningRecord] {
        Self.reminderRecords(records, for: person)
    }
    nonisolated static func reminderRecords(_ records: [PlanningRecord], for person: PlanningPerson) -> [PlanningRecord] {
        records.filter {
            guard !$0.deleted else { return false }
            if case .reminder(let value) = $0.payload { return value.isVisible(to: person) }
            return false
        }.sorted {
            guard case .reminder(let first) = $0.payload, case .reminder(let second) = $1.payload else { return false }
            if first.dueDate != second.dueDate { return (first.dueDate ?? "9999") < (second.dueDate ?? "9999") }
            return first.title.localizedStandardCompare(second.title) == .orderedAscending
        }
    }
    var bookingRecords: [PlanningRecord] { records.filter { $0.kind == .leaveBooking } }
    var bookings: [LeaveBooking] { bookingRecords.compactMap { if case .booking(let value) = $0.payload { value } else { nil } } }
    func settingsRecord(for person: PlanningPerson) -> PlanningRecord? {
        records.first { if case .settings(let value) = $0.payload { value.person == person } else { false } }
    }
    func settings(for person: PlanningPerson) -> LeaveSettings? {
        guard let record = settingsRecord(for: person), case .settings(let value) = record.payload else { return nil }
        return value
    }
    func balance(for person: PlanningPerson, offset: Int = 0) -> LeaveBalance? {
        guard let settings = settings(for: person) else { return nil }
        return LeaveCalculator.balance(settings: settings, bookings: bookings, asOf: today, offset: offset, holidays: holidays)
    }

    func startVisible() async {
        await reload()
        await synchronise()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled else { return }
            await synchronise()
        }
    }

    func synchronise() async {
        guard !running else { return }
        running = true
        defer { running = false }
        do { try await syncEngine.synchronise() }
        catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        await reload()
    }

    func beginReminder(person: PlanningPerson, record: PlanningRecord? = nil) {
        let value: PlanningReminder
        if let record, case .reminder(let reminder) = record.payload { value = reminder }
        else { value = PlanningReminder(title: "", person: person, priority: .normal, completed: false) }
        reminderEditor = ReminderEditorContext(id: record?.id ?? UUID().uuidString.lowercased(), value: value,
                                              baseRevision: baseRevision(record), isExisting: record != nil)
    }

    func beginBooking(record: PlanningRecord? = nil) {
        let value: LeaveBooking
        if let record, case .booking(let booking) = record.payload { value = booking }
        else { value = LeaveBooking(title: "", people: [.zac, .adiba], startDate: today, endDate: today, halfDay: false) }
        bookingEditor = LeaveBookingEditorContext(id: record?.id ?? UUID().uuidString.lowercased(), value: value,
                                                 baseRevision: baseRevision(record), isExisting: record != nil)
    }

    func settingsContext(for person: PlanningPerson) -> LeaveSettingsEditorContext {
        let record = settingsRecord(for: person)
        return LeaveSettingsEditorContext(id: record?.id ?? "settings-\(person.rawValue)",
                                          value: settings(for: person) ?? .empty(for: person), baseRevision: baseRevision(record))
    }
    func beginSettings(person: PlanningPerson) { settingsEditor = settingsContext(for: person) }

    func saveReminder(_ context: ReminderEditorContext) async throws {
        var value = context.value
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.title.isEmpty, value.title.count <= 240 else { throw PlanningError.invalid("Enter a reminder, up to 240 characters.") }
        if let due = value.dueDate, PlanningDay.date(due) == nil || due < "1900-01-01" || due > "2200-12-31" {
            throw PlanningError.invalid("Choose a valid due date between 1900 and 2200.")
        }
        try await put(.reminder(value), id: context.id, base: context.baseRevision)
    }

    func toggleReminder(_ record: PlanningRecord) async {
        guard case .reminder(var value) = record.payload else { return }
        value.completed.toggle()
        do { try await put(.reminder(value), id: record.id, base: baseRevision(record)) }
        catch { errorMessage = error.localizedDescription }
    }

    func saveBooking(_ context: LeaveBookingEditorContext) async throws {
        var value = context.value
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.title.isEmpty { value.title = "Time off" }
        guard value.title.count <= 240, !value.people.isEmpty else { throw PlanningError.invalid("Choose who is off and keep the name under 240 characters.") }
        if value.isUndated {
            guard value.people.count == 1, let days = value.reservedDays, validDays(days), days > 0,
                  let year = value.reservedYearStart, PlanningDay.date(year) != nil,
                  year >= "1900-01-01", year <= "2200-12-31" else {
                throw PlanningError.invalid("Choose one person, a leave year and the days to reserve.")
            }
            value.endDate = nil
            value.halfDay = false
        } else {
            guard let start = value.startDate, let end = value.endDate,
                  PlanningDay.date(start) != nil, PlanningDay.date(end) != nil,
                  start >= "1900-01-01", end <= "2200-12-31", end >= start,
                  PlanningDay.days(from: start, through: end).count <= 366,
                  !value.halfDay || start == end else {
                throw PlanningError.invalid("Choose dates in order, up to a year. A half day must use one date.")
            }
            value.reservedDays = nil
            value.reservedYearStart = nil
            for person in value.people {
                guard let settings = settings(for: person) else { continue }
                let days = Set(LeaveCalculator.chargedDays(value, settings: settings, holidays: holidays).keys)
                let overlap = bookingRecords.contains { record in
                    guard record.id != context.id, case .booking(let other) = record.payload,
                          other.people.contains(person) else { return false }
                    return !days.isDisjoint(with: LeaveCalculator.chargedDays(other, settings: settings, holidays: holidays).keys)
                }
                if overlap { throw PlanningError.invalid("\(person.title) already has time off on these dates. Edit that booking instead.") }
            }
        }
        try await put(.booking(value), id: context.id, base: context.baseRevision)
    }

    func saveSettings(_ context: LeaveSettingsEditorContext) async throws {
        let value = context.value
        let reset = String(format: "2001-%02d-%02d", value.yearStartMonth, value.yearStartDay)
        guard validDays(value.annualDays), PlanningDay.date(reset) != nil,
              !value.workdays.isEmpty, value.workdays.allSatisfy({ (1...7).contains($0) }),
              Set(value.workdays).count == value.workdays.count,
              value.employer.count <= 160,
              value.allowanceOverrides.count <= 100, value.openingBalances.count <= 100,
              Set(value.allowanceOverrides.map(\.yearStart)).count == value.allowanceOverrides.count,
              Set(value.openingBalances.map(\.asOf)).count == value.openingBalances.count,
              value.allowanceOverrides.allSatisfy({ validDays($0.days) && PlanningDay.date($0.yearStart) != nil && $0.yearStart.suffix(6) == reset.suffix(6)
                  && $0.yearStart >= "1900-01-01" && $0.yearStart <= "2200-12-31" && ($0.note?.count ?? 0) <= 240 }),
              value.openingBalances.allSatisfy({ validDays($0.days) && validDays($0.bookedDaysIncluded ?? 0) && PlanningDay.date($0.asOf) != nil
                  && $0.asOf >= "1900-01-01" && $0.asOf <= "2200-12-31" }) else {
            throw PlanningError.invalid("Check the allowance, reset date and working days. Use whole or half days, up to 366.")
        }
        try await put(.settings(value), id: context.id, base: context.baseRevision)
    }

    func delete(id: String, kind: PlanningRecordKind, base: Int?) async throws {
        try await enqueue(PlanningCommand(deviceId: deviceId, deviceName: deviceName, kind: .delete,
                                          recordId: id, recordKind: kind, payload: nil, baseRevision: base))
    }

    func localSummary(for conflict: PlanningConflict) -> String {
        guard let command = outbox.last(where: { $0.command.recordId == conflict.recordId })?.command else { return "Your change" }
        return command.kind == .delete ? "Delete this item" : command.payload?.reviewDetails ?? "Your change"
    }
    func useLatest(_ conflict: PlanningConflict) async {
        do { try await store.useLatest(recordId: conflict.recordId); await reload() }
        catch { errorMessage = error.localizedDescription }
    }
    func retry(_ conflict: PlanningConflict) async {
        do { try await store.retryMyChange(recordId: conflict.recordId); await reload(); scheduleSync() }
        catch { errorMessage = error.localizedDescription }
    }

    private func validDays(_ days: Double) -> Bool { days.isFinite && days >= 0 && days <= 366 && days * 2 == (days * 2).rounded() }
    private func baseRevision(_ record: PlanningRecord?) -> Int? { record.flatMap { $0.revision > 0 ? $0.revision : nil } }
    private func put(_ payload: PlanningPayload, id: String, base: Int?) async throws {
        try await enqueue(PlanningCommand(deviceId: deviceId, deviceName: deviceName, recordId: id,
                                          recordKind: payload.kind, payload: payload, baseRevision: base))
    }
    private func enqueue(_ command: PlanningCommand) async throws {
        try await store.enqueue(command)
        await reload()
        scheduleSync()
    }
    private func reload() async {
        let state = await store.snapshot()
        records = state.projectedRecords
        outbox = state.outbox
        conflicts = state.conflicts
        errorMessage = state.lastIssue
    }
    private func scheduleSync() {
        saveSyncTask?.cancel()
        saveSyncTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await self?.synchronise()
        }
    }
}
