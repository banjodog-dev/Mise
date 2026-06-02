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
        self.categories = LocalCache.loadCategories()
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            categories = try await cloudKit.fetchCategories()
            // Seed defaults if empty
            if categories.isEmpty {
                for cat in Category.defaults {
                    let saved = try await cloudKit.save(cat)
                    categories.append(saved)
                }
            }
            LocalCache.save(categories: categories)
        } catch {
            if categories.isEmpty {
                self.error = error.localizedDescription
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
            LocalCache.save(categories: categories)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ category: Category) async {
        do {
            try await cloudKit.delete(category)
            categories.removeAll { $0.id == category.id }
            LocalCache.save(categories: categories)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
