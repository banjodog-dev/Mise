import Foundation
import CloudKit

nonisolated private final class LibraryFetchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private var timeoutTask: Task<Void, Never>?

    func installTimeout(_ task: Task<Void, Never>) {
        lock.lock()
        if didResume {
            lock.unlock()
            task.cancel()
        } else {
            timeoutTask = task
            lock.unlock()
        }
    }

    @discardableResult
    func resume(
        _ continuation: CheckedContinuation<Void, Error>,
        with result: Result<Void, Error>
    ) -> Bool {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return false
        }
        didResume = true
        let taskToCancel = timeoutTask
        self.timeoutTask = nil
        lock.unlock()
        taskToCancel?.cancel()
        continuation.resume(with: result)
        return true
    }
}

/// One token-bounded batch from the active recipe-library zone. Marked
/// unchecked only because CloudKit's token and record-ID classes don't declare
/// Sendable; the operation has finished before this value crosses actors.
struct LibraryChangeSet: @unchecked Sendable {
    let isInitial: Bool
    var recipes: [Recipe]
    var categories: [Category]
    var plannedMeals: [PlannedMeal]
    var deletedRecipeIDs: [CKRecord.ID]
    var deletedCategoryIDs: [CKRecord.ID]
    var deletedPlannedMealIDs: [CKRecord.ID]
    let serverChangeToken: CKServerChangeToken
}

// Weekly meal-planner CloudKit storage. PlannedMeal records live in the *active*
// library zone — the user's own `MiseSharedZone` or an accepted shared zone, the
// same zone as recipes — so a shared library's plan rides the existing zone-wide
// CKShare and is visible to recipients. The planner is per-library: switching
// libraries changes `activeZoneID`, so it changes the plan that's shown.
//
// The zone itself always exists already by the time the app runs: the user's own
// zone is created in `setup()`, and a shared zone exists once its share is
// accepted — so no ensure-zone step is needed here.
//
// Kept in its own file (Mise target only) so the ShareExtension — which also
// compiles CloudKitService.swift — doesn't need the PlannedMeal type.
extension CloudKitService {

    /// Fetches only changes since `previousServerChangeToken`. The first call
    /// (nil token) is the sole full-zone bootstrap; every later launch, foreground
    /// sync, and pull-to-refresh is a small delta request. Recipes, categories,
    /// and planned meals share one operation and one durable token.
    func fetchLibraryChanges(
        previousServerChangeToken: CKServerChangeToken?
    ) async throws -> LibraryChangeSet {
        let started = Date()
        let zoneID = activeZoneID
        let database = activeDB
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        config.previousServerChangeToken = previousServerChangeToken

        var recipes: [Recipe] = []
        var categories: [Category] = []
        var plannedMeals: [PlannedMeal] = []
        var deletedRecipeIDs: [CKRecord.ID] = []
        var deletedCategoryIDs: [CKRecord.ID] = []
        var deletedPlannedMealIDs: [CKRecord.ID] = []
        var finalToken: CKServerChangeToken?
        var itemError: Error?
        var zoneError: Error?
        let deadline: Duration = previousServerChangeToken == nil ? .seconds(30) : .seconds(12)
        let gate = LibraryFetchGate()

        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [zoneID],
            configurationsByRecordZoneID: [zoneID: config]
        )
        operation.configuration = Self.boundedConfiguration()
        operation.recordWasChangedBlock = { _, result in
            switch result {
            case .failure(let error):
                // Never advance the token past a record that failed (commonly a
                // transient CKAsset download); otherwise it would be skipped forever.
                if itemError == nil { itemError = error }
            case .success(let record):
                switch record.recordType {
                case Recipe.recordType:
                    guard var recipe = Recipe(record: record) else { return }
                    recipe.imageAssetURL = Self.persistFetchedImage(for: record, recipeID: recipe.id)
                    recipe.imageNeedsRepair = record["imageAsset"] is CKAsset && recipe.imageAssetURL == nil
                    recipe.imageRevision = recipe.imageAssetURL.flatMap { try? String(contentsOf: $0.appendingPathExtension("revision"), encoding: .utf8) }
                    if recipe.imageAssetURL == nil {
                        recipe.imageAssetURL = (record["imageAsset"] as? CKAsset)?.fileURL
                    }
                    recipes.append(recipe)
                case Category.recordType:
                    if let category = Category(record: record) { categories.append(category) }
                case PlannedMeal.recordType:
                    if let meal = PlannedMeal(record: record) { plannedMeals.append(meal) }
                default:
                    break
                }
            }
        }
        operation.recordWithIDWasDeletedBlock = { recordID, recordType in
            switch recordType {
            case Recipe.recordType:      deletedRecipeIDs.append(recordID)
            case Category.recordType:    deletedCategoryIDs.append(recordID)
            case PlannedMeal.recordType: deletedPlannedMealIDs.append(recordID)
            default:                     break
            }
        }
        operation.recordZoneFetchResultBlock = { _, result in
            switch result {
            case .success(let result): finalToken = result.serverChangeToken
            case .failure(let error):  zoneError = error
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.fetchRecordZoneChangesResultBlock = { result in
                    switch result {
                    case .failure(let error):
                        gate.resume(continuation, with: .failure(error))
                    case .success:
                        if let error = zoneError ?? itemError {
                            gate.resume(continuation, with: .failure(error))
                        } else if finalToken == nil {
                            gate.resume(continuation, with: .failure(CloudKitError.unknown(
                                NSError(domain: "Mise.LibrarySync", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "CloudKit returned no change token."])
                            )))
                        } else {
                            gate.resume(continuation, with: .success(()))
                        }
                    }
                }
                database.add(operation)
                let timeoutTask = Task.detached {
                    try? await Task.sleep(for: deadline)
                    guard !Task.isCancelled else { return }
                    if gate.resume(continuation, with: .failure(CloudKitError.timedOut)) {
                        operation.cancel()
                    }
                }
                gate.installTimeout(timeoutTask)
            }
        } onCancel: {
            operation.cancel()
        }

        let elapsed = Date().timeIntervalSince(started)
        print(String(format: "[CK] Library %@ in %.2fs — %d recipes, %d categories, %d meals, %d deletions",
                     previousServerChangeToken == nil ? "bootstrap" : "delta",
                     elapsed,
                     recipes.count,
                     categories.count,
                     plannedMeals.count,
                     deletedRecipeIDs.count + deletedCategoryIDs.count + deletedPlannedMealIDs.count))

        return LibraryChangeSet(
            isInitial: previousServerChangeToken == nil,
            recipes: recipes,
            categories: categories,
            plannedMeals: plannedMeals,
            deletedRecipeIDs: deletedRecipeIDs,
            deletedCategoryIDs: deletedCategoryIDs,
            deletedPlannedMealIDs: deletedPlannedMealIDs,
            serverChangeToken: finalToken!
        )
    }

    func fetchPlannedMeals() async throws -> [PlannedMeal] {
        var records: [CKRecord] = []
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        config.desiredKeys = ["id", "recipeID", "recipeTitle", "date", "createdAt"]
        let database = activeDB
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [activeZoneID],
            configurationsByRecordZoneID: [activeZoneID: config]
        )
        operation.configuration = Self.boundedConfiguration()
        operation.recordWasChangedBlock = { _, result in
            if case .success(let record) = result { records.append(record) }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.fetchRecordZoneChangesResultBlock = { result in
                    switch result {
                    case .success:        continuation.resume()
                    case .failure(let e): continuation.resume(throwing: e)
                    }
                }
                database.add(operation)
            }
        } onCancel: {
            operation.cancel()
        }

        return records
            .filter { $0.recordType == PlannedMeal.recordType }
            .compactMap { PlannedMeal(record: $0) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func savePlannedMeal(_ meal: PlannedMeal) async throws {
        noteLibraryMutation()
        let database = activeDB
        let record = meal.toRecord(in: activeZoneID)
        let (results, _) = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .changedKeys
        )
        _ = try results[record.recordID]?.get()
    }

    func deletePlannedMeal(_ meal: PlannedMeal) async throws {
        noteLibraryMutation()
        let recordID = CKRecord.ID(recordName: meal.id, zoneID: activeZoneID)
        let database = activeDB
        try await database.deleteRecord(withID: recordID)
    }
}
