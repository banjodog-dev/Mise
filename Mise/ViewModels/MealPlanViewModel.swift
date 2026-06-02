import Foundation
import Combine

@MainActor
final class MealPlanViewModel: ObservableObject {

    @Published var plannedMeals: [PlannedMeal] = []
    @Published var isLoading = false
    @Published var error: String?

    private let cloudKit: CloudKitService

    // Count of mutations whose CloudKit writes are still in flight. While this
    // is non-zero, `load()` skips overwriting `plannedMeals` — otherwise a
    // reload triggered mid-write would clobber the optimistic local state with
    // stale server data.
    private var pendingWrites = 0

    init(cloudKit: CloudKitService) {
        self.cloudKit = cloudKit
        // Hydrate from the on-disk cache so the planner renders before — and at
        // all when offline — the CloudKit fetch completes.
        self.plannedMeals = LocalCache.loadMealPlan()
    }

    /// Meals scheduled on the given day, in the order they were added.
    func meals(on date: Date) -> [PlannedMeal] {
        plannedMeals
            .filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: - Load

    func load() async {
        // Don't fetch over the top of an in-flight add/delete — its server
        // write hasn't landed yet, so a fetch would return stale data.
        guard pendingWrites == 0 else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await cloudKit.fetchPlannedMeals()
            guard pendingWrites == 0 else { return }
            plannedMeals = fetched
            LocalCache.save(mealPlan: plannedMeals)
        } catch {
            // Keep cached data; only surface the error if there's nothing.
            if plannedMeals.isEmpty { self.error = error.localizedDescription }
        }
    }

    // MARK: - Mutations

    func add(recipe: Recipe, date: Date) async {
        let meal = PlannedMeal(recipeID: recipe.id, recipeTitle: recipe.title, date: date)
        plannedMeals.append(meal)
        LocalCache.save(mealPlan: plannedMeals)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do { try await cloudKit.savePlannedMeal(meal) }
        catch { self.error = error.localizedDescription }
    }

    func remove(_ meal: PlannedMeal) async {
        plannedMeals.removeAll { $0.id == meal.id }
        LocalCache.save(mealPlan: plannedMeals)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do { try await cloudKit.deletePlannedMeal(meal) }
        catch { self.error = error.localizedDescription }
    }
}
