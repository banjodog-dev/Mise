import XCTest
import WebKit
@testable import Mise

/// Run the shipped HTML/JS/CSS in iOS WebKit, with the exact Vercel headers.
/// A bundled URL scheme keeps these tests offline and independent of deployment.
@MainActor
final class HomeViewWebTests: XCTestCase {
    private var webView: WKWebView!

    override func setUpWithError() throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(try Assets(bundle: Bundle(for: Self.self)), forURLScheme: "mise-test")
        configuration.userContentController.addUserScript(WKUserScript(source: """
            window.cspViolations = [];
            document.addEventListener('DOMContentLoaded', () => {
              window.atDOMContentLoaded = {
                data: document.head.querySelector('script[type="application/ld+json"]')?.textContent ?? null,
                title: document.title,
                image: document.querySelector('meta[property="og:image"]')?.content ?? null,
                referrer: document.querySelector('img')?.referrerPolicy ?? null,
                parsing: window.recipeParsedWhileLoading === true
              };
            });
            addEventListener('securitypolicyviolation', event => {
              window.cspViolations.push(event.violatedDirective + ': ' + event.blockedURI);
            });
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 600), configuration: configuration)
    }

    override func tearDown() {
        webView.stopLoading()
        webView = nil
    }

    private func open(_ hash: String = "") {
        webView.load(URLRequest(url: URL(string: "mise-test://recipe/index.html" + hash)!))
    }

    private func waitFor(_ expression: String) async throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let value = try? await webView.evaluateJavaScript(expression) as? Bool, value { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try? await webView.evaluateJavaScript("document.body.innerText")
        XCTFail("Timed out waiting for \(expression). Page: \(String(describing: text))")
    }

    private func text(_ expression: String) async throws -> String {
        let value = try await webView.evaluateJavaScript(expression)
        return try XCTUnwrap(value as? String)
    }

    func testNodeFixtureRendersAndInjectsJSONLDWithCSP() async throws {
        let root = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "homeview", withExtension: nil))
        let sample = try String(contentsOf: root.appendingPathComponent("test/sample-url.txt"), encoding: .utf8)
        let fragment = try XCTUnwrap(URL(string: sample.trimmingCharacters(in: .whitespacesAndNewlines))?.fragment)
        open("#" + fragment)
        try await waitFor("document.getElementById('recipe-data') !== null")
        let title = try await text("document.title")
        XCTAssertEqual(title, "Crêpes 🥞")
        let body = try await text("document.body.innerText")
        for expected in ["Serves 4", "Ingredients", "200 g flour", "Method", "Cook until golden — enjoy!", "Prep: 15 min", "Source"] {
            XCTAssertTrue(body.contains(expected), "Missing \(expected)")
        }
        let data = try await text("document.getElementById('recipe-data').textContent")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])
        let expected = HomeViewLink.jsonLD(for: try HomeViewLink.decode(String(fragment.dropFirst(2))))
        XCTAssertEqual(json as NSDictionary, expected as NSDictionary)
        let violations = try await text("JSON.stringify(window.cspViolations)")
        XCTAssertEqual(violations, "[]", "JSON-LD must remain valid under script-src 'self'")
        let lists = try await text("JSON.stringify([...document.querySelectorAll('ol')].map(list => list.children.length))")
        XCTAssertEqual(lists, "[2,1]")
        try await waitFor("window.atDOMContentLoaded !== undefined")
        let early = try await text("window.atDOMContentLoaded.data || ''")
        XCTAssertEqual(early, data)
        let parsing = try await webView.evaluateJavaScript("window.atDOMContentLoaded.parsing") as? Bool
        XCTAssertEqual(parsing, true)
        let earlyTitle = try await text("window.atDOMContentLoaded.title")
        XCTAssertEqual(earlyTitle, "Crêpes 🥞")
        let earlyImage = try await text("window.atDOMContentLoaded.image")
        XCTAssertEqual(earlyImage, "https://example.com/crepes.jpg")
        let referrer = try await text("window.atDOMContentLoaded.referrer || ''")
        // The fixture's remote image may fail before DOMContentLoaded; a dedicated
        // offline image test below verifies referrer policy without a network race.
        XCTAssertTrue(["", "no-referrer"].contains(referrer))
        let overflow = try await webView.evaluateJavaScript("document.documentElement.scrollWidth > innerWidth") as? Bool
        XCTAssertEqual(overflow, false)
    }

    func testSwiftDeflateRendersFlatStepsAndMatchesJSONLD() async throws {
        let recipe = Recipe(title: "日本語 & café", servings: 2,
                            ingredients: [Ingredient(name: "rice", quantity: 200, unit: "g")],
                            steps: [Step(text: "Rinse"), Step(text: "Cook")])
        let payload = HomeViewLink.payload(for: recipe)
        open("#r=" + (try HomeViewLink.encode(payload)))
        try await waitFor("document.getElementById('recipe-data') !== null")
        let data = try await text("document.getElementById('recipe-data').textContent")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any])
        let expected = HomeViewLink.jsonLD(for: payload)
        XCTAssertEqual(json as NSDictionary, expected as NSDictionary)
    }

    func testEmptyInvalidAndChangedHashesClearStaleRecipe() async throws {
        open()
        try await waitFor("document.body.innerText.includes('This page shows a recipe sent from the Mise app.')")
        let recipe = Recipe(title: "Toast", ingredients: [Ingredient(name: "bread", quantity: 1, unit: "slice")], steps: [Step(text: "Toast")])
        let encoded = try HomeViewLink.encode(HomeViewLink.payload(for: recipe))
        _ = try await webView.evaluateJavaScript("location.hash = 'r=\(encoded)'")
        try await waitFor("document.title === 'Toast'")
        _ = try await webView.evaluateJavaScript("location.hash = 'r=incomplete'")
        try await waitFor("document.body.innerText.includes('This link looks incomplete. Send it again from Mise.')")
        let cleared = try await webView.evaluateJavaScript("document.getElementById('recipe-data') === null && document.title === 'Recipe from Mise'") as? Bool
        XCTAssertEqual(cleared, true)
        _ = try await webView.evaluateJavaScript("location.hash = ''")
        try await waitFor("document.body.innerText.includes('Open a recipe in Mise and choose Show on HomeView.')")
    }

    func testUntrustedContentRendersAsTextAndUnsafeSourceIsOmitted() async throws {
        var payload = HomeViewLink.payload(for: Recipe(title: "<img src=x onerror=alert(1)>",
                            ingredients: [Ingredient(name: "<script>bad()</script>", quantity: 0, unit: "")],
                            steps: [Step(text: "</script><script>bad()</script>")]))
        payload.source = "javascript:alert(1)"
        payload.image = "file:///tmp/private.jpg"
        open("#r=" + (try HomeViewLink.encode(payload)))
        try await waitFor("document.getElementById('recipe-data') !== null")
        let title = try await text("document.querySelector('h1').textContent")
        XCTAssertEqual(title, payload.title)
        let safe = try await webView.evaluateJavaScript("document.querySelectorAll('img, a').length === 0 && document.querySelectorAll('script:not([src]):not([type=\"application/ld+json\"])').length === 0") as? Bool
        XCTAssertEqual(safe, true)
    }

    func testFailingImageRemovesFigure() async throws {
        var payload = HomeViewLink.payload(for: Recipe(title: "Broken photo", servings: 1,
            ingredients: [Ingredient(name: "bread", quantity: 1, unit: "slice")], steps: [Step(text: "Toast")]))
        // A real decode failure, completely offline; no synthetic error event.
        payload.image = "data:image/jpeg;base64,YmFkLWltYWdl"
        open("#r=" + (try HomeViewLink.encode(payload)))
        try await waitFor("document.getElementById('recipe-data') !== null && document.querySelector('figure') === null")
        let removed = try await webView.evaluateJavaScript("document.querySelector('img') === null") as? Bool
        XCTAssertEqual(removed, true)
        let json = try await text("document.getElementById('recipe-data').textContent")
        XCTAssertFalse(json.contains("data:image"))
    }

    func testEmbeddedJPEGAndUncompressedLinkRenderBeforeDOMContentLoaded() async throws {
        var payload = HomeViewLink.payload(for: Recipe(title: "Local photo", servings: 1,
            ingredients: [Ingredient(name: "bread", quantity: 1, unit: "slice")], steps: [Step(text: "Toast")]))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        let image = renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        payload.image = try XCTUnwrap(HomeViewThumbnail.dataURL(image))
        let json = try JSONEncoder().encode(payload)
        let encoded = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        open("#j=" + encoded)
        try await waitFor("window.atDOMContentLoaded !== undefined && document.querySelector('img')?.naturalWidth > 0")
        let referrer = try await text("window.atDOMContentLoaded.referrer")
        XCTAssertEqual(referrer, "no-referrer")
        let early = try await text("window.atDOMContentLoaded.data || ''")
        XCTAssertTrue(early.contains("Local photo"))
        let metadata = try await webView.evaluateJavaScript("JSON.parse(window.atDOMContentLoaded.data).image === undefined && window.atDOMContentLoaded.image === null") as? Bool
        XCTAssertEqual(metadata, true)
    }

    private final class Assets: NSObject, WKURLSchemeHandler {
        let root: URL
        let headers: [String: String]

        init(bundle: Bundle) throws {
            root = try XCTUnwrap(bundle.url(forResource: "homeview", withExtension: nil))
            let config = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("vercel.json"))) as? [String: Any]
            let rules = try XCTUnwrap(config?["headers"] as? [[String: Any]])
            let values = try XCTUnwrap(rules.first?["headers"] as? [[String: String]])
            headers = Dictionary(uniqueKeysWithValues: values.compactMap { value in
                guard let key = value["key"], let content = value["value"] else { return nil }
                return (key, content)
            })
        }

        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            do {
                let url = try XCTUnwrap(urlSchemeTask.request.url)
                let file = root.appendingPathComponent(url.lastPathComponent)
                var data = try Data(contentsOf: file)
                if file.lastPathComponent == "app.js" {
                    data.append(Data("\nwindow.recipeParsedWhileLoading = document.readyState === 'loading';".utf8))
                }
                var fields = headers
                fields["Content-Type"] = ["html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8"][file.pathExtension]
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields))
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } catch { urlSchemeTask.didFailWithError(error) }
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }
}
