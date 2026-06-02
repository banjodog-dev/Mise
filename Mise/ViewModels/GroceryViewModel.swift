import Foundation
import Combine

@MainActor
final class GroceryViewModel: ObservableObject {

    @Published var items: [GroceryItem] = []
    @Published var isLoading = false
    @Published var error: String?
    /// True while the AI categoriser is sorting one or more items into aisles.
    @Published private(set) var isCategorizing = false

    private let cloudKit: CloudKitService
    private let groceryService = GroceryService()

    // Count of mutations whose CloudKit writes are still in flight. While this
    // is non-zero, `load()` skips overwriting `items` — otherwise a reload
    // triggered mid-write (e.g. opening the Grocery tab right after adding a
    // recipe's ingredients) would clobber the optimistic local state with
    // stale server data.
    private var pendingWrites = 0
    private var categorizeCount = 0

    init(cloudKit: CloudKitService) {
        self.cloudKit = cloudKit
        // Hydrate from the on-disk cache so the list renders before — and at all
        // when offline — the CloudKit fetch completes.
        self.items = LocalCache.loadGroceries()
    }

    /// Items grouped by supermarket section, sections in canonical order,
    /// unchecked items before checked within each section.
    var sections: [(section: GrocerySection, items: [GroceryItem])] {
        var bySection: [GrocerySection: [GroceryItem]] = [:]
        for item in items { bySection[item.section, default: []].append(item) }
        return GrocerySection.allCases.compactMap { section -> (GrocerySection, [GroceryItem])? in
            guard let group = bySection[section], !group.isEmpty else { return nil }
            let sorted = group.sorted { a, b in
                if a.isChecked != b.isChecked { return !a.isChecked }
                return a.createdAt < b.createdAt
            }
            return (section, sorted)
        }
    }

    var checkedCount: Int { items.lazy.filter(\.isChecked).count }

    // MARK: - Load

    func load() async {
        // Don't fetch over the top of an in-flight add/delete — its server
        // write hasn't landed yet, so a fetch would return stale data.
        guard pendingWrites == 0 else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await cloudKit.fetchGroceryItems()
            guard pendingWrites == 0 else { return }
            items = fetched
            LocalCache.save(groceries: items)
        } catch {
            // Keep cached data; only surface the error if there's nothing.
            if items.isEmpty { self.error = error.localizedDescription }
        }
    }

    // MARK: - Mutations

    func add(_ rawName: String) async {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // A bare typed item carries no quantity, so an existing unchecked item
        // of the same name is a true duplicate — skip rather than add a second.
        guard mergeTarget(name: name, unit: nil) == nil else { return }
        let item = GroceryItem(name: name)
        items.append(item)
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do { try await cloudKit.saveGroceryItem(item) }
        catch { self.error = error.localizedDescription }
        await categorize([item])
    }

    /// Adds a recipe's ingredients to the list in one batch, merging each into
    /// an existing unchecked row of the same name and unit when one exists
    /// (e.g. two recipes' onions become a single "onion (5)" row).
    func addFromRecipe(_ ingredients: [Ingredient]) async {
        var affectedIDs: Set<String> = []
        var newIDs: Set<String> = []
        for ing in ingredients {
            let name = ing.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let quantity = ing.quantity > 0 ? ing.quantity : nil
            let trimmedUnit = ing.unit.trimmingCharacters(in: .whitespacesAndNewlines)
            let unit = trimmedUnit.isEmpty ? nil : trimmedUnit

            if let idx = mergeTarget(name: name, unit: unit) {
                if let quantity {
                    items[idx].quantity = (items[idx].quantity ?? 0) + quantity
                }
                affectedIDs.insert(items[idx].id)
            } else {
                let item = GroceryItem(name: name, quantity: quantity, unit: unit)
                items.append(item)
                affectedIDs.insert(item.id)
                newIDs.insert(item.id)
            }
        }
        guard !affectedIDs.isEmpty else { return }
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        for item in items where affectedIDs.contains(item.id) {
            do { try await cloudKit.saveGroceryItem(item) }
            catch { self.error = error.localizedDescription }
        }
        await categorize(items.filter { newIDs.contains($0.id) })
    }

    /// Index of an existing unchecked item that an incoming item should merge
    /// into — same name and unit, case-insensitively. Checked items are left
    /// alone (already bought). Returns nil when there's no match.
    private func mergeTarget(name: String, unit: String?) -> Int? {
        let targetName = name.lowercased()
        let targetUnit = (unit ?? "").lowercased()
        return items.firstIndex { existing in
            !existing.isChecked
            && existing.name.lowercased() == targetName
            && (existing.unit ?? "").lowercased() == targetUnit
        }
    }

    func toggleChecked(_ item: GroceryItem) async {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isChecked.toggle()
        let updated = items[idx]
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do { try await cloudKit.saveGroceryItem(updated) }
        catch { self.error = error.localizedDescription }
    }

    func delete(_ item: GroceryItem) async {
        items.removeAll { $0.id == item.id }
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do { try await cloudKit.deleteGroceryItem(item) }
        catch { self.error = error.localizedDescription }
    }

    func clearChecked() async {
        let checked = items.filter(\.isChecked)
        guard !checked.isEmpty else { return }
        items.removeAll(where: \.isChecked)
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        for item in checked {
            do { try await cloudKit.deleteGroceryItem(item) }
            catch { self.error = error.localizedDescription }
        }
    }

    func clearAll() async {
        let all = items
        guard !all.isEmpty else { return }
        items.removeAll()
        LocalCache.save(groceries: items)

        pendingWrites += 1
        defer { pendingWrites -= 1 }
        for item in all {
            do { try await cloudKit.deleteGroceryItem(item) }
            catch { self.error = error.localizedDescription }
        }
    }

    /// Re-runs AI categorisation on items still in "Other" — handy for items
    /// added while offline.
    func sortUncategorized() async {
        await categorize(items.filter { $0.section == .other })
    }

    // MARK: - Sharing

    /// A plain-text rendering of the list for the share sheet.
    var shareText: String {
        var lines = ["Grocery list"]
        for group in sections {
            lines.append("")
            lines.append(group.section.rawValue)
            for item in group.items {
                lines.append("\(item.isChecked ? "☑" : "☐") \(item.displayText)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Categorisation

    /// Sends names to the backend categoriser and applies the returned sections.
    /// Items left uncategorised (offline, or no match) stay in "Other".
    private func categorize(_ toCategorize: [GroceryItem]) async {
        guard !toCategorize.isEmpty else { return }
        pendingWrites += 1
        categorizeCount += 1
        isCategorizing = true
        defer {
            pendingWrites -= 1
            categorizeCount -= 1
            isCategorizing = categorizeCount > 0
        }

        guard let map = try? await groceryService.categorize(toCategorize.map(\.name)),
              !map.isEmpty else { return }

        var changed: [GroceryItem] = []
        for target in toCategorize {
            guard let section = map[target.name.lowercased()],
                  let idx = items.firstIndex(where: { $0.id == target.id }),
                  items[idx].section != section else { continue }
            items[idx].section = section
            changed.append(items[idx])
        }
        guard !changed.isEmpty else { return }
        LocalCache.save(groceries: items)
        for item in changed {
            try? await cloudKit.saveGroceryItem(item)
        }
    }
}
