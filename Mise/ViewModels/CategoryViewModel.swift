import Foundation
import Combine

@MainActor
final class CategoryViewModel: ObservableObject {

    @Published var categories: [Category] = []
    @Published var isLoading = false
    @Published var error: String? = nil

    private let cloudKit: CloudKitService

    init(cloudKit: CloudKitService) {
        self.cloudKit = cloudKit
        self.categories = LocalCache.loadLastLibrarySnapshot().categories
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let libraryKey = cloudKit.activeLibraryKey
        LocalCache.prepareLibrary(libraryKey)
        let snapshot = LocalCache.loadLibrarySnapshot(for: libraryKey)
        categories = snapshot.categories

        // Seed defaults only after a successful library bootstrap. An offline
        // empty cache must not be mistaken for a genuinely empty server library.
        if categories.isEmpty, snapshot.changeToken != nil {
            do {
                for cat in Category.defaults {
                    let saved = try await cloudKit.save(cat)
                    categories.append(saved)
                }
                LocalCache.save(categories: categories, for: libraryKey)
            } catch {
                if categories.isEmpty { self.error = error.localizedDescription }
            }
        }
    }

    func save(_ category: Category) async {
        do {
            let saved = try await cloudKit.save(category)
            if let idx = categories.firstIndex(where: { $0.id == saved.id }) {
                categories[idx] = saved
            } else {
                categories.append(saved)
            }
            LocalCache.save(categories: categories, for: cloudKit.activeLibraryKey)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ category: Category) async {
        do {
            try await cloudKit.delete(category)
            categories.removeAll { $0.id == category.id }
            LocalCache.save(categories: categories, for: cloudKit.activeLibraryKey)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
