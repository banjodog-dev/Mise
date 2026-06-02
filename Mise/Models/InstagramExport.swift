import Foundation

/// One saved Instagram post parsed from a "Download Your Information" export.
struct SavedPost: Identifiable, Hashable {
    var id: String { url }
    let url: String
    let caption: String
    /// When the post was saved on Instagram, from the export's per-entry
    /// timestamp. Nil if the file didn't carry one.
    let savedAt: Date?

    /// The reel/post shortcode — the last path component of the URL — used as a
    /// human-readable label when there's no recipe title to show.
    var shortcode: String {
        URL(string: url)?.pathComponents.last(where: { !$0.isEmpty && $0 != "/" }) ?? url
    }
}

/// A named collection (folder) of saved posts from the export.
struct SavedCollection: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let posts: [SavedPost]
}

/// Parses Instagram's `saved_posts.json` / `saved_collections.json` export
/// files. The export uses an irregular `label_values` array (entries are a mix
/// of label/value pairs and nested `dict`s), so it is walked with
/// JSONSerialization rather than Codable.
enum InstagramExport {

    struct ParseResult {
        var allPosts: [SavedPost] = []
        var collections: [SavedCollection] = []
    }

    enum ParseError: LocalizedError {
        case unreadable
        case noSavedData

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "Couldn't read those files. Pick saved_posts.json and/or saved_collections.json from your Instagram export."
            case .noSavedData:
                return "No saved posts were found in those files."
            }
        }
    }

    /// Parses one or more export files. Each file is identified by its content:
    /// the posts file is a flat array of posts; the collections file is an
    /// array of named folders.
    static func parse(fileURLs: [URL]) throws -> ParseResult {
        var result = ParseResult()
        var readAny = false

        for url in fileURLs {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data),
                  let array = json as? [[String: Any]] else {
                continue
            }
            readAny = true

            if let collections = parseCollections(array), !collections.isEmpty {
                result.collections = collections
            } else {
                let posts = parseFlatPosts(array)
                if !posts.isEmpty { result.allPosts = posts }
            }
        }

        guard readAny else { throw ParseError.unreadable }
        guard !result.allPosts.isEmpty || !result.collections.isEmpty else {
            throw ParseError.noSavedData
        }

        // If only the collections file was supplied, synthesise the flat list
        // from every collection so "all saved posts" is still offered.
        if result.allPosts.isEmpty {
            var seen = Set<String>()
            result.allPosts = result.collections
                .flatMap(\.posts)
                .filter { seen.insert($0.url).inserted }
        }

        // The flat saved_posts list carries a save date for every post;
        // collection entries may not. Backfill collection posts by URL so a
        // recipe imported from a folder still gets its save date.
        var savedAtByURL: [String: Date] = [:]
        for post in result.allPosts + result.collections.flatMap(\.posts) {
            if let savedAt = post.savedAt { savedAtByURL[post.url] = savedAt }
        }
        func backfilled(_ post: SavedPost) -> SavedPost {
            guard post.savedAt == nil, let savedAt = savedAtByURL[post.url] else { return post }
            return SavedPost(url: post.url, caption: post.caption, savedAt: savedAt)
        }
        result.allPosts = result.allPosts.map(backfilled)
        result.collections = result.collections.map {
            SavedCollection(name: $0.name, posts: $0.posts.map(backfilled))
        }
        return result
    }

    // MARK: - saved_posts.json (flat array)

    private static func parseFlatPosts(_ array: [[String: Any]]) -> [SavedPost] {
        array.compactMap {
            post(fromLabelValues: $0["label_values"], savedAt: date(from: $0["timestamp"]))
        }
    }

    /// A post is a `label_values` array carrying "URL" and "Caption" entries.
    private static func post(fromLabelValues raw: Any?, savedAt: Date?) -> SavedPost? {
        guard let labelValues = raw as? [[String: Any]] else { return nil }
        var url: String?
        var caption = ""
        for entry in labelValues {
            guard let label = entry["label"] as? String,
                  let value = entry["value"] as? String else { continue }
            if label == "URL" { url = value }
            else if label == "Caption" { caption = value }
        }
        guard let url, !url.isEmpty else { return nil }
        return SavedPost(url: url, caption: caption, savedAt: savedAt)
    }

    /// Instagram exports timestamps as Unix epoch seconds.
    private static func date(from raw: Any?) -> Date? {
        guard let seconds = (raw as? NSNumber)?.doubleValue, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    // MARK: - saved_collections.json (array of folders)

    /// Returns the collections, or nil if `array` isn't the collections file
    /// (i.e. its entries don't carry a "Name" label).
    private static func parseCollections(_ array: [[String: Any]]) -> [SavedCollection]? {
        var collections: [SavedCollection] = []
        for entry in array {
            guard let labelValues = entry["label_values"] as? [[String: Any]] else { return nil }
            var name: String?
            var posts: [SavedPost] = []
            for lv in labelValues {
                if (lv["label"] as? String) == "Name", let value = lv["value"] as? String {
                    name = value
                }
                // The folder's posts sit in the lone `dict` entry: an array of
                // wrappers, each holding the post's own `dict` of label/values.
                if let nested = lv["dict"] as? [[String: Any]] {
                    posts = nested.compactMap {
                        post(fromLabelValues: $0["dict"], savedAt: date(from: $0["timestamp"]))
                    }
                }
            }
            guard let name else { return nil }
            collections.append(SavedCollection(name: name, posts: posts))
        }
        return collections
    }
}
