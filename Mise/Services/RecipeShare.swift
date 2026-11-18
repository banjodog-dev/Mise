import Foundation

// Builds the two payloads the recipe share sheet carries:
//   • a plain-text rendering for Messages/Mail/anyone, including the source URL
//     so a Mise user who can't open the file can still re-import from the link;
//   • a `.miserecipe` document (a single-recipe LibraryArchive) that another
//     Mise install can open and import losslessly, image and all.
enum RecipeShare {

    static let fileExtension = "miserecipe"

    // MARK: - Plain text

    static func plainText(for recipe: Recipe) -> String {
        var lines: [String] = [recipe.title, ""]

        if let desc = recipe.description, !desc.isEmpty {
            lines.append(desc)
            lines.append("")
        }

        lines.append("Serves \(max(recipe.servings, 1))")
        lines.append("")

        if !recipe.ingredients.isEmpty {
            lines.append("Ingredients:")
            var currentSection: String? = nil
            for ing in recipe.ingredients {
                if ing.section != currentSection, let section = ing.section {
                    lines.append("\(section):")
                }
                currentSection = ing.section
                lines.append("- \(ingredientLine(ing))")
            }
            lines.append("")
        }

        if !recipe.steps.isEmpty {
            lines.append("Method:")
            // Restart numbering within each section so a grouped recipe reads as
            // a set of sub-recipes, matching how RecipeDetailView shows it.
            var currentSection: String? = nil
            var n = 0
            for step in recipe.steps {
                if step.section != currentSection {
                    if let section = step.section { lines.append("\(section):") }
                    currentSection = step.section
                    n = 0
                }
                n += 1
                lines.append("\(n). \(step.text)")
            }
            lines.append("")
        }

        if let source = recipe.sourceURL, !source.isEmpty {
            lines.append("Source: \(source)")
            lines.append("")
        }

        lines.append("Shared from Mise")
        return lines.joined(separator: "\n")
    }

    // MARK: - Mise file

    /// Writes a single-recipe `LibraryArchive` to a `.miserecipe` file in the
    /// temp directory and returns its URL. Reuses the archive types and the
    /// image-embedding approach from `LibraryTransfer` so the recipient's import
    /// path is the same one the Settings library-import already exercises. The
    /// recipe's category is bundled when known so the recipient's library can map
    /// or create it.
    static func makeRecipeFile(for recipe: Recipe, category: Category?) throws -> URL {
        var imageData: Data?
        var ext: String?
        if let url = recipe.imageAssetURL,
           FileManager.default.fileExists(atPath: url.path),
           let bytes = try? Data(contentsOf: url) {
            imageData = bytes
            ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
        }

        let archived = ArchivedRecipe(recipe: recipe, imageData: imageData, imageFileExtension: ext)
        let archive = LibraryArchive(recipes: [archived], categories: category.map { [$0] } ?? [])
        let payload = try JSONEncoder().encode(archive)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(sanitizedFilename(recipe.title))
            .appendingPathExtension(fileExtension)
        try payload.write(to: url)
        return url
    }

    // MARK: - Helpers

    private static func sanitizedFilename(_ title: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = title
            .components(separatedBy: illegal)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Recipe" : String(cleaned.prefix(80))
    }

    nonisolated static func ingredientLine(_ ingredient: Ingredient) -> String {
        guard ingredient.quantity != 0 else { return ingredient.name }
        let qty = "\(formatQty(ingredient.quantity)) \(ingredient.unit)".trimmingCharacters(in: .whitespaces)
        return "\(qty) \(ingredient.name)"
    }

    nonisolated static func formatQty(_ q: Double) -> String {
        if q.truncatingRemainder(dividingBy: 1) == 0 { return "\(Int(q))" }
        return String(format: "%g", (q * 100).rounded() / 100)
    }
}
