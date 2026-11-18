import Foundation
import CryptoKit
import Combine
import SwiftUI

/// Publishes recipe pages. Only successful short URLs are cached; failures remain retryable.
@MainActor
final class HomeViewPageService {
    typealias Fetch = (URLRequest) async throws -> (Data, URLResponse)
    static let shared = HomeViewPageService()
    private let fetch: Fetch
    private let imageFetch: HomeViewUploadImage.Fetch?
    private var cache: [String: URL] = [:]
    private var pending: [String: Task<URL?, Never>] = [:]

    init(session: URLSession = .shared) {
        fetch = { try await session.data(for: $0) }
        imageFetch = nil
    }

    init(fetch: @escaping Fetch, imageFetch: HomeViewUploadImage.Fetch? = nil) {
        self.fetch = fetch
        self.imageFetch = imageFetch
    }

    static func cacheKey(encoded: String, recipe: Recipe) -> String {
        // v2 invalidates URLs saved before image uploads; image edits publish again.
        let parts = ["homeview-image-v2", encoded, recipe.imageRevision ?? "",
                     recipe.imageAssetURL?.absoluteString ?? "", recipe.imageURL ?? ""]
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func shortURL(for recipe: Recipe, resolvedImage: String? = nil) async -> Result<URL, HomeViewLinkError> {
        guard HomeViewLink.canShow(recipe) else { return .failure(.missingContent) }
        let fallback = HomeViewLink.url(for: recipe, resolvedImage: resolvedImage)
        // Keep the long-fragment fallback unchanged; give the server a remote source
        // when direct callers have not run the display-image resolver.
        guard let encoded = try? HomeViewLink.encode(HomeViewLink.payload(for: recipe, image: resolvedImage ?? recipe.imageURL)) else { return fallback }
        let key = Self.cacheKey(encoded: encoded, recipe: recipe)
        if let url = cache[key] { return .success(url) }
        if let task = pending[key] {
            return await task.value.map { .success($0) } ?? fallback
        }
        let fetch = self.fetch
        let imageFetch = self.imageFetch
        let source = HomeViewUploadImage.Source(localURL: recipe.imageAssetURL, remoteURL: recipe.imageURL.flatMap(URL.init(string:)),
                                               cacheID: recipe.id, revision: recipe.imageRevision, resolvedImage: resolvedImage)
        let task = Task<URL?, Never> {
            do {
                let image: Data?
                if let imageFetch { image = await HomeViewUploadImage.make(source, fetch: imageFetch) }
                else { image = await HomeViewUploadImage.make(source) }
                let request = try Self.request(encoded: encoded, image: image)
                let (data, response) = try await fetch(request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 201,
                      let reply = try? JSONDecoder().decode(Reply.self, from: data),
                      Self.validID(reply.id),
                      let url = URL(string: reply.url),
                      url.absoluteString == HomeViewLink.baseURL.absoluteString + "r/" + reply.id else { return nil }
                return url
            } catch { return nil }
        }
        pending[key] = task
        let url = await task.value
        pending[key] = nil
        if let url { cache[key] = url; return .success(url) }
        return fallback
    }

    static func request(encoded: String, image: Data? = nil) throws -> URLRequest {
        var request = URLRequest(url: HomeViewLink.baseURL.appendingPathComponent("api/recipes"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["r": encoded]
        if let image {
            guard image.count <= HomeViewUploadImage.maximumBytes else { throw HomeViewLinkError.tooLong }
            body["img"] = image.base64EncodedString()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpBody = try encoder.encode(body)
        guard encoded.utf8.count <= 128 * 1024, (request.httpBody?.count ?? 0) <= 2_300_000 else { throw HomeViewLinkError.tooLong }
        return request
    }

    /// Handoff is advertised only for a prepared server page, never a fragment fallback.
    static func activityURL(_ result: Result<URL, HomeViewLinkError>?) -> URL? {
        guard case .success(let url) = result,
              url.scheme == "https", url.host == HomeViewLink.baseURL.host,
              url.port == nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              url.path.hasPrefix("/r/"), validID(String(url.path.dropFirst(3))) else { return nil }
        return url
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 16 && value.range(of: "^[A-Za-z0-9_-]{16}$", options: .regularExpression) != nil
    }
    private struct Reply: Decodable { let id: String; let url: String }
}

/// The detail and sheet share preparation so all actions and Handoff use the same page.
@MainActor
final class HomeViewPreparation: ObservableObject {
    struct Key: Equatable {
        let payload: HomeViewPayload
        let recipeID: String
        let imageURL: String?
        let assetURL: URL?
        let revision: String?
        init(_ recipe: Recipe) {
            payload = HomeViewLink.payload(for: recipe)
            recipeID = recipe.id
            imageURL = recipe.imageURL
            assetURL = recipe.imageAssetURL
            revision = recipe.imageRevision
        }
    }

    @Published private(set) var link: Result<URL, HomeViewLinkError>?
    private var key: Key?

    func result(for recipe: Recipe) -> Result<URL, HomeViewLinkError>? {
        key == Key(recipe) ? link : nil
    }

    func prepare(_ recipe: Recipe) async {
        let currentKey = Key(recipe)
        key = currentKey
        link = nil
        guard HomeViewLink.canShow(recipe) else { link = .failure(.missingContent); return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        let localURL = recipe.imageAssetURL
        let remoteURL = recipe.imageURL.flatMap(URL.init(string:))
        let cacheID = recipe.id
        let revision = recipe.imageRevision
        let resolver = HomeViewImageResolver(thumbnailEndpoint: URL(string: "\(ImportService.baseURL)/api/thumbnail")!)
        let image = await resolver.resolve(storedURL: recipe.imageURL, sourceURL: recipe.sourceURL) {
            HomeViewThumbnail.make(localURL: localURL, remoteURL: remoteURL, cacheID: cacheID, revision: revision)
        }
        guard !Task.isCancelled else { return }
        let result = await HomeViewLink.shortURL(for: recipe, resolvedImage: image)
        guard !Task.isCancelled, key == currentKey else { return }
        link = result
    }
}

extension View {
    func homeViewActivity(recipe: Recipe, link: Result<URL, HomeViewLinkError>?, isActive: Bool) -> some View {
        let url = HomeViewPageService.activityURL(link)
        return userActivity(NSUserActivityTypeBrowsingWeb, isActive: isActive && HomeViewLink.canShow(recipe) && url != nil) { activity in
            activity.title = recipe.title
            activity.webpageURL = url
            activity.isEligibleForHandoff = true
            activity.becomeCurrent()
        }
    }
}
