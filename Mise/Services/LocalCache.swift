import Foundation
import CloudKit
import CryptoKit

extension Notification.Name {
    static let libraryCacheDidSync = Notification.Name("Mise.libraryCacheDidSync")
    static let recipeImagesShouldRetry = Notification.Name("Mise.recipeImagesShouldRetry")
    static let cloudKitPushReceived = Notification.Name("Mise.cloudKitPushReceived")
}

/// On-disk cache for data that mirrors CloudKit.
///
/// Recipe-library data is partitioned by the complete CloudKit library identity
/// (`database scope + zone name + zone owner`). Own and shared libraries often
/// have the same zone name, so using the name alone can display or overwrite the
/// wrong cache. Grocery data lives in its own private zone and remains global.
///
/// Writes are placed on one serial queue. This preserves call order: an older
/// snapshot can no longer finish after and overwrite a newer one.
enum LocalCache {

    struct LibrarySnapshot {
        var recipes: [Recipe]
        var categories: [Category]
        var mealPlan: [PlannedMeal]
        var changeToken: CKServerChangeToken?
    }

    // MARK: - Paths

    private static let lastLibraryKey = "LocalCache.lastLibrary.v2"
    private static let migrationCompleteKey = "LocalCache.scopedMigration.v2"
    private static let writeQueue = DispatchQueue(label: "LocalCache.write", qos: .utility)

    private static var rootDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static var librariesDirectory: URL {
        let url = rootDirectory.appendingPathComponent("Libraries", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func directory(for libraryKey: String) -> URL {
        let digest = SHA256.hash(data: Data(libraryKey.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let url = librariesDirectory.appendingPathComponent(digest, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func recipesURL(for key: String) -> URL {
        directory(for: key).appendingPathComponent("recipes.json")
    }

    private static func categoriesURL(for key: String) -> URL {
        directory(for: key).appendingPathComponent("categories.json")
    }

    private static func mealPlanURL(for key: String) -> URL {
        directory(for: key).appendingPathComponent("mealplan.json")
    }

    private static func tokenURL(for key: String) -> URL {
        directory(for: key).appendingPathComponent("change-token.data")
    }

    private static var groceriesURL: URL { rootDirectory.appendingPathComponent("groceries.json") }

    // Pre-v2, unscoped paths. They are copied once into the library that was
    // active during migration, then retained as a harmless rollback fallback.
    private static var legacyRecipesURL: URL { rootDirectory.appendingPathComponent("recipes.json") }
    private static var legacyCategoriesURL: URL { rootDirectory.appendingPathComponent("categories.json") }
    private static var legacyMealPlanURL: URL { rootDirectory.appendingPathComponent("mealplan.json") }

    // MARK: - Library identity / migration

    static var lastLibrary: String? {
        UserDefaults.standard.string(forKey: lastLibraryKey)
    }

    /// Copies the old unscoped cache into the first fully-identified library.
    /// This happens only after CloudKit setup has restored own/shared selection.
    static func prepareLibrary(_ libraryKey: String) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migrationCompleteKey) else { return }

        let fm = FileManager.default
        let pairs = [
            (legacyRecipesURL, recipesURL(for: libraryKey)),
            (legacyCategoriesURL, categoriesURL(for: libraryKey)),
            (legacyMealPlanURL, mealPlanURL(for: libraryKey)),
        ]
        for (source, destination) in pairs
            where fm.fileExists(atPath: source.path) && !fm.fileExists(atPath: destination.path) {
            try? fm.copyItem(at: source, to: destination)
        }
        defaults.set(true, forKey: migrationCompleteKey)
        defaults.set(libraryKey, forKey: lastLibraryKey)
    }

    static func markLibraryActive(_ libraryKey: String) {
        UserDefaults.standard.set(libraryKey, forKey: lastLibraryKey)
    }

    // MARK: - Library reads

    static func loadLastLibrarySnapshot() -> LibrarySnapshot {
        guard let key = lastLibrary else {
            return LibrarySnapshot(
                recipes: decodeOrEmpty(legacyRecipesURL),
                categories: decodeOrEmpty(legacyCategoriesURL),
                mealPlan: decodeOrEmpty(legacyMealPlanURL),
                changeToken: nil
            )
        }
        return loadLibrarySnapshot(for: key)
    }

    static func loadLibrarySnapshot(for libraryKey: String) -> LibrarySnapshot {
        let recipeURL = recipesURL(for: libraryKey)
        let categoryURL = categoriesURL(for: libraryKey)
        let mealsURL = mealPlanURL(for: libraryKey)
        let hasCompleteSnapshot = FileManager.default.fileExists(atPath: recipeURL.path)
            && FileManager.default.fileExists(atPath: categoryURL.path)
            && FileManager.default.fileExists(atPath: mealsURL.path)

        let recipes: [Recipe] = decodeOrEmpty(recipeURL)
        return LibrarySnapshot(
            recipes: recipes,
            categories: decodeOrEmpty(categoryURL),
            mealPlan: decodeOrEmpty(mealsURL),
            // A token is usable only with the complete snapshot it advances.
            changeToken: hasCompleteSnapshot ? decodeToken(tokenURL(for: libraryKey)) : nil
        )
    }

    static func loadRecipes(for libraryKey: String) -> [Recipe] {
        decodeOrEmpty(recipesURL(for: libraryKey))
    }

    static func loadCategories(for libraryKey: String) -> [Category] {
        decodeOrEmpty(categoriesURL(for: libraryKey))
    }

    static func loadMealPlan(for libraryKey: String) -> [PlannedMeal] {
        decodeOrEmpty(mealPlanURL(for: libraryKey))
    }

    static func loadGroceries() -> [GroceryItem] {
        decodeOrEmpty(groceriesURL)
    }

    private static func decodeOrEmpty<T: Decodable>(_ url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let items = try? JSONDecoder().decode([T].self, from: data) else {
            try? FileManager.default.removeItem(at: url)
            return []
        }
        return items
    }

    private static func decodeToken(_ url: URL) -> CKServerChangeToken? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    // MARK: - Library writes

    /// Persists a coherent library snapshot. The token is written last; if the
    /// process is interrupted, the older token simply causes safe replay of a
    /// few already-applied, idempotent changes on the next launch.
    static func saveLibrary(
        recipes: [Recipe],
        categories: [Category],
        mealPlan: [PlannedMeal],
        changeToken: CKServerChangeToken,
        for libraryKey: String
    ) async {
        guard let recipeData = try? JSONEncoder().encode(recipes),
              let categoryData = try? JSONEncoder().encode(categories),
              let mealData = try? JSONEncoder().encode(mealPlan),
              let tokenData = try? NSKeyedArchiver.archivedData(
                withRootObject: changeToken,
                requiringSecureCoding: true
              ) else { return }

        let recipeURL = recipesURL(for: libraryKey)
        let categoryURL = categoriesURL(for: libraryKey)
        let mealsURL = mealPlanURL(for: libraryKey)
        let changeTokenURL = tokenURL(for: libraryKey)
        await withCheckedContinuation { continuation in
            writeQueue.async {
                try? recipeData.write(to: recipeURL, options: .atomic)
                try? categoryData.write(to: categoryURL, options: .atomic)
                try? mealData.write(to: mealsURL, options: .atomic)
                try? tokenData.write(to: changeTokenURL, options: .atomic)
                continuation.resume()
            }
        }
        markLibraryActive(libraryKey)
    }

    static func clearChangeToken(for libraryKey: String) {
        writeQueue.sync {
            try? FileManager.default.removeItem(at: tokenURL(for: libraryKey))
        }
    }

    static func save(recipes: [Recipe], for libraryKey: String) {
        write(recipes, to: recipesURL(for: libraryKey))
    }

    static func save(categories: [Category], for libraryKey: String) {
        write(categories, to: categoriesURL(for: libraryKey))
    }

    static func save(mealPlan: [PlannedMeal], for libraryKey: String) {
        write(mealPlan, to: mealPlanURL(for: libraryKey))
    }

    static func save(groceries: [GroceryItem]) {
        write(groceries, to: groceriesURL)
    }

    private static func write<T: Encodable>(_ items: [T], to url: URL) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        writeQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }
}
