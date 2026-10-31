import SwiftUI

struct MealPlanView: View {

    @EnvironmentObject var mealPlanVM: MealPlanViewModel
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var groceryVM: GroceryViewModel

    @State private var weekStart: Date = MealPlanView.mondayOfWeek(containing: .now)
    @State private var addingFor: DaySelection?
    @State private var showGroceryConfirm = false
    @State private var addedToGroceries = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        weekStrip(proxy: proxy)
                        ForEach(weekDays, id: \.self) { day in
                            dayCard(day)
                                .id(day)
                        }
                        if !weekRecipes.isEmpty {
                            generateGroceryButton
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 40)
                }
                .background(MiseTheme.background)
                .safeAreaBar(edge: .top) { customHeader }
            }
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .miseAdaptiveToolbar()
            .miseToolbar {
                ToolbarItemGroup(placement: .topBarTrailing) { headerButtons }
            }
            .navigationDestination(for: Recipe.self) { RecipeDetailView(recipe: $0) }
            .miseStyle()
            .task { await mealPlanVM.load() }
            .sheet(item: $addingFor) { selection in
                RecipePickerSheet(recipes: sortedRecipes) { recipe in
                    Task { await mealPlanVM.add(recipe: recipe, date: selection.date) }
                }
            }
            .alert("Couldn't sync the planner", isPresented: Binding(
                get: { mealPlanVM.error != nil },
                set: { if !$0 { mealPlanVM.error = nil } }
            )) {
                Button("OK", role: .cancel) { mealPlanVM.error = nil }
            } message: {
                Text(mealPlanVM.error ?? "")
            }
            .confirmationDialog(
                "Add this week's ingredients?",
                isPresented: $showGroceryConfirm,
                titleVisibility: .visible
            ) {
                Button("Add to Grocery List") { generateGroceryList() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Ingredients from \(weekRecipes.count) planned meal\(weekRecipes.count == 1 ? "" : "s") will be merged into your grocery list.")
            }
        }
    }

    // MARK: - Custom header (single line, glass capsule on the right)

    private var customHeader: some View {
        HStack(alignment: .center) {
            // Tap the title block to jump back to the current week — the
            // "Today" pill in the old chrome is gone, this is its replacement.
            Button {
                weekStart = Self.mondayOfWeek(containing: .now)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan")
                        .font(.system(.largeTitle, design: .serif).weight(.bold))
                        .foregroundStyle(MiseTheme.textPrimary)
                    Text(weekSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Individual week steppers for the adaptive system toolbar.
    private var headerButtons: some View {
        Group {
            Button {
                shiftWeek(by: -1)
            } label: {
                headerIcon("chevron.left")
            }
            .buttonStyle(.plain)

            Button {
                shiftWeek(by: 1)
            } label: {
                headerIcon("chevron.right")
            }
            .buttonStyle(.plain)
        }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.orange)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var weekSubtitle: String {
        let last = weekDays.last ?? weekStart
        let range = "\(weekStart.formatted(.dateTime.day().month(.abbreviated)))–\(last.formatted(.dateTime.day().month(.abbreviated)))"
        let total = weekDays.reduce(0) { $0 + mealPlanVM.meals(on: $1).count }
        let mealsPart = total > 0 ? "\(total) meal\(total == 1 ? "" : "s") planned" : "Nothing planned"
        return "\(range)  ·  \(mealsPart)"
    }

    // MARK: - Week strip

    /// A row of seven day chips — weekday letter, date, and a dot for days with
    /// meals. Today is filled with the accent colour; tapping a chip scrolls its
    /// day card into view.
    private func weekStrip(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            ForEach(weekDays, id: \.self) { day in
                dayChip(day, proxy: proxy)
            }
        }
    }

    private func dayChip(_ day: Date, proxy: ScrollViewProxy) -> some View {
        let isToday = Calendar.current.isDateInToday(day)
        let count = mealPlanVM.meals(on: day).count
        return Button {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(day, anchor: .top)
            }
        } label: {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.narrow)))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isToday ? .white : MiseTheme.textSecondary)
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? .white : MiseTheme.textPrimary)
                Circle()
                    .fill(count > 0 ? (isToday ? Color.white : MiseTheme.accent) : Color.clear)
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                isToday ? MiseTheme.accent : MiseTheme.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Day card

    private func dayCard(_ day: Date) -> some View {
        let meals = mealPlanVM.meals(on: day)
        let isToday = Calendar.current.isDateInToday(day)
        return VStack(spacing: 0) {
            dayCardHeader(day, meals: meals, isToday: isToday)

            if meals.isEmpty {
                emptyDay
            } else {
                ForEach(Array(meals.enumerated()), id: \.element.id) { index, meal in
                    mealRow(meal)
                    if index < meals.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }

            Divider().padding(.leading, 16)
            addRecipeButton(for: day)
        }
        .background(MiseTheme.background)
        // Concentric continuous corners + soft shadow for separation —
        // same treatment as RecipeGridCard. The orange today-stroke is
        // gone; today emphasis lives in the header (accent day name +
        // "TODAY" pill), per docs/RecipeCard.swift.
        .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private func dayCardHeader(_ day: Date, meals: [PlannedMeal], isToday: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(day.formatted(.dateTime.weekday(.wide)))
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(isToday ? MiseTheme.accent : MiseTheme.textPrimary)
            Text(day.formatted(.dateTime.day().month(.abbreviated)))
                .font(.caption)
                .foregroundStyle(MiseTheme.textSecondary)
            Spacer()
            if isToday {
                Text("TODAY")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(MiseTheme.accent, in: Capsule())
            }
            if let kcal = dayCalories(meals) {
                Text("\(kcal) kcal")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(MiseTheme.textSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var emptyDay: some View {
        HStack(spacing: 7) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 12))
            Text("Nothing planned")
                .font(.subheadline)
        }
        .foregroundStyle(MiseTheme.textSecondary.opacity(0.6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - Meal row

    @ViewBuilder
    private func mealRow(_ meal: PlannedMeal) -> some View {
        if let recipe = libraryVM.recipes.first(where: { $0.id == meal.recipeID }) {
            NavigationLink(value: recipe) {
                mealRowContent(recipe: recipe, fallbackTitle: meal.recipeTitle)
            }
            .buttonStyle(.plain)
            .contextMenu { removeButton(meal) }
        } else {
            // The recipe was deleted, or lives in a library that isn't loaded.
            mealRowContent(recipe: nil, fallbackTitle: meal.recipeTitle)
                .contextMenu { removeButton(meal) }
        }
    }

    private func removeButton(_ meal: PlannedMeal) -> some View {
        Button("Remove from Plan", systemImage: "trash", role: .destructive) {
            Task { await mealPlanVM.remove(meal) }
        }
    }

    private func mealRowContent(recipe: Recipe?, fallbackTitle: String) -> some View {
        let available = recipe != nil
        let title = recipe?.title ?? (fallbackTitle.isEmpty ? "Unavailable recipe" : fallbackTitle)
        return HStack(spacing: 12) {
            mealThumbnail(recipe)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(available ? MiseTheme.textPrimary : MiseTheme.textSecondary)
                    .lineLimit(2)
                if let recipe {
                    HStack(spacing: 8) {
                        if let macros = recipe.macrosPerServing {
                            Text("\(Int(macros.calories)) kcal")
                        }
                        Text("\(recipe.servings) serving\(recipe.servings == 1 ? "" : "s")")
                    }
                    .font(.caption)
                    .foregroundStyle(MiseTheme.textSecondary)
                } else {
                    Text("Not in this library")
                        .font(.caption)
                        .foregroundStyle(MiseTheme.textSecondary.opacity(0.7))
                }
            }
            Spacer(minLength: 4)
            if available {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MiseTheme.textSecondary.opacity(0.4))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func mealThumbnail(_ recipe: Recipe?) -> some View {
        let url = recipe.flatMap { $0.imageAssetURL ?? $0.imageURL.flatMap(URL.init) }
        return RecipeImage(cacheID: recipe?.id ?? "missing-meal", url: url, fallbackURL: recipe?.imageURL.flatMap(URL.init),
                           revision: recipe?.imageRevision, targetSize: 52, iconSize: 16)
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func addRecipeButton(for day: Date) -> some View {
        Button {
            addingFor = DaySelection(date: day)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 15))
                Text("Add recipe")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(MiseTheme.accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Grocery list generation

    private var generateGroceryButton: some View {
        Button {
            showGroceryConfirm = true
        } label: {
            HStack(spacing: 9) {
                Image(systemName: addedToGroceries ? "checkmark.circle.fill" : "cart.badge.plus")
                    .font(.system(size: 17, weight: .semibold))
                Text(addedToGroceries ? "Added to grocery list" : "Add this week to grocery list")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(MiseTheme.accent)
            .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(addedToGroceries)
        .animation(.easeInOut(duration: 0.2), value: addedToGroceries)
        .padding(.top, 6)
    }

    /// The recipes behind this week's planned meals, in day order, for meals
    /// whose recipe is in the loaded library. A recipe planned on two days
    /// appears twice, so its ingredients are gathered twice — correct, that is
    /// two cooks' worth of shopping.
    private var weekRecipes: [Recipe] {
        weekDays.flatMap { day in
            mealPlanVM.meals(on: day).compactMap { meal in
                libraryVM.recipes.first { $0.id == meal.recipeID }
            }
        }
    }

    /// Adds every ingredient from this week's planned meals to the grocery list.
    /// `addFromRecipe` merges same-name/unit items and AI-sorts them into aisles.
    private func generateGroceryList() {
        let ingredients = weekRecipes.flatMap(\.ingredients)
        guard !ingredients.isEmpty else { return }
        addedToGroceries = true
        Task { await groceryVM.addFromRecipe(ingredients) }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            addedToGroceries = false
        }
    }

    // MARK: - Helpers

    /// Total calories of a day's meals, when at least one recipe has macros.
    /// nil when none do, so the header simply omits the chip.
    private func dayCalories(_ meals: [PlannedMeal]) -> Int? {
        let total = meals.reduce(0.0) { sum, meal in
            guard let recipe = libraryVM.recipes.first(where: { $0.id == meal.recipeID }),
                  let macros = recipe.macrosPerServing else { return sum }
            return sum + macros.calories
        }
        return total > 0 ? Int(total) : nil
    }

    private var weekDays: [Date] {
        let cal = Calendar.current
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    private var sortedRecipes: [Recipe] {
        libraryVM.recipes.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private func shiftWeek(by weeks: Int) {
        if let shifted = Calendar.current.date(byAdding: .day, value: weeks * 7, to: weekStart) {
            weekStart = shifted
        }
    }

    /// The Monday (start of day) of the week containing `date`. Weeks run
    /// Monday–Sunday regardless of the device's locale first-weekday setting.
    static func mondayOfWeek(containing date: Date) -> Date {
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: date)
        // weekday: 1=Sun, 2=Mon … 7=Sat → days since Monday
        let daysFromMonday = (cal.component(.weekday, from: startOfDay) + 5) % 7
        return cal.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
    }
}

// MARK: - Day selection wrapper

/// Identifiable wrapper so a tapped day can drive `.sheet(item:)`.
private struct DaySelection: Identifiable {
    let id = UUID()
    let date: Date
}

// MARK: - Recipe picker sheet

/// A searchable list of the current library's recipes, presented when adding a
/// recipe to a planned day.
private struct RecipePickerSheet: View {

    let recipes: [Recipe]
    let onPick: (Recipe) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [Recipe] {
        guard !search.isEmpty else { return recipes }
        return recipes.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if recipes.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(filtered) { recipe in
                            Button {
                                onPick(recipe)
                                dismiss()
                            } label: {
                                Text(recipe.title)
                                    .font(.body)
                                    .foregroundStyle(MiseTheme.textPrimary)
                            }
                            .listRowBackground(MiseTheme.background)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .searchable(text: $search, prompt: "Search recipes")
                }
            }
            .background(MiseTheme.background)
            .navigationTitle("Add Recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .miseStyle()
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "fork.knife")
                .font(.system(size: 40))
                .foregroundStyle(MiseTheme.textSecondary)
            Text("No recipes in this library yet")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
