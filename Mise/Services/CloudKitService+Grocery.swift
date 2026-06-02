import Foundation
import CloudKit

// Grocery-list CloudKit storage. The list lives in a dedicated zone in the
// user's *private* database (never the shared library zone), so it syncs across
// the user's own devices but is never shared with library recipients.
//
// Kept in its own file (Mise target only) so the ShareExtension — which also
// compiles CloudKitService.swift — doesn't need the GroceryItem type.
extension CloudKitService {

    private var groceryDB: CKDatabase { CK.container.privateCloudDatabase }

    /// Creates the grocery zone if it hasn't been created this session.
    /// Guarded by `groceryZoneReady`, so it does one network round trip on the
    /// first grocery operation and is free thereafter — meaning every grocery
    /// operation can (and must) call it before touching the zone.
    private func ensureGroceryZone() async throws {
        guard !groceryZoneReady else { return }
        _ = try await groceryDB.save(CKRecordZone(zoneID: CK.groceryZoneID))
        groceryZoneReady = true
    }

    func fetchGroceryItems() async throws -> [GroceryItem] {
        try await ensureGroceryZone()

        var records: [CKRecord] = []
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [CK.groceryZoneID],
            configurationsByRecordZoneID: [CK.groceryZoneID: config]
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
            groceryDB.add(operation)
        }

        return records
            .filter { $0.recordType == GroceryItem.recordType }
            .compactMap { GroceryItem(record: $0) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func saveGroceryItem(_ item: GroceryItem) async throws {
        try await ensureGroceryZone()
        let record = item.toRecord(in: CK.groceryZoneID)
        let (results, _) = try await groceryDB.modifyRecords(
            saving: [record], deleting: [], savePolicy: .changedKeys
        )
        _ = try results[record.recordID]?.get()
    }

    func deleteGroceryItem(_ item: GroceryItem) async throws {
        try await ensureGroceryZone()
        let recordID = CKRecord.ID(recordName: item.id, zoneID: CK.groceryZoneID)
        try await groceryDB.deleteRecord(withID: recordID)
    }
}
