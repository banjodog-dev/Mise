import SwiftUI
import UIKit
import ImageIO
import CryptoKit

// MARK: - Cached, downsampling recipe image
//
// AsyncImage decodes every photo at full resolution and discards it the moment
// a cell is recycled, so scrolling a library of large Instagram photos
// re-decodes full-size bitmaps on the main thread and drops frames. RecipeImage
// instead downsamples each photo to the size it is actually drawn at — via
// ImageIO's thumbnail path, so the full bitmap is never materialised — and keeps
// the result in a bounded in-memory cache for instant reuse on the next scroll.

/// In-memory store of decoded, downsampled images. Marked `nonisolated` (the
/// project defaults declarations to the main actor) and `@unchecked Sendable`
/// because NSCache is itself thread-safe and the only stored property is
/// immutable; NSCache also evicts on its own under memory pressure.
nonisolated final class RecipeImageCache: @unchecked Sendable {
    static let shared = RecipeImageCache()

    private let store = NSCache<NSString, UIImage>()

    private init() {
        store.countLimit = 240
        store.totalCostLimit = 96 * 1024 * 1024   // ~96 MB
    }

    func image(forKey key: String) -> UIImage? {
        store.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        store.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// Key combining the source and the pixel size it was decoded for, so a grid
    /// thumbnail and a full-width hero of the same photo don't collide.
    static func key(url: URL, pixelSize: CGFloat, revision: String? = nil) -> String {
        let sourceRevision: String
        if let revision {
            sourceRevision = revision
        } else if url.isFileURL,
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
            sourceRevision = "\(values.fileSize ?? -1)-\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        } else {
            sourceRevision = "remote"
        }
        return "\(url.absoluteString)|\(sourceRevision)|\(Int(pixelSize.rounded()))"
    }
}

// MARK: - Disk-backed thumbnail cache
//
// Survives app launches so cold-start library scrolls don't pay for re-decoding
// — or worse, re-downloading evicted CKAsset originals from CloudKit. Stores
// downsampled JPEGs in Library/Caches, keyed by a hash of the in-memory cache
// key (same URL + pixelSize), so the same recipe photo rendered at two sizes
// (grid thumb, hero) ends up as two distinct files instead of fighting over one.
//
// The cache is allowed to grow to ~150 MB; a simple LRU-by-mtime eviction trims
// it back down whenever a write would push it over. Reads bump mtime so
// recently-viewed photos survive eviction.
nonisolated final class RecipeImageDiskCache: @unchecked Sendable {
    static let shared = RecipeImageDiskCache()

    private let directory: URL
    private let maxBytes: Int64 = 150 * 1024 * 1024
    /// Serializes writes/evictions so a burst of inserts can't race the cleanup
    /// scan. Reads (which iOS file APIs already make thread-safe) bypass this.
    private let writeQueue = DispatchQueue(label: "RecipeImageDiskCache", qos: .utility)

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("RecipeThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func image(forKey key: String) -> UIImage? {
        let url = fileURL(forKey: key)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let image = UIImage(data: data) else { return nil }
        // Bump mtime so the LRU eviction below keeps recently-touched files.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return image
    }

    func insert(_ image: UIImage, forKey key: String) {
        writeQueue.async { [directory, maxBytes] in
            guard let data = image.jpegData(compressionQuality: 0.85) else { return }
            let url = directory.appendingPathComponent(Self.hash(key) + ".jpg")
            try? data.write(to: url, options: .atomic)
            Self.evictIfNeeded(in: directory, max: maxBytes)
        }
    }

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent(Self.hash(key) + ".jpg")
    }

    /// Walks the cache dir, sums sizes, and deletes oldest-mtime files until
    /// total is back under the cap. Runs on the write queue, never on main.
    private static func evictIfNeeded(in directory: URL, max: Int64) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let contents = try? fm.contentsOfDirectory(at: directory,
                                                         includingPropertiesForKeys: keys,
                                                         options: .skipsHiddenFiles) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in contents {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize,
                  let date = values.contentModificationDate else { continue }
            entries.append((url, Int64(size), date))
            total += Int64(size)
        }
        guard total > max else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > max else { return }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// Loads and downsamples images off the main thread, coalescing duplicate
/// in-flight requests so the same photo is never decoded twice at once.
actor RecipeImageLoader {
    nonisolated static let shared = RecipeImageLoader()

    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func load(url: URL, pixelSize: CGFloat, revision: String? = nil) async -> UIImage? {
        let key = RecipeImageCache.key(url: url, pixelSize: pixelSize, revision: revision)
        if let cached = RecipeImageCache.shared.image(forKey: key) {
            return cached
        }
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            // Disk → decoded source. Both legs return a ready-to-display
            // UIImage; we only need to warm the memory cache once at the end.
            let result = await Self.loadFromDiskOrSource(url: url, key: key, pixelSize: pixelSize)
            if let result {
                RecipeImageCache.shared.insert(result, forKey: key)
            }
            return result
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    /// Disk-cache hit returns immediately; otherwise decode the original and
    /// persist the downsampled JPEG so the next launch is fast.
    nonisolated private static func loadFromDiskOrSource(url: URL, key: String, pixelSize: CGFloat) async -> UIImage? {
        if let onDisk = RecipeImageDiskCache.shared.image(forKey: key) {
            return onDisk
        }
        guard let decoded = await decode(url: url, pixelSize: pixelSize) else { return nil }
        RecipeImageDiskCache.shared.insert(decoded, forKey: key)
        return decoded
    }

    /// Decodes `url` to a bitmap no larger than `pixelSize` on its long edge.
    /// `nonisolated` so the decode runs off both the main actor and this loader.
    nonisolated private static func decode(url: URL, pixelSize: CGFloat) async -> UIImage? {
        let source: CGImageSource?
        if url.isFileURL {
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else {
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= 25 * 1024 * 1024 else {
                return nil
            }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard let source else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Decode the bitmap now, on this background thread, so no main-thread
            // decode happens when the image is first drawn.
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelSize, 1),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// A recipe photo that downsamples to its display size and serves from cache on
/// every reappearance. Drop-in replacement for `AsyncImage` in cards and rows:
/// give it the frame and clip shape the `AsyncImage` had. Shows a surface-tinted
/// fork placeholder while loading, or permanently when there is no photo.
struct RecipeImage: View {
    let url: URL?
    /// A secondary URL (typically the recipe's remote `imageURL`) tried only if
    /// `url` fails to load. Covers the case where `url` is a local CKAsset path
    /// that iOS purged from Library/Caches between launches, so the photo still
    /// appears instead of collapsing to a placeholder.
    var fallbackURL: URL? = nil
    /// Changes whenever CloudKit returns a newer version of the recipe record,
    /// even though its stable local asset URL stays the same.
    var revision: String? = nil
    /// Long-edge size, in points, of the frame this renders into — the photo is
    /// decoded to roughly this size and no larger.
    let targetSize: CGFloat
    var iconSize: CGFloat = 20

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var retryGeneration = 0

    var body: some View {
        // The Color fixes the layout size to whatever frame the caller gives;
        // the photo sits in an overlay so its scaledToFill overflow is purely
        // visual (clipped away) and never grows the cell.
        MiseTheme.surface
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "fork.knife")
                        .font(.system(size: iconSize))
                        .foregroundStyle(MiseTheme.textSecondary.opacity(0.4))
                }
            }
            .clipped()
            .task(id: taskID) { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .recipeImagesShouldRetry)) { _ in
                retryGeneration &+= 1
            }
    }

    /// Restarts the loader whenever the photo (or the size it needs) changes —
    /// this is what refreshes the image when a lazy cell is recycled.
    private var taskID: String {
        guard let url else { return "" }
        let primary = RecipeImageCache.key(
            url: url,
            pixelSize: targetSize * displayScale,
            revision: revision
        )
        return "\(primary)|\(fallbackURL?.absoluteString ?? "")|retry:\(retryGeneration)"
    }

    private func load() async {
        guard let url else {
            image = nil
            return
        }
        let pixelSize = targetSize * displayScale
        let key = RecipeImageCache.key(url: url, pixelSize: pixelSize, revision: revision)
        // Synchronous cache hit — show it with no placeholder flash.
        if let cached = RecipeImageCache.shared.image(forKey: key) {
            image = cached
            return
        }
        // A different recipe just scrolled into this recycled cell.
        image = nil
        if let loaded = await RecipeImageLoader.shared.load(
            url: url,
            pixelSize: pixelSize,
            revision: revision
        ) {
            guard !Task.isCancelled else { return }
            image = loaded
            return
        }
        // Primary URL failed — most often a purged CKAsset path. Try the remote
        // fallback so the photo still appears until the next fetch re-copies it.
        guard !Task.isCancelled else { return }
        if let fallbackURL, fallbackURL != url {
            image = await RecipeImageLoader.shared.load(
                url: fallbackURL,
                pixelSize: pixelSize,
                revision: revision.map { "\($0)-fallback" }
            )
        }
    }
}
