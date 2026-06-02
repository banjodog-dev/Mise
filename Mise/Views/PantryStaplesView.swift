import SwiftUI

/// Sheet listing the most-used ingredients across the recipe library, so the
/// user knows what to keep stocked. Tapping a row adds the ingredient to the
/// grocery list as a manual entry.
struct PantryStaplesView: View {

    let recipes: [Recipe]

    @EnvironmentObject var groceryVM: GroceryViewModel
    @Environment(\.dismiss) private var dismiss

    /// Cap on how many ingredients to surface — beyond ~30 the tail is rarely
    /// "stuff to keep on hand" and becomes noise.
    private static let topN = 30

    /// An ingredient only counts as a staple once it shows up in this many
    /// recipes. With 1 it isn't shared at all, so it's not really a staple.
    private static let minRecipeCount = 2

    var body: some View {
        NavigationStack {
            Group {
                if rankedStaples.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .background(MiseTheme.background)
            .navigationTitle("Pantry Staples")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Ranking

    /// (display name, recipe count) for the top staples, sorted by count
    /// descending then name ascending.
    ///
    /// Ingredients are bucketed by their lowercased trimmed name so trivial
    /// casing differences ("Onion" vs "onion") collapse into one staple. Each
    /// bucket counts *distinct recipes* — listing salt twice in one recipe
    /// doesn't double-weight it. The most-common original casing wins as the
    /// display label.
    private var rankedStaples: [(name: String, count: Int)] {
        struct Bucket {
            var recipeIDs: Set<String> = []
            var displayCounts: [String: Int] = [:]
        }
        var buckets: [String: Bucket] = [:]
        for recipe in recipes {
            var seenInRecipe: Set<String> = []
            for ing in recipe.ingredients {
                let raw = ing.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                let key = raw.lowercased()
                guard seenInRecipe.insert(key).inserted else { continue }
                var bucket = buckets[key, default: Bucket()]
                bucket.recipeIDs.insert(recipe.id)
                bucket.displayCounts[raw, default: 0] += 1
                buckets[key] = bucket
            }
        }
        let ranked: [(name: String, count: Int)] = buckets.values
            .filter { $0.recipeIDs.count >= Self.minRecipeCount }
            .map { bucket in
                let display = bucket.displayCounts.max { $0.value < $1.value }?.key ?? ""
                return (name: display, count: bucket.recipeIDs.count)
            }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        return Array(ranked.prefix(Self.topN))
    }

    // MARK: - List

    private var list: some View {
        List {
            Section {
                ForEach(rankedStaples, id: \.name) { staple in
                    row(staple)
                        .listRowBackground(MiseTheme.background)
                }
            } header: {
                Text("Tap to add to your grocery list")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MiseTheme.textSecondary)
            } footer: {
                Text("Ingredients that appear across the most recipes in your library — handy for what to keep stocked.")
                    .font(.footnote)
                    .foregroundStyle(MiseTheme.textSecondary)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(MiseTheme.background)
    }

    private func row(_ staple: (name: String, count: Int)) -> some View {
        let onList = isOnGroceryList(staple.name)
        return Button {
            guard !onList else { return }
            Task { await groceryVM.add(staple.name) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: onList ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(onList ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.6))
                Text(staple.name)
                    .font(.body)
                    .foregroundStyle(onList ? MiseTheme.textSecondary : MiseTheme.textPrimary)
                Spacer()
                Text("\(staple.count) recipes")
                    .font(.footnote)
                    .foregroundStyle(MiseTheme.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(onList)
    }

    /// True when an unchecked grocery row with the same name already exists,
    /// so the row can render as "already added" instead of inviting a duplicate
    /// tap. Matches `GroceryViewModel.mergeTarget`'s case-insensitive rule.
    private func isOnGroceryList(_ name: String) -> Bool {
        let lower = name.lowercased()
        return groceryVM.items.contains { !$0.isChecked && $0.name.lowercased() == lower }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "basket")
                .font(.system(size: 48))
                .foregroundStyle(MiseTheme.textSecondary)
            Text("No staples yet")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Once a few of your recipes share ingredients, they'll show up here as suggested staples.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
