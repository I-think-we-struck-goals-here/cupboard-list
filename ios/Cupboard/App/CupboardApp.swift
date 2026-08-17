import SwiftData
import SwiftUI

@main
struct CupboardApp: App {
    private let environment: AppEnvironment
    @StateObject private var model: CupboardViewModel
    @StateObject private var mealModel: MealPlannerViewModel

    init() {
        do {
            let environment = try AppEnvironment.make()
            self.environment = environment
            _model = StateObject(wrappedValue: CupboardViewModel(environment: environment))
            _mealModel = StateObject(wrappedValue: MealPlannerViewModel(environment: environment))
        } catch {
            fatalError("Could not open the cupboard database: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                CupboardRootView(model: model)
                    .tabItem { Label("Cupboard", systemImage: "cabinet") }

                MealPlannerView(model: mealModel)
                    .tabItem { Label("Meals", systemImage: "fork.knife") }
            }
                .tint(CupboardTheme.forest)
                .modelContainer(environment.modelContainer)
        }
    }
}
