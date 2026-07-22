import Foundation
import CloudKit
import Combine
import UIKit

// MARK: - Local image storage
//
// Recipe images picked by the user are written to Application Support so they
// survive temp-dir purges and CKAsset cache evictions. This URL is what we
// store in Recipe.imageAssetURL on this device; CloudKit syncs the file as a
// CKAsset, and other devices receive it via CKAsset.fileURL on fetch.
enum LocalImageStore {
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
    static func fetchedImageURL(recipeID: String) -> URL {
        directory
            .appendingPathComponent("fetched-\(recipeID)")
            .appendingPathExtension("jpg")
    }

    static func isManaged(_ url: URL) -> Bool {
        let dirPath = directory.standardizedFileURL.path
        return url.isFileURL
            && url.standardizedFileURL.path.hasPrefix(dirPath + "/")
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
    case unknown(Error)

    var errorDescription: String? {
        switch self {
        case .noAccount:      return "iCloud account required. Sign in under Settings → Apple ID."
        case .zoneNotFound:   return "Shared zone not found."
        case .encodingFailed: return "Failed to encode record data."
        case .unknown(let e): return e.localizedDescription
        }
    }
}

// MARK: - CloudKitService
@MainActor
final class CloudKitService: ObservableObject {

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
    nonisolated private static func boundedConfiguration() -> CKOperation.Configuration {
        let config = CKOperation.Configuration()
        config.qualityOfService = .userInitiated
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return config
    }

    /// Fetches all records from the zone using zone changes (no index required).
    private func fetchAllRecords() async throws -> [CKRecord] {
        var records: [CKRecord] = []
        let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            operation.fetchRecordZoneChangesResultBlock = { result in
                switch result {
                case .success: continuation.resume()
                case .failure(let e): continuation.resume(throwing: e)
                }
            }
            activeDB.add(operation)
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
            if let stable = persistFetchedImage(for: record, recipeID: recipe.id) {
                recipe.imageAssetURL = stable
            }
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
    /// round-trip. Re-copies only when the byte size differs, so an unchanged
    /// photo isn't rewritten on every fetch.
    nonisolated private static func persistFetchedImage(for record: CKRecord, recipeID: String) -> URL? {
        guard let asset = record["imageAsset"] as? CKAsset, let src = asset.fileURL else { return nil }
        let fm = FileManager.default
        let dest = LocalImageStore.fetchedImageURL(recipeID: recipeID)
        let srcSize = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        let destSize = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let destSize, srcSize >= 0, destSize == srcSize {
            return dest   // identical copy already on disk
        }
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: src, to: dest)
            return dest
        } catch {
            // Copy failed (e.g. the volatile asset was already purged): fall back
            // to the volatile URL; RecipeImage's remote fallback covers the rest.
            return src
        }
    }

    // MARK: - Save recipe

    @discardableResult
    func save(_ recipe: Recipe) async throws -> Recipe {
        let existingRecord: CKRecord? = recipe.cloudKitRecordID.flatMap { id in
            CKRecord(recordType: Recipe.recordType, recordID: id)
        }
        let zoneRecord = existingRecord ?? CKRecord(
            recordType: Recipe.recordType,
            recordID: CKRecord.ID(recordName: recipe.id, zoneID: activeZoneID)
        )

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
           FileManager.default.fileExists(atPath: assetURL.path) {
            imageFileURL = assetURL
        } else if !isExtension, recipe.imageAssetURL == nil,
           let urlString = recipe.imageURL, let url = URL(string: urlString) {
            imageFileURL = await downloadImageToTemp(url: url)
            tempFileToCleanup = imageFileURL
        }

        let record = recipe.toRecord(existingRecord: zoneRecord, imageFileURL: imageFileURL)
        print("[CK] Saving recipe '\(recipe.title)' to zone \(activeZoneID.zoneName)")
        do {
            let (saveResults, _) = try await activeDB.modifyRecords(
                saving: [record],
                deleting: [],
                savePolicy: .changedKeys
            )
            guard let result = saveResults[record.recordID] else {
                throw CloudKitError.unknown(NSError(domain: "CK", code: -1))
            }
            let saved = try result.get()
            print("[CK] Save succeeded: \(saved.recordID)")
            if let tmp = tempFileToCleanup { try? FileManager.default.removeItem(at: tmp) }
            var updated = recipe
            updated.cloudKitRecordID = saved.recordID
            updated.imageRemoved = false
            // Prefer the stable LocalImageStore URL if we just uploaded a managed
            // local file — CKAsset.fileURL on the returned record may point into
            // Library/Caches which iOS can purge between sessions.
            if let local = imageFileURL, LocalImageStore.isManaged(local) {
                updated.imageAssetURL = local
            } else if let asset = saved["imageAsset"] as? CKAsset {
                updated.imageAssetURL = asset.fileURL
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
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("jpg")
            try data.write(to: tempURL)
            print("[CK] Downloaded image to temp: \(tempURL.lastPathComponent)")
            return tempURL
        } catch {
            print("[CK] Image download failed: \(error)")
            return nil
        }
    }

    // MARK: - Delete recipe

    func delete(_ recipe: Recipe) async throws {
        guard let recordID = recipe.cloudKitRecordID else { return }
        try await activeDB.deleteRecord(withID: recordID)
    }

    // MARK: - Fetch categories

    func fetchCategories() async throws -> [Category] {
        let records = try await fetchAllRecords()
        return await Self.decodeCategories(from: records)
    }

    // MARK: - Save category

    @discardableResult
    func save(_ category: Category) async throws -> Category {
        let existingRecord: CKRecord? = category.cloudKitRecordID.flatMap { id in
            CKRecord(recordType: Category.recordType, recordID: id)
        }
        let zoneRecord = existingRecord ?? CKRecord(
            recordType: Category.recordType,
            recordID: CKRecord.ID(recordName: category.id, zoneID: activeZoneID)
        )
        let record = category.toRecord(existingRecord: zoneRecord)
        let (saveResults, _) = try await activeDB.modifyRecords(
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
        try await activeDB.deleteRecord(withID: recordID)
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
            try? await sharedDB.deleteSubscription(withID: CK.sharedZoneSubscriptionID)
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
            if let recipe = Recipe(record: record) {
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
