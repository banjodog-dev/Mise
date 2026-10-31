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
        #if DEBUG
        if Self.isDemoLibrary {
            populateDemoLibrary()
            return
        }
        #endif
        // Hydrate the last-viewed library before any network work begins. Once
        // CloudKit setup resolves the full current identity, performLoad swaps to
        // that library's own cache before requesting its delta.
        let snapshot = LocalCache.loadLastLibrarySnapshot()
        self.recipes = snapshot.recipes
        self.categories = snapshot.categories
        self.displayedLibraryKey = LocalCache.lastLibrary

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

    /// Coalesces launch/foreground/push refreshes for the exact same library.
    /// Switching own/shared libraries cancels the previous operation instead of
    /// letting its result cross the database/zone-owner boundary.
    private var loadTask: Task<Void, Never>?
    private var inFlightLibraryKey: String?
    private var loadGeneration = 0
    private var loadingCount = 0
    private var displayedLibraryKey: String?
    private var imageBackfillTask: Task<Void, Never>?
    private var reloadRequested = false
    /// Consecutive empty-cache load failures, for bounded launch retry.
    private var retryCount = 0

    func load() async {
        #if DEBUG
        if Self.isDemoLibrary { return }
        #endif
        let libraryKey = cloudKit.activeLibraryKey
        if let loadTask, inFlightLibraryKey == libraryKey {
            await loadTask.value
            return
        }
        // Switching own/shared libraries must cancel the old database operation;
        // those zones often have the same name but different owners/databases.
        loadTask?.cancel()
        imageBackfillTask?.cancel()
        imageBackfillTask = nil
        loadGeneration += 1
        let generation = loadGeneration
        inFlightLibraryKey = libraryKey
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(libraryKey: libraryKey)
        }
        loadTask = task
        await task.value
        // Clear the shared slot only if a newer load hasn't already replaced it.
        if generation == loadGeneration {
            loadTask = nil
            inFlightLibraryKey = nil
            if reloadRequested {
                reloadRequested = false
                await load()
            }
        }
    }

    private func performLoad(libraryKey: String) async {
        loadingCount += 1
        isLoading = true
        error = nil
        defer {
            loadingCount -= 1
            isLoading = loadingCount > 0
        }

        LocalCache.prepareLibrary(libraryKey)
        LocalCache.markLibraryActive(libraryKey)
        var snapshot = LocalCache.loadLibrarySnapshot(for: libraryKey)
        let mutationGeneration = cloudKit.libraryMutationGeneration
        if displayedLibraryKey != libraryKey {
            recipes = snapshot.recipes
            categories = snapshot.categories
            displayedLibraryKey = libraryKey
        }

        do {
            let changes: LibraryChangeSet
            do {
                changes = try await cloudKit.fetchLibraryChanges(
                    previousServerChangeToken: snapshot.changeToken
                )
            } catch let ckError as CKError where ckError.code == .changeTokenExpired {
                // CloudKit pruned the token. Discard it and perform the rare full
                // bootstrap; this is the only normal path that replays the zone.
                LocalCache.clearChangeToken(for: libraryKey)
                snapshot.changeToken = nil
                changes = try await cloudKit.fetchLibraryChanges(previousServerChangeToken: nil)
            }

            guard !Task.isCancelled, cloudKit.activeLibraryKey == libraryKey else { return }
            guard cloudKit.libraryMutationGeneration == mutationGeneration else {
                // Keep optimistic/local mutation state intact. Since the token was
                // not committed, the requested follow-up safely replays this delta.
                reloadRequested = true
                return
            }
            apply(changes, to: &snapshot)
            await LocalCache.saveLibrary(
                recipes: snapshot.recipes,
                categories: snapshot.categories,
                mealPlan: snapshot.mealPlan,
                changeToken: changes.serverChangeToken,
                for: libraryKey
            )
            guard !Task.isCancelled, cloudKit.activeLibraryKey == libraryKey else { return }
            recipes = snapshot.recipes
            categories = snapshot.categories
            displayedLibraryKey = libraryKey
            retryCount = 0
            NotificationCenter.default.post(
                name: .libraryCacheDidSync,
                object: nil,
                userInfo: ["libraryKey": libraryKey]
            )
            // Fire-and-forget so the spinner clears as soon as the fetch lands;
            // the migration mutates `recipes` on the MainActor as it saves.
            Task { await migrateTablespoonUnitsIfNeeded(libraryKey: libraryKey) }
            scheduleAssetRepair(libraryKey: libraryKey)
            scheduleImageBackfillIfNeeded(libraryKey: libraryKey)
        } catch {
            guard !Task.isCancelled else { return }
            print("[Library] Sync failed for \(libraryKey):", error)
            // Stay on the cached data the VM was hydrated with; only surface
            // the error (and retry) if there's nothing cached to render.
            if recipes.isEmpty {
                self.error = error.localizedDescription
                scheduleEmptyCacheRetry()
            }
        }
    }

    private func apply(_ changes: LibraryChangeSet, to snapshot: inout LocalCache.LibrarySnapshot) {
        if changes.isInitial {
            snapshot.recipes = changes.recipes
            snapshot.categories = changes.categories
            snapshot.mealPlan = changes.plannedMeals
        } else {
            for recipe in changes.recipes {
                if let index = snapshot.recipes.firstIndex(where: { $0.id == recipe.id }) {
                    snapshot.recipes[index] = recipe
                } else {
                    snapshot.recipes.append(recipe)
                }
            }
            for category in changes.categories {
                if let index = snapshot.categories.firstIndex(where: { $0.id == category.id }) {
                    snapshot.categories[index] = category
                } else {
                    snapshot.categories.append(category)
                }
            }
            for meal in changes.plannedMeals {
                if let index = snapshot.mealPlan.firstIndex(where: { $0.id == meal.id }) {
                    snapshot.mealPlan[index] = meal
                } else {
                    snapshot.mealPlan.append(meal)
                }
            }
            snapshot.recipes.removeAll { recipe in
                let deleted = changes.deletedRecipeIDs.contains {
                    recipe.cloudKitRecordID == $0 || recipe.id == $0.recordName
                }
                if deleted { LocalImageStore.removeManagedImage(at: recipe.imageAssetURL) }
                return deleted
            }
            snapshot.categories.removeAll { category in
                changes.deletedCategoryIDs.contains {
                    category.cloudKitRecordID == $0 || category.id == $0.recordName
                }
            }
            snapshot.mealPlan.removeAll { meal in
                changes.deletedPlannedMealIDs.contains { meal.id == $0.recordName }
            }
        }
        snapshot.recipes.sort { $0.createdAt > $1.createdAt }
        snapshot.mealPlan.sort { $0.createdAt < $1.createdAt }
        snapshot.changeToken = changes.serverChangeToken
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
        let libraryKey = cloudKit.activeLibraryKey
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self,
                  self.recipes.isEmpty,
                  self.cloudKit.activeLibraryKey == libraryKey else { return }
            await self.load()
        }
    }

    // MARK: - Missing image repair

    /// Older imports may contain only a signed social thumbnail URL after the
    /// original best-effort local download failed. Repair these records in the
    /// background so refresh completion never waits on scraping or image upload.
    private var assetRepairTask: Task<Void, Never>?
    private var attemptedAssetRepairs: Set<CKRecord.ID> = []

    private func scheduleAssetRepair(libraryKey: String) {
        guard assetRepairTask == nil else { return }
        let candidates = recipes
        assetRepairTask = Task { [weak self] in
            guard let self else { return }
            defer { self.assetRepairTask = nil }
            let ids = await Task.detached(priority: .utility) {
                candidates.compactMap { recipe -> CKRecord.ID? in
                    if recipe.imageNeedsRepair { return recipe.cloudKitRecordID }
                    guard let url = recipe.imageAssetURL,
                          !LocalImageStore.isManaged(url) || !FileManager.default.fileExists(atPath: url.path)
                    else { return nil }
                    return recipe.cloudKitRecordID
                }
            }.value.filter { !self.attemptedAssetRepairs.contains($0) }
            let batch = Array(ids.prefix(12))
            self.attemptedAssetRepairs.formUnion(batch)
            let repaired = await self.cloudKit.repairImageRecords(batch)
            guard self.cloudKit.activeLibraryKey == libraryKey else { return }
            for recipe in repaired {
                if let index = self.recipes.firstIndex(where: { $0.id == recipe.id }),
                   candidates.first(where: { $0.id == recipe.id }) == self.recipes[index] {
                    self.recipes[index] = recipe
                }
            }
            if !repaired.isEmpty {
                LocalCache.save(recipes: self.recipes, for: libraryKey)
                NotificationCenter.default.post(name: .recipeImagesShouldRetry, object: nil)
            }
        }
    }

    private func scheduleImageBackfillIfNeeded(libraryKey: String) {
        guard imageBackfillTask == nil else { return }
        let candidates = recipes.filter { recipe in
            let assetMissing: Bool
            if recipe.imageAssetURL != nil {
                assetMissing = false // Existing CKAssets use targeted record repair.
            } else {
                assetMissing = recipe.imageAssetURL == nil
            }
            return assetMissing && (recipe.imageURL != nil || recipe.sourceURL != nil)
        }
        guard !candidates.isEmpty else { return }

        let defaultsKey = "imageBackfill.lastAttempt.v1"
        let now = Date().timeIntervalSince1970
        var attempts = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        if let last = attempts[libraryKey], now - last < 24 * 60 * 60 { return }
        attempts[libraryKey] = now
        UserDefaults.standard.set(attempts, forKey: defaultsKey)

        imageBackfillTask = Task { [weak self] in
            guard let self else { return }
            defer { self.imageBackfillTask = nil }
            let service = ImportService()
            var didRepair = false
            for recipe in candidates {
                guard !Task.isCancelled, self.cloudKit.activeLibraryKey == libraryKey else { return }
                var localURL: URL?
                if let remote = recipe.imageURL.flatMap(URL.init) {
                    localURL = await service.persistImage(from: remote)
                }
                if localURL == nil, let sourceURL = recipe.sourceURL {
                    localURL = try? await service.fetchThumbnail(forSourceURL: sourceURL)
                }
                guard let localURL,
                      !Task.isCancelled,
                      self.cloudKit.activeLibraryKey == libraryKey else { continue }
                var repaired = recipe
                repaired.imageAssetURL = localURL
                repaired.imageRevision = nil
                await self.save(repaired)
                didRepair = true
            }
            if didRepair { NotificationCenter.default.post(name: .recipeImagesShouldRetry, object: nil) }
        }
    }

    // MARK: - CRUD

    func save(_ recipe: Recipe) async {
        #if DEBUG
        if Self.isDemoLibrary {
            if let index = recipes.firstIndex(where: { $0.id == recipe.id }) {
                recipes[index] = recipe
            } else {
                recipes.insert(recipe, at: 0)
            }
            return
        }
        #endif
        let previousImageURL = recipes.first(where: { $0.id == recipe.id })?.imageAssetURL
        do {
            let saved = try await cloudKit.save(recipe)
            if let idx = recipes.firstIndex(where: { $0.id == saved.id }) {
                recipes[idx] = saved
            } else {
                recipes.insert(saved, at: 0)
            }
            if previousImageURL != saved.imageAssetURL {
                LocalImageStore.removeManagedImage(at: previousImageURL)
            }
            LocalCache.save(recipes: recipes, for: cloudKit.activeLibraryKey)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ recipe: Recipe) async {
        #if DEBUG
        if Self.isDemoLibrary {
            recipes.removeAll { $0.id == recipe.id }
            return
        }
        #endif
        do {
            try await cloudKit.delete(recipe)
            recipes.removeAll { $0.id == recipe.id }
            LocalImageStore.removeManagedImage(at: recipe.imageAssetURL)
            LocalCache.save(recipes: recipes, for: cloudKit.activeLibraryKey)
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
    private func migrateTablespoonUnitsIfNeeded(libraryKey: String) async {
        guard !isMigratingUnits, cloudKit.activeLibraryKey == libraryKey else { return }
        let flagKey = "unitMigration.tbspToTbsp.v1.\(libraryKey)"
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
            guard cloudKit.activeLibraryKey == libraryKey else { return }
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

        LocalCache.save(recipes: recipes, for: libraryKey)
        // Only mark complete once every changed recipe persisted, so a partial
        // failure (offline mid-run) retries rather than silently leaving "tbsp".
        if savedAll { UserDefaults.standard.set(true, forKey: flagKey) }
    }

    // MARK: - Push change handling

    func handlePushChanges() async {
        await load()
    }
}

#if DEBUG
// MARK: - In-memory simulator demo (-MiseDemoLibrary); never persisted
private extension RecipeLibraryViewModel {
    static var isDemoLibrary: Bool {
        ProcessInfo.processInfo.arguments.contains("-MiseDemoLibrary")
    }

    func populateDemoLibrary() {
        categories = [
            Category(id: "demo-breakfast", name: "Breakfast", color: "#FFD93D", icon: "🍳"),
            Category(id: "demo-dinner", name: "Dinner", color: "#4D96FF", icon: "🍝"),
        ]
        let titles = [
            "Avocado Toast", "Blueberry Pancakes", "Overnight Oats",
            "Shakshuka", "Lemon Ricotta French Toast with Summer Berries",
            "Mushroom Risotto", "Roast Chicken", "Crispy Tofu Bowls",
            "Tomato & Basil Pasta", "Salmon with Greens", "Chickpea Curry",
            "Butternut Squash Soup", "Fish Tacos", "Spinach Lasagne",
        ]
        let now = Date.now
        recipes = titles.enumerated().map { index, title in
            Recipe(
                id: "demo-recipe-\(index + 1)",
                title: title,
                categoryID: index < 5 ? "demo-breakfast" : "demo-dinner",
                tags: index.isMultiple(of: 2) ? ["quick"] : [],
                servings: [1, 2, 4, 6][index % 4],
                macrosPerServing: index.isMultiple(of: 3) ? nil : MacroSummary(
                    calories: Double(280 + index * 25),
                    protein: Double(10 + index * 2),
                    carbs: Double(30 + index * 3),
                    fat: Double(8 + index)
                ),
                imageURL: index.isMultiple(of: 4) ? nil :
                    "https://picsum.photos/seed/mise\(index + 1)/400/300",
                rating: index.isMultiple(of: 3) ? nil : 3 + index % 3,
                createdAt: now.addingTimeInterval(-Double(index) * 3600)
            )
        }
    }
}
#endif
