import Foundation

enum MealSlotKind: String, Codable, CaseIterable, Sendable {
    case lunch
    case dinner

    var title: String { rawValue.capitalized }
}

enum MealAudience: String, Codable, CaseIterable, Sendable {
    case both
    case zac
    case adiba

    var title: String {
        switch self {
        case .both: "Both"
        case .zac: "Zac only"
        case .adiba: "Adiba only"
        }
    }

    var initials: [String] {
        switch self {
        case .both: ["Z", "A"]
        case .zac: ["Z"]
        case .adiba: ["A"]
        }
    }
}

struct MealPlan: Codable, Equatable, Identifiable, Sendable {
    var dayKey: String
    var kind: MealSlotKind
    var title: String
    var audience: MealAudience
    var recipeURL: String?
    var revision: Int64
    var deletedAt: Date?
    var updatedAt: Date?

    var id: String { Self.id(dayKey: dayKey, kind: kind) }
    var isDeleted: Bool { deletedAt != nil }

    static func id(dayKey: String, kind: MealSlotKind) -> String {
        "\(dayKey):\(kind.rawValue)"
    }
}

enum MealCommandKind: String, Codable, Sendable {
    case setMeal
    case clearMeal
}

struct MealCommand: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var deviceId: String
    var deviceName: String
    var kind: MealCommandKind
    var dayKey: String
    var mealKind: MealSlotKind
    var baseMealRevision: Int64?
    var title: String?
    var audience: MealAudience?
    var recipeURL: String?
    var createdAt: Date

    var slotId: String { MealPlan.id(dayKey: dayKey, kind: mealKind) }
}

struct PendingMealCommand: Equatable, Sendable {
    var command: MealCommand
    var state: PendingCommandState
    var attemptCount: Int
    var lastError: String?
}

struct MealSnapshot: Codable, Equatable, Sendable {
    var householdRevision: Int64
    var meals: [MealPlan]
    var serverTime: Date
}

enum MealCommandResultStatus: String, Codable, Sendable {
    case accepted
    case duplicate
    case conflict
}

struct MealCommandConflict: Codable, Equatable, Sendable {
    var reason: String
    var currentMeal: MealPlan?
}

struct MealCommandResult: Codable, Equatable, Sendable {
    var status: MealCommandResultStatus
    var commandId: String
    var householdRevision: Int64
    var meal: MealPlan?
    var conflict: MealCommandConflict?
    var acceptedAt: Date
}

struct ProjectedMeal: Identifiable, Equatable, Sendable {
    var meal: MealPlan
    var hasPendingChanges: Bool

    var id: String { meal.id }
}

struct MealStoreStatus: Equatable, Sendable {
    var pendingCount: Int
    var householdRevision: Int64
    var lastSuccessfulSync: Date?
    var lastIssue: String?
}

enum MealDay {
    static func calendar(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    static func weekStart(containing date: Date, timeZone: TimeZone = .current) -> Date {
        let calendar = calendar(timeZone: timeZone)
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay)
        let daysSinceMonday = (weekday - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -daysSinceMonday, to: startOfDay) ?? startOfDay
    }

    static func dates(inWeekStarting start: Date, timeZone: TimeZone = .current) -> [Date] {
        let calendar = calendar(timeZone: timeZone)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    static func dayKey(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar(timeZone: timeZone)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

enum MealRecipeLink {
    static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2_048 else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host?.isEmpty == false,
              let url = components.url else { return nil }
        return url.absoluteString
    }
}
