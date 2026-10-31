import Foundation

/// Text-only matching; does not infer synonyms, pronouns, or recipe components.
enum StepIngredientMatcher {
    typealias Mapping = [Int: [String]]

    private struct Candidate {
        let ingredient: Int
        let tokens: [String]
        let priority: Int
    }

    private static let descriptors: Set<String> = [
        "fresh", "chopped", "large", "small", "ground", "dried", "minced",
        "sliced", "diced", "grated", "crushed", "peeled", "drained", "beaten"
    ]

    private static let genericHeads: Set<String> = Set([
        "juice", "oil", "water", "sauce", "stock", "broth", "powder", "zest",
        "paste", "seed", "leaf", "extract", "vinegar", "cream", "milk",
        "sugar", "flour", "salt", "pepper", "wine"
    ].map { stem($0) })

    /// Pure entry point. IDs are always returned in recipe ingredient order.
    static func match(ingredients: [Ingredient], steps: [Step]) -> Mapping {
        let names = ingredients.map { words($0.name) }
        let keys = ingredients.map { ingredient in
            words(ingredient.name, removingDescriptors: true)
        }
        var headCounts: [String: Int] = [:]
        for name in names {
            if let head = name.last { headCounts[head, default: 0] += 1 }
        }
        var candidates: [Candidate] = []
        var fallbacks: [Candidate] = []
        for index in ingredients.indices {
            if !names[index].isEmpty {
                candidates.append(Candidate(ingredient: index, tokens: names[index], priority: 0))
            }
            if !keys[index].isEmpty, keys[index] != names[index] {
                candidates.append(Candidate(ingredient: index, tokens: keys[index], priority: 1))
            }
            if let head = names[index].last, headCounts[head] == 1,
               !genericHeads.contains(head) {
                fallbacks.append(Candidate(ingredient: index, tokens: [head], priority: 2))
            }
        }
        candidates.sort {
            if $0.tokens.count != $1.tokens.count { return $0.tokens.count > $1.tokens.count }
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.ingredient < $1.ingredient
        }
        var result: Mapping = [:]
        for (index, step) in steps.enumerated() {
            let tokens = words(step.text)
            var consumed = Set<Int>()
            var matched = Set<Int>()
            for candidate in candidates {
                claim(candidate, in: tokens, consumed: &consumed, matched: &matched)
            }
            for candidate in fallbacks where !matched.contains(candidate.ingredient) {
                claim(candidate, in: tokens, consumed: &consumed, matched: &matched)
            }
            result[index] = ingredients.indices.filter { matched.contains($0) }.map { ingredients[$0].id }
        }
        return result
    }

    private static func claim(_ candidate: Candidate, in tokens: [String],
                              consumed: inout Set<Int>, matched: inout Set<Int>) {
        let length = candidate.tokens.count
        guard length > 0, length <= tokens.count else { return }
        for start in 0...(tokens.count - length) {
            let range = start..<(start + length)
            guard !range.contains(where: { consumed.contains($0) }),
                  Array(tokens[range]) == candidate.tokens else { continue }
            consumed.formUnion(range)
            matched.insert(candidate.ingredient)
        }
    }

    private static func words(_ text: String, removingDescriptors: Bool = false) -> [String] {
        let normalized = text.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let tokens = normalized.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return tokens.filter { !$0.isEmpty && (!removingDescriptors || !descriptors.contains($0)) }
            .map { stem($0) }
    }

    private static func stem(_ word: String) -> String {
        if word.hasSuffix("ies"), word.count > 4 { return String(word.dropLast(3)) + "y" }
        if word.hasSuffix("oes"), word.count > 4 { return String(word.dropLast(2)) }
        // Keep singular endings such as cheese and asparagus intact.
        if ["ses", "xes", "zes", "ches", "shes"].contains(where: { word.hasSuffix($0) }), word.count > 4 {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), word.count > 3 {
            return String(word.dropLast())
        }
        for suffix in ["ing", "ed"] where word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
            return String(word.dropLast(suffix.count))
        }
        return word
    }

    private final class CachedMapping: NSObject {
        let value: Mapping
        init(_ value: Mapping) { self.value = value }
    }

    private static let cache: NSCache<NSString, CachedMapping> = {
        let cache = NSCache<NSString, CachedMapping>()
        cache.countLimit = 24
        return cache
    }()

    static func mapping(for recipe: Recipe) -> Mapping {
        var hasher = Hasher()
        for ingredient in recipe.ingredients {
            hasher.combine(ingredient.id)
            hasher.combine(ingredient.name)
        }
        for step in recipe.steps { hasher.combine(step.text) }
        let key = "\(recipe.id):\(hasher.finalize())" as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        let value = match(ingredients: recipe.ingredients, steps: recipe.steps)
        cache.setObject(CachedMapping(value), forKey: key)
        return value
    }
}
