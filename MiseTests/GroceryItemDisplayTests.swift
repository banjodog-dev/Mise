import XCTest
@testable import Mise

final class GroceryItemDisplayTests: XCTestCase {
    func testHalfCupUsesFractionAndAbbreviation() {
        let item = GroceryItem(name: "milk", quantity: 0.5, unit: "cup")
        XCTAssertEqual(item.displayText, "milk (½ cup)")
    }

    func testMixedNumberPounds() {
        let item = GroceryItem(name: "beef", quantity: 1.25, unit: "lb")
        XCTAssertEqual(item.displayText, "beef (1¼ lb)")
    }

    func testThirdWithNoUnit() {
        let item = GroceryItem(name: "onion", quantity: 0.33)
        XCTAssertEqual(item.displayText, "onion (⅓)")
    }

    func testWholeCountWithNoUnit() {
        let item = GroceryItem(name: "eggs", quantity: 3)
        XCTAssertEqual(item.displayText, "eggs (3)")
    }

    func testTablespoonsAbbreviated() {
        let item = GroceryItem(name: "olive oil", quantity: 2, unit: "tablespoons")
        XCTAssertEqual(item.displayText, "olive oil (2 tbsp)")
    }

    func testZeroOrMissingQuantityHidden() {
        XCTAssertEqual(GroceryItem(name: "salt", quantity: 0, unit: "tsp").displayText, "salt")
        XCTAssertEqual(GroceryItem(name: "salt", quantity: 0, unit: "pinch").displayText, "salt")
        XCTAssertEqual(GroceryItem(name: "salt").displayText, "salt")
    }
}
