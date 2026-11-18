import Foundation
import UIKit
import ImageIO

/// A value snapshot keeps file access, decoding and JPEG encoding off the main actor.
nonisolated enum HomeViewUploadImage {
    static let maximumBytes = 1_400_000
    static let maximumEdge = 1600
    typealias Fetch = HomeViewImageResolver.Fetch

    struct Source: Sendable {
        var localURL: URL?
        var remoteURL: URL?
        var cacheID: String
        var revision: String?
        var resolvedImage: String?
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    static func make(_ source: Source, fetch: @escaping Fetch = { try await session.data(for: $0) }) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            if let local = source.localURL, local.isFileURL,
               let image = CGImageSourceCreateWithURL(local as CFURL, nil), let data = jpeg(image) { return data }
            for url in [source.localURL, source.remoteURL].compactMap({ $0 }) {
                if let image = RecipeImageCache.shared.image(cacheID: source.cacheID, url: url, revision: source.revision),
                   let data = jpeg(image) { return data }
            }
            var urls = [source.remoteURL].compactMap { $0 }
            if let resolved = HomeViewImageResolver.httpsURL(source.resolvedImage), !urls.contains(resolved) { urls.append(resolved) }
            for url in urls where ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                var request = URLRequest(url: url)
                request.timeoutInterval = 5
                request.setValue("Mozilla/5.0 AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await fetch(request),
                      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      http.mimeType?.hasPrefix("image/") == true, data.count <= 20 * 1024 * 1024,
                      let image = CGImageSourceCreateWithData(data as CFData, nil), let encoded = jpeg(image) else { continue }
                return encoded
            }
            // The existing tiny fallback is still better than omitting an available photo.
            if let resolved = source.resolvedImage, resolved.hasPrefix("data:image/jpeg;base64,"),
               let data = Data(base64Encoded: String(resolved.dropFirst("data:image/jpeg;base64,".count))),
               let image = CGImageSourceCreateWithData(data as CFData, nil) { return jpeg(image) }
            return nil
        }.value
    }

    static func jpeg(_ source: CGImageSource) -> Data? {
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumEdge
        ] as CFDictionary) else { return nil }
        return jpeg(UIImage(cgImage: bitmap))
    }

    static func jpeg(_ image: UIImage) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        for edge in [CGFloat(maximumEdge), 1280, 1024, 800] {
            let scale = min(1, edge / max(pixels.width, pixels.height))
            let size = CGSize(width: max(1, floor(pixels.width * scale)), height: max(1, floor(pixels.height * scale)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.85, 0.75, 0.65, 0.5, 0.35, 0.2] {
                if let data = resized.jpegData(compressionQuality: quality), data.count <= maximumBytes { return data }
            }
        }
        return nil
    }
}
