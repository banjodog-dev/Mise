import Foundation
import Combine
import CloudKit

enum LibrarySort: String, CaseIterable, Identifiable {
    case lastOpened, newestFirst, oldestFirst, titleAZ, titleZA, highestRated
    case caloriesDesc, caloriesAsc, proteinDesc, proteinAsc
    case carbsDesc, carbsAsc, fatDesc, fatAsc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .lastOpened:   return "Last opened"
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

    static let sortMenuCases: [LibrarySort]  = [.newestFirst, .lastOpened, .oldestFirst, .titleAZ, .titleZA, .highestRated]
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
        case .lastOpened:
            result.sort(by: openedBefore)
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

    private func openedBefore(_ a: Recipe, _ b: Recipe) -> Bool {
        if a.lastOpened != b.lastOpened {
            return (a.lastOpened ?? .distantPast) > (b.lastOpened ?? .distantPast)
        }
        return a.createdAt > b.createdAt
    }

    private struct OpenKey: Hashable {
        let library: String
        let recipe: String
    }
    private var openTasks: [OpenKey: Task<Void, Never>] = [:]
    private var lastOpenWrites: [OpenKey: Date] = [:]

    func markOpened(id: String) {
        guard let index = recipes.firstIndex(where: { $0.id == id }) else { return }
        recipes[index].lastOpened = .now
        #if DEBUG
        if Self.isDemoLibrary { return }
        #endif
        let library = displayedLibraryKey ?? cloudKit.activeLibraryKey
        LocalCache.save(recipes: recipes, for: library)
        let recipe = recipes[index]
        guard library == cloudKit.activeLibraryKey, canSyncOpened(recipe) else { return }
        scheduleOpened(id: id, library: library)
    }

    private func scheduleOpened(id: String, library: String) {
        let key = OpenKey(library: library, recipe: id)
        guard openTasks[key] == nil else { return }
        let elapsed = Date.now.timeIntervalSince(lastOpenWrites[key] ?? .distantPast)
        let delay = max(1, 60 - elapsed)
        openTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self else { return }
            guard !Task.isCancelled, self.cloudKit.activeLibraryKey == library,
                  self.displayedLibraryKey == library,
                  let latest = self.recipes.first(where: { $0.id == id }),
                  self.canSyncOpened(latest) else {
                self.openTasks[key] = nil
                return
            }
            self.lastOpenWrites[key] = .now
            // Timestamp-only save: no reload, image upload, or user-facing error.
            do {
                _ = try await self.cloudKit.save(latest, lastOpenedOnly: true)
            } catch {
                // Keep the cached local timestamp; never retry a failed write.
                self.openTasks[key] = nil
                return
            }
            self.openTasks[key] = nil
            if self.cloudKit.activeLibraryKey == library,
               let current = self.recipes.first(where: { $0.id == id }),
               current.lastOpened != latest.lastOpened {
                self.scheduleOpened(id: id, library: library)
            }
        }
    }

    private func canSyncOpened(_ recipe: Recipe) -> Bool {
        guard recipe.cloudKitRecordID != nil else { return false }
        guard cloudKit.canSyncLastOpened else { return false }
        guard cloudKit.isShared else { return true }
        // Shared participants may only write records they created.
        guard recipe.creatorUserRecordName != nil else { return false }
        return recipe.wasAddedBy(localUserRecordName: cloudKit.localUserRecordName)
    }

    private func preservingOpened(_ incoming: [Recipe], local: [Recipe]) -> [Recipe] {
        let dates = Dictionary(local.compactMap { recipe -> (String, Date)? in
            guard let date = recipe.lastOpened else { return nil }
            return (recipe.id, date)
        }, uniquingKeysWith: { max($0, $1) })
        return incoming.map { recipe in
            var updated = recipe
            if let date = dates[recipe.id], date > (recipe.lastOpened ?? .distantPast) {
                updated.lastOpened = date
            }
            return updated
        }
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
            let localRecipes = LocalCache.loadLibrarySnapshot(for: libraryKey).recipes
            apply(changes, to: &snapshot)
            snapshot.recipes = preservingOpened(snapshot.recipes, local: localRecipes)
            snapshot.recipes = preservingOpened(snapshot.recipes, local: recipes)
            await LocalCache.saveLibrary(
                recipes: snapshot.recipes,
                categories: snapshot.categories,
                mealPlan: snapshot.mealPlan,
                changeToken: changes.serverChangeToken,
                for: libraryKey
            )
            guard !Task.isCancelled, cloudKit.activeLibraryKey == libraryKey else { return }
            recipes = preservingOpened(snapshot.recipes, local: recipes)
            LocalCache.save(recipes: recipes, for: libraryKey)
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
        var recipe = recipe
        recipe = preservingOpened([recipe], local: recipes)[0]
        let previousImageURL = recipes.first(where: { $0.id == recipe.id })?.imageAssetURL
        do {
            var saved = try await cloudKit.save(recipe)
            saved = preservingOpened([saved], local: recipes)[0]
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
                ingredients: demoIngredients(index, servings: [1, 2, 4, 6][index % 4]),
                steps: demoSteps(index),
                macrosPerServing: index.isMultiple(of: 3) ? nil : MacroSummary(
                    calories: Double(280 + index * 25),
                    protein: Double(10 + index * 2),
                    carbs: Double(30 + index * 3),
                    fat: Double(8 + index)
                ),
                imageURL: index.isMultiple(of: 4) ? nil :
                    "https://picsum.photos/seed/mise\(index + 1)/400/300",
                rating: index.isMultiple(of: 3) ? nil : 3 + index % 3,
                createdAt: now.addingTimeInterval(-Double(index) * 3600),
                lastOpened: [2, 6, 9].contains(index)
                    ? now.addingTimeInterval(-Double(index) * 600) : nil
            )
        }
    }

    // Per-serving amounts keep the varied demo serving counts realistic.
    func demoIngredients(_ index: Int, servings: Int) -> [Ingredient] {
        let items: [(String, Double, String)]
        switch index {
        case 0: items = [
            ("sourdough bread", 2, "slices"),
            ("oil", 0.5, "tsp"),
            ("avocado", 1, ""),
            ("lemon juice", 1, "tsp"),
            ("olive oil", 1, "tsp"),
            ("cherry tomatoes", 60, "g"),
            ("chilli flakes", 0.25, "tsp"),
            ("sea salt", 0.25, "tsp"),
        ]
        case 1: items = [
            ("plain flour", 60, "g"),
            ("milk", 75, "ml"),
            ("beaten egg", 0.5, ""),
            ("blueberries", 50, "g"),
            ("baking powder", 0.5, "tsp"),
            ("caster sugar", 1, "tsp"),
            ("butter", 10, "g"),
            ("maple syrup", 1, "Tbsp"),
        ]
        case 2: items = [
            ("rolled oats", 50, "g"),
            ("milk", 100, "ml"),
            ("Greek yoghurt", 60, "g"),
            ("chia seeds", 1, "tsp"),
            ("honey", 1, "tsp"),
            ("raspberries", 50, "g"),
            ("almonds", 10, "g"),
        ]
        case 3: items = [
            ("eggs", 2, ""),
            ("chopped tomatoes", 200, "g"),
            ("red pepper", 0.5, ""),
            ("onion", 0.5, ""),
            ("garlic", 1, "clove"),
            ("olive oil", 1, "Tbsp"),
            ("ground cumin", 0.5, "tsp"),
            ("smoked paprika", 0.5, "tsp"),
            ("parsley", 5, "g"),
        ]
        case 4: items = [
            ("brioche", 2, "slices"),
            ("egg", 1, ""),
            ("milk", 60, "ml"),
            ("ricotta", 60, "g"),
            ("lemon zest", 0.5, "tsp"),
            ("mixed berries", 80, "g"),
            ("butter", 10, "g"),
            ("honey", 2, "tsp"),
            ("vanilla extract", 0.25, "tsp"),
        ]
        case 5: items = [
            ("arborio rice", 80, "g"),
            ("mushrooms", 150, "g"),
            ("vegetable stock", 350, "ml"),
            ("onion", 0.5, ""),
            ("garlic", 1, "clove"),
            ("white wine", 40, "ml"),
            ("Parmesan", 20, "g"),
            ("butter", 15, "g"),
            ("thyme leaves", 0.5, "tsp"),
        ]
        case 6: items = [
            ("chicken leg quarter", 1, ""),
            ("potatoes", 200, "g"),
            ("carrot", 1, ""),
            ("lemon", 0.25, ""),
            ("garlic", 2, "cloves"),
            ("olive oil", 1, "Tbsp"),
            ("rosemary", 1, "sprig"),
            ("sea salt", 0.5, "tsp"),
        ]
        case 7: items = [
            ("firm tofu", 150, "g"),
            ("rice", 75, "g"),
            ("broccoli", 100, "g"),
            ("carrot", 1, ""),
            ("cornflour", 1, "Tbsp"),
            ("soy sauce", 1, "Tbsp"),
            ("sesame oil", 1, "tsp"),
            ("lime juice", 2, "tsp"),
            ("neutral oil", 1, "Tbsp"),
        ]
        case 8: items = [
            ("dried spaghetti", 90, "g"),
            ("chopped tomatoes", 200, "g"),
            ("garlic", 1, "clove"),
            ("olive oil", 1, "Tbsp"),
            ("fresh basil", 10, "g"),
            ("Parmesan", 15, "g"),
            ("sea salt", 0.5, "tsp"),
        ]
        case 9: items = [
            ("salmon fillet", 150, "g"),
            ("baby potatoes", 180, "g"),
            ("spinach", 80, "g"),
            ("peas", 60, "g"),
            ("lemon", 0.25, ""),
            ("olive oil", 2, "tsp"),
            ("Dijon mustard", 1, "tsp"),
            ("dill", 5, "g"),
        ]
        case 10: items = [
            ("drained chickpeas", 200, "g"),
            ("chopped tomatoes", 150, "g"),
            ("coconut milk", 100, "ml"),
            ("onion", 0.5, ""),
            ("garlic", 1, "clove"),
            ("ginger", 10, "g"),
            ("curry powder", 2, "tsp"),
            ("spinach", 50, "g"),
            ("neutral oil", 2, "tsp"),
            ("basmati rice", 60, "g"),
        ]
        case 11: items = [
            ("butternut squash", 300, "g"),
            ("onion", 0.5, ""),
            ("carrot", 1, ""),
            ("vegetable stock", 300, "ml"),
            ("olive oil", 2, "tsp"),
            ("ground cumin", 0.5, "tsp"),
            ("double cream", 1, "Tbsp"),
            ("pumpkin seeds", 1, "Tbsp"),
        ]
        case 12: items = [
            ("white fish fillet", 150, "g"),
            ("small tortillas", 3, ""),
            ("red cabbage", 60, "g"),
            ("Greek yoghurt", 40, "g"),
            ("lime", 0.5, ""),
            ("avocado", 0.5, ""),
            ("smoked paprika", 0.5, "tsp"),
            ("neutral oil", 2, "tsp"),
            ("coriander", 5, "g"),
        ]
        case 13: items = [
            ("lasagne sheets", 60, "g"),
            ("spinach", 150, "g"),
            ("ricotta", 100, "g"),
            ("passata", 150, "ml"),
            ("mozzarella", 40, "g"),
            ("Parmesan", 15, "g"),
            ("garlic", 1, "clove"),
            ("olive oil", 1, "tsp"),
            ("ground nutmeg", 0.125, "tsp"),
        ]
        default: return []
        }
        return items.map { item in
            Ingredient(name: item.0, quantity: item.1 * Double(servings), unit: item.2)
        }
    }

    func demoSteps(_ index: Int) -> [Step] {
        let instructions: [String]
        switch index {
        case 0: instructions = [
            "Halve the cherry tomatoes and toss with olive oil and a pinch of sea salt. Let them stand for 5 minutes while you prepare the toast so their juices mingle.",
            "Mash the avocado with lemon juice and the remaining sea salt, leaving a few small chunks for texture.",
            "Brush the sourdough bread with oil and toast until crisp and golden on both sides. Spread the avocado generously over each slice.",
            "Spoon over the cherry tomatoes and their juices, then finish with chilli flakes. Serve immediately while the bread is still warm.",
        ]
        case 1: instructions = [
            "Whisk the plain flour, baking powder and caster sugar in a bowl. In a jug, combine the milk and beaten egg.",
            "Pour the wet mixture into the dry ingredients and stir just until combined; a few small lumps will keep the pancakes tender. Fold in the blueberries.",
            "Melt a little butter in a frying pan over medium heat. Cook small ladlefuls of batter until bubbles appear, then flip and cook until golden underneath.",
            "Repeat with the remaining batter, adding butter as needed. Stack the pancakes and drizzle with maple syrup before serving.",
        ]
        case 2: instructions = [
            "Stir the rolled oats, milk, Greek yoghurt, chia seeds and honey together in a jar, scraping the bottom to make sure no dry oats remain.",
            "Cover and refrigerate for at least six hours or overnight, giving the chia seeds time to thicken the mixture.",
            "In the morning, stir well and add a splash of milk if you prefer a looser consistency.",
            "Top with raspberries and chopped almonds just before eating so the nuts stay crunchy.",
        ]
        case 3: instructions = [
            "Dice the onion and red pepper. Soften them in olive oil over medium heat for 8 minutes, stirring occasionally until the edges begin to colour.",
            "Add the minced garlic, ground cumin and smoked paprika and stir for 1 minute. Pour in the chopped tomatoes and simmer until the sauce is thick enough to hold a shallow well.",
            "Make two wells in the sauce and crack the eggs into them. Cover the pan and cook gently until the whites are set and the yolks remain soft.",
            "Scatter with chopped parsley and serve straight from the pan, spooning plenty of tomato sauce alongside each egg.",
        ]
        case 4: instructions = [
            "Whisk the egg, milk and vanilla extract in a shallow dish. In a separate bowl, beat the ricotta with lemon zest and half the honey until creamy.",
            "Dip the brioche into the egg mixture, turning once and allowing it to soak briefly without becoming so soft that it falls apart.",
            "Heat the butter in a frying pan and cook the soaked slices for 2-3 minutes on each side, until golden and set in the centre.",
            "Spread the warm toast with lemon ricotta, pile the mixed berries on top and drizzle with the remaining honey.",
        ]
        case 5: instructions = [
            "Keep the vegetable stock hot in a small saucepan. Slice the mushrooms and brown them in half the butter, working in batches if necessary so they fry rather than steam.",
            "Set the mushrooms aside. Soften the chopped onion in the remaining butter, add the garlic and thyme leaves, then stir in the arborio rice until every grain looks glossy.",
            "Pour in the white wine and stir until absorbed. Add hot vegetable stock a ladle at a time, stirring frequently and waiting until each addition is mostly absorbed before adding more.",
            "After about twenty minutes, when the rice is tender with a little bite, fold in the mushrooms and Parmesan. Rest for 2 minutes and serve while loose and creamy.",
        ]
        case 6: instructions = [
            "Heat the oven to 200°C. Cut the potatoes and carrot into even pieces and toss with half the olive oil and sea salt in a roasting tin.",
            "Pat the chicken leg quarter dry and rub with the remaining olive oil and sea salt. Place over the vegetables with the crushed garlic, rosemary and lemon wedge.",
            "Roast for 45-55 minutes, turning the vegetables halfway through, until the chicken reaches 75°C at the thickest part away from the bone.",
            "Transfer the chicken to a warm plate and rest for 10 minutes. Toss the vegetables through the roasting juices and serve with the rested chicken.",
        ]
        case 7: instructions = [
            "Press the firm tofu between clean towels, then cut into cubes. Cook the rice according to the packet instructions and keep covered until ready to serve.",
            "Toss the firm tofu with cornflour. Heat the neutral oil in a large frying pan and fry the cubes, turning gently until crisp and golden on several sides.",
            "Steam the broccoli until just tender and shave the carrot into ribbons. Whisk the soy sauce, sesame oil and lime juice together for the dressing.",
            "Divide the rice between bowls and arrange the tofu and vegetables on top. Spoon over the dressing just before eating to keep the tofu crisp.",
        ]
        case 8: instructions = [
            "Bring a large pan of water seasoned with sea salt to the boil. Gently warm the olive oil and sliced garlic in a separate pan until fragrant but not browned.",
            "Add the chopped tomatoes and simmer for 15 minutes, stirring occasionally and crushing any large pieces with the back of a spoon.",
            "Cook the dried spaghetti until just al dente. Reserve a mug of cooking water before draining, then transfer the pasta straight into the sauce.",
            "Toss with a splash of pasta water until glossy. Tear in the fresh basil, adjust the seasoning and serve with freshly grated Parmesan.",
        ]
        case 9: instructions = [
            "Boil the baby potatoes in salted water until tender, then drain. Stir the Dijon mustard with lemon juice, chopped dill and half the olive oil.",
            "Pat the salmon fillet dry. Heat the remaining olive oil in a non-stick pan and cook skin-side down until the skin is crisp, then turn and cook until the centre flakes easily.",
            "Add the peas to a small pan with a splash of water. Once hot, fold in the spinach and stir just until wilted, then drain excess liquid.",
            "Divide the greens and potatoes between plates, add the salmon and spoon the lemon and dill dressing over everything.",
        ]
        case 10: instructions = [
            "Cook the basmati rice according to the packet instructions. Meanwhile, finely chop the onion and soften it in the neutral oil over medium heat.",
            "Add the grated ginger, minced garlic and curry powder. Stir for 1 minute until fragrant, adding a splash of water if the spices begin to catch.",
            "Stir in the drained chickpeas, chopped tomatoes and coconut milk. Simmer uncovered for 15 minutes, stirring occasionally, until the sauce thickens around the chickpeas.",
            "Fold in the spinach and cook until wilted. Taste for seasoning and serve the curry over the hot basmati rice.",
        ]
        case 11: instructions = [
            "Heat the oven to 200°C. Peel and cube the butternut squash, toss with half the olive oil and roast for 30 minutes until tender and caramelised at the edges.",
            "Chop the onion and carrot and soften in the remaining olive oil in a saucepan. Stir in the ground cumin and cook briefly until fragrant.",
            "Add the roasted butternut squash and vegetable stock. Simmer for 10 minutes, then blend carefully until smooth, adding a little more water if the soup is too thick.",
            "Season to taste and ladle into warm bowls. Swirl in the double cream and scatter toasted pumpkin seeds over the top just before serving.",
        ]
        case 12: instructions = [
            "Finely shred the red cabbage and toss with half the lime juice and a pinch of salt. Stir the remaining lime juice into the Greek yoghurt to make a quick sauce.",
            "Cut the white fish fillet into thick strips, pat dry and rub with smoked paprika and neutral oil. Fry over medium-high heat until lightly browned and opaque all the way through.",
            "Warm the small tortillas in a dry frying pan, stacking them under a clean towel so they stay soft while you finish the fish.",
            "Fill each tortilla with cabbage, flaked fish and sliced avocado. Spoon over the lime yoghurt and finish with coriander leaves.",
        ]
        case 13: instructions = [
            "Heat the oven to 190°C. Soften the minced garlic in olive oil, add the passata and simmer for 10 minutes while you prepare the filling.",
            "Wilt the spinach in a covered pan with a splash of water. Drain, squeeze out as much liquid as possible, then chop and mix with ricotta and ground nutmeg.",
            "Spread a little tomato sauce in a small baking dish. Layer the lasagne sheets, spinach filling and sauce, repeating until used and finishing with sauce.",
            "Top with torn mozzarella and grated Parmesan. Bake for 35-40 minutes until bubbling and golden, then rest for 10 minutes before slicing.",
        ]
        default: return []
        }
        return (instructions + ["Serve immediately."]).map { Step(text: $0) }
    }

}
#endif
