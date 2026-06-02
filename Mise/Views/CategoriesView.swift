import SwiftUI

struct CategoriesView: View {

    @EnvironmentObject var categoryVM: CategoryViewModel
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @State private var showAddSheet = false
    @State private var editingCategory: Category? = nil

    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if categoryVM.isLoading && categoryVM.categories.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    } else if categoryVM.categories.isEmpty {
                        emptyState
                    } else {
                        categoryGrid
                    }
                }
            }
            .background(MiseTheme.background)
            .navigationBarHidden(true)
            .miseStyle()
            .sheet(isPresented: $showAddSheet) {
                CategoryEditSheet(category: nil) { cat in
                    Task { await categoryVM.save(cat) }
                }
            }
            .sheet(item: $editingCategory) { cat in
                CategoryEditSheet(category: cat) { updated in
                    Task { await categoryVM.save(updated) }
                }
            }
            .navigationDestination(for: Category.self) { cat in
                CategoryRecipesView(category: cat)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Categories")
                    .font(.system(size: 34, weight: .bold, design: .serif))
                    .foregroundStyle(MiseTheme.textPrimary)
                Text("\(categoryVM.categories.count) categories")
                    .font(.subheadline)
                    .foregroundStyle(MiseTheme.textSecondary)
            }
            Spacer()
            Button { showAddSheet = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(MiseTheme.accent)
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 16)
    }

    // MARK: - Grid

    private var categoryPairs: [(Category, Category?)] {
        let cats = categoryVM.categories
        return stride(from: 0, to: cats.count, by: 2).map { i -> (Category, Category?) in
            (cats[i], i + 1 < cats.count ? cats[i + 1] : nil)
        }
    }

    private var categoryGrid: some View {
        VStack(spacing: 12) {
            ForEach(Array(categoryPairs.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 12) {
                    folderCard(pair.0)
                    if let second = pair.1 {
                        folderCard(second)
                    } else {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 32)
    }

    private func folderCard(_ cat: Category) -> some View {
        let count = libraryVM.recipes.filter { $0.categoryID == cat.id }.count
        return NavigationLink(value: cat) {
            VStack(alignment: .leading, spacing: 0) {
                // Colour strip with icon
                ZStack(alignment: .bottomLeading) {
                    Color(hex: cat.color).opacity(0.15)
                        .frame(height: 90)
                    Text(cat.icon)
                        .font(.system(size: 36))
                        .padding(12)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(cat.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(MiseTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(count) recipe\(count == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundStyle(MiseTheme.textSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MiseTheme.background)
            }
            .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius))
            .shadow(color: MiseTheme.cardShadow, radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editingCategory = cat }
            Button("Delete", systemImage: "trash", role: .destructive) {
                Task { await categoryVM.delete(cat) }
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "folder")
                .font(.system(size: 48))
                .foregroundStyle(MiseTheme.textSecondary)
            Text("No categories yet")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Add a category to organise your recipes.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button("Add Category") { showAddSheet = true }
                .buttonStyle(PillButtonStyle(isSelected: true))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

// MARK: - Category recipes list

struct CategoryRecipesView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var categoryVM: CategoryViewModel
    @Environment(\.dismiss) private var dismiss

    let category: Category

    private var recipes: [Recipe] {
        libraryVM.recipes.filter { $0.categoryID == category.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(MiseTheme.textPrimary)
                            .frame(width: 38, height: 38)
                            .background(MiseTheme.surface)
                            .clipShape(Circle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 8)

                HStack(spacing: 12) {
                    Text(category.icon)
                        .font(.system(size: 32))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.name)
                            .font(.system(size: 28, weight: .bold, design: .serif))
                            .foregroundStyle(MiseTheme.textPrimary)
                        Text("\(recipes.count) recipe\(recipes.count == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundStyle(MiseTheme.textSecondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)

                if recipes.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "fork.knife")
                            .font(.system(size: 40))
                            .foregroundStyle(MiseTheme.textSecondary)
                        Text("No recipes in this category")
                            .font(.subheadline)
                            .foregroundStyle(MiseTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(recipes) { recipe in
                            NavigationLink(value: recipe) {
                                RecipeRowView(recipe: recipe, category: category)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                }
            }
        }
        .background(MiseTheme.background)
        .navigationBarHidden(true)
        .navigationDestination(for: Recipe.self) { RecipeDetailView(recipe: $0) }
        .miseStyle()
    }
}

// MARK: - Category edit sheet

private struct CategoryEditSheet: View {

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: String
    @State private var color: Color

    let existingCategory: Category?
    let onSave: (Category) -> Void

    init(category: Category?, onSave: @escaping (Category) -> Void) {
        self.existingCategory = category
        self.onSave = onSave
        _name  = State(initialValue: category?.name  ?? "")
        _icon  = State(initialValue: category?.icon  ?? "🍽️")
        _color = State(initialValue: Color(hex: category?.color ?? "#4D96FF"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Icon") {
                    TextField("Emoji icon", text: $icon)
                }
                Section("Name") {
                    TextField("Category name", text: $name)
                }
                Section("Colour") {
                    ColorPicker("Pick a colour", selection: $color, supportsOpacity: false)
                }
            }
            .navigationTitle(existingCategory == nil ? "New Category" : "Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let hexColor = UIColor(color).toHex() ?? "#4D96FF"
                        var cat = existingCategory ?? Category(name: name, color: hexColor, icon: icon)
                        cat.name = name
                        cat.icon = icon
                        cat.color = hexColor
                        onSave(cat)
                        dismiss()
                    }
                    .disabled(name.isEmpty || icon.isEmpty)
                }
            }
        }
    }
}

// MARK: - UIColor hex helper

extension UIColor {
    func toHex() -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
