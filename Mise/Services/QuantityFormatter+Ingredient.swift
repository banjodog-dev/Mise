import Foundation

// Kept apart from QuantityFormatter.swift because that file is also compiled
// into the ShareExtension (via GroceryItem), which doesn't include Ingredient.
nonisolated extension QuantityFormatter {
    /// "1¼ cups all-purpose flour"; just the name when there's no amount.
    static func line(for ingredient: Ingredient, system: UnitSystem = .us) -> String {
        let text = amount(quantity: ingredient.quantity, unit: ingredient.unit, system: system)
        return text.isEmpty ? ingredient.name : "\(text) \(ingredient.name)"
    }
}
