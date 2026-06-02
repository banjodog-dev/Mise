import Foundation

// A portable, lossless snapshot of the recipe library, used to move a library
// between CloudKit environments (Development ↔ Production), which Apple keeps
// isolated with no built-in data migration. Recipe and Category are already
// Codable; recipe images are embedded as raw bytes so the archive depends on
// neither local file URLs nor expiring remote image URLs.

struct LibraryArchive: Codable {
    var formatVersion = 1
    var exportedAt = Date()
    var recipes: [ArchivedRecipe]
    var categories: [Category]
}

struct ArchivedRecipe: Codable {
    var recipe: Recipe
    var imageData: Data?
    var imageFileExtension: String?
}

struct LibraryImportResult {
    var recipesImported = 0
    var categoriesImported = 0
    var failures = 0
}

enum LibraryTransfer {

    // MARK: - Export

    /// Builds an archive file in the temporary directory and returns its URL,
    /// ready to hand to a share sheet.
    static func makeArchiveFile(recipes: [Recipe], categories: [Category]) throws -> URL {
        let archived = recipes.map { recipe -> ArchivedRecipe in
            var data: Data?
            var ext: String?
            if let url = recipe.imageAssetURL,
               FileManager.default.fileExists(atPath: url.path),
               let bytes = try? Data(contentsOf: url) {
                data = bytes
                ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
            }
            return ArchivedRecipe(recipe: recipe, imageData: data, imageFileExtension: ext)
        }
        let archive = LibraryArchive(recipes: archived, categories: categories)
        let payload = try JSONEncoder().encode(archive)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Mise-Library-\(formatter.string(from: Date())).json")
        try payload.write(to: url)
        return url
    }

    static func readArchive(from url: URL) throws -> LibraryArchive {
        try JSONDecoder().decode(LibraryArchive.self, from: Data(contentsOf: url))
    }

    // MARK: - Import

    /// Saves every recipe and category in the archive into the library the
    /// CloudKit service is currently pointed at. Categories are de-duplicated by
    /// name so the app's auto-seeded defaults don't pile up after a migration.
    @MainActor
    static func importArchive(_ archive: LibraryArchive,
                              into cloudKit: CloudKitService,
                              progress: (Int, Int) -> Void) async -> LibraryImportResult {
        var result = LibraryImportResult()
        let total = archive.categories.count + archive.recipes.count
        var processed = 0

        // Map each archived category to an effective ID in the target library:
        // an existing same-named category, or itself if it needs creating.
        let existing = (try? await cloudKit.fetchCategories()) ?? []
        var categoryIDMap: [String: String] = [:]
        for category in archive.categories {
            if let match = existing.first(where: {
                $0.name.caseInsensitiveCompare(category.name) == .orderedSame
            }) {
                categoryIDMap[category.id] = match.id
            } else {
                categoryIDMap[category.id] = category.id
                var fresh = category
                fresh.cloudKitRecordID = nil
                do {
                    try await cloudKit.save(fresh)
                    result.categoriesImported += 1
                } catch {
                    result.failures += 1
                }
            }
            processed += 1
            progress(processed, total)
        }

        for archived in archive.recipes {
            var recipe = materialize(archived)
            if let oldID = recipe.categoryID {
                recipe.categoryID = categoryIDMap[oldID] ?? oldID
            }
            do {
                try await cloudKit.save(recipe)
                result.recipesImported += 1
            } catch {
                result.failures += 1
            }
            processed += 1
            progress(processed, total)
        }
        return result
    }

    /// Prepares an archived recipe for saving into the current environment:
    /// drops the old CloudKit record ID and rebuilds the local image file from
    /// the embedded bytes.
    private static func materialize(_ archived: ArchivedRecipe) -> Recipe {
        var recipe = archived.recipe
        recipe.cloudKitRecordID = nil
        recipe.imageAssetURL = nil
        recipe.imageRemoved = false
        if let data = archived.imageData {
            let dest = LocalImageStore.urlForNewImage(ext: archived.imageFileExtension ?? "jpg")
            if (try? data.write(to: dest)) != nil {
                recipe.imageAssetURL = dest
            }
        }
        return recipe
    }
}
