import Foundation
import Compression

struct HomeViewPayload: Codable, Equatable {
    struct Group: Codable, Equatable {
        var heading: String?
        var lines: [String]

        enum CodingKeys: String, CodingKey { case heading = "h", lines = "x" }
    }

    var version = 1
    var title: String
    var description: String?
    var image: String?
    var servings: Int
    var source: String?
    var ingredients: [Group]
    var method: [Group]
    var prepTime: String?
    var cookTime: String?
    var totalTime: String?

    enum CodingKeys: String, CodingKey {
        case version = "v", title = "t", description = "d", image = "i", servings = "s", source = "u"
        case ingredients = "g", method = "m", prepTime = "pt", cookTime = "ct", totalTime = "tt"
    }
}

enum HomeViewLinkError: Error, Equatable {
    case missingContent, tooLong, invalidPayload, encodingFailed
}

enum HomeViewLink {
    static let baseURL = URL(string: "https://mise-homeview.vercel.app/")!
    static let maximumURLLength = 60_000

    static func canShow(_ recipe: Recipe) -> Bool {
        !recipe.ingredients.isEmpty && recipe.steps.contains { clean($0.text) != nil }
    }

    static func payload(for recipe: Recipe) -> HomeViewPayload {
        HomeViewPayload(
            title: recipe.title,
            description: clean(recipe.description),
            image: remoteImage(recipe.imageURL),
            servings: max(1, recipe.servings),
            source: clean(recipe.sourceURL),
            ingredients: groups(recipe.ingredients, heading: { $0.section }, line: RecipeShare.ingredientLine),
            method: groups(recipe.steps, heading: { $0.section }, line: { $0.text })
        )
    }

    static func encode(_ payload: HomeViewPayload) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(payload)
        // Foundation's .zlib codec uses RFC 1951 raw deflate, without a zlib wrapper.
        let compressed = try (json as NSData).compressed(using: .zlib) as Data
        return compressed.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ encoded: String) throws -> HomeViewPayload {
        guard !encoded.isEmpty,
              encoded.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw HomeViewLinkError.invalidPayload
        }
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let compressed = Data(base64Encoded: base64) else { throw HomeViewLinkError.invalidPayload }
        let json = try (compressed as NSData).decompressed(using: .zlib) as Data
        let payload = try JSONDecoder().decode(HomeViewPayload.self, from: json)
        guard payload.version == 1 else { throw HomeViewLinkError.invalidPayload }
        return payload
    }

    static func url(for recipe: Recipe) -> Result<URL, HomeViewLinkError> {
        guard canShow(recipe) else { return .failure(.missingContent) }
        var payload = payload(for: recipe)
        do {
            // Try full content, then omit description, then image. Never truncate the recipe.
            for attempt in 0...2 {
                if attempt == 1 { payload.description = nil }
                if attempt == 2 { payload.image = nil }
                let string = baseURL.absoluteString + "#r=" + (try encode(payload))
                if string.count <= maximumURLLength, let url = URL(string: string) { return .success(url) }
            }
            return .failure(.tooLong)
        } catch {
            return .failure(.encodingFailed)
        }
    }

    static func jsonLD(for payload: HomeViewPayload) -> [String: Any] {
        var result: [String: Any] = [
            "@context": "https://schema.org", "@type": "Recipe", "name": payload.title,
            "recipeYield": "\(payload.servings) servings", "url": baseURL.absoluteString,
            "recipeIngredient": payload.ingredients.flatMap(\.lines)
        ]
        if let value = clean(payload.description) { result["description"] = value }
        if let value = clean(payload.image) { result["image"] = [value] }
        if let value = clean(payload.source) { result["isBasedOn"] = value }
        if let value = clean(payload.prepTime) { result["prepTime"] = value }
        if let value = clean(payload.cookTime) { result["cookTime"] = value }
        if let value = clean(payload.totalTime) { result["totalTime"] = value }
        func steps(_ lines: [String]) -> [[String: Any]] {
            lines.map { ["@type": "HowToStep", "text": $0] }
        }
        if payload.method.contains(where: { clean($0.heading) != nil }) {
            result["recipeInstructions"] = payload.method.map { group -> [String: Any] in
                var section: [String: Any] = ["@type": "HowToSection", "itemListElement": steps(group.lines)]
                if let name = clean(group.heading) { section["name"] = name }
                return section
            }
        } else {
            result["recipeInstructions"] = steps(payload.method.flatMap(\.lines))
        }
        return result
    }

    private static func clean(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func remoteImage(_ string: String?) -> String? {
        guard let string = clean(string), let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return string
    }

    private static func groups<Item>(_ items: [Item], heading: (Item) -> String?, line: (Item) -> String) -> [HomeViewPayload.Group] {
        var result: [HomeViewPayload.Group] = []
        for item in items {
            guard let text = clean(line(item)) else { continue }
            let name = clean(heading(item))
            if result.last?.heading == name, !result.isEmpty {
                result[result.count - 1].lines.append(text)
            } else {
                result.append(.init(heading: name, lines: [text]))
            }
        }
        return result
    }
}
