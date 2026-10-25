import SwiftData
import SwiftUI

@main
struct CupboardApp: App {
    private let environment: AppEnvironment
    @StateObject private var model: CupboardViewModel
    @StateObject private var mealModel: MealPlannerViewModel
    @StateObject private var planningModel: PlanningViewModel
    @State private var selectedTab = 0

    init() {
        do {
            let environment = try AppEnvironment.make()
            self.environment = environment
            _model = StateObject(wrappedValue: CupboardViewModel(environment: environment))
            _mealModel = StateObject(wrappedValue: MealPlannerViewModel(environment: environment))
            _planningModel = StateObject(wrappedValue: PlanningViewModel(environment: environment))
        } catch {
            fatalError("Could not open the cupboard database: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                CupboardRootView(model: model)
                    .tabItem { Label("Cupboard", systemImage: "cabinet") }
                    .tag(0)

                MealPlannerView(model: mealModel)
                    .tabItem { Label("Meals", systemImage: "fork.knife") }
                    .tag(1)

                RemindersView(model: planningModel, isVisible: selectedTab == 2)
                    .tabItem { Label("Reminders", systemImage: "checkmark.circle") }
                    .tag(2)

                AnnualLeaveView(model: planningModel, isVisible: selectedTab == 3)
                    .tabItem { Label("Leave", systemImage: "calendar") }
                    .tag(3)
            }
                .tint(CupboardTheme.forest)
                .modelContainer(environment.modelContainer)
        }
    }
}
