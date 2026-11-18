import XCTest
import UIKit
@testable import Mise

@MainActor
final class HomeViewImageResolverTests: XCTestCase {
    private let stored = "https://cdn.example/expired.jpg"
    private let fresh = "https://cdn.example/fresh.jpg"
    private let source = "https://example.com/recipe"
    private let endpoint = URL(string: "https://backend.example/api/thumbnail")!

    private actor Stub {
        struct Reply: Sendable {
            var status = 200
            var mime = "image/jpeg"
            var data = Data()
            var redirect: URL?
        }
        var requests: [URLRequest] = []
        let replies: [String: Reply]
        init(_ replies: [String: Reply]) { self.replies = replies }
        func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
            requests.append(request)
            let url = request.url!
            let reply = replies[url.absoluteString] ?? Reply(status: 404, mime: "text/html")
            return (reply.data, HTTPURLResponse(url: reply.redirect ?? url, statusCode: reply.status, httpVersion: nil,
                                               headerFields: ["Content-Type": reply.mime])!)
        }
    }

    private func resolver(_ stub: Stub) -> HomeViewImageResolver {
        HomeViewImageResolver(thumbnailEndpoint: endpoint, fetch: { try await stub.fetch($0) })
    }

    private func localImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 700), format: format).image { context in
            // Deterministic texture forces JPEG quality/size reduction.
            for x in stride(from: 0, to: 1000, by: 3) {
                for y in stride(from: 0, to: 700, by: 3) {
                    UIColor(red: CGFloat((x * 17 + y * 3) % 256) / 255,
                            green: CGFloat((x * 7 + y * 19) % 256) / 255,
                            blue: CGFloat((x * 31 + y * 11) % 256) / 255, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 3, height: 3))
                }
            }
        }
    }

    func testValidStoredImageWinsWithoutRefreshOrLocalWork() async {
        let stub = Stub([stored: .init()])
        let image = await resolver(stub).resolve(storedURL: stored, sourceURL: source) {
            XCTFail("Must not encode local image when stored image works")
            return nil
        }
        XCTAssertEqual(image, stored)
        let requests = await stub.requests
        XCTAssertEqual(requests.map(\.url?.absoluteString), [stored])
        XCTAssertEqual(requests.first?.httpMethod, "HEAD")
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Referer"))
    }

    func testExpiredStoredImageRefreshesAndVerifiesThumbnail() async throws {
        let data = try JSONEncoder().encode(["imageURL": fresh])
        let stub = Stub([endpoint.absoluteString: .init(mime: "application/json", data: data), fresh: .init()])
        let image = await resolver(stub).resolve(storedURL: stored, sourceURL: source)
        XCTAssertEqual(image, fresh)
        let requests = await stub.requests
        XCTAssertEqual(requests.map(\.url?.absoluteString), [stored, endpoint.absoluteString, fresh])
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "POST", "HEAD"])
        let body = try XCTUnwrap(requests[1].httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: body), ["url": source])
    }

    func testBothRemoteImagesFailUsesLocalJPEGWithinBudget() async throws {
        let data = try JSONEncoder().encode(["imageURL": fresh])
        let stub = Stub([endpoint.absoluteString: .init(mime: "application/json", data: data),
                         fresh: .init(mime: "text/html")])
        let local = localImage()
        let resolved = await resolver(stub).resolve(storedURL: stored, sourceURL: source) {
            HomeViewThumbnail.dataURL(local)
        }
        let image = try XCTUnwrap(resolved)
        XCTAssertTrue(image.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertLessThanOrEqual(image.utf8.count, 24 * 1024)
        let bytes = try XCTUnwrap(Data(base64Encoded: String(image.dropFirst("data:image/jpeg;base64,".count))))
        let decoded = try XCTUnwrap(UIImage(data: bytes))
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height), 480)
        let requests = await stub.requests
        XCTAssertEqual(requests.count, 3)
    }

    func testMissingImagesReturnNone() async {
        let stub = Stub([:])
        let image = await resolver(stub).resolve(storedURL: nil, sourceURL: nil)
        XCTAssertNil(image)
        let requests = await stub.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testHTTPUpgradedAndNeverUsedIfUpgradeFails() async {
        let stub = Stub(["https://cdn.example/photo.jpg": .init()])
        let image = await resolver(stub).resolve(storedURL: "http://cdn.example/photo.jpg", sourceURL: nil)
        XCTAssertEqual(image, "https://cdn.example/photo.jpg")
        let missing = await resolver(stub).resolve(storedURL: "http://cdn.example/missing.jpg", sourceURL: nil)
        XCTAssertNil(missing)
        let requests = await stub.requests
        XCTAssertTrue(requests.allSatisfy { $0.url?.scheme == "https" })
    }

    func testRedirectToHTTPAndNonImageAndServerErrorsRejected() async {
        for reply in [Stub.Reply(status: 403), .init(mime: "text/html"),
                      .init(redirect: URL(string: "http://cdn.example/photo.jpg"))] {
            let stub = Stub([stored: reply])
            let image = await resolver(stub).resolve(storedURL: stored, sourceURL: nil)
            XCTAssertNil(image)
        }
    }

    func testTimeoutCancelsNetworkingAndContinuesWithLocalImage() async throws {
        var resolver = HomeViewImageResolver(networkTimeout: 0.05, fetch: { _ in
            try await Task.sleep(for: .seconds(10))
            throw URLError(.timedOut)
        })
        resolver.thumbnailEndpoint = endpoint
        let started = Date()
        let image = await resolver.resolve(storedURL: stored, sourceURL: source) { "local-thumbnail" }
        XCTAssertEqual(image, "local-thumbnail")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testLocalFileAndDisplayedCacheBothProduceThumbnails() throws {
        let image = localImage()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let fromFile = try XCTUnwrap(HomeViewThumbnail.make(localURL: file, remoteURL: nil, cacheID: "file", revision: nil))
        XCTAssertLessThanOrEqual(fromFile.utf8.count, 24 * 1024)
        let cacheID = UUID().uuidString
        let key = RecipeImageCache.key(cacheID: cacheID, url: file, pixelSize: 1024)
        RecipeImageCache.shared.insert(image, forKey: key)
        RecipeImageCache.shared.remember(key: key, cacheID: cacheID, url: file, pixelSize: 1024, revision: "v1")
        try FileManager.default.removeItem(at: file)
        let fromCache = try XCTUnwrap(HomeViewThumbnail.make(localURL: file, remoteURL: nil, cacheID: cacheID, revision: "v1"))
        XCTAssertLessThanOrEqual(fromCache.utf8.count, 24 * 1024)
        XCTAssertNil(HomeViewThumbnail.make(localURL: file, remoteURL: nil, cacheID: cacheID, revision: "v2"))
    }

    func testUploadUsesDisplayedCacheBeforeDownload() async throws {
        let url = URL(string: stored)!
        let cacheID = UUID().uuidString
        let image = localImage()
        let key = RecipeImageCache.key(cacheID: cacheID, url: url, pixelSize: 1024)
        RecipeImageCache.shared.insert(image, forKey: key)
        RecipeImageCache.shared.remember(key: key, cacheID: cacheID, url: url, pixelSize: 1024, revision: "v1")
        let source = HomeViewUploadImage.Source(remoteURL: url, cacheID: cacheID, revision: "v1")
        let data = await HomeViewUploadImage.make(source) { _ in
            XCTFail("Displayed cache should avoid downloading the expired URL")
            throw URLError(.badServerResponse)
        }
        let decoded = try XCTUnwrap(UIImage(data: XCTUnwrap(data)))
        XCTAssertEqual(decoded.size.width, 1000)
        XCTAssertLessThanOrEqual(try XCTUnwrap(data).count, 1_400_000)
    }

    func testUploadDownloadsOffMainThreadAndMissingImageReturnsNone() async throws {
        let bytes = try XCTUnwrap(localImage().jpegData(compressionQuality: 1))
        let source = HomeViewUploadImage.Source(remoteURL: URL(string: stored), cacheID: UUID().uuidString)
        let data = await HomeViewUploadImage.make(source) { request in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
            return (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/jpeg"])!)
        }
        XCTAssertNotNil(data)
        let missing = await HomeViewUploadImage.make(source) { _ in throw URLError(.timedOut) }
        XCTAssertNil(missing)
    }

    func testUploadDownscalesPixelsAndReducesQualityForDetailedImage() async throws {
        // Deterministic RGB noise exceeds the upload budget at quality 0.85.
        let width = 1600, height = 1600
        var state: UInt64 = 42
        let pixels = Data((0..<(width * height * 4)).map { index -> UInt8 in
            if index % 4 == 3 { return 255 }
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return UInt8(truncatingIfNeeded: state)
        })
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let bitmap = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let image = UIImage(cgImage: bitmap, scale: 2, orientation: .up)
        XCTAssertGreaterThan(try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).count, HomeViewUploadImage.maximumBytes)
        let result = await Task.detached { HomeViewUploadImage.jpeg(image) }.value
        let data = try XCTUnwrap(result)
        XCTAssertLessThanOrEqual(data.count, HomeViewUploadImage.maximumBytes)
        let decoded = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(decoded.width, 1600)
        XCTAssertEqual(decoded.height, 1600)
    }
}
