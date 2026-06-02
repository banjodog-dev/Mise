import Foundation
import CloudKit

struct Category: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var color: String   // hex e.g. "#FF6B6B"
    var icon: String    // emoji e.g. "🥗"
    var cloudKitRecordID: CKRecord.ID?

    init(id: String = UUID().uuidString, name: String, color: String, icon: String) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
    }

    // MARK: - CKRecord serialisation

    static let recordType = "Category"

    init?(record: CKRecord) {
        guard
            let id = record["id"] as? String,
            let name = record["name"] as? String,
            let color = record["color"] as? String,
            let icon = record["icon"] as? String
        else { return nil }
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
        self.cloudKitRecordID = record.recordID
    }

    func toRecord(existingRecord: CKRecord? = nil) -> CKRecord {
        let record = existingRecord ?? CKRecord(recordType: Self.recordType)
        record["id"] = id as CKRecordValue
        record["name"] = name as CKRecordValue
        record["color"] = color as CKRecordValue
        record["icon"] = icon as CKRecordValue
        return record
    }

    // MARK: - Codable (excludes CKRecord.ID)
    enum CodingKeys: String, CodingKey {
        case id, name, color, icon
    }
}

// MARK: - Default categories
extension Category {
    static let defaults: [Category] = [
        Category(name: "Breakfast", color: "#FFD93D", icon: "🍳"),
        Category(name: "Lunch", color: "#6BCB77", icon: "🥗"),
        Category(name: "Dinner", color: "#4D96FF", icon: "🍝"),
        Category(name: "Snacks", color: "#FF6B6B", icon: "🍎"),
        Category(name: "Desserts", color: "#C77DFF", icon: "🍰"),
        Category(name: "Drinks", color: "#48CAE4", icon: "🥤"),
    ]
}
