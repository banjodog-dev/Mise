import Foundation

/// On-disk cache for recipes and categories so the library can render before
/// the CloudKit fetch completes — and at all when the device is offline.
///
/// Files live in Application Support (same volume as LocalImageStore, so cached
/// image URLs stay valid). Reads are synchronous because the VMs need data
/// ready at init time; writes are async to keep the main thread responsive.
enum LocalCache {

    // MARK: - Paths

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static var recipesURL: URL { directory.appendingPathComponent("recipes.json") }
    private static var categoriesURL: URL { directory.appendingPathComponent("categories.json") }
    private static var groceriesURL: URL { directory.appendingPathComponent("groceries.json") }
    private static var mealPlanURL: URL { directory.appendingPathComponent("mealplan.json") }

    // MARK: - Read (synchronous, tolerant)

    static func loadRecipes() -> [Recipe] {
        decodeOrEmpty(recipesURL)
    }

    static func loadCategories() -> [Category] {
        decodeOrEmpty(categoriesURL)
    }

    static func loadGroceries() -> [GroceryItem] {
        decodeOrEmpty(groceriesURL)
    }

    static func loadMealPlan() -> [PlannedMeal] {
        decodeOrEmpty(mealPlanURL)
    }

    private static func decodeOrEmpty<T: Decodable>(_ url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let items = try? JSONDecoder().decode([T].self, from: data) else {
            // Corrupt cache (likely a schema change): drop it so subsequent
            // writes start clean rather than failing on every save.
            try? FileManager.default.removeItem(at: url)
            return []
        }
        return items
    }

    // MARK: - Write (async, fire-and-forget)

    static func save(recipes: [Recipe]) {
        write(recipes, to: recipesURL)
    }

    static func save(categories: [Category]) {
        write(categories, to: categoriesURL)
    }

    static func save(groceries: [GroceryItem]) {
        write(groceries, to: groceriesURL)
    }

    static func save(mealPlan: [PlannedMeal]) {
        write(mealPlan, to: mealPlanURL)
    }

    private static func write<T: Encodable>(_ items: [T], to url: URL) {
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(items) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
