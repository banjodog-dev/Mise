import Foundation
import Combine

/// Drives the Instagram batch-import flow: parse the export, extract recipes
/// from captions (no scraping), review the results, and save the chosen ones.
@MainActor
final class BatchImportViewModel: ObservableObject {

    enum Phase: Equatable {
        case chooseFiles, chooseSource, running, review, committing, done
    }

    /// A selectable import source — a named collection, or all saved posts.
    struct Source: Identifiable {
        let id: String
        let label: String
        let posts: [SavedPost]
    }

    /// One post's outcome, shown in the review list.
    struct Item: Identifiable {
        let id: String          // the post URL
        let post: SavedPost
        var status: Status
        var recipe: Recipe?
        var include: Bool

        enum Status: Equatable {
            case imported
            case failed(String)
            case duplicate      // already in the library
        }
    }

    @Published var phase: Phase = .chooseFiles
    @Published private(set) var collections: [SavedCollection] = []
    @Published private(set) var allPosts: [SavedPost] = []
    @Published private(set) var items: [Item] = []
    @Published private(set) var processed = 0
    @Published private(set) var total = 0
    @Published private(set) var importedCount = 0
    @Published var error: String?

    private let importService = ImportService()
    private let maxConcurrent = 4

    // MARK: - File selection

    func loadFiles(_ urls: [URL]) {
        do {
            let result = try InstagramExport.parse(fileURLs: urls)
            collections = result.collections
            allPosts = result.allPosts
            phase = .chooseSource
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Each collection, plus "all saved posts" when a flat list is available.
    var sources: [Source] {
        var list = collections.map {
            Source(id: "c:\($0.name)", label: $0.name, posts: $0.posts)
        }
        if !allPosts.isEmpty {
            list.append(Source(id: "all", label: "All saved posts", posts: allPosts))
        }
        return list
    }

    // MARK: - Run the batch

    func runImport(source: Source, existing: Set<String>) async {
        var seen = Set<String>()
        let posts = source.posts.filter { seen.insert($0.url).inserted }
        items = []
        processed = 0
        total = posts.count
        phase = .running

        let service = importService
        let importOne: @Sendable (SavedPost) async -> Item = { post in
            if existing.contains(post.url) {
                return Item(id: post.url, post: post, status: .duplicate,
                            recipe: nil, include: false)
            }
            do {
                var recipe = try await service.extractRecipe(fromCaption: post.caption,
                                                             sourceURL: post.url)
                // Date the recipe by when it was saved on Instagram so the
                // library's Newest/Oldest sort reflects the original order.
                if let savedAt = post.savedAt {
                    recipe.createdAt = savedAt
                }
                return Item(id: post.url, post: post, status: .imported,
                            recipe: recipe, include: true)
            } catch {
                return Item(id: post.url, post: post,
                            status: .failed(error.localizedDescription),
                            recipe: nil, include: false)
            }
        }

        // Bounded concurrency: keep `maxConcurrent` extractions in flight,
        // refilling the group as each one finishes.
        var collected: [Item] = []
        await withTaskGroup(of: Item.self) { group in
            var iterator = posts.makeIterator()
            for _ in 0..<maxConcurrent {
                if let post = iterator.next() {
                    group.addTask { await importOne(post) }
                }
            }
            for await item in group {
                collected.append(item)
                processed += 1
                if let post = iterator.next() {
                    group.addTask { await importOne(post) }
                }
            }
        }

        // Results arrive out of order; restore the source's original order.
        let order = Dictionary(uniqueKeysWithValues:
            posts.enumerated().map { ($1.url, $0) })
        items = collected.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        phase = .review
    }

    // MARK: - Review

    var successCount: Int { items.filter { $0.status == .imported }.count }
    var skippedCount: Int { items.count - successCount }
    var selectedCount: Int { items.filter(\.include).count }

    func toggle(_ item: Item) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              items[idx].status == .imported else { return }
        items[idx].include.toggle()
    }

    // MARK: - Commit

    func commit(into libraryVM: RecipeLibraryViewModel) async {
        let toSave = items.filter(\.include).compactMap(\.recipe)
        total = toSave.count
        processed = 0
        phase = .committing
        for recipe in toSave {
            await libraryVM.save(recipe)
            processed += 1
        }
        importedCount = toSave.count
        phase = .done
    }
}
