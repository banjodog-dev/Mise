import XCTest
@testable import Mise

@MainActor
final class HomeViewLinkTests: XCTestCase {
    private func recipe() -> Recipe {
        Recipe(title: "Crêpes 🥞", description: "Café favourites — 日本語", sourceURL: "https://example.com/crepes", servings: 4,
               ingredients: [
                Ingredient(name: "flour", quantity: 200, unit: "g", section: "Batter"),
                Ingredient(name: "eggs", quantity: 2, unit: "", section: "Batter"),
                Ingredient(name: "salt", quantity: 0, unit: "tsp"),
                Ingredient(name: "sugar", quantity: 0.3333, unit: "tsp", section: "Batter")
               ], steps: [Step(text: "Whisk 🥣", section: "Batter"), Step(text: "Rest", section: "Batter"),
                          Step(text: "Cook", section: "Pan"), Step(text: "Enjoy")],
               imageURL: "https://example.com/crepes.jpg")
    }

    func testRoundTripUnicodeAndSections() throws {
        let payload = HomeViewLink.payload(for: recipe())
        XCTAssertEqual(try HomeViewLink.decode(HomeViewLink.encode(payload)), payload)
    }

    func testPayloadMappingAndConsecutiveSections() throws {
        let payload = HomeViewLink.payload(for: recipe())
        XCTAssertEqual(payload.title, "Crêpes 🥞")
        XCTAssertEqual(payload.servings, 4)
        XCTAssertEqual(payload.source, "https://example.com/crepes")
        XCTAssertEqual(payload.ingredients, [
            .init(heading: "Batter", lines: ["200 g flour", "2 eggs"]),
            .init(heading: nil, lines: ["salt"]),
            .init(heading: "Batter", lines: ["0.33 tsp sugar"])
        ])
        XCTAssertEqual(payload.method, [
            .init(heading: "Batter", lines: ["Whisk 🥣", "Rest"]),
            .init(heading: "Pan", lines: ["Cook"]), .init(heading: nil, lines: ["Enjoy"])
        ])
        let text = RecipeShare.plainText(for: recipe())
        for line in payload.ingredients.flatMap(\.lines) { XCTAssertTrue(text.contains("- " + line)) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        for key in ["pt", "ct", "tt"] { XCTAssertNil(json[key]) }
    }

    func testImageRequiresExplicitResolution() {
        let sample = recipe()
        XCTAssertNil(HomeViewLink.payload(for: sample).image)
        XCTAssertEqual(HomeViewLink.payload(for: sample, image: sample.imageURL).image, sample.imageURL)
    }

    func testEmptyOptionalsOmittedAndServingsClamped() throws {
        var sample = recipe()
        sample.servings = 0
        sample.description = " \n"
        sample.sourceURL = ""
        sample.imageURL = nil
        sample.ingredients[0].section = ""
        sample.steps = [Step(text: " \n"), Step(text: "Cook", section: " ")]
        let payload = HomeViewLink.payload(for: sample)
        XCTAssertEqual(payload.servings, 1)
        XCTAssertEqual(payload.method, [.init(heading: nil, lines: ["Cook"])])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        for key in ["d", "u", "i", "pt", "ct", "tt"] { XCTAssertNil(json[key]) }
        XCTAssertNil(payload.ingredients[0].heading)
    }

    func testJSONLDFlatSteps() throws {
        var sample = recipe()
        sample.steps = [Step(text: "Mix"), Step(text: "Cook")]
        let payload = HomeViewLink.payload(for: sample, image: sample.imageURL)
        let json = HomeViewLink.jsonLD(for: payload)
        XCTAssertEqual(json["@context"] as? String, "https://schema.org")
        XCTAssertEqual(json["@type"] as? String, "Recipe")
        XCTAssertEqual(json["name"] as? String, payload.title)
        XCTAssertEqual(json["description"] as? String, payload.description)
        XCTAssertEqual(json["recipeYield"] as? String, "4 servings")
        XCTAssertNil(json["url"])
        XCTAssertNil(json["isBasedOn"])
        XCTAssertEqual(json["image"] as? [String], [try XCTUnwrap(payload.image)])
        XCTAssertEqual(json["recipeIngredient"] as? [String], payload.ingredients.flatMap(\.lines))
        let steps = try XCTUnwrap(json["recipeInstructions"] as? [[String: String]])
        XCTAssertEqual(steps, [["@type": "HowToStep", "text": "Mix"], ["@type": "HowToStep", "text": "Cook"]])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(json))
    }

    func testJSONLDSectionsAndDurations() throws {
        var payload = HomeViewLink.payload(for: recipe())
        payload.prepTime = "PT15M"
        payload.cookTime = "PT1H"
        payload.totalTime = "PT1H15M"
        let json = HomeViewLink.jsonLD(for: payload)
        let steps = try XCTUnwrap(json["recipeInstructions"] as? [[String: String]])
        XCTAssertEqual(steps.count, 4)
        XCTAssertTrue(steps.allSatisfy { $0["@type"] == "HowToStep" })
        XCTAssertEqual(steps.compactMap { $0["text"] }, ["Whisk 🥣", "Rest", "Cook", "Enjoy"])
        XCTAssertEqual(json["prepTime"] as? String, "PT15M")
        XCTAssertEqual(json["cookTime"] as? String, "PT1H")
        XCTAssertEqual(json["totalTime"] as? String, "PT1H15M")
    }

    func testMissingContent() {
        var sample = recipe()
        XCTAssertTrue(HomeViewLink.canShow(sample))
        sample.ingredients = []
        XCTAssertFalse(HomeViewLink.canShow(sample))
        XCTAssertEqual(HomeViewLink.url(for: sample), .failure(.missingContent))
        sample = recipe()
        for steps in [[], [Step(text: ""), Step(text: " \n\t")]] {
            sample.steps = steps
            XCTAssertFalse(HomeViewLink.canShow(sample))
            XCTAssertEqual(HomeViewLink.url(for: sample), .failure(.missingContent))
        }
    }

    // Deterministic, poorly compressible content exercises the actual 60,000-character limit.
    private func noise(_ count: Int, seed: UInt64 = 42) -> String {
        var state = seed
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".utf8)
        return String(decoding: (0..<count).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return alphabet[Int(state % UInt64(alphabet.count))]
        }, as: UTF8.self)
    }

    private func decodedURL(_ recipe: Recipe) throws -> HomeViewPayload {
        let url = try HomeViewLink.url(for: recipe, resolvedImage: recipe.imageURL).get()
        XCTAssertLessThanOrEqual(url.absoluteString.count, 60_000)
        XCTAssertTrue(url.absoluteString.hasPrefix(HomeViewLink.baseURL.absoluteString + "#r="))
        return try HomeViewLink.decode(String(try XCTUnwrap(url.fragment).dropFirst(2)))
    }

    func testOversizeDropsDescriptionBeforeImage() throws {
        var sample = recipe()
        sample.description = noise(90_000)
        let payload = try decodedURL(sample)
        XCTAssertNil(payload.description)
        XCTAssertEqual(payload.image, sample.imageURL)
        XCTAssertEqual(payload.method, HomeViewLink.payload(for: sample).method)
    }

    func testOversizeDropsImageAfterDescription() throws {
        var sample = recipe()
        sample.description = noise(90_000)
        sample.imageURL = "https://example.com/" + noise(90_000, seed: 123)
        let payload = try decodedURL(sample)
        XCTAssertNil(payload.description)
        XCTAssertNil(payload.image)
        XCTAssertEqual(payload.ingredients, HomeViewLink.payload(for: sample).ingredients)
    }

    func testOversizeContentFailsAfterOptionalFieldsDropped() {
        var sample = recipe()
        sample.description = noise(90_000)
        sample.imageURL = "https://example.com/" + noise(90_000, seed: 123)
        sample.steps = [Step(text: noise(100_000, seed: 999))]
        XCTAssertTrue(HomeViewLink.canShow(sample))
        XCTAssertEqual(HomeViewLink.url(for: sample), .failure(.tooLong))
    }

    func testEmbeddedThumbnailDroppedBeforeLinkLengthFailure() throws {
        var sample = recipe()
        sample.steps = [Step(text: noise(48_000))]
        let thumbnail = "data:image/jpeg;base64," + noise(24_000, seed: 123)
        let full = HomeViewLink.payload(for: sample, image: thumbnail)
        XCTAssertGreaterThan(HomeViewLink.baseURL.absoluteString.count + 3 + (try HomeViewLink.encode(full)).count, 60_000)
        let url = try HomeViewLink.url(for: sample, resolvedImage: thumbnail).get()
        XCTAssertLessThanOrEqual(url.absoluteString.count, 60_000)
        let decoded = try HomeViewLink.decode(String(try XCTUnwrap(url.fragment).dropFirst(2)))
        XCTAssertNil(decoded.image)
        XCTAssertEqual(decoded.method, full.method)
    }

    func testDataAndHTTPImagesOmittedFromJSONLD() {
        for image in ["data:image/jpeg;base64,YQ==", "http://example.com/image.jpg", "file:///tmp/image.jpg"] {
            let payload = HomeViewLink.payload(for: recipe(), image: image)
            XCTAssertNil(HomeViewLink.jsonLD(for: payload)["image"])
        }
    }

    func testBase64URLHasNoPadding() throws {
        let encoded = try HomeViewLink.encode(HomeViewLink.payload(for: recipe()))
        XCTAssertNotNil(encoded.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression))
        XCTAssertFalse(encoded.contains("="))
    }

    func testMalformedEncodingAndUnsupportedVersion() throws {
        for value in ["", "=", "not deflate", "AA"] { XCTAssertThrowsError(try HomeViewLink.decode(value)) }
        var payload = HomeViewLink.payload(for: recipe())
        payload.version = 2
        XCTAssertThrowsError(try HomeViewLink.decode(HomeViewLink.encode(payload)))
    }

    func testFixedNodeDeflateRawFixture() throws {
        // Generated by node web/homeview/test/roundtrip.mjs; literal from sample-url.txt.
        let encoded = "fZAxTsNAEEWvMvx65SQWabaDNDRICCFRRCmMM15vsvZau2MrURSJQ1BDRQHXyE04AUdAS0gZuj8zf57-zA4D9ERBoDELh8-OI32_vb9CYQmNK3JWxDGVRXX4oKoYfB-scAYFC41apIt6NOJN0XSOs9I3ozJwxzFbdQYKEfpSof_XCgUDPd-hhsZ1IcIBChvoOfLxmAxVzveplRMbk-z5dEyNo8a6NRZ7tTuan_rf1cV-odCcAT7WNq6JBw5bqW1rSLxhqTmki-45ClU-0GRKjW174Zgd-Qk08359wiRNfSvWkfFuyS19Pb8Qtyu_vTgG6NJH7x4m01solH_FDRTkpNNo_wM"
        let payload = try HomeViewLink.decode(encoded)
        XCTAssertEqual(payload.title, "Crêpes 🥞")
        XCTAssertEqual(payload.servings, 4)
        XCTAssertEqual(payload.ingredients[0], .init(heading: "Batter", lines: ["200 g flour", "2 eggs", "250 ml milk"]))
        XCTAssertEqual(payload.ingredients[1], .init(heading: nil, lines: ["butter"]))
        XCTAssertEqual(payload.method[1], .init(heading: "Cook", lines: ["Cook until golden — enjoy!"]))
        XCTAssertEqual(payload.totalTime, "PT1H15M")
    }
}
