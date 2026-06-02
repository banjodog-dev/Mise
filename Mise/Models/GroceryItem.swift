import Foundation
import CloudKit

/// A supermarket aisle. The backend AI categoriser returns one of these raw
/// values; `.other` is the fallback for uncategorised items (offline adds, or
/// anything the AI can't place). `allCases` order is also the display order.
enum GrocerySection: String, CaseIterable, Codable, Equatable {
    case produce     = "Produce"
    case dairyEggs   = "Dairy & Eggs"
    case meatSeafood = "Meat & Seafood"
    case bakery      = "Bakery"
    case pantry      = "Pantry"
    case frozen      = "Frozen"
    case beverages   = "Beverages"
    case household   = "Household"
    case other       = "Other"

    var systemImage: String {
        switch self {
        case .produce:     return "leaf"
        case .dairyEggs:   return "drop"
        case .meatSeafood: return "fish"
        case .bakery:      return "birthday.cake"
        case .pantry:      return "archivebox"
        case .frozen:      return "snowflake"
        case .beverages:   return "cup.and.saucer"
        case .household:   return "house"
        case .other:       return "bag"
        }
    }
}

/// A single grocery-list entry. Stored in the user's private CloudKit zone
/// (`MiseGroceryZone`) — never in the shared library zone — so the list syncs
/// across the user's own devices but is never visible to share recipients.
struct GroceryItem: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var quantity: Double?
    var unit: String?
    var section: GrocerySection
    var isChecked: Bool
    var createdAt: Date

    init(id: String = UUID().uuidString,
         name: String,
         quantity: Double? = nil,
         unit: String? = nil,
         section: GrocerySection = .other,
         isChecked: Bool = false,
         createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.quantity = quantity
        self.unit = unit
        self.section = section
        self.isChecked = isChecked
        self.createdAt = createdAt
    }

    /// The name with its amount in parens — e.g. "onion (3 cups)" — for display
    /// and sharing. Falls back to the bare name when there's no quantity (manual
    /// adds, or items created before structured quantities existed).
    var displayText: String {
        guard let quantity, quantity > 0 else { return name }
        let amount = quantity.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(quantity))"
            : String(format: "%.1f", quantity)
        if let unit, !unit.isEmpty {
            return "\(name) (\(amount) \(unit))"
        }
        return "\(name) (\(amount))"
    }

    // MARK: - CKRecord serialisation

    static let recordType = "GroceryItem"

    init?(record: CKRecord) {
        guard let id = record["id"] as? String,
              let name = record["name"] as? String else { return nil }
        self.id = id
        self.name = name
        self.quantity = (record["quantity"] as? NSNumber)?.doubleValue
        self.unit = record["unit"] as? String
        self.section = GrocerySection(rawValue: record["section"] as? String ?? "") ?? .other
        self.isChecked = (record["isChecked"] as? Int ?? 0) == 1
        self.createdAt = record["createdAt"] as? Date ?? .now
    }

    /// Builds the CKRecord for this item. The record name is the item `id`, so
    /// saves are deterministic and `.changedKeys` updates the right server row.
    func toRecord(in zoneID: CKRecordZone.ID) -> CKRecord {
        let record = CKRecord(
            recordType: Self.recordType,
            recordID: CKRecord.ID(recordName: id, zoneID: zoneID)
        )
        record["id"] = id as CKRecordValue
        record["name"] = name as CKRecordValue
        record["quantity"] = quantity.map { NSNumber(value: $0) }
        record["unit"] = unit as? CKRecordValue
        record["section"] = section.rawValue as CKRecordValue
        record["isChecked"] = (isChecked ? 1 : 0) as CKRecordValue
        record["createdAt"] = createdAt as CKRecordValue
        return record
    }
}
