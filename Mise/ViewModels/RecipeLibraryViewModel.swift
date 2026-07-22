import Foundation
import Combine
import CloudKit

enum LibrarySort: String, CaseIterable, Identifiable {
    case newestFirst, oldestFirst, titleAZ, titleZA, highestRated
    case caloriesDesc, caloriesAsc, proteinDesc, proteinAsc
    case carbsDesc, carbsAsc, fatDesc, fatAsc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newestFirst:  return "Newest first"
        case .oldestFirst:  return "Oldest first"
        case .titleAZ:      return "Title A–Z"
        case .titleZA:      return "Title Z–A"
        case .highestRated: return "Highest rated"
        case .caloriesDesc: return "Calories, high to low"
        case .caloriesAsc:  return "Calories, low to high"
        case .proteinDesc:  return "Protein, high to low"
        case .proteinAsc:   return "Protein, low to high"
        case .carbsDesc:    return "Carbs, high to low"
        case .carbsAsc:     return "Carbs, low to high"
        case .fatDesc:      return "Fat, high to low"
        case .fatAsc:       return "Fat, low to high"
        }
    }

    static let sortMenuCases: [LibrarySort]  = [.newestFirst, .oldestFirst, .titleAZ, .titleZA, .highestRated]
    static let macroMenuCases: [LibrarySort] = [.caloriesDesc, .caloriesAsc, .proteinDesc, .proteinAsc,
                                                .carbsDesc, .carbsAsc, .fatDesc, .fatAsc]
}

@MainActor
final class RecipeLibraryViewModel: ObservableObject {

    // MARK: Published state
    @Published var recipes: [Recipe] = []
    @Published var categories: [Category] = []
    @Published var selectedCategoryID: String? = nil
    @Published var selectedTag: String? = nil
    @Published var searchText: String = ""
    @Published var sort: LibrarySort = .newestFirst
    /// Restrict to recipes whose `creatorUserRecordName` matches the local
    /// user — i.e. recipes I personally added. Only meaningful in the shared
    /// library, where the "added by partner" badge is also shown.
    @Published var onlyMine: Bool = false
    @Published var isLoading = false
    @Published var error: String? = nil

    // MARK: Services
    let cloudKit: CloudKitService

    /// Re-entrancy guard for the one-time unit migration. `load()` fires from
    /// several triggers (launch, foreground, account/zone changes) that can
    /// overlap; this prevents two migration passes running concurrently. Safe to
    /// read/write without locking because the VM is @MainActor.
    private var isMigratingUnits = false

    init(cloudKit: CloudKitService) {
        self.cloudKit = cloudKit
        // Hydrate from the on-disk cache before any network work begins so the
        // library has something to render immediately — including when the
        // device is offline and CloudKit's fetch will never complete.
        self.recipes = LocalCache.loadRecipes()
        self.categories = LocalCache.loadCategories()
    }

    // MARK: - Computed

    var filteredRecipes: [Recipe] {
        var result = recipes

        if onlyMine {
            let me = cloudKit.localUserRecordName
            result = result.filter { $0.wasAddedBy(localUserRecordName: me) }
        }

        if let catID = selectedCategoryID {
            result = result.filter { $0.categoryID == catID }
        }

        if let tag = selectedTag {
            result = result.filter { $0.tags.contains(tag) }
        }

        if !searchText.isEmpty {
            let q = searchText.lowercased()
            result = result.filter {
                $0.title.lowercased().contains(q) ||
                ($0.description?.lowercased().contains(q) ?? false) ||
                $0.ingredients.contains { $0.name.lowercased().contains(q) } ||
                $0.tags.contains { $0.contains(q) }
            }
        }

        switch sort {
        case .newestFirst:
            result.sort { $0.createdAt > $1.createdAt }
        case .oldestFirst:
            result.sort { $0.createdAt < $1.createdAt }
        case .titleAZ:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .titleZA:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedDescending }
        case .highestRated:
            result = sortByOptional(result, descending: true) { $0.rating.map(Double.init) }
        case .caloriesDesc:
            result = sortByOptional(result, descending: true) { $0.macrosPerServing?.calories }
        case .caloriesAsc:
            result = sortByOptional(result, descending: false) { $0.macrosPerServing?.calories }
        case .proteinDesc:
            result = sortByOptional(result, descending: true) { $0.macrosPerServing?.protein }
        case .proteinAsc:
            result = sortByOptional(result, descending: false) { $0.macrosPerServing?.protein }
        case .carbsDesc:
            result = sortByOptional(result, descending: true) { $0.macrosPerServing?.carbs }
        case .carbsAsc:
            result = sortByOptional(result, descending: false) { $0.macrosPerServing?.carbs }
        case .fatDesc:
            result = sortByOptional(result, descending: true) { $0.macrosPerServing?.fat }
        case .fatAsc:
            result = sortByOptional(result, descending: false) { $0.macrosPerServing?.fat }
        }

        return result
    }

    // Nil keys always sink to the end so that "lowest calories" doesn't put
    // unrated/unestimated recipes at the top.
    private func sortByOptional<T: Comparable>(
        _ arr: [Recipe],
        descending: Bool,
        key: (Recipe) -> T?
    ) -> [Recipe] {
        arr.sorted { a, b in
            switch (key(a), key(b)) {
            case (nil, nil): return false
            case (nil, _):   return false
            case (_, nil):   return true
            case let (x?, y?): return descending ? x > y : x < y
            }
        }
    }

    func category(for recipe: Recipe) -> Category? {
        guard let id = recipe.categoryID else { return nil }
        return categories.first { $0.id == id }
    }

    /// Every distinct tag across the library, alphabetised — drives the tag
    /// filter menu.
    var allTags: [String] {
        Set(recipes.flatMap(\.tags)).sorted()
    }

    /// True when any of the user-controlled filters or the search are active.
    /// Drives the filter-button's active glyph and the "Show all" CTA pill.
    var hasActiveFilters: Bool {
        selectedCategoryID != nil
            || selectedTag != nil
            || onlyMine
            || sort != .newestFirst
            || !searchText.isEmpty
    }

    /// Reset every filter (including search) so the library shows everything.
    /// Called by the "Show all N recipes" pill in the header.
    func clearFilters() {
        selectedCategoryID = nil
        selectedTag = nil
        onlyMine = false
        sort = .newestFirst
        searchText = ""
    }

    // MARK: - Load

    /// Coalesces the launch load()-storm. On a cold launch several triggers
    /// (`.task`, scene-phase, library switch) fire load() at once, and each fetch
    /// scans the entire CloudKit zone. This awaits an in-flight load for the SAME
    /// zone instead of starting a duplicate; a library switch (different zone)
    /// still forces a fresh load.
    private var loadTask: Task<Void, Never>?
    private var inFlightZone: String?
    private var loadGeneration = 0
    /// Consecutive empty-cache load failures, for bounded launch retry.
    private var retryCount = 0

    func load() async {
        let zone = cloudKit.activeZoneID.zoneName
        if let loadTask, inFlightZone == zone {
            await loadTask.value
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        inFlightZone = zone
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(zone: zone)
        }
        loadTask = task
        await task.value
        // Clear the shared slot only if a newer load hasn't already replaced it.
        if generation == loadGeneration {
            loadTask = nil
            inFlightZone = nil
        }
    }

    private func performLoad(zone: String) async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let library = try await cloudKit.fetchLibrary()
            // Discard stale results if the active library changed mid-fetch, so a
            // slow old-zone fetch can't overwrite the zone the user switched to.
            guard cloudKit.activeZoneID.zoneName == zone else { return }
            recipes = library.recipes
            categories = library.categories
            retryCount = 0
            LocalCache.save(recipes: recipes)
            LocalCache.save(categories: categories)
            // Fire-and-forget so the spinner clears as soon as the fetch lands;
            // the migration mutates `recipes` on the MainActor as it saves.
            Task { await migrateTablespoonUnitsIfNeeded() }
        } catch {
            // Stay on the cached data the VM was hydrated with; only surface
            // the error (and retry) if there's nothing cached to render.
            if recipes.isEmpty {
                self.error = error.localizedDescription
                scheduleEmptyCacheRetry()
            }
        }
    }

    /// A first launch that can't reach CloudKit (iCloud not ready yet, a brief
    /// outage) would otherwise leave the user on a permanently empty library
    /// until they manually pull to refresh. Retry a few times with backoff so a
    /// transient failure recovers on its own; bounded so a genuinely offline
    /// device doesn't retry forever.
    private func scheduleEmptyCacheRetry() {
        guard retryCount < 3 else { return }
        retryCount += 1
        let seconds = Double(retryCount) * 2   // 2s, 4s, 6s
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.recipes.isEmpty else { return }
            await self.load()
        }
    }

    // MARK: - CRUD

    func save(_ recipe: Recipe) async {
        do {
            let saved = try await cloudKit.save(recipe)
            if let idx = recipes.firstIndex(where: { $0.id == saved.id }) {
                recipes[idx] = saved
            } else {
                recipes.insert(saved, at: 0)
            }
            LocalCache.save(recipes: recipes)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ recipe: Recipe) async {
        do {
            try await cloudKit.delete(recipe)
            recipes.removeAll { $0.id == recipe.id }
            LocalCache.save(recipes: recipes)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - One-time unit migration
    //
    // Older recipes were parsed with the unit "tbsp"; the parser now emits "Tbsp"
    // (backend/lib/claude.js). This rewrites any existing ingredient whose unit
    // is exactly "tbsp" to "Tbsp" and pushes the change back to CloudKit so it
    // propagates across the user's devices. A cache-only fix would be undone by
    // the next load(), which overwrites the cache with the server's copy — hence
    // the round-trip through cloudKit.save (which uses .changedKeys, so only the
    // ingredients field changes and images/other fields are preserved).
    //
    // Gated per library zone (own vs. shared) so it runs once per library and a
    // zone switch migrates the newly-active library too. Idempotent regardless:
    // a recipe with no "tbsp" units is skipped, so an extra pass is a no-op.
    private func migrateTablespoonUnitsIfNeeded() async {
        guard !isMigratingUnits else { return }
        let flagKey = "unitMigration.tbspToTbsp.v1.\(cloudKit.activeZoneID.zoneName)"
        guard !UserDefaults.standard.bool(forKey: flagKey) else { return }
        isMigratingUnits = true
        defer { isMigratingUnits = false }

        // Collect the recipes needing a rewrite, replacing exactly "tbsp".
        var pending: [Recipe] = []
        for recipe in recipes where recipe.ingredients.contains(where: { $0.unit == "tbsp" }) {
            var updated = recipe
            for i in updated.ingredients.indices where updated.ingredients[i].unit == "tbsp" {
                updated.ingredients[i].unit = "Tbsp"
            }
            pending.append(updated)
        }

        guard !pending.isEmpty else {
            // Nothing to migrate in this library — mark done so future loads
            // don't rescan.
            UserDefaults.standard.set(true, forKey: flagKey)
            return
        }

        var savedAll = true
        for recipe in pending {
            do {
                let saved = try await cloudKit.save(recipe)
                if let idx = recipes.firstIndex(where: { $0.id == saved.id }) {
                    recipes[idx] = saved
                }
            } catch {
                // e.g. a read-only partner record in a shared zone, or a transient
                // CloudKit error. Leave the flag unset so the next launch retries.
                savedAll = false
                print("[Library] Unit migration save failed for \(recipe.id):", error)
            }
        }

        LocalCache.save(recipes: recipes)
        // Only mark complete once every changed recipe persisted, so a partial
        // failure (offline mid-run) retries rather than silently leaving "tbsp".
        if savedAll { UserDefaults.standard.set(true, forKey: flagKey) }
    }

    // MARK: - Push change handling

    func handlePushChanges() async {
        do {
            let (changed, changedCats) = try await cloudKit.fetchChanges()
            for recipe in changed {
                if let idx = recipes.firstIndex(where: { $0.id == recipe.id }) {
                    recipes[idx] = recipe
                } else {
                    recipes.insert(recipe, at: 0)
                }
            }
            for cat in changedCats {
                if let idx = categories.firstIndex(where: { $0.id == cat.id }) {
                    categories[idx] = cat
                } else {
                    categories.append(cat)
                }
            }
            if !changed.isEmpty { LocalCache.save(recipes: recipes) }
            if !changedCats.isEmpty { LocalCache.save(categories: categories) }
        } catch {
            print("[Library] Push change error:", error)
        }
    }
}
