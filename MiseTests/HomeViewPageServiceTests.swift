import XCTest
@testable import Mise

@MainActor
final class HomeViewPageServiceTests: XCTestCase {
    private let id = "abcdefghijklmn_-"
    private var short: URL { HomeViewLink.baseURL.appendingPathComponent("r/" + id) }

    private final class Stub {
        var requests: [URLRequest] = []
        var status = 201
        var data: Data
        var error: Error?
        var delay = false
        init(id: String, url: URL) {
            data = try! JSONEncoder().encode(["id": id, "url": url.absoluteString])
        }
        func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            if delay { try await Task.sleep(for: .milliseconds(30)) }
            if let error { throw error }
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func stub() -> Stub { Stub(id: id, url: short) }
    private func service(_ stub: Stub) -> HomeViewPageService {
        HomeViewPageService(fetch: { try await stub.fetch($0) })
    }

    func testInjectedURLSessionUsesMockProtocol() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HomeViewPageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = await HomeViewPageService(session: session).shortURL(for: Recipe.sample)
        XCTAssertEqual(try result.get(), short)
    }

    func testRequestEncodesExistingDeflatePayloadAndTimeout() async throws {
        let stub = stub()
        let recipe = Recipe.sample
        let result = await service(stub).shortURL(for: recipe, resolvedImage: "https://example.com/image.jpg")
        XCTAssertEqual(try result.get(), short)
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://mise-homeview.vercel.app/api/recipes")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.timeoutInterval, 6)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(Set(body.keys), ["r"])
        XCTAssertEqual(try HomeViewLink.decode(XCTUnwrap(body["r"])), HomeViewLink.payload(for: recipe, image: "https://example.com/image.jpg"))
    }

    func testCacheUsesPayloadContentIncludingResolvedImage() async throws {
        let stub = stub()
        let service = service(stub)
        var recipe = Recipe.sample
        _ = await service.shortURL(for: recipe)
        _ = await service.shortURL(for: recipe)
        XCTAssertEqual(stub.requests.count, 1)
        recipe.id = "different-local-id"
        recipe.lastOpened = Date()
        _ = await service.shortURL(for: recipe)
        XCTAssertEqual(stub.requests.count, 1)
        recipe.steps[0].text = "Changed method"
        _ = await service.shortURL(for: recipe)
        XCTAssertEqual(stub.requests.count, 2)
        _ = await service.shortURL(for: recipe, resolvedImage: "https://example.com/image.jpg")
        XCTAssertEqual(stub.requests.count, 3)
    }

    func testConcurrentPreparationCoalescesOneUpload() async throws {
        let stub = stub()
        stub.delay = true
        let service = service(stub)
        async let first = service.shortURL(for: Recipe.sample)
        async let second = service.shortURL(for: Recipe.sample)
        let results = await [first, second]
        XCTAssertEqual(try results.map { try $0.get() }, [short, short])
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testNetworkFailureAndTimeoutFallBackAndCanRetry() async throws {
        for error in [URLError(.notConnectedToInternet), URLError(.timedOut)] {
            let stub = stub()
            stub.error = error
            let service = service(stub)
            let result = await service.shortURL(for: Recipe.sample)
            XCTAssertEqual(result, HomeViewLink.url(for: Recipe.sample))
            XCTAssertNil(HomeViewPageService.activityURL(result))
            stub.error = nil
            let retry = await service.shortURL(for: Recipe.sample)
            XCTAssertEqual(try retry.get(), short)
            XCTAssertEqual(stub.requests.count, 2)
        }
    }

    func testBadStatusMalformedResponseAndUntrustedURLsFallBack() async {
        let stub = stub()
        stub.status = 503
        let badStatus = await service(stub).shortURL(for: Recipe.sample)
        XCTAssertEqual(badStatus, HomeViewLink.url(for: Recipe.sample))
        stub.status = 201
        for data in [Data("invalid".utf8),
                     try! JSONEncoder().encode(["id": id, "url": "https://evil.example/r/" + id]),
                     try! JSONEncoder().encode(["id": id, "url": short.absoluteString + "#r=too-long"]),
                     try! JSONEncoder().encode(["id": "invalid", "url": short.absoluteString])] {
            stub.data = data
            let result = await service(stub).shortURL(for: Recipe.sample)
            XCTAssertEqual(result, HomeViewLink.url(for: Recipe.sample))
        }
    }

    func testMissingContentAndOversizedRequestDoNotUpload() async {
        let stub = stub()
        let service = service(stub)
        var recipe = Recipe.sample
        recipe.steps = []
        let result = await service.shortURL(for: recipe)
        XCTAssertEqual(result, .failure(.missingContent))
        XCTAssertTrue(stub.requests.isEmpty)
        XCTAssertThrowsError(try HomeViewPageService.request(encoded: String(repeating: "x", count: 128 * 1024)))
    }

    func testActivityURLAcceptsOnlyPreparedServerPages() {
        XCTAssertEqual(HomeViewPageService.activityURL(.success(short)), short)
        XCTAssertNil(HomeViewPageService.activityURL(nil))
        XCTAssertNil(HomeViewPageService.activityURL(.failure(.tooLong)))
        for url in ["https://mise-homeview.vercel.app/#r=abc", "https://mise-homeview.vercel.app/#r=" + String(repeating: "a", count: 3000),
                    "http://mise-homeview.vercel.app/r/" + id, "https://evil.example/r/" + id,
                    short.absoluteString + "?x=1", short.absoluteString + "#fragment", short.absoluteString + "/extra",
                    "https://mise-homeview.vercel.app/r/invalid", "https://user@mise-homeview.vercel.app/r/" + id] {
            XCTAssertNil(HomeViewPageService.activityURL(.success(URL(string: url)!)), url)
        }
    }

    func testPreparationKeyRefreshesContentAndImagesWithoutLastOpenedChurn() {
        var recipe = Recipe.sample
        let original = HomeViewPreparation.Key(recipe)
        recipe.lastOpened = Date()
        XCTAssertEqual(HomeViewPreparation.Key(recipe), original)
        recipe.title = "New name"
        XCTAssertNotEqual(HomeViewPreparation.Key(recipe), original)
        recipe = Recipe.sample
        recipe.imageRevision = "new-image"
        XCTAssertNotEqual(HomeViewPreparation.Key(recipe), original)
    }

    func testPreparationNeverExposesPreviousRecipeResult() async {
        let preparation = HomeViewPreparation()
        var recipe = Recipe.sample
        recipe.steps = []
        await preparation.prepare(recipe)
        XCTAssertEqual(preparation.result(for: recipe), .failure(.missingContent))
        recipe.title = "Changed"
        XCTAssertNil(preparation.result(for: recipe))
    }
}

private final class HomeViewPageURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"abcdefghijklmn_-","url":"https://mise-homeview.vercel.app/r/abcdefghijklmn_-"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
