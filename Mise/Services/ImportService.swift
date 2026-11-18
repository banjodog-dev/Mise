import Foundation
import AVFoundation
import UIKit

enum ImportError: Error, LocalizedError {
    case invalidURL
    case networkError(Error)
    case serverError(Int, String)
    case noRecipeFound(String)
    case decodingError(Error)
    case imageUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:              return "Invalid recipe URL."
        case .networkError(let e):     return "Network error: \(e.localizedDescription)"
        case .serverError(let c, let m): return "Server error \(c): \(m)"
        case .noRecipeFound(let d):    return "No recipe found. \(d)"
        case .decodingError(let e):    return "Decoding error: \(e.localizedDescription)"
        case .imageUnavailable(let d): return "Couldn't fetch an image. \(d)"
        }
    }
}

struct ImportedRecipe: Decodable {
    var title: String
    var description: String?
    var servings: Int
    var ingredients: [ImportedIngredient]
    var steps: [ImportedStep]
    var tags: [String]?
    var sourceURL: String?
    var imageURL: String?
    var videoURL: String?
    var sourceNotes: String?
    var macrosPerServing: ImportedMacros?
}

struct ImportedIngredient: Decodable {
    var name: String
    var quantity: Double
    var unit: String
    var section: String?
}

/// Mirror of Step's wire format: accepts either a plain string (the model
/// sometimes returns a flat list when there are no sections) or an object
/// with `text` and optional `section`.
struct ImportedStep: Decodable {
    var text: String
    var section: String?

    enum CodingKeys: String, CodingKey { case text, section }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            self.text = raw
            self.section = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try c.decode(String.self, forKey: .text)
        self.section = try? c.decode(String.self, forKey: .section)
    }
}

struct ImportedMacros: Decodable {
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var source: String  // "parsed" or "estimated"
}

struct ImportResponse: Decodable {
    var recipe: ImportedRecipe
    var source: String
}

struct ImportErrorResponse: Decodable {
    var error: String
    var details: [String]?
}

@MainActor
final class ImportService {
    // Update this with your deployed Vercel URL
    static let baseURL = ProcessInfo.processInfo.environment["MISE_API_URL"]
        ?? "https://mise-vert.vercel.app"

    private let session: URLSession
    private let renderer: any RecipePageRendering
    private let allowsRenderedFallback: Bool

    init(session: URLSession = .shared, renderer: (any RecipePageRendering)? = nil,
         allowsRenderedFallback: Bool = !Bundle.main.bundlePath.hasSuffix(".appex")) {
        self.session = session
        self.renderer = renderer ?? RecipePageRenderer()
        self.allowsRenderedFallback = allowsRenderedFallback
    }

    /// Kept separate from image persistence so the extraction ordering is testable.
    func importResponse(from input: String) async throws -> ImportResponse {
        guard let source = RecipeURL.normalize(input) else { throw ImportError.invalidURL }
        do {
            return try await requestImport(path: "import", body: JSONEncoder().encode(["url": source.absoluteString]))
        } catch {
            try Task.checkCancellation()
            guard allowsRenderedFallback, !RecipeURL.isSocial(source) else { throw error }
            let page = try await renderer.render(source)
            return try await requestImport(path: "extract", body: JSONEncoder().encode(page))
        }
    }

    private func requestImport(path: String, body: Data) async throws -> ImportResponse {
        let url = URL(string: "\(Self.baseURL)/api/\(path)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 70
        request.httpBody = body
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw ImportError.networkError(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let message = (try? JSONDecoder().decode(ImportErrorResponse.self, from: data))?.error ?? "Unknown error"
        if status == 422 { throw ImportError.noRecipeFound(message) }
        guard (200..<300).contains(status) else { throw ImportError.serverError(status, message) }
        let result: ImportResponse
        do { result = try JSONDecoder().decode(ImportResponse.self, from: data) }
        catch { throw ImportError.decodingError(error) }
        guard result.recipe.isUsable else { throw ImportError.noRecipeFound("The page returned an incomplete recipe.") }
        return result
    }

    func importRecipe(from sourceURL: String) async throws -> (recipe: Recipe, source: String) {
        let importResponse = try await importResponse(from: sourceURL)

        var recipe = importResponse.recipe.toRecipe()

        // For video posts, swap the generic Unsplash/thumbnail image for a real
        // frame of the finished dish. Best-effort — any failure keeps the
        // fallback (and TikTok's signed video URLs often 403 here, by design).
        if let videoURLString = importResponse.recipe.videoURL,
           let videoURL = URL(string: videoURLString),
           let frameURL = await reelImage(videoURL: videoURL) {
            recipe.imageAssetURL = frameURL
        }

        // Persist the image locally. The platform's thumbnail URL (post photo
        // or video cover frame) is signed and lapses within days, so storing
        // only the remote URL would leave the recipe imageless within a week.
        // Best-effort — on failure the remote URL stays as a fallback.
        if recipe.imageAssetURL == nil,
           let remote = recipe.imageURL.flatMap(URL.init),
           let localURL = await cachedImage(from: remote) {
            recipe.imageAssetURL = localURL
        }

        return (recipe, importResponse.source)
    }

    // MARK: - Caption-only extraction (batch import)

    /// Extracts a recipe from caption text alone — no Instagram scraping.
    /// Used by the batch importer, which already has the caption from the
    /// user's Instagram data export.
    func extractRecipe(fromCaption caption: String, sourceURL: String?) async throws -> Recipe {
        guard let url = URL(string: "\(Self.baseURL)/api/extract") else {
            throw ImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 70
        request.httpBody = try? JSONEncoder().encode(
            ExtractRequest(caption: caption, sourceURL: sourceURL)
        )

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ImportError.networkError(error)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if statusCode == 422 {
            let body = try? JSONDecoder().decode(ImportErrorResponse.self, from: data)
            throw ImportError.noRecipeFound(body?.error ?? "No recipe in caption")
        }
        guard (200..<300).contains(statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ImportError.serverError(statusCode, message)
        }

        do {
            return try JSONDecoder().decode(ImportResponse.self, from: data).recipe.toRecipe()
        } catch {
            throw ImportError.decodingError(error)
        }
    }

    // MARK: - Tag suggestion (backfill)

    /// Asks the backend to suggest tags for already-saved recipes that predate
    /// tagging, working from their title/description/ingredients. Returns a map
    /// of recipe id → tags; ids the backend omits simply won't appear.
    func suggestTags(for recipes: [Recipe]) async throws -> [String: [String]] {
        guard let url = URL(string: "\(Self.baseURL)/api/suggest-tags") else {
            throw ImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 70
        request.httpBody = try? JSONEncoder().encode(
            TagSuggestRequest(recipes: recipes.map {
                TagSuggestRequestRecipe(
                    id: $0.id,
                    title: $0.title,
                    description: $0.description,
                    ingredients: $0.ingredients.map(\.name)
                )
            })
        )

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ImportError.networkError(error)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ImportError.serverError(statusCode, message)
        }

        let decoded: TagSuggestResponse
        do {
            decoded = try JSONDecoder().decode(TagSuggestResponse.self, from: data)
        } catch {
            throw ImportError.decodingError(error)
        }
        return Dictionary(decoded.results.map { ($0.id, $0.tags) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Thumbnail fetch (recipe editor "Fetch Image")

    /// Scrapes the post's cover thumbnail (Instagram or TikTok) and stores it
    /// locally as a JPEG, returning the local file URL. The remote thumbnail
    /// link is signed and expires within days, so the bytes are downloaded
    /// immediately.
    func fetchThumbnail(forSourceURL sourceURL: String) async throws -> URL {
        guard let url = URL(string: "\(Self.baseURL)/api/thumbnail") else {
            throw ImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 40
        request.httpBody = try? JSONEncoder().encode(["url": sourceURL])

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ImportError.networkError(error)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            let body = try? JSONDecoder().decode(ImportErrorResponse.self, from: data)
            throw ImportError.imageUnavailable(body?.error ?? "The source returned no image.")
        }

        guard let thumb = try? JSONDecoder().decode(ThumbnailResponse.self, from: data),
              let remoteURL = URL(string: thumb.imageURL) else {
            throw ImportError.imageUnavailable("The response couldn't be read.")
        }
        guard let localURL = await cachedImage(from: remoteURL) else {
            throw ImportError.imageUnavailable("The image couldn't be downloaded.")
        }
        return localURL
    }

    /// Downloads a remote image and saves it to local storage so the recipe
    /// keeps its picture after the source URL expires. Returns the local file
    /// URL, or nil on any failure.
    private func cachedImage(from remoteURL: URL) async -> URL? {
        let data: Data
        do {
            let (bytes, response) = try await session.data(from: remoteURL)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), bytes.count <= 25 * 1024 * 1024 else {
                ImageDiagnostics.log("Import image rejected HTTP=\((response as? HTTPURLResponse)?.statusCode ?? 0)")
                return nil
            }
            data = bytes
        } catch {
            ImageDiagnostics.log("Import image download failed: \(error.localizedDescription)")
            return nil
        }
        guard let image = UIImage(data: data),
              let jpeg = image.jpegData(compressionQuality: 0.9) else {
            ImageDiagnostics.log("Import image decode failed")
            return nil
        }
        let dest = LocalImageStore.urlForNewImage(ext: "jpg")
        do {
            try jpeg.write(to: dest, options: .atomic)
            ImageDiagnostics.log("Import image retained in Application Support")
            return dest
        } catch {
            return nil
        }
    }

    /// Used by the library's background repair pass before it falls back to
    /// re-scraping the original source URL.
    func persistImage(from remoteURL: URL) async -> URL? {
        await cachedImage(from: remoteURL)
    }

    // MARK: - Reel frame image

    /// Extracts candidate frames from the reel, asks the backend which best
    /// shows the finished dish, and writes that frame to local storage.
    /// Returns the local file URL, or nil on any failure.
    private func reelImage(videoURL: URL) async -> URL? {
        guard let frames = try? await extractFrames(from: videoURL),
              frames.count >= 2 else { return nil }

        // If the vision pick fails, fall back to the last frame — cooking reels
        // almost always end on the plated dish.
        let index = (try? await pickBestFrame(frames)) ?? frames.count - 1
        let chosen = frames[min(max(index, 0), frames.count - 1)]

        guard let jpeg = chosen.jpegData(compressionQuality: 0.85) else { return nil }
        let dest = LocalImageStore.urlForNewImage(ext: "jpg")
        do {
            try jpeg.write(to: dest, options: .atomic)
            ImageDiagnostics.log("Import image retained in Application Support")
            return dest
        } catch {
            return nil
        }
    }

    /// Pulls frames from the latter ~60% of the reel, where the finished-dish
    /// reveal almost always lands.
    private func extractFrames(from videoURL: URL) async throws -> [UIImage] {
        let asset = AVURLAsset(url: videoURL)
        let total = try await asset.load(.duration).seconds
        guard total.isFinite, total > 0 else { return [] }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1080, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        var images: [UIImage] = []
        for fraction in [0.4, 0.55, 0.7, 0.85, 0.95] {
            let time = CMTime(seconds: total * fraction, preferredTimescale: 600)
            if let cgImage = try? await generator.image(at: time).image {
                images.append(UIImage(cgImage: cgImage))
            }
        }
        return images
    }

    /// Asks the backend vision endpoint which frame is the best recipe photo.
    private func pickBestFrame(_ frames: [UIImage]) async throws -> Int {
        let encoded = frames.compactMap {
            $0.jpegData(compressionQuality: 0.7)?.base64EncodedString()
        }
        guard encoded.count == frames.count,
              let url = URL(string: "\(Self.baseURL)/api/pick-image") else {
            throw ImportError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 40
        request.httpBody = try JSONEncoder().encode(["images": encoded])

        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ImportError.serverError((response as? HTTPURLResponse)?.statusCode ?? 0, "pick-image")
        }
        return try JSONDecoder().decode(PickImageResponse.self, from: data).index
    }

    private struct PickImageResponse: Decodable { let index: Int }
    private struct ExtractRequest: Encodable { let caption: String; let sourceURL: String? }
    private struct ThumbnailResponse: Decodable { let imageURL: String }

    private struct TagSuggestRequest: Encodable { let recipes: [TagSuggestRequestRecipe] }
    private struct TagSuggestRequestRecipe: Encodable {
        let id: String
        let title: String
        let description: String?
        let ingredients: [String]
    }
    private struct TagSuggestResult: Decodable { let id: String; let tags: [String] }
    private struct TagSuggestResponse: Decodable { let results: [TagSuggestResult] }
}

// MARK: - Convert ImportedRecipe → Recipe
private extension ImportedRecipe {
    var isUsable: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        ingredients.contains { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
        steps.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func toRecipe() -> Recipe {
        let macros: MacroSummary? = macrosPerServing.map {
            MacroSummary(
                calories: $0.calories,
                protein: $0.protein,
                carbs: $0.carbs,
                fat: $0.fat,
                isEstimated: $0.source == "estimated"
            )
        }
        return Recipe(
            title: title,
            description: description,
            sourceURL: sourceURL,
            tags: tags ?? [],
            servings: servings,
            ingredients: ingredients.map {
                Ingredient(name: $0.name, quantity: $0.quantity, unit: $0.unit, section: $0.section)
            },
            steps: steps.map { Step(text: $0.text, section: $0.section) },
            macrosPerServing: macros,
            imageURL: imageURL
        )
    }
}
