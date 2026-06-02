import Foundation
import CloudKit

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

    func fetchPlannedMeals() async throws -> [PlannedMeal] {
        var records: [CKRecord] = []
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [activeZoneID],
            configurationsByRecordZoneID: [activeZoneID: config]
        )
        operation.recordWasChangedBlock = { _, result in
            if case .success(let record) = result { records.append(record) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            operation.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success:        continuation.resume()
                case .failure(let e): continuation.resume(throwing: e)
                }
            }
            activeDB.add(operation)
        }

        return records
            .filter { $0.recordType == PlannedMeal.recordType }
            .compactMap { PlannedMeal(record: $0) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func savePlannedMeal(_ meal: PlannedMeal) async throws {
        let record = meal.toRecord(in: activeZoneID)
        let (results, _) = try await activeDB.modifyRecords(
            saving: [record], deleting: [], savePolicy: .changedKeys
        )
        _ = try results[record.recordID]?.get()
    }

    func deletePlannedMeal(_ meal: PlannedMeal) async throws {
        let recordID = CKRecord.ID(recordName: meal.id, zoneID: activeZoneID)
        try await activeDB.deleteRecord(withID: recordID)
    }
}
