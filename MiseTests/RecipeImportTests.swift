import XCTest
import WebKit
@testable import Mise

@MainActor
final class RecipeImportTests: XCTestCase {
    func testPasteUsesFirstWebLinkAndPreservesTypedText() {
        let vm = RecipeImportViewModel()
        vm.urlText = "  "
        vm.pasteLinks(["file:///recipe", "Try https://example.com/soup.", "https://example.com/pie"])
        XCTAssertEqual(vm.urlText, "https://example.com/soup")
        vm.urlText = "my recipe"
        vm.pasteLinks(["https://example.com/pie"])
        XCTAssertEqual(vm.urlText, "my recipe")
    }

    func testPasteDoesNotKeepStaleImportFeedback() {
        let vm = RecipeImportViewModel()
        vm.urlText = "https://example.com/soup"
        vm.state = .success(Recipe(title: "Soup"), "website")
        vm.urlText = ""
        guard case .idle = vm.state else { return XCTFail("Clearing the URL left the old recipe visible") }
        vm.pasteLinks(["mailto:chef@example.com"])
        guard case .failure = vm.state else { return XCTFail("Unsupported paste failed silently") }
        XCTAssertTrue(vm.urlText.isEmpty)
        vm.pasteLinks(["https://example.com/pie"])
        guard case .idle = vm.state else { return XCTFail("Valid paste left the old error visible") }
    }

    func testClipboardWebLinks() {
        let cases = [
            "  https://example.com/soup\n": "https://example.com/soup",
            "Try this (http://example.com/pie).": "http://example.com/pie",
            "From example.com: https://example.com/cake?a=1&b=2": "https://example.com/cake?a=1&b=2",
            "https://example.com/one https://example.com/two": "https://example.com/one"
        ]
        for (input, expected) in cases {
            XCTAssertEqual(RecipeURL.normalize(input, allowBareDomain: false)?.absoluteString, expected, input)
        }
        for input in ["", "just a recipe", "example.com", "https://", "https:///path",
                      "ftp://www.example.com", "file:///recipe.txt", "mailto:chef@example.com",
                      "custom+https://example.com", "https://user:password@example.com"] {
            XCTAssertNil(RecipeURL.normalize(input, allowBareDomain: false), input)
        }
    }

    func testURLNormalization() {
        let cases = [
            "  https://example.com/recipe\n": "https://example.com/recipe",
            "www.example.com/recipe": "https://www.example.com/recipe",
            "example.com/recipe": "https://example.com/recipe",
            "httpbin.org/recipe": "https://httpbin.org/recipe",
            "example.com?recipe=1": "https://example.com?recipe=1",
            "First example.com/a then https://second.com/b": "https://example.com/a",
            "Try this: https://example.com/recipe. Enjoy!": "https://example.com/recipe",
            "[Recipe](https://example.com/a_(b))": "https://example.com/a_(b)",
            "https://example.com/one https://example.com/two": "https://example.com/one",
            "https://example.com/?x=1&y=2": "https://example.com/?x=1&y=2"
        ]
        for (input, expected) in cases { XCTAssertEqual(RecipeURL.normalize(input)?.absoluteString, expected, input) }
        for input in ["", "not a link", "file:///etc/hosts", "javascript:alert(1)", "ftp://example.com/a", "https://user:password@example.com"] {
            XCTAssertNil(RecipeURL.normalize(input), input)
        }
        XCTAssertTrue(RecipeURL.isSocial(URL(string: "https://vm.tiktok.com/abc")!))
        XCTAssertFalse(RecipeURL.isSocial(URL(string: "https://instagram.com.attacker.example")!))
    }

    func testJavaScriptResultParsingAndEncoding() throws {
        let url = URL(string: "https://example.com/recipe")!
        let page = try RenderedRecipePage(result: ["jsonld": ["{\"@type\":\"Recipe\"}"], "html": "<article></article>", "text": "Soup & bread"], url: url)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as! [String: Any]
        XCTAssertEqual(encoded["url"] as? String, url.absoluteString)
        XCTAssertEqual(encoded["jsonld"] as? [String], ["{\"@type\":\"Recipe\"}"])
        XCTAssertEqual(encoded["text"] as? String, "Soup & bread")
        for bad: Any in [NSNull(), [:], ["jsonld": [1], "html": "", "text": ""]] {
            XCTAssertThrowsError(try RenderedRecipePage(result: bad, url: url))
        }
    }

    func testActualDOMScriptFindsDynamicSchemaMicrodataAndVisibleText() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        // Inject into an already-created document; evaluates exactly the production script.
        _ = try await view.evaluateJavaScript(#"""
        document.body.innerHTML = '<main><h1>Soup &amp; bread</h1><p>Cook tomatoes.</p><div style="display:none">HIDDEN</div><nav>MENU</nav><article itemscope itemtype="https://schema.org/Recipe"><span itemprop="name">Soup</span></article></main>';
        const script = document.createElement('script'); script.type = 'application/ld+json'; script.textContent = '{"@type":"Recipe","name":"Soup"}'; document.head.appendChild(script);
        const second = document.createElement('script'); second.type = 'application/ld+json'; second.textContent = '{"@type":"WebPage"}'; document.head.appendChild(second); true;
        """#)
        let result = try await view.evaluateJavaScript(RecipePageRenderer.extractionScript)
        let page = try RenderedRecipePage(result: result as Any, url: URL(string: "https://example.com")!)
        XCTAssertEqual(page.jsonld.count, 2)
        XCTAssertTrue(page.html.contains("itemprop=\"name\""))
        XCTAssertTrue(page.text.contains("Soup & bread"))
        XCTAssertFalse(page.text.contains("HIDDEN")); XCTAssertFalse(page.text.contains("MENU"))
    }

    private func service(renderer: MockRecipeRenderer, allowsFallback: Bool = true,
                         handler: @escaping (URLRequest) throws -> (Int, Data)) -> ImportService {
        ImportURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImportURLProtocol.self]
        return ImportService(session: URLSession(configuration: config), renderer: renderer, allowsRenderedFallback: allowsFallback)
    }

    private var valid: Data {
        Data(#"{"recipe":{"title":"Soup","servings":2,"ingredients":[{"name":"tomato","quantity":1,"unit":""}],"steps":[{"text":"Cook."}]},"source":"website"}"#.utf8)
    }

    func testServerSuccessSkipsRendering() async throws {
        let renderer = MockRecipeRenderer(), payload = valid
        var paths: [String] = []
        let service = service(renderer: renderer) { req in paths.append(req.url!.path); return (200, payload) }
        let result = try await service.importResponse(from: "example.com/recipe")
        XCTAssertEqual(result.recipe.title, "Soup"); XCTAssertEqual(paths, ["/api/import"]); XCTAssertEqual(renderer.calls, 0)
    }

    func testFailureAndUnusableSuccessRenderThenExtract() async throws {
        for status in [422, 500, 200, -1] {
            let renderer = MockRecipeRenderer(), payload = valid
            var paths: [String] = []
            let service = service(renderer: renderer) { req in
                paths.append(req.url!.path)
                if req.url!.path == "/api/extract" { return (200, payload) }
                if status == -1 { throw URLError(.cannotConnectToHost) }
                return (status, Data(#"{"recipe":{"title":"","servings":2,"ingredients":[],"steps":[]},"source":"website"}"#.utf8))
            }
            _ = try await service.importResponse(from: "https://example.com/recipe")
            XCTAssertEqual(paths, ["/api/import", "/api/extract"]); XCTAssertEqual(renderer.calls, 1)
        }
    }

    func testSocialAndShareExtensionSkipRendering() async {
        for (url, allowsFallback) in [("https://www.instagram.com/reel/a", true), ("https://vm.tiktok.com/a", true), ("https://example.com/a", false)] {
            let renderer = MockRecipeRenderer()
            var paths: [String] = []
            let service = service(renderer: renderer, allowsFallback: allowsFallback) { req in paths.append(req.url!.path); return (422, Data("{}".utf8)) }
            do { _ = try await service.importResponse(from: url); XCTFail("Expected failure") } catch { }
            XCTAssertEqual(paths, ["/api/import"]); XCTAssertEqual(renderer.calls, 0)
        }
    }

    func testRenderFailureDoesNotSendEmptyExtraction() async {
        let renderer = MockRecipeRenderer(); renderer.shouldFail = true
        var paths: [String] = []
        let service = service(renderer: renderer) { req in paths.append(req.url!.path); return (422, Data("{}".utf8)) }
        do { _ = try await service.importResponse(from: "https://example.com"); XCTFail("Expected failure") } catch { }
        XCTAssertEqual(paths, ["/api/import"]); XCTAssertEqual(renderer.calls, 1)
    }

    func testRendererDeadlineAndCancellationFinish() async {
        let renderer = RecipePageRenderer(settleNanoseconds: 100_000_000, timeoutNanoseconds: 10_000_000)
        do { _ = try await renderer.render(URL(string: "https://example.invalid")!); XCTFail("Expected failure") } catch { }
        let cancelled = Task { try await RecipePageRenderer().render(URL(string: "https://example.invalid")!) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
    }
}

@MainActor
private final class MockRecipeRenderer: RecipePageRendering {
    var calls = 0
    var shouldFail = false
    func render(_ url: URL) async throws -> RenderedRecipePage {
        calls += 1
        if shouldFail { throw ImportError.noRecipeFound("Render failed") }
        return try RenderedRecipePage(result: ["jsonld": ["{}"], "html": "", "text": "Soup ingredients and recipe instructions."], url: url)
    }
}

private final class ImportURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}
