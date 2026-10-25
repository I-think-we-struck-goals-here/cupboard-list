import Foundation
import XCTest
@testable import Cupboard

@MainActor
final class PlanningTests: XCTestCase {
    private var holidays: BankHolidayCatalog {
        let dates = ["2026-01-01", "2026-04-03", "2026-04-06", "2026-05-04", "2026-05-25", "2026-08-31", "2026-12-25", "2026-12-28",
                     "2027-01-01", "2027-03-26", "2027-03-29", "2027-05-03", "2027-05-31", "2027-08-30", "2027-12-27", "2027-12-28"]
        return BankHolidayCatalog(events: ["england-and-wales": dates.map { .init(title: "Bank holiday", date: $0) }])
    }

    func testSyntheticBoundaryBalancesAndSeparateLeaveYears() {
        let settings = PlanningFixtures.settings
        let first = LeaveCalculator.balance(settings: settings[0], bookings: PlanningFixtures.bookings,
                                            asOf: PlanningFixtures.today, holidays: holidays)
        let second = LeaveCalculator.balance(settings: settings[1], bookings: PlanningFixtures.bookings,
                                             asOf: PlanningFixtures.today, holidays: holidays)
        let next = LeaveCalculator.balance(settings: settings[1], bookings: PlanningFixtures.bookings,
                                           asOf: PlanningFixtures.today, offset: 1, holidays: holidays)
        let reset = LeaveCalculator.balance(settings: settings[0], bookings: PlanningFixtures.bookings,
                                            asOf: PlanningFixtures.today, offset: 1, holidays: holidays)
        XCTAssertEqual(first.left, 6)
        XCTAssertTrue(first.estimated)
        XCTAssertEqual(second.left, 3)
        XCTAssertFalse(second.estimated)
        XCTAssertEqual(next.left, 16)
        XCTAssertEqual(next.allowance, 29)
        XCTAssertEqual(next.allowanceNote, "Includes 3 days carried over")
        XCTAssertEqual(reset.allowance, 30)
        XCTAssertEqual(reset.left, 30)
        XCTAssertEqual(first.year.start, "2026-09-01")
        XCTAssertEqual(second.year.start, "2026-01-01")
    }

    func testCrossCalendarYearTripSplitsThreeAndTenExcludingNewYear() {
        let booking = PlanningFixtures.bookings[1]
        let settings = PlanningFixtures.settings[1]
        let charged = LeaveCalculator.chargedDays(booking, settings: settings, holidays: holidays)
        XCTAssertEqual(charged.filter { $0.key.hasPrefix("2026-") }.values.reduce(0, +), 3)
        XCTAssertEqual(charged.filter { $0.key.hasPrefix("2027-") }.values.reduce(0, +), 10)
        XCTAssertNil(charged["2027-01-01"])
        XCTAssertEqual(LeaveCalculator.cost(booking, settings: settings, holidays: holidays), 13)
    }

    func testOpeningBalanceIsRemainingNotInventedHistoricalLeave() {
        var settings = PlanningFixtures.settings[1]
        settings.annualDays = 27
        settings.allowanceOverrides = []
        settings.openingBalances = [.init(asOf: PlanningFixtures.today, days: 12, estimated: true)]
        let old = LeaveBooking(title: "Earlier example", people: [.adiba], startDate: "2026-07-06", endDate: "2026-07-10", halfDay: false)
        let balance = LeaveCalculator.balance(settings: settings, bookings: PlanningFixtures.bookings + [old],
                                              asOf: PlanningFixtures.today, holidays: holidays)
        XCTAssertEqual(balance.opening?.days, 12)
        XCTAssertEqual(balance.taken, 0)
        XCTAssertEqual(balance.booked, 8)
        XCTAssertEqual(balance.left, 4)
    }

    func testConfirmedNetBalanceAddsBackAlreadyDeductedBookingsOnce() {
        let settings = PlanningFixtures.settings[1]
        let balance = LeaveCalculator.balance(settings: settings, bookings: PlanningFixtures.bookings,
                                              asOf: PlanningFixtures.today, holidays: holidays)
        XCTAssertEqual(balance.opening?.days, 6)
        XCTAssertEqual(balance.opening?.bookedDaysIncluded, 5)
        XCTAssertEqual(balance.booked, 8)
        XCTAssertEqual(balance.left, 3)
    }

    func testHalfDaysAndOverlapsAreNotDoubleCounted() {
        let half = LeaveBooking(title: "Half day", people: [.zac], startDate: "2026-11-02", endDate: "2026-11-02", halfDay: true)
        let full = LeaveBooking(title: "Day", people: [.zac], startDate: "2026-11-02", endDate: "2026-11-02", halfDay: false)
        let settings = PlanningFixtures.settings[0]
        XCTAssertEqual(LeaveCalculator.cost(half, settings: settings, holidays: holidays), 0.5)
        let balance = LeaveCalculator.balance(settings: settings, bookings: [half, full], asOf: PlanningFixtures.today, holidays: holidays)
        XCTAssertEqual(balance.booked, 1)
        XCTAssertEqual(balance.left, 27)
    }

    func testUndatedReservationOnlyChargesItsChosenYear() {
        let reservation = PlanningFixtures.bookings[3]
        let settings = PlanningFixtures.settings[0]
        let current = LeaveCalculator.balance(settings: settings, bookings: [reservation], asOf: PlanningFixtures.today, holidays: holidays)
        let next = LeaveCalculator.balance(settings: settings, bookings: [reservation], asOf: PlanningFixtures.today, offset: 1, holidays: holidays)
        XCTAssertEqual(current.undated, 1)
        XCTAssertEqual(current.left, 27)
        XCTAssertEqual(next.undated, 0)
        XCTAssertEqual(next.left, 30)
    }

    func testIncludedBankHolidaysReserveAllowanceWithoutDoubleChargingTrip() {
        var settings = LeaveSettings.empty(for: .zac)
        settings.annualDays = 30
        settings.bankHolidaysExtra = false
        let booking = LeaveBooking(title: "Holiday", people: [.zac], startDate: "2026-12-25", endDate: "2026-12-28", halfDay: false)
        let balance = LeaveCalculator.balance(settings: settings, bookings: [booking], asOf: PlanningFixtures.today, holidays: holidays)
        XCTAssertEqual(balance.bankHolidays, 8)
        XCTAssertEqual(balance.booked, 0)
        XCTAssertEqual(balance.left, 22)
    }

    func testUnknownBankHolidayYearWarnsInsteadOfClaimingExact() {
        let balance = LeaveCalculator.balance(settings: PlanningFixtures.settings[1], bookings: [], asOf: "2035-01-01", holidays: holidays)
        XCTAssertNotNil(balance.warning)
        XCTAssertTrue(balance.estimated)
    }

    func testGregorianDateOnlyKeysAcrossDSTAndISOWeekdays() {
        XCTAssertEqual(PlanningDay.add(1, to: "2026-10-24"), "2026-10-25")
        XCTAssertEqual(PlanningDay.add(1, to: "2026-10-25"), "2026-10-26")
        XCTAssertEqual(PlanningDay.isoWeekday("2026-10-26"), 1)
        XCTAssertEqual(PlanningDay.isoWeekday("2026-10-25"), 7)
        XCTAssertNil(PlanningDay.date("2026-02-29"))
        XCTAssertNotNil(PlanningDay.date("2028-02-29"))
    }

    func testRequiredNullableWireFieldsAreExplicitAndNewOptionalFieldsAreOmitted() throws {
        let payload = PlanningPayload.reminder(.init(title: "Example", person: .zac, priority: .normal, completed: false))
        let command = makeCommand(payload: payload)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        let value = try XCTUnwrap(object["payload"] as? [String: Any])
        XCTAssertTrue(value["dueDate"] is NSNull)
        let opening = LeaveOpeningBalance(asOf: "2026-10-25", days: 12, estimated: false)
        let openingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(opening)) as? [String: Any])
        XCTAssertNil(openingJSON["bookedDaysIncluded"])
        XCTAssertEqual(try JSONDecoder().decode(PlanningCommand.self, from: JSONEncoder().encode(command)), command)
    }

    func testOldReminderPayloadDefaultsToSingleAssignee() throws {
        let legacy = Data(#"{"title":"Older reminder","person":"adiba","priority":"normal","completed":false,"dueDate":null}"#.utf8)
        let value = try JSONDecoder().decode(PlanningReminder.self, from: legacy)
        XCTAssertFalse(value.shared)
        XCTAssertEqual(value.assignee, .adiba)
        XCTAssertTrue(value.isVisible(to: .adiba))
        XCTAssertFalse(value.isVisible(to: .zac))
    }

    func testReminderAlwaysEncodesSharedFlagAndRemainsReadableByOlderClients() throws {
        var value = PlanningReminder(title: "Shared example", person: .adiba, priority: .normal, completed: false, shared: true)
        let sharedData = try JSONEncoder().encode(value)
        let sharedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: sharedData) as? [String: Any])
        XCTAssertEqual(sharedJSON["shared"] as? Bool, true)
        XCTAssertEqual(sharedJSON["person"] as? String, "adiba")
        XCTAssertEqual(try JSONDecoder().decode(PlanningReminder.self, from: sharedData), value)
        let legacy = try JSONDecoder().decode(LegacyPlanningReminder.self, from: sharedData)
        XCTAssertEqual(legacy.person, .adiba)
        XCTAssertEqual(legacy.title, value.title)
        value.assignee = .zac
        let singleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        XCTAssertEqual(singleJSON["shared"] as? Bool, false)
        XCTAssertEqual(singleJSON["person"] as? String, "zac")
    }

    func testBothSelectionKeepsPrimaryPersonAndSingleSelectionClearsShared() {
        var value = PlanningReminder(title: "Example", person: .adiba, priority: .normal, completed: false)
        value.assignee = .both
        XCTAssertTrue(value.shared)
        XCTAssertEqual(value.person, .adiba)
        XCTAssertEqual(value.assignee, .both)
        value.assignee = .zac
        XCTAssertFalse(value.shared)
        XCTAssertEqual(value.person, .zac)
        XCTAssertFalse(value.isVisible(to: .adiba))
        value.assignee = .both
        XCTAssertEqual(value.person, .zac)
        XCTAssertTrue(value.isVisible(to: .adiba))
        value.assignee = .adiba
        XCTAssertFalse(value.shared)
        XCTAssertEqual(value.person, .adiba)
    }

    func testSharedReminderAppearsInBothFiltersWithoutDuplicatingTheRecord() {
        let common = PlanningRecord(id: "common-reminder", payload: .reminder(.init(title: "Together", person: .adiba,
                                                                                  priority: .high, completed: false, shared: true)), revision: 1)
        let zac = PlanningRecord(id: "zac-reminder", payload: .reminder(.init(title: "Zac only", person: .zac,
                                                                            priority: .normal, completed: false)), revision: 1)
        let adiba = PlanningRecord(id: "adiba-reminder", payload: .reminder(.init(title: "Adiba only", person: .adiba,
                                                                                priority: .normal, completed: false)), revision: 1)
        let records = [common, zac, adiba]
        let first = PlanningViewModel.reminderRecords(records, for: .zac)
        let second = PlanningViewModel.reminderRecords(records, for: .adiba)
        XCTAssertEqual(Set(first.map(\.id)), Set([common.id, zac.id]))
        XCTAssertEqual(Set(second.map(\.id)), Set([common.id, adiba.id]))
        XCTAssertEqual(first.first { $0.id == common.id }, second.first { $0.id == common.id })
        XCTAssertTrue(common.payload.reviewDetails.contains("Both"))
    }

    func testSharedReminderCompletionAndDeletionUpdateOneRecordForBothPeople() async throws {
        var value = PlanningReminder(title: "Together", person: .zac, priority: .normal, completed: false, shared: true)
        let original = PlanningRecord(id: "shared-example", payload: .reminder(value), revision: 1)
        let store = try PlanningStore(initialRecords: [original])
        let api = FixturePlanningAPI(records: [original])
        let engine = PlanningSyncEngine(store: store, api: api)
        value.completed.toggle()
        let complete = PlanningCommand(deviceId: "device", deviceName: "Test", recordId: original.id,
                                       recordKind: .reminder, payload: .reminder(value), baseRevision: 1)
        try await store.enqueue(complete)
        try await engine.synchronise()
        let completed = await store.snapshot()
        XCTAssertEqual(completed.records.count, 1)
        for person in PlanningPerson.allCases {
            let filtered = PlanningViewModel.reminderRecords(completed.projectedRecords, for: person)
            XCTAssertEqual(filtered.map(\.id), [original.id])
            guard let record = filtered.first, case .reminder(let projected) = record.payload else { return XCTFail("Missing shared reminder") }
            XCTAssertTrue(projected.completed)
            XCTAssertTrue(projected.shared)
        }
        let deletion = PlanningCommand(deviceId: "device", deviceName: "Test", kind: .delete, recordId: original.id,
                                       recordKind: .reminder, payload: nil, baseRevision: completed.records.first?.revision)
        try await store.enqueue(deletion)
        try await engine.synchronise()
        let deleted = await store.snapshot()
        XCTAssertEqual(deleted.records.count, 1)
        XCTAssertTrue(deleted.records.first?.deleted == true)
        for person in PlanningPerson.allCases {
            XCTAssertTrue(PlanningViewModel.reminderRecords(deleted.projectedRecords, for: person).isEmpty)
        }
    }

    func testDatedPastReservationMovesFromBookedToTakenWithoutChangingBalance() {
        var bookings = PlanningFixtures.bookings
        bookings[3].startDate = "2026-10-01"
        bookings[3].endDate = "2026-10-01"
        bookings[3].reservedDays = nil
        bookings[3].reservedYearStart = nil
        let balance = LeaveCalculator.balance(settings: PlanningFixtures.settings[0], bookings: bookings,
                                              asOf: PlanningFixtures.today, holidays: holidays)
        XCTAssertEqual(balance.taken, 1)
        XCTAssertEqual(balance.booked, 21)
        XCTAssertEqual(balance.undated, 0)
        XCTAssertEqual(balance.left, 6)
    }

    func testOutboxSurvivesAtomicStoreReopenAndOfflineFailure() async throws {
        let url = temporaryStoreURL()
        let store = try PlanningStore(url: url)
        let command = makeCommand()
        try await store.enqueue(command)
        let engine = PlanningSyncEngine(store: store, api: FixturePlanningAPI(records: [], isOffline: true))
        do { try await engine.synchronise(); XCTFail("Expected offline error") } catch {}
        let reopened = try PlanningStore(url: url)
        let state = await reopened.snapshot()
        XCTAssertEqual(state.outbox.map(\.command.id), [command.id])
        XCTAssertEqual(state.projectedRecords.first?.id, command.recordId)
        XCTAssertNotNil(state.lastIssue)
    }

    func testConflictPersistsWithoutLosingDraftAndUseLatestIsExplicit() async throws {
        let original = makeRecord(title: "Original", revision: 1)
        let latest = makeRecord(title: "Changed elsewhere", revision: 2)
        let url = temporaryStoreURL()
        let store = try PlanningStore(url: url, initialRecords: [original])
        let command = makeCommand(payload: .reminder(.init(title: "My draft", person: .zac, priority: .normal, completed: false)), base: 1)
        try await store.enqueue(command)
        try await PlanningSyncEngine(store: store, api: FixturePlanningAPI(records: [latest])).synchronise()
        let reopened = try PlanningStore(url: url)
        let state = await reopened.snapshot()
        XCTAssertEqual(state.conflicts.count, 1)
        XCTAssertEqual(state.outbox.count, 1)
        XCTAssertEqual(state.projectedRecords.first?.payload, command.payload)
        XCTAssertEqual(state.conflicts.first?.current, latest)
        try await reopened.useLatest(recordId: command.recordId)
        let resolved = await reopened.snapshot()
        XCTAssertTrue(resolved.outbox.isEmpty)
        XCTAssertTrue(resolved.conflicts.isEmpty)
        XCTAssertEqual(resolved.projectedRecords.first, latest)
    }

    func testExplicitConflictRetryUsesNewIdAndLatestBaseRevision() async throws {
        let store = try PlanningStore(initialRecords: [makeRecord(title: "Old", revision: 1)])
        let api = FixturePlanningAPI(records: [makeRecord(title: "Remote", revision: 2)])
        let command = makeCommand(base: 1)
        try await store.enqueue(command)
        let engine = PlanningSyncEngine(store: store, api: api)
        try await engine.synchronise()
        try await store.retryMyChange(recordId: command.recordId)
        let nextCommand = await store.nextCommand()
        let retry = try XCTUnwrap(nextCommand)
        XCTAssertNotEqual(retry.id, command.id)
        XCTAssertEqual(retry.baseRevision, 2)
        try await engine.synchronise()
        let state = await store.snapshot()
        XCTAssertTrue(state.outbox.isEmpty)
        XCTAssertTrue(state.conflicts.isEmpty)
        XCTAssertEqual(state.records.first?.payload, command.payload)
    }

    func testQueuedCreateEditDeleteRebasesOnlyOwnAcknowledgements() async throws {
        let store = try PlanningStore()
        let api = FixturePlanningAPI(records: [])
        let create = makeCommand()
        var edit = makeCommand(payload: .reminder(.init(title: "Edited offline", person: .zac, priority: .high, completed: false)))
        edit.recordId = create.recordId
        let delete = PlanningCommand(deviceId: "device", deviceName: "Test", kind: .delete,
                                     recordId: create.recordId, recordKind: .reminder, payload: nil, baseRevision: nil)
        try await store.enqueue(create)
        try await store.enqueue(edit)
        try await store.enqueue(delete)
        try await PlanningSyncEngine(store: store, api: api).synchronise()
        let state = await store.snapshot()
        XCTAssertTrue(state.outbox.isEmpty)
        XCTAssertTrue(state.projectedRecords.isEmpty)
        XCTAssertTrue(state.records.first?.deleted == true)
    }

    func testStaleNilBaseAfterOwnCreateAckUsesOnlyCreationRevision() async throws {
        let store = try PlanningStore()
        let create = makeCommand()
        try await store.enqueue(create)
        let ack = makeRecord(title: "Example", revision: 3)
        try await store.apply(.init(status: .accepted, revision: 3, record: ack), to: create)
        // A newer external edit is deliberately not a safe automatic rebase.
        try await store.merge(.init(revision: 4, records: [makeRecord(title: "External", revision: 4)], serverTime: ""))
        let delete = PlanningCommand(deviceId: "device", deviceName: "Test", kind: .delete,
                                     recordId: create.recordId, recordKind: .reminder, payload: nil, baseRevision: nil)
        try await store.enqueue(delete)
        let pending = await store.nextCommand()
        XCTAssertEqual(pending?.baseRevision, 3)
    }

    func testStaleEditorCannotJoinNewerPendingCommandAndGetSilentlyRebased() async throws {
        let current = makeRecord(title: "Remote text at revision two", revision: 2)
        let store = try PlanningStore(initialRecords: [current])
        let freshPayload = PlanningPayload.reminder(.init(title: "Remote text at revision two", person: .zac,
                                                          priority: .high, completed: true))
        let fresh = makeCommand(payload: freshPayload, base: 2)
        let stale = makeCommand(payload: .reminder(.init(title: "Old editor text", person: .zac,
                                                        priority: .normal, completed: false)), base: 1)
        try await store.enqueue(fresh)
        do {
            try await store.enqueue(stale)
            XCTFail("A stale editor must not be chained to a newer local command")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("changed since you opened"))
        }
        let acknowledged = PlanningRecord(id: fresh.recordId, payload: freshPayload, revision: 3)
        try await store.apply(.init(status: .accepted, revision: 3, record: acknowledged), to: fresh)
        let state = await store.snapshot()
        XCTAssertTrue(state.outbox.isEmpty)
        XCTAssertEqual(state.records.first?.payload, freshPayload)
        XCTAssertEqual(state.records.first?.revision, 3)
    }

    func testAcknowledgedCommandIsIdempotentAndOlderSnapshotCannotReplaceNewerRecord() async throws {
        let api = FixturePlanningAPI(records: [])
        let command = makeCommand()
        let first = try await api.send(command)
        let repeated = try await api.send(command)
        XCTAssertEqual(first.record, repeated.record)
        XCTAssertEqual(first.revision, repeated.revision)
        let store = try PlanningStore()
        try await store.merge(.init(revision: 5, records: [makeRecord(title: "New", revision: 5)], serverTime: ""))
        try await store.merge(.init(revision: 1, records: [makeRecord(title: "Old", revision: 1)], serverTime: ""))
        let state = await store.snapshot()
        XCTAssertEqual(state.records.first?.revision, 5)
    }

    func testRejectedRecordDoesNotBlockOtherRecordsAndRetainsReviewableIntent() async throws {
        let url = temporaryStoreURL()
        let store = try PlanningStore(url: url)
        var invalid = makeCommand()
        invalid.recordId = "invalid-example"
        let valid = makeCommand()
        try await store.enqueue(invalid)
        try await store.enqueue(valid)
        let api = RejectionPlanningAPI(rejectedRecordId: invalid.recordId)
        let engine = PlanningSyncEngine(store: store, api: api)
        try await engine.synchronise()
        let reopened = try PlanningStore(url: url)
        let state = await reopened.snapshot()
        XCTAssertEqual(state.outbox.map(\.command.id), [invalid.id])
        XCTAssertEqual(state.conflicts.first?.recordId, invalid.recordId)
        XCTAssertEqual(state.conflicts.first?.reason, "Example validation problem")
        XCTAssertEqual(state.projectedRecords.count, 2)
        XCTAssertEqual(state.records.map(\.id), [valid.recordId])
        // The user can explicitly discard a rejected draft; it is never silently lost.
        try await reopened.useLatest(recordId: invalid.recordId)
        let resolved = await reopened.snapshot()
        XCTAssertTrue(resolved.outbox.isEmpty)
        XCTAssertTrue(resolved.conflicts.isEmpty)
    }

    private func temporaryStoreURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("planning-test-\(UUID().uuidString)").appendingPathComponent("state.json")
    }
    private func makeRecord(title: String, revision: Int) -> PlanningRecord {
        PlanningRecord(id: "example-record", payload: .reminder(.init(title: title, person: .zac, priority: .normal, completed: false)), revision: revision)
    }
    private func makeCommand(payload: PlanningPayload? = nil, base: Int? = nil) -> PlanningCommand {
        let payload = payload ?? .reminder(.init(title: "Example", person: .zac, priority: .normal, completed: false))
        return PlanningCommand(deviceId: "device", deviceName: "Test", recordId: "example-record", recordKind: payload.kind,
                               payload: payload, baseRevision: base)
    }
}

// Build 6's reminder shape ignores the new shared field and still decodes its primary person.
private struct LegacyPlanningReminder: Decodable {
    var title: String
    var person: PlanningPerson
    var priority: ReminderPriority
    var completed: Bool
    var dueDate: String?
}

private actor RejectionPlanningAPI: PlanningAPI {
    let rejectedRecordId: String
    let api = FixturePlanningAPI(records: [])
    init(rejectedRecordId: String) { self.rejectedRecordId = rejectedRecordId }
    func fetch() async throws -> PlanningSnapshot { try await api.fetch() }
    func send(_ command: PlanningCommand) async throws -> PlanningCommandResult {
        if command.recordId == rejectedRecordId {
            throw PlanningAPIRejection(statusCode: 400, message: "Example validation problem")
        }
        return try await api.send(command)
    }
}
