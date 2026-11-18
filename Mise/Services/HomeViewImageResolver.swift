import Foundation
import UIKit
import ImageIO

/// Resolve without cookies or a referrer, just like the shared Safari page.
/// Fetchers must support task cancellation, as URLSession does.
nonisolated struct HomeViewImageResolver: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    var thumbnailEndpoint = URL(string: "https://mise-vert.vercel.app/api/thumbnail")!
    var networkTimeout: TimeInterval = 4
    var fetch: Fetch = { try await session.data(for: $0) }

    /// A single budget covers stored URL validation, refresh and fresh URL validation.
    /// Local image work runs off the main actor, including after a network timeout.
    func resolve(storedURL: String?, sourceURL: String?,
                 localThumbnail: @escaping @Sendable () -> String? = { nil }) async -> String? {
        let image = await withTaskGroup(of: String?.self) { group in
            group.addTask { await remoteImage(storedURL: storedURL, sourceURL: sourceURL) }
            group.addTask {
                try? await Task.sleep(for: .seconds(networkTimeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard !Task.isCancelled else { return nil }
        if let image { return image }
        return await Task.detached(priority: .userInitiated) { localThumbnail() }.value
    }

    /// HTTP is never emitted into an HTTPS page; verify its upgraded URL instead.
    static func httpsURL(_ string: String?) -> URL? {
        guard let string, var parts = URLComponents(string: string),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    private func verified(_ string: String?) async -> String? {
        guard !Task.isCancelled, let url = Self.httpsURL(string) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = min(1.25, networkTimeout)
        guard let (_, response) = try? await fetch(request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.mimeType?.lowercased().hasPrefix("image/") == true,
              http.url?.scheme?.lowercased() == "https" else { return nil }
        return http.url?.absoluteString
    }

    private func remoteImage(storedURL: String?, sourceURL: String?) async -> String? {
        if let image = await verified(storedURL) { return image }
        guard !Task.isCancelled, let source = Self.httpsURL(sourceURL) else { return nil }
        var request = URLRequest(url: thumbnailEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = min(2, networkTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["url": source.absoluteString])
        guard let (data, response) = try? await fetch(request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let result = try? JSONDecoder().decode(ThumbnailResponse.self, from: data) else { return nil }
        return await verified(result.imageURL)
    }

    private struct ThumbnailResponse: Decodable { var imageURL: String }
}

nonisolated enum HomeViewThumbnail {
    static let maximumDataURLBytes = 24 * 1024

    static func make(localURL: URL?, remoteURL: URL?, cacheID: String, revision: String?) -> String? {
        // The image already displayed in Mise can survive even a purged asset file.
        for url in [localURL, remoteURL].compactMap({ $0 }) {
            if let image = RecipeImageCache.shared.image(cacheID: cacheID, url: url, revision: revision),
               let thumbnail = dataURL(image) { return thumbnail }
        }
        guard let localURL, localURL.isFileURL,
              let source = CGImageSourceCreateWithURL(localURL as CFURL, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 480
              ] as CFDictionary) else { return nil }
        return dataURL(UIImage(cgImage: bitmap))
    }

    static func dataURL(_ image: UIImage) -> String? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        // Lower quality first, then dimensions for unusually detailed photos.
        for edge in [480.0, 360, 240, 160, 80] {
            let scale = min(1, edge / max(image.size.width, image.size.height))
            let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.75, 0.55, 0.35, 0.2] {
                guard let data = resized.jpegData(compressionQuality: quality) else { continue }
                let value = "data:image/jpeg;base64," + data.base64EncodedString()
                if value.utf8.count <= maximumDataURLBytes { return value }
            }
        }
        return nil
    }
}
