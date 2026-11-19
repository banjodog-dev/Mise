import XCTest
@testable import Mise

final class QuantityFormatterTests: XCTestCase {
    private func us(_ q: Double, _ unit: String = "") -> String {
        QuantityFormatter.amount(quantity: q, unit: unit)
    }

    private func metric(_ q: Double, _ unit: String) -> String {
        QuantityFormatter.amount(quantity: q, unit: unit, system: .metric)
    }

    // MARK: - Fractions

    func testFractionSnapping() {
        XCTAssertEqual(QuantityFormatter.fractionString(0.5), "½")
        XCTAssertEqual(QuantityFormatter.fractionString(0.33), "⅓")
        XCTAssertEqual(QuantityFormatter.fractionString(0.333), "⅓")
        XCTAssertEqual(QuantityFormatter.fractionString(0.66), "⅔")
        XCTAssertEqual(QuantityFormatter.fractionString(1.25), "1¼")
        XCTAssertEqual(QuantityFormatter.fractionString(4.5), "4½")
        XCTAssertEqual(QuantityFormatter.fractionString(2), "2")
        XCTAssertEqual(QuantityFormatter.fractionString(0.125), "⅛")
        XCTAssertEqual(QuantityFormatter.fractionString(0.2), "⅕")
    }

    func testTidyDecimalWhenNoFractionIsClose() {
        XCTAssertEqual(QuantityFormatter.fractionString(1.1), "1.1")
        XCTAssertEqual(QuantityFormatter.fractionString(2.4), "2.4")
    }

    func testNearWholeRoundsUp() {
        XCTAssertEqual(QuantityFormatter.fractionString(1.99), "2")
    }

    func testScaledQuantity() {
        XCTAssertEqual(us(0.75 * 2, "cup"), "1½ cups")
        XCTAssertEqual(us(0.25 * 3, "tsp"), "¾ tsp")
    }

    // MARK: - Hidden quantity and abbreviations

    func testZeroQuantityIsHidden() {
        XCTAssertEqual(us(0, ""), "")
        XCTAssertEqual(us(0, "tsp"), "")
        XCTAssertEqual(us(-1, "cup"), "")
        XCTAssertEqual(us(0, "pinch"), "pinch")
    }

    func testLineOmitsAmountWhenZero() {
        let salt = Ingredient(name: "salt", quantity: 0, unit: "")
        XCTAssertEqual(QuantityFormatter.line(for: salt), "salt")
        let flour = Ingredient(name: "flour", quantity: 1.25, unit: "cups")
        XCTAssertEqual(QuantityFormatter.line(for: flour), "1¼ cups flour")
    }

    func testUnitAbbreviations() {
        XCTAssertEqual(us(2, "teaspoons"), "2 tsp")
        XCTAssertEqual(us(4.5, "tablespoons"), "4½ tbsp")
        XCTAssertEqual(us(4.5, "Tbsp"), "4½ tbsp")
        XCTAssertEqual(us(1, "T"), "1 tbsp")
        XCTAssertEqual(us(1, "t"), "1 tsp")
        XCTAssertEqual(us(1.25, "pounds"), "1¼ lb")
        XCTAssertEqual(us(2, "lbs"), "2 lb")
        XCTAssertEqual(us(3, "ounces"), "3 oz")
        XCTAssertEqual(us(1, "c"), "1 cup")
        XCTAssertEqual(us(0.5, "cups"), "½ cup")
        XCTAssertEqual(us(2, "cup"), "2 cups")
        XCTAssertEqual(us(8, "fluid ounces"), "8 fl oz")
        XCTAssertEqual(us(1, "pints"), "1 pt")
        XCTAssertEqual(us(2, "quarts"), "2 qt")
    }

    func testGramsAndMillilitersAreWholeNumbers() {
        XCTAssertEqual(us(200, "g"), "200 g")
        XCTAssertEqual(us(249.6, "grams"), "250 g")
        XCTAssertEqual(us(120, "ml"), "120 ml")
    }

    func testUnknownUnitUnchanged() {
        XCTAssertEqual(us(2, "slices"), "2 slices")
        XCTAssertEqual(us(0.5, "large"), "½ large")
        XCTAssertEqual(metric(2, "slices"), "2 slices")
        XCTAssertEqual(us(3, ""), "3")
    }

    // MARK: - Metric

    func testMetricWeights() {
        XCTAssertEqual(metric(1.5, "lb"), "680 g")
        XCTAssertEqual(metric(8, "oz"), "225 g")
        XCTAssertEqual(metric(2.2, "lb"), "1 kg")
        XCTAssertEqual(metric(0.25, "oz"), "7 g")
        XCTAssertEqual(metric(4, "pounds"), "1.8 kg")
    }

    func testMetricVolumes() {
        XCTAssertEqual(metric(1.0 / 3.0, "cup"), "80 ml")
        XCTAssertEqual(metric(1, "cup"), "240 ml")
        XCTAssertEqual(metric(4, "cups"), "950 ml")
        XCTAssertEqual(metric(5, "cups"), "1.2 L")
        XCTAssertEqual(metric(2, "fl oz"), "60 ml")
    }

    func testMetricLeavesSpoonsAndMetricUnitsAlone() {
        XCTAssertEqual(metric(1, "tbsp"), "1 tbsp")
        XCTAssertEqual(metric(0.5, "tsp"), "½ tsp")
        XCTAssertEqual(metric(200, "g"), "200 g")
    }

    func testMetricZeroQuantityStillHidden() {
        XCTAssertEqual(metric(0, "lb"), "")
    }
}
