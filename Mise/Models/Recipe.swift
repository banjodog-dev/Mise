import Foundation
import CloudKit

struct Ingredient: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var quantity: Double
    var unit: String
    // Optional component grouping, e.g. "For the dressing". Set during import
    // when the source recipe explicitly delimits components; otherwise nil.
    var section: String? = nil
}

/// A single instruction step. Carries an optional `section` for the same
/// grouping reason as Ingredient (e.g. "Filling", "Topping").
///
/// Codable is hand-written to stay wire-compatible with the legacy `[String]`
/// shape that older CKRecord rows use:
///   • Decode: a JSON string element becomes a Step with nil section.
///   • Encode: a Step with nil section is written as a plain string, so a
///     recipe with no sections round-trips into the same `["…", "…"]` JSON
///     older clients can already read.
struct Step: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var text: String
    var section: String? = nil

    init(id: String = UUID().uuidString, text: String, section: String? = nil) {
        self.id = id
        self.text = text
        self.section = section
    }

    enum CodingKeys: String, CodingKey { case id, text, section }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            self.id = UUID().uuidString
            self.text = raw
            self.section = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.text = try c.decode(String.self, forKey: .text)
        self.section = try? c.decode(String.self, forKey: .section)
    }

    func encode(to encoder: Encoder) throws {
        if section == nil {
            var c = encoder.singleValueContainer()
            try c.encode(text)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(text, forKey: .text)
            try c.encode(section, forKey: .section)
        }
    }
}

struct Recipe: Identifiable, Hashable {
    var id: String
    var title: String
    var description: String?
    var sourceURL: String?
    var categoryID: String?
    var tags: [String]
    var servings: Int
    var ingredients: [Ingredient]
    var steps: [Step]
    var macrosPerServing: MacroSummary?
    var imageURL: String?          // remote URL (fallback, may expire)
    var imageAssetURL: URL?        // local file URL from CKAsset (preferred)
    /// Image-content fingerprint used to refresh the view when the
    /// stable local asset path is overwritten with newer bytes.
    var imageRevision: String?
    /// Local-only marker; never discard the library delta token for an asset failure.
    var imageNeedsRepair = false
    var rating: Int?               // 1...5; nil = unrated
    var createdAt: Date
    var lastOpened: Date? = nil
    var cloudKitRecordID: CKRecord.ID?

    /// CKRecord's system-managed `creatorUserRecordID.recordName` — who
    /// uploaded this recipe. nil for locally-built (unsaved) recipes and for
    /// cached recipes from before this field was tracked. Use `wasAddedBy(_:)`
    /// to compare rather than equality directly: CloudKit stamps records the
    /// *current* user created with the `__defaultOwner__` placeholder, which
    /// doesn't equal the user's real record-name hash.
    var creatorUserRecordName: String?

    // Transient: set by the editor when the user explicitly removes the
    // photo, read during save to clear the CKAsset server-side. Without
    // this, a nil imageAssetURL is indistinguishable from "no change".
    var imageRemoved: Bool = false

    init(
        id: String = UUID().uuidString,
        title: String,
        description: String? = nil,
        sourceURL: String? = nil,
        categoryID: String? = nil,
        tags: [String] = [],
        servings: Int = 1,
        ingredients: [Ingredient] = [],
        steps: [Step] = [],
        macrosPerServing: MacroSummary? = nil,
        imageURL: String? = nil,
        rating: Int? = nil,
        createdAt: Date = .now,
        lastOpened: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.sourceURL = sourceURL
        self.categoryID = categoryID
        self.tags = tags
        self.servings = servings
        self.ingredients = ingredients
        self.steps = steps
        self.macrosPerServing = macrosPerServing
        self.imageURL = imageURL
        self.rating = rating
        self.createdAt = createdAt
        self.lastOpened = lastOpened
    }

    // MARK: - CKRecord serialisation

    static let recordType = "Recipe"

    init?(record: CKRecord) {
        guard
            let id = record["id"] as? String,
            let title = record["title"] as? String,
            let servings = record["servings"] as? Int,
            let createdAt = record["createdAt"] as? Date
        else { return nil }

        self.id = id
        self.title = title
        self.servings = servings
        self.createdAt = createdAt
        self.cloudKitRecordID = record.recordID
        self.creatorUserRecordName = record.creatorUserRecordID?.recordName
        self.imageRevision = nil

        self.description = record["description"] as? String
        self.sourceURL = record["sourceURL"] as? String
        self.categoryID = record["categoryID"] as? String
        self.tags = (record["tags"] as? [String]) ?? []
        self.imageURL = record["imageURL"] as? String
        self.lastOpened = record["lastOpened"] as? Date
        self.rating = record["rating"] as? Int

        // CKAsset image
        if let asset = record["imageAsset"] as? CKAsset {
            self.imageAssetURL = asset.fileURL
        }

        // Decode JSON-encoded arrays
        if let data = record["ingredientsJSON"] as? Data {
            self.ingredients = (try? JSONDecoder().decode([Ingredient].self, from: data)) ?? []
        } else {
            self.ingredients = []
        }

        if let data = record["stepsJSON"] as? Data {
            // Step's custom decoder accepts both legacy plain strings and the
            // new object shape, so a single decode handles either wire format.
            self.steps = (try? JSONDecoder().decode([Step].self, from: data)) ?? []
        } else {
            self.steps = []
        }

        if let data = record["macrosJSON"] as? Data {
            self.macrosPerServing = try? JSONDecoder().decode(MacroSummary.self, from: data)
        }
    }

    func toRecord(existingRecord: CKRecord? = nil, imageFileURL: URL? = nil) -> CKRecord {
        let record = existingRecord ?? CKRecord(recordType: Self.recordType)
        record["id"] = id as CKRecordValue
        record["title"] = title as CKRecordValue
        record["servings"] = servings as CKRecordValue
        record["createdAt"] = createdAt as CKRecordValue
        // lastOpened is not deployed in Production. Only the optional,
        // timestamp-only save may attempt to write it.

        record["description"] = description as? CKRecordValue
        record["sourceURL"] = sourceURL as? CKRecordValue
        record["categoryID"] = categoryID as? CKRecordValue
        // Stored as a native CloudKit string list. Skipped when empty: CloudKit's
        // auto-schema rejects an empty list when the field doesn't yet exist
        // ("cannot use an empty list to initialize a new field"), and under the
        // .changedKeys save policy, omitting the key preserves the server value —
        // matching how the other optional fields above behave when nil.
        record["tags"] = tags.isEmpty ? nil : (tags as CKRecordValue)
        record["imageURL"] = imageURL as? CKRecordValue
        record["rating"] = rating as? CKRecordValue

        // Attach image as CKAsset if we have a local file, or clear the
        // asset server-side when the user explicitly removed the photo.
        if let fileURL = imageFileURL {
            record["imageAsset"] = CKAsset(fileURL: fileURL)
        } else if imageRemoved {
            record["imageAsset"] = nil
        }

        if let data = try? JSONEncoder().encode(ingredients) {
            record["ingredientsJSON"] = data as CKRecordValue
        }
        if let data = try? JSONEncoder().encode(steps) {
            record["stepsJSON"] = data as CKRecordValue
        }
        if let macros = macrosPerServing, let data = try? JSONEncoder().encode(macros) {
            record["macrosJSON"] = data as CKRecordValue
        }

        return record
    }

    // MARK: - Hashable
    //
    // == must compare all fields, not just id. SwiftUI uses Equatable to decide
    // whether a view's input has changed; an id-only == makes in-place edits
    // (e.g., user picked a new photo — same id, new imageAssetURL) diff as equal
    // and the library cards never re-render, leaving the stale image on screen
    // until a full reload.
    //
    // hash stays id-only so NavigationLink(value:) and ForEach stay stable when
    // unrelated fields change. Hashable only requires equal values to share a
    // hash, not the converse, so this is well-formed.
    static func == (lhs: Recipe, rhs: Recipe) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.description == rhs.description &&
        lhs.sourceURL == rhs.sourceURL &&
        lhs.categoryID == rhs.categoryID &&
        lhs.tags == rhs.tags &&
        lhs.servings == rhs.servings &&
        lhs.ingredients == rhs.ingredients &&
        lhs.steps == rhs.steps &&
        lhs.macrosPerServing == rhs.macrosPerServing &&
        lhs.imageURL == rhs.imageURL &&
        lhs.imageAssetURL == rhs.imageAssetURL &&
        lhs.imageRevision == rhs.imageRevision &&
        lhs.imageNeedsRepair == rhs.imageNeedsRepair &&
        lhs.rating == rhs.rating &&
        lhs.createdAt == rhs.createdAt &&
        lhs.lastOpened == rhs.lastOpened &&
        lhs.cloudKitRecordID == rhs.cloudKitRecordID &&
        lhs.creatorUserRecordName == rhs.creatorUserRecordName &&
        lhs.imageRemoved == rhs.imageRemoved
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Codable (for the offline cache)
//
// Recipe is encoded to JSON in Application Support so the library can hydrate
// before the CloudKit fetch completes — including when the device is offline.
// cloudKitRecordID is preserved as three primitives (recordName + zone identity)
// so that saves issued against a cached recipe target the right server record
// once connectivity returns. imageRemoved is transient and always decodes false.
extension Recipe: Codable {
    enum CodingKeys: String, CodingKey {
        case id, title, description, sourceURL, categoryID, tags, servings
        case ingredients, steps, macrosPerServing, imageURL, imageAssetURL, imageRevision, imageNeedsRepair
        case rating, createdAt, lastOpened, creatorUserRecordName
        case cloudKitRecordName, cloudKitZoneName, cloudKitZoneOwnerName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        self.categoryID = try c.decodeIfPresent(String.self, forKey: .categoryID)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.servings = try c.decode(Int.self, forKey: .servings)
        self.ingredients = try c.decode([Ingredient].self, forKey: .ingredients)
        self.steps = try c.decode([Step].self, forKey: .steps)
        self.macrosPerServing = try c.decodeIfPresent(MacroSummary.self, forKey: .macrosPerServing)
        self.imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        self.imageAssetURL = try c.decodeIfPresent(URL.self, forKey: .imageAssetURL)
        // App container UUIDs can change after restore/update. Managed images
        // belong to the current Application Support directory, not that UUID.
        if let stored = imageAssetURL, stored.isFileURL,
           stored.deletingLastPathComponent().lastPathComponent == "RecipeImages" {
            imageAssetURL = LocalImageStore.directory.appendingPathComponent(stored.lastPathComponent)
        }
        self.imageRevision = try c.decodeIfPresent(String.self, forKey: .imageRevision)
        self.imageNeedsRepair = try c.decodeIfPresent(Bool.self, forKey: .imageNeedsRepair) ?? false
        self.rating = try c.decodeIfPresent(Int.self, forKey: .rating)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.lastOpened = try c.decodeIfPresent(Date.self, forKey: .lastOpened)
        self.creatorUserRecordName = try c.decodeIfPresent(String.self, forKey: .creatorUserRecordName)
        if let name = try c.decodeIfPresent(String.self, forKey: .cloudKitRecordName),
           let zone = try c.decodeIfPresent(String.self, forKey: .cloudKitZoneName),
           let owner = try c.decodeIfPresent(String.self, forKey: .cloudKitZoneOwnerName) {
            self.cloudKitRecordID = CKRecord.ID(
                recordName: name,
                zoneID: CKRecordZone.ID(zoneName: zone, ownerName: owner)
            )
        }
        self.imageRemoved = false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try c.encodeIfPresent(categoryID, forKey: .categoryID)
        try c.encode(tags, forKey: .tags)
        try c.encode(servings, forKey: .servings)
        try c.encode(ingredients, forKey: .ingredients)
        try c.encode(steps, forKey: .steps)
        try c.encodeIfPresent(macrosPerServing, forKey: .macrosPerServing)
        try c.encodeIfPresent(imageURL, forKey: .imageURL)
        try c.encodeIfPresent(imageAssetURL, forKey: .imageAssetURL)
        try c.encodeIfPresent(imageRevision, forKey: .imageRevision)
        try c.encode(imageNeedsRepair, forKey: .imageNeedsRepair)
        try c.encodeIfPresent(rating, forKey: .rating)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(lastOpened, forKey: .lastOpened)
        try c.encodeIfPresent(creatorUserRecordName, forKey: .creatorUserRecordName)
        if let recordID = cloudKitRecordID {
            try c.encode(recordID.recordName, forKey: .cloudKitRecordName)
            try c.encode(recordID.zoneID.zoneName, forKey: .cloudKitZoneName)
            try c.encode(recordID.zoneID.ownerName, forKey: .cloudKitZoneOwnerName)
        }
    }
}

// MARK: - Authorship

extension Recipe {
    /// Whether this recipe was added by the given local user. Handles the two
    /// quirks of CloudKit's `creatorUserRecordID`:
    /// - It's stamped as `CKCurrentUserDefaultName` ("__defaultOwner__"), *not*
    ///   the user's hash, for records the current user created in their own
    ///   zone — so we must accept the placeholder as "mine".
    /// - It's nil on cached recipes from before tracking was added, which we
    ///   treat as mine for backward compatibility. After the next CloudKit
    ///   refetch the field is populated and this fallback drops out.
    func wasAddedBy(localUserRecordName me: String?) -> Bool {
        guard let creator = creatorUserRecordName else { return true }
        if creator == CKCurrentUserDefaultName { return true }
        guard let me else { return false }
        return creator == me
    }
}

// MARK: - Sample data
extension Recipe {
    static let sample = Recipe(
        title: "Avocado Toast",
        description: "Quick and nutritious breakfast",
        categoryID: nil,
        servings: 2,
        ingredients: [
            Ingredient(name: "sourdough bread", quantity: 2, unit: "slices"),
            Ingredient(name: "avocado", quantity: 1, unit: "large"),
            Ingredient(name: "lemon juice", quantity: 1, unit: "tsp"),
            Ingredient(name: "salt", quantity: 0.25, unit: "tsp"),
            Ingredient(name: "red pepper flakes", quantity: 0.25, unit: "tsp"),
        ],
        steps: [
            Step(text: "Toast the sourdough bread until golden and crisp."),
            Step(text: "Mash the avocado with lemon juice, salt, and red pepper flakes."),
            Step(text: "Spread avocado mixture on toast and serve immediately."),
        ],
        macrosPerServing: MacroSummary(calories: 280, protein: 7, carbs: 32, fat: 14)
    )
}
