import Foundation

/// Which measurement system ingredient amounts are shown in. Display-only:
/// recipe data is never converted, only the text built from it.
nonisolated enum UnitSystem: String, CaseIterable, Identifiable {
    case us
    case metric

    var id: String { rawValue }

    var label: String {
        switch self {
        case .us: return "US"
        case .metric: return "Metric"
        }
    }
}

/// Pure formatting for ingredient amounts: vulgar fractions, short unit
/// abbreviations and US → metric conversion. Shared by the recipe screen,
/// Cook Mode and the share/HomeView text so they all read the same.
nonisolated enum QuantityFormatter {

    // MARK: - Public API

    /// "1¼ cups", "½ tsp", "680 g". Empty when the quantity is 0 or missing so
    /// callers can hide the column ("as needed" items). Unknown units pass
    /// through unchanged.
    static func amount(quantity: Double, unit: String, system: UnitSystem = .us) -> String {
        let trimmedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        // No quantity: hide it. A free-text unit ("pinch", "to taste") still
        // reads fine on its own, but "0 tsp" must not become a bare "tsp".
        guard quantity.isFinite, quantity > 0 else {
            return parseUnit(trimmedUnit) == nil ? trimmedUnit : ""
        }

        guard let parsed = parseUnit(trimmedUnit) else {
            let number = fractionString(quantity)
            if number.isEmpty { return "" }
            return trimmedUnit.isEmpty ? number : "\(number) \(trimmedUnit)"
        }

        if system == .metric, let converted = metric(quantity, unit: parsed) {
            return "\(converted.number) \(converted.unit)"
        }

        switch parsed {
        case .gram, .milliliter:
            // Whole numbers, never fractions.
            let whole = wholeString(max(1, quantity.rounded()))
            return "\(whole) \(abbreviation(parsed, quantity: quantity))"
        case .kilogram, .liter:
            let number = decimalString(quantity, places: 1)
            return "\(number) \(abbreviation(parsed, quantity: quantity))"
        default:
            let number = fractionString(quantity)
            if number.isEmpty { return "" }
            return "\(number) \(abbreviation(parsed, quantity: quantity))"
        }
    }

    // MARK: - Fractions

    private static let fractions: [(value: Double, glyph: String)] = [
        (1.0 / 8, "⅛"), (1.0 / 6, "⅙"), (1.0 / 5, "⅕"), (1.0 / 4, "¼"),
        (1.0 / 3, "⅓"), (3.0 / 8, "⅜"), (1.0 / 2, "½"), (5.0 / 8, "⅝"),
        (2.0 / 3, "⅔"), (3.0 / 4, "¾"), (5.0 / 6, "⅚"), (7.0 / 8, "⅞")
    ]

    private static let fractionTolerance = 0.02

    /// Accept the displayed glyphs as well as typed fractions and decimals.
    /// Keep the exact input value here – snapping is only for display.
    static func parseQuantity(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return 0 }

        func integer(_ digits: some StringProtocol) -> Double? {
            guard digits.allSatisfy(\.isNumber), let value = Int(digits) else { return nil }
            return Double(value)
        }

        if let fraction = fractions.first(where: { text.hasSuffix($0.glyph) }) {
            let prefix = text.dropLast().trimmingCharacters(in: .whitespaces)
            if prefix.isEmpty { return fraction.value }
            guard let whole = integer(prefix) else { return nil }
            return whole + fraction.value
        }

        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 2 {
            let left = parts[0].split(whereSeparator: \.isWhitespace)
            let right = parts[1].trimmingCharacters(in: .whitespaces)
            guard left.count <= 2, let last = left.last, let numerator = integer(last),
                  let denominator = integer(right), denominator > 0 else { return nil }
            let fraction = numerator / denominator
            if left.count == 1 { return fraction }
            guard let whole = integer(left[0]) else { return nil }
            return whole + fraction
        }

        let decimal = text.replacingOccurrences(of: ",", with: ".")
        guard decimal.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(decimal), value.isFinite else { return nil }
        return value
    }

    /// Snaps to the nearest common fraction ("1¼", "⅓", "4½"), otherwise a
    /// tidy decimal with at most two places. Empty if it rounds to nothing.
    static func fractionString(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        var whole = value.rounded(.down)
        let frac = value - whole

        if frac < fractionTolerance { return whole == 0 ? decimalString(value, places: 2) : wholeString(whole) }
        if 1 - frac < fractionTolerance { whole += 1; return wholeString(whole) }

        var best: (glyph: String, distance: Double)?
        for candidate in fractions {
            let distance = abs(candidate.value - frac)
            if distance < fractionTolerance, distance < (best?.distance ?? .infinity) {
                best = (candidate.glyph, distance)
            }
        }
        if let best {
            return whole == 0 ? best.glyph : "\(wholeString(whole))\(best.glyph)"
        }
        return decimalString(value, places: 2)
    }

    private static func wholeString(_ value: Double) -> String {
        String(format: "%.0f", value)
    }

    /// Fixed decimals with trailing zeros (and a dangling point) removed.
    private static func decimalString(_ value: Double, places: Int) -> String {
        var s = String(format: "%.\(places)f", value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "0" ? "" : s
    }

    // MARK: - Units

    private enum Unit {
        case teaspoon, tablespoon, cup, fluidOunce, pint, quart, gallon
        case pound, ounce, gram, kilogram, milliliter, liter
    }

    private static func parseUnit(_ raw: String) -> Unit? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Single letters are case-sensitive: T = tablespoon, t = teaspoon.
        switch text {
        case "T": return .tablespoon
        case "t": return .teaspoon
        case "L": return .liter
        default: break
        }
        if text.hasSuffix(".") { text.removeLast() }
        let key = text.lowercased().replacingOccurrences(of: ".", with: "")

        switch key {
        case "tsp", "tsps", "teaspoon", "teaspoons": return .teaspoon
        case "tbsp", "tbsps", "tbs", "tablespoon", "tablespoons": return .tablespoon
        case "c", "cup", "cups": return .cup
        case "fl oz", "floz", "fl ounce", "fl ounces", "fluid ounce", "fluid ounces": return .fluidOunce
        case "pt", "pint", "pints": return .pint
        case "qt", "quart", "quarts": return .quart
        case "gal", "gallon", "gallons": return .gallon
        case "lb", "lbs", "pound", "pounds": return .pound
        case "oz", "ounce", "ounces": return .ounce
        case "g", "gram", "grams", "gr": return .gram
        case "kg", "kgs", "kilogram", "kilograms": return .kilogram
        case "ml", "milliliter", "milliliters", "millilitre", "millilitres": return .milliliter
        case "l", "liter", "liters", "litre", "litres": return .liter
        default: return nil
        }
    }

    private static func abbreviation(_ unit: Unit, quantity: Double) -> String {
        switch unit {
        case .teaspoon: return "tsp"
        case .tablespoon: return "tbsp"
        case .cup: return quantity > 1.0001 ? "cups" : "cup"
        case .fluidOunce: return "fl oz"
        case .pint: return "pt"
        case .quart: return "qt"
        case .gallon: return "gal"
        case .pound: return "lb"
        case .ounce: return "oz"
        case .gram: return "g"
        case .kilogram: return "kg"
        case .milliliter: return "ml"
        case .liter: return "L"
        }
    }

    // MARK: - Metric conversion

    private static func metric(_ quantity: Double, unit: Unit) -> (number: String, unit: String)? {
        switch unit {
        case .pound: return grams(quantity * 453.6)
        case .ounce: return grams(quantity * 28.35)
        case .cup: return milliliters(quantity * 236.6)
        case .fluidOunce: return milliliters(quantity * 29.57)
        case .pint: return milliliters(quantity * 473)
        case .quart: return milliliters(quantity * 946)
        case .gallon: return milliliters(quantity * 3785)
        default: return nil   // tsp/tbsp and already-metric units stay as written
        }
    }

    private static func grams(_ g: Double) -> (String, String) {
        let rounded: Double
        switch g {
        case ..<10: rounded = max(1, g.rounded())
        case ..<250: rounded = (g / 5).rounded() * 5
        default: rounded = (g / 10).rounded() * 10
        }
        if rounded >= 1000 { return (decimalString(g / 1000, places: 1), "kg") }
        return (wholeString(rounded), "g")
    }

    private static func milliliters(_ ml: Double) -> (String, String) {
        let rounded = ml < 100 ? max(5, (ml / 5).rounded() * 5) : (ml / 10).rounded() * 10
        if rounded >= 1000 { return (decimalString(ml / 1000, places: 1), "L") }
        return (wholeString(rounded), "ml")
    }
}
