import Foundation
import SwiftUI

@MainActor
final class MealPlannerViewModel: ObservableObject {
    @Published private(set) var meals: [ProjectedMeal] = []
    @Published var weekStart = MealDay.weekStart(containing: Date())
    @Published var editor: MealEditorContext?
    @Published private(set) var errorMessage: String?
    private var slotRevisions: [String: Int64] = [:]

    private let store: MealStore
    private let syncEngine: MealSyncEngine
    private let deviceId: String
    private let deviceName: String
    private let connectivityMonitor: ConnectivityMonitor?
    private var syncTask: Task<Void, Never>?
    private var isSynchronising = false

    init(environment: AppEnvironment) {
        store = environment.mealStore
        syncEngine = environment.mealSyncEngine
        deviceId = environment.deviceId
        deviceName = environment.deviceName
        connectivityMonitor = environment.mealConnectivityMonitor
    }

    deinit { syncTask?.cancel() }

    var days: [Date] { MealDay.dates(inWeekStarting: weekStart) }

    func meal(on date: Date, kind: MealSlotKind) -> ProjectedMeal? {
        let id = MealPlan.id(dayKey: MealDay.dayKey(for: date), kind: kind)
        return meals.first(where: { $0.id == id })
    }

    func start() async {
        do {
            try await store.recoverInterruptedCommands()
            try await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
        await synchronise()
    }

    func synchronise() async {
        guard !isSynchronising else { return }
        isSynchronising = true
        defer { isSynchronising = false }
        do {
            let status = try await syncEngine.synchronise()
            errorMessage = status.lastIssue
            try await reload()
        } catch {
            try? await reload()
            errorMessage = error.localizedDescription
        }
    }

    func periodicSynchronise() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await synchronise()
        }
    }

    func monitorConnectivity() async {
        guard let connectivityMonitor else { return }
        for await isOnline in connectivityMonitor.updates where isOnline {
            guard !Task.isCancelled else { return }
            await synchronise()
        }
    }

    func moveWeek(_ offset: Int) {
        weekStart = MealDay.calendar().date(byAdding: .day, value: offset * 7, to: weekStart) ?? weekStart
    }

    func beginEditing(date: Date, kind: MealSlotKind) {
        let existing = meal(on: date, kind: kind)?.meal
        let slotId = MealPlan.id(dayKey: MealDay.dayKey(for: date), kind: kind)
        editor = MealEditorContext(
            date: date,
            kind: kind,
            title: existing?.title ?? "",
            audience: existing?.audience ?? .both,
            recipeURL: existing?.recipeURL ?? "",
            baseRevision: existing?.revision ?? slotRevisions[slotId]
        )
    }

    func save(_ context: MealEditorContext) async {
        let trimmed = context.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else {
            errorMessage = "Enter a meal (up to 240 characters)."
            return
        }
        let rawRecipeURL = context.recipeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipeURL = MealRecipeLink.normalized(rawRecipeURL)
        guard rawRecipeURL.isEmpty || recipeURL != nil else {
            errorMessage = "Enter a valid recipe link."
            return
        }
        let command = MealCommand(
            id: UUID().uuidString.lowercased(),
            deviceId: deviceId,
            deviceName: deviceName,
            kind: .setMeal,
            dayKey: MealDay.dayKey(for: context.date),
            mealKind: context.kind,
            baseMealRevision: context.baseRevision,
            title: trimmed,
            audience: context.audience,
            recipeURL: recipeURL,
            createdAt: Date()
        )
        await enqueue(command)
        editor = nil
    }

    func clear(_ context: MealEditorContext) async {
        guard context.baseRevision != nil else { editor = nil; return }
        let command = MealCommand(
            id: UUID().uuidString.lowercased(),
            deviceId: deviceId,
            deviceName: deviceName,
            kind: .clearMeal,
            dayKey: MealDay.dayKey(for: context.date),
            mealKind: context.kind,
            baseMealRevision: context.baseRevision,
            title: nil,
            audience: nil,
            recipeURL: nil,
            createdAt: Date()
        )
        await enqueue(command)
        editor = nil
    }

    func dismissError() async {
        errorMessage = nil
        try? await store.clearIssue()
    }

    private func enqueue(_ command: MealCommand) async {
        do {
            try await store.enqueue(command)
            try await reload()
            scheduleSynchronise()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reload() async throws {
        meals = try await store.projectedMeals()
        slotRevisions = try await store.slotRevisions()
    }

    private func scheduleSynchronise() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.synchronise()
        }
    }
}

struct MealEditorContext: Identifiable, Equatable {
    var date: Date
    var kind: MealSlotKind
    var title: String
    var audience: MealAudience
    var recipeURL: String
    var baseRevision: Int64?

    var id: String { MealPlan.id(dayKey: MealDay.dayKey(for: date), kind: kind) }
}
