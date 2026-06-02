import Foundation
import CloudKit

/// A single recipe scheduled on a date in the weekly meal planner. Stored in the
/// *active* library's CloudKit zone (`MiseSharedZone` or an accepted shared
/// zone) alongside recipes — so a shared library's plan is visible to share
/// recipients under the existing zone-wide CKShare, and each library has its own
/// separate week.
///
/// `recipeTitle` is a denormalized snapshot of the recipe's name so a meal whose
/// recipe has been deleted (or isn't in the currently loaded library) still
/// renders, just as a non-tappable row.
struct PlannedMeal: Identifiable, Codable, Equatable {
    var id: String
    var recipeID: String
    var recipeTitle: String
    var date: Date
    var createdAt: Date

    init(id: String = UUID().uuidString,
         recipeID: String,
         recipeTitle: String,
         date: Date,
         createdAt: Date = .now) {
        self.id = id
        self.recipeID = recipeID
        self.recipeTitle = recipeTitle
        self.date = Calendar.current.startOfDay(for: date)
        self.createdAt = createdAt
    }

    // MARK: - CKRecord serialisation

    static let recordType = "PlannedMeal"

    init?(record: CKRecord) {
        guard let id = record["id"] as? String,
              let recipeID = record["recipeID"] as? String,
              let date = record["date"] as? Date else { return nil }
        self.id = id
        self.recipeID = recipeID
        self.recipeTitle = record["recipeTitle"] as? String ?? ""
        self.date = date
        self.createdAt = record["createdAt"] as? Date ?? .now
    }

    /// Builds the CKRecord for this meal. The record name is the meal `id`, so
    /// saves are deterministic and `.changedKeys` updates the right server row.
    func toRecord(in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: Self.recordType,
            recordID: CKRecord.ID(recordName: id, zoneID: zoneID)
        )
        record["id"] = id as CKRecordValue
        record["recipeID"] = recipeID as CKRecordValue
        record["recipeTitle"] = recipeTitle as CKRecordValue
        record["date"] = date as CKRecordValue
        record["createdAt"] = createdAt as CKRecordValue
        return record
    }
}
