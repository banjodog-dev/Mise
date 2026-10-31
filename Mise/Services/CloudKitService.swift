import Foundation
import CloudKit
import Combine
import UIKit
import CryptoKit
import os

// Image diagnostics deliberately omit signed URLs and recipe contents.
nonisolated enum ImageDiagnostics {
    static func log(_ message: String) {
        #if DEBUG
        Logger(subsystem: "com.banjodog.mise", category: "images").debug("\(message, privacy: .public)")
        #endif
    }
}

// MARK: - Local image storage
//
// Recipe images picked by the user are written to Application Support so they
// survive temp-dir purges and CKAsset cache evictions. This URL is what we
// store in Recipe.imageAssetURL on this device; CloudKit syncs the file as a
// CKAsset, and other devices receive it via CKAsset.fileURL on fetch.
nonisolated enum LocalImageStore {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecipeImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func urlForNewImage(ext: String = "jpg") -> URL {
        directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
    }

    /// Stable home for an image that arrived via a CloudKit fetch (a CKAsset).
    /// Lives alongside user-picked images in Application Support — which iOS does
    /// NOT purge — so fetched photos survive the OS clearing Library/Caches
    /// (where CKAsset files live) between launches. Keyed by recipe id so a
    /// re-fetch overwrites in place rather than accumulating files. Being under
    /// `directory` it reads as `isManaged`, so a subsequent save() preserves this
    /// stable URL instead of reverting to a volatile CKAsset path.
    static func fetchedImageURL(recipeID: String, zoneID: CKRecordZone.ID) -> URL {
        let identity = "\(zoneID.ownerName)|\(zoneID.zoneName)|\(recipeID)"
        let digest = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory
            .appendingPathComponent("fetched-\(digest)")
            .appendingPathExtension("jpg")
    }

    static func isManaged(_ url: URL) -> Bool {
        let dirPath = directory.standardizedFileURL.path
        return url.isFileURL
            && url.standardizedFileURL.path.hasPrefix(dirPath + "/")
    }

    static func removeManagedImage(at url: URL?) {
        guard let url, isManaged(url) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        try? fm.removeItem(at: url.appendingPathExtension("revision"))
        try? fm.removeItem(at: url.appendingPathExtension("incoming"))
    }
}

// MARK: - CloudKit container & zone constants
enum CK {
    static let containerID  = "iCloud.com.banjodog.mise"
    static let container    = CKContainer(identifier: containerID)
    static let zoneID       = CKRecordZone.ID(zoneName: "MiseSharedZone", ownerName: CKCurrentUserDefaultName)
    static let groceryZoneID = CKRecordZone.ID(zoneName: "MiseGroceryZone", ownerName: CKCurrentUserDefaultName)
    static let shareRecordType = "cloudkit.share"
    static let sharedZoneSubscriptionID = "MiseSharedLibraryUpdates"
    static let sharedNotificationsKey   = "notifyOnSharedLibraryUpdates"
    static let selectedLibraryKey       = "selectedLibraryIsShared"
    static let userDisplayNameKey       = "userDisplayName"
}

// MARK: - Share diagnostics
//
// CloudKit share acceptance can't be exercised in the simulator, and the path
// it takes (scene delegate vs app delegate, cold vs warm launch) is
// environment-dependent. This logger records each step to UserDefaults so a
// TestFlight tester can read it back under Settings → Sharing Diagnostics.
// Defined here, not in MiseApp, so the ShareExtension target can see it too.
enum ShareLog {
    private static let key = "miseShareDiagnostics"
    private static let cap = 40

    static func record(_ message: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        var entries = UserDefaults.standard.stringArray(forKey: key) ?? []
        entries.append("\(time)  \(message)")
        if entries.count > cap { entries.removeFirst(entries.count - cap) }
        UserDefaults.standard.set(entries, forKey: key)
        print("[CK] \(message)")
    }

    static var entries: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Errors
enum CloudKitError: Error, LocalizedError {
    case noAccount
    case zoneNotFound
    case encodingFailed
    case timedOut
    case unknown(Error)

    var errorDescription: String? {
        switch self {
        case .noAccount:      return "iCloud account required. Sign in under Settings → Apple ID."
        case .zoneNotFound:   return "Shared zone not found."
        case .encodingFailed: return "Failed to encode record data."
        case .timedOut:       return "The library refresh timed out. Your cached recipes are still available."
        case .unknown(let e): return e.localizedDescription
        }
    }
}

// MARK: - CloudKitService
@MainActor
final class CloudKitService: ObservableObject {
    // Shared by all service instances, and reset only when the process exits.
    private static var lastOpenedWritesDisabled = false
    var canSyncLastOpened: Bool { !Self.lastOpenedWritesDisabled }

    private static func rejectsLastOpened(_ error: Error) -> Bool {
        if let ckError = error as? CKError {
            if ckError.code == .invalidArguments || ckError.code == .serverRejectedRequest {
                return true
            }
            if let partialErrors = ckError.partialErrorsByItemID,
               partialErrors.values.contains(where: { rejectsLastOpened($0) }) {
                return true
            }
        }
        let description = (error as NSError).localizedDescription.lowercased()
        return description.contains("unknown field")
            || description.contains("unknown-field")
            || (description.contains("lastopened")
                && (description.contains("not deployed") || description.contains("not found")))
    }


    // MARK: State

    @Published var accountStatus: CKAccountStatus = .couldNotDetermine

    /// Whether the user is currently viewing the shared library (vs. their own).
    @Published private(set) var isShared = false

    /// The local user's CloudKit record name. Used by views to tell
    /// "I added this" apart from "the other person added this" in a shared
    /// library, by comparing against each recipe's `creatorUserRecordName`.
    /// nil until iCloud is reached during `setup()`.
    @Published private(set) var localUserRecordName: String?

    /// Whether a shared library exists for this user to switch to. A recipient
    /// can have both their own library and a shared one; an owner only ever has
    /// their own.
    @Published private(set) var sharedLibraryAvailable = false

    /// Owner side: a summary of who this user's own library is shared with
    /// (a participant's name, "2 people", etc.), or nil when it isn't shared.
    @Published private(set) var libraryShareSummary: String?

    // MARK: Private
    private var privateDB: CKDatabase { CK.container.privateCloudDatabase }
    private var sharedDB: CKDatabase { CK.container.sharedCloudDatabase }

    /// The shared zone (owned by whoever shared with this user), once detected.
    /// nil for owners and for recipients before the share has been fetched.
    private var sharedZoneID: CKRecordZone.ID?

    /// The database and zone the app currently reads from and writes to,
    /// driven by `isShared` — the user's library selection. Not private so
    /// CloudKitService+MealPlan can read/write the active library's zone.
    var activeDB: CKDatabase { isShared ? sharedDB : privateDB }
    var activeZoneID: CKRecordZone.ID = CK.zoneID

    /// Stable, collision-free identity for cache and in-flight work. A shared
    /// zone usually has the same `zoneName` as the recipient's own zone; the
    /// database scope and owner name are what distinguish them.
    var activeLibraryKey: String {
        let scope = isShared ? "shared" : "private"
        return "\(scope)|\(activeZoneID.ownerName)|\(activeZoneID.zoneName)"
    }

    /// Changes as soon as any local library mutation begins. A zone sync uses
    /// this to avoid committing a snapshot captured over an in-flight save/delete.
    private(set) var libraryMutationGeneration = 0

    func noteLibraryMutation() {
        libraryMutationGeneration &+= 1
    }

    /// Whether the grocery zone has been created this session. Not private so
    /// CloudKitService+Grocery can guard its ensure call.
    var groceryZoneReady = false

    /// Tracks the `setup()` task started during init so callers can await its
    /// completion. Library loads must wait for this — `setup()` is what
    /// restores the shared-library selection, and fetching before then runs
    /// against the user's own zone, which for a shared-library recipient
    /// means the wrong library shows on launch.
    private var setupTask: Task<Void, Never>?

    // MARK: - Init / setup
    init() {
        setupTask = Task { [weak self] in
            await self?.setup()
        }
    }

    /// Awaits the initial `setup()` that was kicked off from `init`. Safe to
    /// call repeatedly; resolves immediately once setup has finished.
    func waitForSetup() async {
        await setupTask?.value
    }

    func setup() async {
        do {
            let status = try await CK.container.accountStatus()
            accountStatus = status
            ShareLog.record("Setup: iCloud account \(status == .available ? "available" : "unavailable (status \(status.rawValue))")")
            do {
                let id = try await CK.container.userRecordID()
                localUserRecordName = id.recordName
                print("[CK] userRecordID = \(id.recordName)")
            } catch {
                print("[CK] userRecordID error: \(error)")
            }
            guard status == .available else { return }
            await restoreSharedZoneIfNeeded()
            try await ensureZoneExists()
            await refreshLibraryShareStatus()
            await subscribeToChanges()
            if sharedLibraryAvailable {
                await applySharedLibrarySubscription(enabled: sharedNotificationsEnabled)
            }
        } catch {
            ShareLog.record("Setup error: \(error.localizedDescription)")
        }
    }

    /// Re-probe the iCloud account status without re-running zone setup.
    /// Call when the app comes to the foreground so the Settings UI
    /// reflects current state rather than the cached probe from launch.
    func refreshAccountStatus() async {
        if let status = try? await CK.container.accountStatus() {
            accountStatus = status
        }
    }

    // MARK: - Zone

    private func ensureZoneExists() async throws {
        let zone = CKRecordZone(zoneID: CK.zoneID)
        let _ = try await privateDB.save(zone)
        print("[CK] Zone ready: \(CK.zoneID.zoneName)")
    }

    // MARK: - Fetch all records in zone

    /// A CKOperation configuration bounded so a launch/foreground fetch can't
    /// hang indefinitely on a stalled or offline connection (the default
    /// resource timeout is a week). Without this the launch spinner can spin
    /// forever when the device is offline with an empty cache.
    nonisolated static func boundedConfiguration() -> CKOperation.Configuration {
        let config = CKOperation.Configuration()
        config.qualityOfService = .userInitiated
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return config
    }

    /// Fetches all records from the zone using zone changes (no index required).
    private func fetchAllRecords(desiredKeys: [CKRecord.FieldKey]? = nil) async throws -> [CKRecord] {
        var records: [CKRecord] = []
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        config.desiredKeys = desiredKeys
        let database = activeDB
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [activeZoneID],
            configurationsByRecordZoneID: [activeZoneID: config]
        )
        operation.configuration = Self.boundedConfiguration()
        operation.recordWasChangedBlock = { _, result in
            if case .success(let record) = result {
                records.append(record)
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.fetchRecordZoneChangesResultBlock = { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let e): continuation.resume(throwing: e)
                    }
                }
                database.add(operation)
            }
        } onCancel: {
            operation.cancel()
        }
        return records
    }

    /// Fetches recipes AND categories with a SINGLE zone scan and decodes them
    /// off the main actor. `load()` previously called fetchRecipes() and
    /// fetchCategories() concurrently, each of which ran its own full zone scan —
    /// two whole-library downloads (images included) per load, multiplied by the
    /// launch load()-storm. This does one scan and one decode pass.
    func fetchLibrary() async throws -> (recipes: [Recipe], categories: [Category]) {
        print("[CK] Fetching library from zone \(activeZoneID.zoneName)")
        let records = try await fetchAllRecords()
        let decoded = await Self.decodeLibrary(from: records)
        print("[CK] Fetched \(decoded.recipes.count) recipes, \(decoded.categories.count) categories")
        return decoded
    }

    func fetchRecipes() async throws -> [Recipe] {
        print("[CK] Fetching recipes from zone \(activeZoneID.zoneName)")
        let records = try await fetchAllRecords()
        let recipes = await Self.decodeRecipes(from: records)
        print("[CK] Fetched \(recipes.count) recipes")
        return recipes
    }

    // MARK: - Off-main record decoding

    /// Ferries freshly-fetched CKRecords across an actor hop so decoding (JSON
    /// decode per recipe + sort + image persistence) runs off the main actor —
    /// on a large library this would otherwise pin the main thread on launch.
    /// Safe as @unchecked Sendable: the records are just-fetched, owned solely by
    /// this box, and only read (never mutated) during decode; CKRecord itself
    /// isn't Sendable. Mirrors the RecipeImageCache @unchecked pattern.
    private struct RecordBatch: @unchecked Sendable {
        let records: [CKRecord]
    }

    nonisolated private static func decodeLibrary(
        from records: [CKRecord]
    ) async -> (recipes: [Recipe], categories: [Category]) {
        let batch = RecordBatch(records: records)
        return await Task.detached(priority: .userInitiated) {
            (recipes: makeRecipes(from: batch.records),
             categories: makeCategories(from: batch.records))
        }.value
    }

    nonisolated private static func decodeRecipes(from records: [CKRecord]) async -> [Recipe] {
        let batch = RecordBatch(records: records)
        return await Task.detached(priority: .userInitiated) {
            makeRecipes(from: batch.records)
        }.value
    }

    nonisolated private static func decodeCategories(from records: [CKRecord]) async -> [Category] {
        let batch = RecordBatch(records: records)
        return await Task.detached(priority: .userInitiated) {
            makeCategories(from: batch.records)
        }.value
    }

    /// Filters to Recipe records, decodes each, persists any CKAsset image to
    /// non-purgeable storage, and sorts newest-first. Pure/off-main.
    nonisolated private static func makeRecipes(from records: [CKRecord]) -> [Recipe] {
        var recipes: [Recipe] = []
        recipes.reserveCapacity(records.count)
        for record in records where record.recordType == Recipe.recordType {
            guard var recipe = Recipe(record: record) else { continue }
            // Repoint the image at a stable local copy so it survives the OS
            // purging Library/Caches (where CKAsset.fileURL lives) between launches.
            recipe.imageAssetURL = persistFetchedImage(for: record, recipeID: recipe.id)
            recipe.imageNeedsRepair = record["imageAsset"] is CKAsset && recipe.imageAssetURL == nil
            recipe.imageRevision = recipe.imageAssetURL.flatMap { try? String(contentsOf: $0.appendingPathExtension("revision"), encoding: .utf8) }
            recipes.append(recipe)
        }
        recipes.sort { $0.createdAt > $1.createdAt }
        return recipes
    }

    nonisolated private static func makeCategories(from records: [CKRecord]) -> [Category] {
        records
            .filter { $0.recordType == Category.recordType }
            .compactMap { Category(record: $0) }
    }

    /// Copies a fetched CKAsset image into LocalImageStore (Application Support),
    /// which iOS does NOT purge, and returns that stable URL. `CKAsset.fileURL`
    /// points into Library/Caches, which the OS clears between launches;
    /// persisting that volatile path in the recipe cache leaves a dead file URL
    /// that wins over the remote fallback and shows a permanent placeholder.
    /// Copying once, on fetch, makes photos survive launches with no network
    /// round-trip. A sidecar content hash avoids rewriting unchanged assets
    /// while still detecting same-sized replacements.
    nonisolated static func persistFetchedImage(for record: CKRecord, recipeID: String, sourceURL: URL? = nil) -> URL? {
        guard let src = sourceURL ?? (record["imageAsset"] as? CKAsset)?.fileURL else { return nil }
        let fm = FileManager.default
        let dest = LocalImageStore.fetchedImageURL(
            recipeID: recipeID,
            zoneID: record.recordID.zoneID
        )
        let revisionURL = dest.appendingPathExtension("revision")
        guard let bytes = try? Data(contentsOf: src, options: .mappedIfSafe) else { return nil }
        let revision = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        if fm.fileExists(atPath: dest.path),
           (try? String(contentsOf: revisionURL, encoding: .utf8)) == revision {
            ImageDiagnostics.log("CKAsset stable copy hit")
            return dest
        }
        do {
            let replacement = dest.appendingPathExtension("incoming")
            if fm.fileExists(atPath: replacement.path) { try fm.removeItem(at: replacement) }
            try fm.copyItem(at: src, to: replacement)
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: replacement)
            } else {
                try fm.moveItem(at: replacement, to: dest)
            }
            try revision.write(to: revisionURL, atomically: true, encoding: .utf8)
            ImageDiagnostics.log("CKAsset persisted in Application Support")
            return dest
        } catch {
            ImageDiagnostics.log("CKAsset persistence failed: \(error.localizedDescription)")
            // Never hand a temporary URL (or an older revision's bytes) to the
            // JSON cache. A targeted record repair retries persistence later.
            return nil
        }
    }

    /// At most one record per request; failures keep the existing delta token.
    func repairImageRecords(_ ids: [CKRecord.ID]) async -> [Recipe] {
        let database = activeDB
        var repaired: [Recipe] = []
        for id in ids.prefix(12) {
            guard !Task.isCancelled else { break }
            do {
                let record = try await database.record(for: id)
                let decoded = await Task.detached(priority: .utility) {
                    Self.makeRecipes(from: [record])
                }.value
                repaired.append(contentsOf: decoded.filter { $0.imageAssetURL != nil })
            } catch {
                ImageDiagnostics.log("Targeted asset repair failed: \(error.localizedDescription)")
            }
        }
        return repaired
    }

    // MARK: - Save recipe

    @discardableResult
    func save(_ recipe: Recipe, lastOpenedOnly: Bool = false) async throws -> Recipe {
        if !lastOpenedOnly { noteLibraryMutation() }
        let database = activeDB
        let zoneID = activeZoneID
        let existingRecord: CKRecord? = recipe.cloudKitRecordID.flatMap { id in
            CKRecord(recordType: Recipe.recordType, recordID: id)
        }
        let zoneRecord = existingRecord ?? CKRecord(
            recordType: Recipe.recordType,
            recordID: CKRecord.ID(recordName: recipe.id, zoneID: zoneID)
        )

        if lastOpenedOnly {
            guard recipe.cloudKitRecordID != nil else { return recipe }
            guard canSyncLastOpened else { return recipe }
            zoneRecord["lastOpened"] = recipe.lastOpened as? CKRecordValue
            do {
                let (results, _) = try await database.modifyRecords(
                    saving: [zoneRecord], deleting: [], savePolicy: .changedKeys
                )
                guard let result = results[zoneRecord.recordID] else {
                    throw CloudKitError.unknown(NSError(domain: "CK", code: -1))
                }
                _ = try result.get()
            } catch {
                if Self.rejectsLastOpened(error) {
                    Self.lastOpenedWritesDisabled = true
                }
                // The caller treats this optional sync as best effort and
                // retains the timestamp in the local cache without retrying.
                throw error
            }
            return recipe
        }

        // Attach a CKAsset when we have a local file to upload. Two cases:
        //   1. User picked a photo in the editor — the URL lives in our managed
        //      Application Support directory (see LocalImageStore). Don't delete
        //      after upload: it's the canonical local copy for this device.
        //   2. Imported recipe with a remote imageURL and no existing asset —
        //      download to a temp file and attach (skipped in the Share Extension).
        //      The temp download IS cleaned up after upload.
        // CKAsset cache URLs from prior CloudKit fetches fall through and aren't
        // re-uploaded; with .changedKeys the existing server asset is preserved.
        var imageFileURL: URL? = nil
        var tempFileToCleanup: URL? = nil
        let isExtension = Bundle.main.bundlePath.hasSuffix(".appex")

        if let assetURL = recipe.imageAssetURL,
           LocalImageStore.isManaged(assetURL),
           recipe.imageRevision == nil,
           FileManager.default.fileExists(atPath: assetURL.path) {
            imageFileURL = assetURL
        } else if !isExtension, recipe.imageAssetURL == nil,
           let urlString = recipe.imageURL, let url = URL(string: urlString) {
            imageFileURL = await downloadImageToTemp(url: url)
            tempFileToCleanup = imageFileURL
        }

        let record = recipe.toRecord(existingRecord: zoneRecord, imageFileURL: imageFileURL)
        print("[CK] Saving recipe '\(recipe.title)' to zone \(zoneID.zoneName)")
        do {
            let (saveResults, _) = try await database.modifyRecords(
                saving: [record],
                deleting: [],
                savePolicy: .changedKeys
            )
            guard let result = saveResults[record.recordID] else {
                throw CloudKitError.unknown(NSError(domain: "CK", code: -1))
            }
            let saved = try result.get()
            print("[CK] Save succeeded: \(saved.recordID)")
            defer {
                if let tmp = tempFileToCleanup { try? FileManager.default.removeItem(at: tmp) }
            }
            var updated = recipe
            updated.cloudKitRecordID = saved.recordID
            updated.imageRevision = recipe.imageRevision
            updated.imageRemoved = false
            updated.imageNeedsRepair = recipe.imageNeedsRepair && !recipe.imageRemoved
            // Prefer the stable LocalImageStore URL if we just uploaded a managed
            // local file — CKAsset.fileURL on the returned record may point into
            // Library/Caches which iOS can purge between sessions.
            if let local = imageFileURL, LocalImageStore.isManaged(local) {
                updated.imageAssetURL = local
                updated.imageNeedsRepair = false
                updated.imageRevision = await Task.detached(priority: .utility) {
                    guard let data = try? Data(contentsOf: local, options: .mappedIfSafe) else { return nil as String? }
                    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }.value
                ImageDiagnostics.log("Save retained managed original")
            } else if imageFileURL != nil || saved["imageAsset"] is CKAsset {
                let sourceURL = imageFileURL
                let recipeID = recipe.id
                guard let stable = await Task.detached(priority: .utility, operation: {
                    Self.persistFetchedImage(for: saved, recipeID: recipeID, sourceURL: sourceURL)
                }).value else {
                    throw CocoaError(.fileWriteUnknown)
                }
                updated.imageAssetURL = stable
                updated.imageNeedsRepair = false
                updated.imageRevision = await Task.detached(priority: .utility) {
                    try? String(contentsOf: stable.appendingPathExtension("revision"), encoding: .utf8)
                }.value
            }
            // A save response may omit unchanged fields. Preserve the existing
            // managed source, but never persist a CloudKit/upload temporary URL.
            if let url = updated.imageAssetURL, !LocalImageStore.isManaged(url) {
                updated.imageAssetURL = nil
            }
            return updated
        } catch {
            if let tmp = tempFileToCleanup { try? FileManager.default.removeItem(at: tmp) }
            print("[CK] Save FAILED: \(error)")
            throw error
        }
    }

    private func downloadImageToTemp(url: URL) async -> URL? {
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= 25 * 1024 * 1024, UIImage(data: data) != nil else {
                ImageDiagnostics.log("Upload image download rejected HTTP=\((response as? HTTPURLResponse)?.statusCode ?? 0)")
                return nil
            }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("jpg")
            try data.write(to: tempURL)
            print("[CK] Downloaded image to temp: \(tempURL.lastPathComponent)")
            return tempURL
        } catch {
            ImageDiagnostics.log("Upload image download failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Delete recipe

    func delete(_ recipe: Recipe) async throws {
        guard let recordID = recipe.cloudKitRecordID else { return }
        noteLibraryMutation()
        let database = activeDB
        try await database.deleteRecord(withID: recordID)
    }

    // MARK: - Fetch categories

    func fetchCategories() async throws -> [Category] {
        // The zone also contains recipes and their CKAssets. Restricting fields
        // keeps this lightweight for the share extension and import/export paths.
        let records = try await fetchAllRecords(desiredKeys: ["id", "name", "icon", "color"])
        return await Self.decodeCategories(from: records)
    }

    // MARK: - Save category

    @discardableResult
    func save(_ category: Category) async throws -> Category {
        noteLibraryMutation()
        let database = activeDB
        let zoneID = activeZoneID
        let existingRecord: CKRecord? = category.cloudKitRecordID.flatMap { id in
            CKRecord(recordType: Category.recordType, recordID: id)
        }
        let zoneRecord = existingRecord ?? CKRecord(
            recordType: Category.recordType,
            recordID: CKRecord.ID(recordName: category.id, zoneID: zoneID)
        )
        let record = category.toRecord(existingRecord: zoneRecord)
        let (saveResults, _) = try await database.modifyRecords(
            saving: [record],
            deleting: [],
            savePolicy: .changedKeys
        )
        guard let result = saveResults[record.recordID] else {
            throw CloudKitError.unknown(NSError(domain: "CK", code: -1))
        }
        let saved = try result.get()
        var updated = category
        updated.cloudKitRecordID = saved.recordID
        return updated
    }

    func delete(_ category: Category) async throws {
        guard let recordID = category.cloudKitRecordID else { return }
        noteLibraryMutation()
        let database = activeDB
        try await database.deleteRecord(withID: recordID)
    }

    // MARK: - CloudKit Sharing (owner → participant)

    /// The CKShare title recipients see. Uses the user's name when set, so the
    /// shared library reads "<name>'s Recipes" rather than something generic.
    private var shareTitle: String {
        let name = (UserDefaults.standard.string(forKey: CK.userDisplayNameKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Mise Recipes" : "\(name)'s Recipes"
    }

    /// Fetch or create the CKShare for the shared zone. Call from the owner's device only.
    func fetchOrCreateShare() async throws -> CKShare {
        // Zone-wide shares always have this fixed record name in the zone.
        let zoneShareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: CK.zoneID)
        let title = shareTitle

        // If a zone-wide share already exists, return it — keeping its title in
        // sync with the user's current name.
        if let existing = try? await privateDB.record(for: zoneShareID) as? CKShare {
            guard existing[CKShare.SystemFieldKey.title] as? String != title else {
                return existing
            }
            existing[CKShare.SystemFieldKey.title] = title
            let (results, _) = try await privateDB.modifyRecords(saving: [existing], deleting: [])
            return ((try? results[existing.recordID]?.get()) as? CKShare) ?? existing
        }

        // Otherwise create a new share for the entire zone.
        let share = CKShare(recordZoneID: CK.zoneID)
        share[CKShare.SystemFieldKey.title] = title
        share.publicPermission = .none

        let (savedResults, _) = try await privateDB.modifyRecords(
            saving: [share],
            deleting: []
        )
        guard let result = savedResults[share.recordID] else {
            throw CloudKitError.unknown(NSError(
                domain: "Mise.CloudKit", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "CloudKit returned no result for the share record."]
            ))
        }
        let savedShare = try result.get()
        guard let ckShare = savedShare as? CKShare else {
            throw CloudKitError.unknown(NSError(
                domain: "Mise.CloudKit", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Saved record was not a CKShare."]
            ))
        }
        return ckShare
    }

    /// Present the CloudKit sharing UI. Call from the owner's device.
    func presentSharingController(share: CKShare, from viewController: UIViewController) {
        let sharingController = UICloudSharingController(share: share, container: CK.container)
        sharingController.availablePermissions = [.allowReadWrite, .allowPrivate]
        viewController.present(sharingController, animated: true)
    }

    // MARK: - Library share status (owner side)

    /// Fetches the existing zone-wide CKShare for this user's own library,
    /// or nil if the library hasn't been shared.
    private func fetchExistingShare() async -> CKShare? {
        let zoneShareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: CK.zoneID)
        return try? await privateDB.record(for: zoneShareID) as? CKShare
    }

    /// Refreshes `libraryShareSummary` — the owner-side view of who this
    /// library is currently shared with.
    func refreshLibraryShareStatus() async {
        guard let share = await fetchExistingShare() else {
            libraryShareSummary = nil
            return
        }
        let others = share.participants.filter { $0.role != .owner }
        guard !others.isEmpty else {
            libraryShareSummary = nil
            return
        }
        let formatter = PersonNameComponentsFormatter()
        let names = others.compactMap { participant -> String? in
            guard let components = participant.userIdentity.nameComponents else { return nil }
            let name = formatter.string(from: components)
            return name.isEmpty ? nil : name
        }
        if names.count == others.count {
            libraryShareSummary = names.formatted()
        } else if names.isEmpty {
            libraryShareSummary = others.count == 1 ? "1 person" : "\(others.count) people"
        } else {
            libraryShareSummary = "\(names.joined(separator: ", ")) + \(others.count - names.count) more"
        }
    }

    // MARK: - Accept share (participant's device)

    /// Call this from the app delegate / scene delegate when a universal link
    /// arrives. Accepting a share switches the user to the shared library and
    /// makes that their persisted default — they tapped the invite, so that is
    /// what they want to see.
    func acceptShare(metadata: CKShare.Metadata) async throws {
        ShareLog.record("acceptShare: calling CKContainer.accept")
        try await CK.container.accept(metadata)
        sharedZoneID = metadata.share.recordID.zoneID
        sharedLibraryAvailable = true
        selectLibrary(shared: true)
        ShareLog.record("acceptShare: accepted zone \(metadata.share.recordID.zoneID.zoneName)")
        await applySharedLibrarySubscription(enabled: sharedNotificationsEnabled)
    }

    /// Detects whether a shared library exists for this user and restores their
    /// last library selection across launches. The accepted share is durable in
    /// CloudKit — it appears as a zone in the shared database — but the in-memory
    /// `isShared`/`activeZoneID` are not, so we re-derive them here.
    private func restoreSharedZoneIfNeeded() async {
        do {
            let sharedZones = try await sharedDB.allRecordZones()
            ShareLog.record("Shared database has \(sharedZones.count) zone(s)")
            guard let zone = sharedZones.first else {
                // No shared library — owners, or recipients whose access was
                // revoked. Fall back to the user's own library without
                // persisting, so a transient outage can't erase their choice.
                sharedLibraryAvailable = false
                sharedZoneID = nil
                applySelectedLibrary(shared: false, persist: false)
                return
            }
            sharedZoneID = zone.zoneID
            sharedLibraryAvailable = true
            // Restore the user's choice; default to the shared library, since
            // the only way one exists is that they accepted a share.
            let wantsShared = UserDefaults.standard.object(forKey: CK.selectedLibraryKey) as? Bool ?? true
            applySelectedLibrary(shared: wantsShared, persist: false)
            ShareLog.record("Shared library restored — viewing \(isShared ? "shared" : "own") library")
        } catch {
            ShareLog.record("Shared zone check failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Library selection

    /// Switches which library the app shows. Called from the Settings picker;
    /// persists the choice so it survives the next launch.
    func selectLibrary(shared: Bool) {
        applySelectedLibrary(shared: shared, persist: true)
    }

    private func applySelectedLibrary(shared: Bool, persist: Bool) {
        if shared, let sharedZoneID {
            isShared = true
            activeZoneID = sharedZoneID
        } else {
            isShared = false
            activeZoneID = CK.zoneID
        }
        if persist {
            UserDefaults.standard.set(isShared, forKey: CK.selectedLibraryKey)
        }
    }

    /// Removes this user from the shared library: deletes the shared zone from
    /// the shared database, drops the change subscription, and returns the app
    /// to the user's own library. The owner's data is unaffected — this only
    /// ends this user's participation, and they can rejoin from a new invite.
    func leaveSharedLibrary() async throws {
        guard let zoneID = sharedZoneID else { return }
        _ = try await sharedDB.deleteRecordZone(withID: zoneID)
        if (try? await sharedDB.subscription(for: CK.sharedZoneSubscriptionID)) != nil {
            _ = try? await sharedDB.deleteSubscription(withID: CK.sharedZoneSubscriptionID)
        }
        sharedZoneID = nil
        sharedLibraryAvailable = false
        UserDefaults.standard.removeObject(forKey: CK.selectedLibraryKey)
        applySelectedLibrary(shared: false, persist: false)
    }

    // MARK: - Shared-library notifications (recipient side)

    /// Recipient preference: receive a push when the shared library changes.
    /// Defaults to on. The Settings toggle writes this same UserDefaults key.
    var sharedNotificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: CK.sharedNotificationsKey) as? Bool ?? true
    }

    /// Creates or removes the recipient's subscription that pushes a visible
    /// notification when the shared library changes. CloudKit can't restrict a
    /// shared-database subscription to record creations, so this fires on any
    /// change to the shared zone.
    func applySharedLibrarySubscription(enabled: Bool) async {
        guard let sharedZoneID else { return }
        let subID = CK.sharedZoneSubscriptionID
        do {
            let existing = try? await sharedDB.subscription(for: subID)
            if enabled {
                guard existing == nil else { return }
                let subscription = CKRecordZoneSubscription(zoneID: sharedZoneID, subscriptionID: subID)
                let info = CKSubscription.NotificationInfo()
                info.alertBody = "A new recipe was added to your shared library."
                info.soundName = "default"
                subscription.notificationInfo = info
                try await sharedDB.save(subscription)
                print("[CK] Shared-library notifications enabled")
            } else if existing != nil {
                try await sharedDB.deleteSubscription(withID: subID)
                print("[CK] Shared-library notifications disabled")
            }
        } catch {
            print("[CK] Shared-library subscription update failed: \(error)")
        }
    }

    // MARK: - Subscriptions (push-based live sync)

    private func subscribeToChanges() async {
        do {
            let subID = "MiseSharedZoneChanges"
            // Check if already subscribed
            if let _ = try? await privateDB.subscription(for: subID) { return }

            let subscription = CKRecordZoneSubscription(zoneID: CK.zoneID, subscriptionID: subID)
            let notificationInfo = CKSubscription.NotificationInfo()
            notificationInfo.shouldSendContentAvailable = true
            subscription.notificationInfo = notificationInfo
            try await privateDB.save(subscription)
            print("[CK] Subscribed to zone changes")
        } catch {
            print("[CK] Subscription error: \(error)")
        }
    }

    // MARK: - Fetch changes (called on push notification)

    func fetchChanges() async throws -> ([Recipe], [Category]) {
        var changedRecipes: [Recipe] = []
        var changedCategories: [Category] = []

        let options = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [activeZoneID],
            configurationsByRecordZoneID: [activeZoneID: options]
        )
        operation.configuration = Self.boundedConfiguration()

        operation.recordWasChangedBlock = { _, result in
            guard case .success(let record) = result else { return }
            if var recipe = Recipe(record: record) {
                recipe.imageAssetURL = Self.persistFetchedImage(for: record, recipeID: recipe.id)
                recipe.imageNeedsRepair = record["imageAsset"] is CKAsset && recipe.imageAssetURL == nil
                recipe.imageRevision = recipe.imageAssetURL.flatMap { try? String(contentsOf: $0.appendingPathExtension("revision"), encoding: .utf8) }
                changedRecipes.append(recipe)
            } else if let category = Category(record: record) {
                changedCategories.append(category)
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            operation.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success: continuation.resume()
                case .failure(let e): continuation.resume(throwing: e)
                }
            }
            activeDB.add(operation)
        }

        return (changedRecipes, changedCategories)
    }
}
