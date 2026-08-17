import Foundation

actor FixtureMealAPI: MealAPI {
    private var meals: [String: MealPlan] = [:]
    private var householdRevision: Int64 = 0
    private var results: [String: MealCommandResult] = [:]
    private let isOffline: Bool

    init(isOffline: Bool = false) {
        self.isOffline = isOffline
    }

    func fetchSnapshot() async throws -> MealSnapshot {
        try ensureOnline()
        return MealSnapshot(
            householdRevision: householdRevision,
            meals: Array(meals.values),
            serverTime: Date()
        )
    }

    func send(_ command: MealCommand) async throws -> MealCommandResult {
        try ensureOnline()
        if var duplicate = results[command.id] {
            if duplicate.status == .accepted { duplicate.status = .duplicate }
            return duplicate
        }

        let current = meals[command.slotId]
        if command.kind != .setMeal && current == nil ||
            (current != nil && command.baseMealRevision != current?.revision) {
            let result = MealCommandResult(
                status: .conflict,
                commandId: command.id,
                householdRevision: householdRevision,
                meal: nil,
                conflict: MealCommandConflict(
                    reason: "That meal changed on the other iPhone.",
                    currentMeal: current
                ),
                acceptedAt: Date()
            )
            results[command.id] = result
            return result
        }

        householdRevision += 1
        let now = Date()
        let next: MealPlan
        switch command.kind {
        case .setMeal:
            next = MealPlan(
                dayKey: command.dayKey,
                kind: command.mealKind,
                title: command.title ?? "",
                audience: command.audience ?? .both,
                recipeURL: command.recipeURL,
                revision: (current?.revision ?? 0) + 1,
                deletedAt: nil,
                updatedAt: now
            )
        case .clearMeal:
            var cleared = current!
            cleared.revision += 1
            cleared.deletedAt = now
            cleared.updatedAt = now
            next = cleared
        }
        meals[next.id] = next
        let result = MealCommandResult(
            status: .accepted,
            commandId: command.id,
            householdRevision: householdRevision,
            meal: next,
            conflict: nil,
            acceptedAt: now
        )
        results[command.id] = result
        return result
    }

    private func ensureOnline() throws {
        if isOffline { throw URLError(.notConnectedToInternet) }
    }
}
