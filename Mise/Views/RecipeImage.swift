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
/// because NSCache is thread-safe and the lookup map is protected by a lock.
/// NSCache also evicts on its own under memory pressure.
nonisolated final class RecipeImageCache: @unchecked Sendable {
    static let shared = RecipeImageCache()

    private let store = NSCache<NSString, UIImage>()
    private let lookupLock = NSLock()
    private var latestKey: [String: String] = [:]

    // Purely in-memory identity: never inspect the source file on the UI thread.
    private static func lookupID(cacheID: String, url: URL, pixelSize: CGFloat, revision: String?) -> String {
        "\(cacheID)|\(url.absoluteString)|\(bucket(pixelSize))|\(revision ?? "")"
    }

    func image(cacheID: String, url: URL, pixelSize: CGFloat, revision: String?) -> UIImage? {
        let id = Self.lookupID(cacheID: cacheID, url: url, pixelSize: pixelSize, revision: revision)
        lookupLock.lock()
        let key = latestKey[id]
        lookupLock.unlock()
        return key.flatMap { image(forKey: $0) }
    }

    /// Reuse any displayed size when exporting a small HomeView thumbnail.
    func image(cacheID: String, url: URL, revision: String?) -> UIImage? {
        let prefix = "\(cacheID)|\(url.absoluteString)|"
        let suffix = "|\(revision ?? "")"
        lookupLock.lock()
        let keys = latestKey.filter { $0.key.hasPrefix(prefix) && $0.key.hasSuffix(suffix) }.map(\.value)
        lookupLock.unlock()
        return keys.lazy.compactMap { self.image(forKey: $0) }.first
    }

    func remember(key: String, cacheID: String, url: URL, pixelSize: CGFloat, revision: String?) {
        let id = Self.lookupID(cacheID: cacheID, url: url, pixelSize: pixelSize, revision: revision)
        lookupLock.lock()
        latestKey[id] = key
        lookupLock.unlock()
    }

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
    static func bucket(_ pixels: CGFloat) -> Int {
        Int(ceil(max(pixels, 1) / 64)) * 64
    }

    // Called only from detached loader work, never SwiftUI body/task identity.
    static func key(cacheID: String, url: URL, pixelSize: CGFloat) -> String {
        let fingerprint: String
        if url.isFileURL {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            fingerprint = (try? String(contentsOf: url.appendingPathExtension("revision"), encoding: .utf8))
                ?? "\(url.lastPathComponent)|\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        } else {
            fingerprint = url.absoluteString
        }
        return "v3|\(cacheID)|\(fingerprint)|\(bucket(pixelSize))"
    }

}

// MARK: - Disk-backed thumbnail cache
//
// Survives app launches so cold-start library scrolls don't pay for re-decoding
// — or worse, re-downloading evicted CKAsset originals from CloudKit. Stores
// downsampled JPEGs in Library/Caches, keyed by a hash of the in-memory cache
// key (stable recipe + image fingerprint + pixel bucket), so the same recipe photo rendered at two sizes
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
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        // Bump mtime so the LRU eviction below keeps recently-touched files.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return UIImage(cgImage: bitmap)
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

    private var active = 0
    private var visibleWaiters: [CheckedContinuation<Void, Never>] = []
    private var prefetchWaiters: [(String, CheckedContinuation<Void, Never>)] = []

    private func acquire(key: String, prefetch: Bool) async {
        if active < 4 { active += 1; return }
        await withCheckedContinuation { continuation in
            if prefetch { prefetchWaiters.append((key, continuation)) }
            else { visibleWaiters.append(continuation) }
        }
    }

    private func release() {
        if !visibleWaiters.isEmpty { visibleWaiters.removeFirst().resume() }
        else if !prefetchWaiters.isEmpty { prefetchWaiters.removeFirst().1.resume() }
        else { active -= 1 }
    }

    nonisolated func prefetch(cacheID: String, url: URL?, fallbackURL: URL? = nil, pixelSize: CGFloat) {
        guard let url = url ?? fallbackURL else { return }
        Task(priority: .utility) {
            if await self.load(cacheID: cacheID, url: url, pixelSize: pixelSize, prefetch: true) == nil,
               let fallbackURL, fallbackURL != url {
                _ = await self.load(cacheID: cacheID, url: fallbackURL, pixelSize: pixelSize, prefetch: true)
            }
        }
    }

    func load(cacheID: String, url: URL, pixelSize: CGFloat, revision: String? = nil, prefetch: Bool = false) async -> UIImage? {
        let started = Date()
        let key = await Task.detached(priority: prefetch ? .utility : .userInitiated) {
            RecipeImageCache.key(cacheID: cacheID, url: url, pixelSize: pixelSize)
        }.value
        RecipeImageCache.shared.remember(key: key, cacheID: cacheID, url: url, pixelSize: pixelSize, revision: revision)
        if let cached = RecipeImageCache.shared.image(forKey: key) {
            Self.timing(started, source: "memory")
            return cached
        }
        if let existing = inFlight[key] {
            if !prefetch, let index = prefetchWaiters.firstIndex(where: { $0.0 == key }) {
                visibleWaiters.append(prefetchWaiters.remove(at: index).1)
            }
            return await existing.value
        }
        let task = Task { () -> UIImage? in
            await self.acquire(key: key, prefetch: prefetch)
            defer { self.release() }
            return await Task.detached(priority: prefetch ? .utility : .userInitiated) {
                if let cached = RecipeImageCache.shared.image(forKey: key) {
                    Self.timing(started, source: "memory")
                    return cached
                }
                if let disk = RecipeImageDiskCache.shared.image(forKey: key) {
                    RecipeImageCache.shared.insert(disk, forKey: key)
                    Self.timing(started, source: "disk")
                    return disk
                }
                let result = await Self.decode(url: url, pixelSize: CGFloat(RecipeImageCache.bucket(pixelSize)))
                if let result {
                    RecipeImageCache.shared.insert(result, forKey: key)
                    RecipeImageDiskCache.shared.insert(result, forKey: key)
                }
                Self.timing(started, source: url.isFileURL ? "decode-file" : "remote")
                return result
            }.value
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    nonisolated private static func timing(_ started: Date, source: String) {
        ImageDiagnostics.log("Image request source=\(source) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
    }

    /// Decodes `url` to a bitmap no larger than `pixelSize` on its long edge.
    /// `nonisolated` so the decode runs off both the main actor and this loader.
    nonisolated private static func decode(url: URL, pixelSize: CGFloat) async -> UIImage? {
        let source: CGImageSource?
        if url.isFileURL {
            if !FileManager.default.fileExists(atPath: url.path) {
                ImageDiagnostics.log("Local source missing")
                return nil
            }
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else {
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.cachePolicy = .returnCacheDataElseLoad
            let data: Data
            do {
                let (bytes, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    ImageDiagnostics.log("Remote response is not HTTP")
                    return nil
                }
                guard (200..<300).contains(http.statusCode), bytes.count <= 25 * 1024 * 1024 else {
                    ImageDiagnostics.log("Remote rejected HTTP=\(http.statusCode) bytes=\(bytes.count)")
                    return nil
                }
                data = bytes
            } catch {
                ImageDiagnostics.log("Remote failed: \(error.localizedDescription)")
                return nil
            }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard let source else {
            ImageDiagnostics.log("ImageIO could not open source")
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Decode the bitmap now, on this background thread, so no main-thread
            // decode happens when the image is first drawn.
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelSize, 1),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            ImageDiagnostics.log("ImageIO thumbnail decode failed")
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
    let cacheID: String
    let url: URL?
    /// A secondary URL (typically the recipe's remote `imageURL`) tried only if
    /// `url` fails to load. Covers the case where `url` is a local CKAsset path
    /// that iOS purged from Library/Caches between launches, so the photo still
    /// appears instead of collapsing to a placeholder.
    var fallbackURL: URL? = nil
    /// Image-content version, independent of other recipe fields.
    var revision: String? = nil
    /// Long-edge size, in points, of the frame this renders into — the photo is
    /// decoded to roughly this size and no larger.
    let targetSize: CGFloat
    var iconSize: CGFloat = 20

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var displayedCacheID: String?
    @State private var retryGeneration = 0

    var body: some View {
        // The Color fixes the layout size to whatever frame the caller gives;
        // the photo sits in an overlay so its scaledToFill overflow is purely
        // visual (clipped away) and never grows the cell.
        MiseTheme.surface
            .overlay {
                if let visibleImage = cachedImage ?? (displayedCacheID == cacheID ? image : nil) {
                    Image(uiImage: visibleImage)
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
                if image == nil { retryGeneration &+= 1 }
            }
    }

    /// Restarts the loader whenever the photo (or the size it needs) changes —
    /// this is what refreshes the image when a lazy cell is recycled.
    private var taskID: String {
        "\(cacheID)|\(url?.absoluteString ?? "")|\(fallbackURL?.absoluteString ?? "")|\(revision ?? "")|\(RecipeImageCache.bucket(targetSize * displayScale))|\(retryGeneration)"
    }

    /// Also used while rendering, so a newly created/recycled cell can show a
    /// memory hit before its task starts. Revision keeps edited photos separate.
    private var cachedImage: UIImage? {
        let pixels = targetSize * displayScale
        for source in [url, fallbackURL].compactMap({ $0 }) {
            if let cached = RecipeImageCache.shared.image(cacheID: cacheID, url: source,
                                                         pixelSize: pixels, revision: revision) {
                return cached
            }
        }
        return nil
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        if let cached = cachedImage {
            image = cached
            displayedCacheID = cacheID
            return
        }
        if displayedCacheID != cacheID {
            image = nil
            displayedCacheID = cacheID
        }
        guard let url = url ?? fallbackURL else { image = nil; return }
        let pixels = targetSize * displayScale
        if let loaded = await RecipeImageLoader.shared.load(cacheID: cacheID, url: url, pixelSize: pixels, revision: revision) {
            guard !Task.isCancelled else { return }
            image = loaded
        } else if let fallbackURL, fallbackURL != url, !Task.isCancelled {
            let loaded = await RecipeImageLoader.shared.load(cacheID: cacheID, url: fallbackURL, pixelSize: pixels, revision: revision)
            guard !Task.isCancelled else { return }
            if let loaded { image = loaded }
        }
    }
}
