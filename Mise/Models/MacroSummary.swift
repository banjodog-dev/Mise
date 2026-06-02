import Foundation

struct MacroSummary: Codable, Hashable {
    var calories: Double
    var protein: Double  // grams
    var carbs: Double    // grams
    var fat: Double      // grams
    var isEstimated: Bool

    init(
        calories: Double,
        protein: Double,
        carbs: Double,
        fat: Double,
        isEstimated: Bool = false
    ) {
        self.calories = calories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.isEstimated = isEstimated
    }

    static let zero = MacroSummary(calories: 0, protein: 0, carbs: 0, fat: 0)

    func divided(by n: Double) -> MacroSummary {
        guard n > 0 else { return self }
        return MacroSummary(
            calories: calories / n,
            protein: protein / n,
            carbs: carbs / n,
            fat: fat / n,
            isEstimated: isEstimated
        )
    }

    // Custom decoder: older CloudKit records won't have `isEstimated`.
    enum CodingKeys: String, CodingKey {
        case calories, protein, carbs, fat, isEstimated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        calories = try c.decode(Double.self, forKey: .calories)
        protein = try c.decode(Double.self, forKey: .protein)
        carbs = try c.decode(Double.self, forKey: .carbs)
        fat = try c.decode(Double.self, forKey: .fat)
        isEstimated = (try? c.decode(Bool.self, forKey: .isEstimated)) ?? false
    }
}
