import SwiftUI

enum LibraryLayout: String, CaseIterable {
    case grid, list
    var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}

struct LibraryView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var categoryVM: CategoryViewModel
    @EnvironmentObject var cloudKit: CloudKitService

    @EnvironmentObject private var foldModel: FoldModel
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var chairPages: [String: Int] = [:]
    @State private var selectedRecipeID: String?
    @State private var navigationPath: [String] = []
    @State private var usesPanes = false
    @State private var didPreselect = false
    @State private var didOpenFirstRecipe = false

    @State private var homeViewRecipe: Recipe?
    @State private var showImport = false
    @State private var showNewRecipe = false
    @State private var showManageCategories = false
    @State private var showSearch = false
    @State private var isRefreshing = false
    @State private var pullOffset: CGFloat = 0
    @AppStorage("librarySort") private var storedSort: LibrarySort = .newestFirst
    @AppStorage("libraryLayout") private var layout: LibraryLayout = .grid

    #if DEBUG
    @State private var launchReview: Recipe?

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-MiseShowImportReview") {
            _launchReview = State(initialValue: Self.sampleImport)
        } else if arguments.contains("-MiseShowImport") {
            _showImport = State(initialValue: true)
        }
    }
    #endif

    var body: some View {
        NavigationStack(path: $navigationPath) {
            GeometryReader { geometry in
                adaptiveContent(in: geometry)
            }
            .onAppear { libraryVM.sort = storedSort }
            .onChange(of: libraryVM.sort) { _, value in storedSort = value }
            .ignoresSafeArea(edges: usesPanes ? .top : [])
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .miseAdaptiveToolbar()
            .task(id: thumbnailScale) {
                for recipe in libraryVM.recipes.prefix(12) {
                    RecipeImageLoader.shared.prefetch(cacheID: recipe.id, url: recipe.imageAssetURL,
                        fallbackURL: recipe.imageURL.flatMap(URL.init), pixelSize: 200 * thumbnailScale)
                }
            }
            .miseToolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !usesPanes || selectedRecipeID == nil { headerButtons }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isRefreshing)
            .navigationDestination(for: String.self) { id in
                if let recipe = libraryVM.recipes.first(where: { $0.id == id }) {
                    RecipeDetailView(recipe: recipe)
                }
            }
            .onChange(of: navigationPath) { _, path in
                if !usesPanes { selectedRecipeID = path.last }
            }
            .onChange(of: libraryVM.recipes.map(\.id)) { _, ids in
                if let id = selectedRecipeID, !ids.contains(id) {
                    selectedRecipeID = nil
                    navigationPath = []
                }
                preselectIfNeeded()
            }
            .miseStyle()
            .sheet(isPresented: $showImport) { ImportView() }
            #if DEBUG
            .sheet(item: $launchReview) { recipe in
                RecipeEditView(recipe: recipe) { saved in
                    Task { await libraryVM.save(saved) }
                }
            }
            #endif
            .sheet(isPresented: $showNewRecipe) {
                RecipeEditView(recipe: Recipe(title: ""), onSave: { recipe in
                    Task { await libraryVM.save(recipe) }
                })
            }
            .sheet(isPresented: $showManageCategories) {
                CategoriesView()
            }
            .sheet(isPresented: $showSearch) { searchSheet }
            .sheet(item: $homeViewRecipe) { recipe in HomeViewSheet(recipe: recipe) }
            .alert("Error", isPresented: Binding(
                get: { libraryVM.error != nil },
                set: { if !$0 { libraryVM.error = nil } }
            )) {
                Button("OK", role: .cancel) { libraryVM.error = nil }
            } message: {
                Text(libraryVM.error ?? "")
            }
        }
    }

    // A single navigation host preserves the existing adaptive right rail.
    // Fold frames are physical global coordinates; placement below is local.
    private enum PaneLayout: Equatable {
        case push
        case columns(CGFloat, CGFloat, CGFloat)
        case chair

        var isSplit: Bool { self != .push }
    }

    private func paneLayout(in geometry: GeometryProxy) -> PaneLayout {
        guard #available(iOS 27.1, *), foldModel.posture != .closed else { return .push }
        if foldModel.posture == .chair { return .chair }
        let bounds = geometry.frame(in: .global)
        if let fold = foldModel.foldFrame, fold.intersects(bounds) {
            let local = fold.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            if foldModel.foldAxis == .vertical, geometry.size.width >= 700 {
                let left = max(0, local.minX)
                let right = max(0, geometry.size.width - local.maxX)
                if left > 0, right > 0 { return .columns(left, local.width, right) }
            }
        }
        guard geometry.size.width >= 700 else { return .push }
        let libraryWidth = max(320, geometry.size.width * 0.4)
        return .columns(libraryWidth, 1, geometry.size.width - libraryWidth - 1)
    }

    private func adaptiveContent(in geometry: GeometryProxy) -> some View {
        let arrangement = paneLayout(in: geometry)
        return cookingOrPaneContent(arrangement)
            .background(MiseTheme.background)
            .onChange(of: arrangement.isSplit, initial: true) { _, split in
                // Capture a pushed recipe before removing the path. Mark the
                // new mode first so the path observer cannot clear selection.
                if split, let id = navigationPath.last { selectedRecipeID = id }
                usesPanes = split
                navigationPath = split ? [] : (selectedRecipeID.map { [$0] } ?? [])
                preselectIfNeeded()
            }
    }

    private var chairRecipe: Recipe? {
        guard #available(iOS 27.1, *), foldModel.posture == .chair,
              let id = selectedRecipeID else { return nil }
        return libraryVM.recipes.first { $0.id == id }
    }

    @ViewBuilder
    private func cookingOrPaneContent(_ arrangement: PaneLayout) -> some View {
        if let recipe = chairRecipe {
            ChairCookView(recipe: recipe, page: chairPage(for: recipe.id)) {
                selectedRecipeID = nil
            }
            .id(recipe.id)
        } else {
            paneContent(arrangement)
        }
    }

    private func chairPage(for id: String) -> Binding<Int> {
        Binding(get: { chairPages[id, default: 0] }, set: { chairPages[id] = $0 })
    }

    @ViewBuilder
    private func paneContent(_ arrangement: PaneLayout) -> some View {
        switch arrangement {
        case .push, .chair:
            libraryPane
        case let .columns(left, gap, right):
            if selectedRecipeID == nil {
                libraryPane
            } else {
                columnPanes(left: left, gap: gap, right: right)
            }
        }
    }

    private func columnPanes(left: CGFloat, gap: CGFloat, right: CGFloat) -> some View {
        HStack(spacing: 0) {
            if layoutDirection == .rightToLeft {
                detailPane.environment(\.layoutDirection, layoutDirection).frame(width: left).clipped()
                Color.clear.frame(width: gap)
                libraryPane.environment(\.layoutDirection, layoutDirection).frame(width: right).clipped()
            } else {
                libraryPane.environment(\.layoutDirection, layoutDirection).frame(width: left).clipped()
                Color.clear.frame(width: gap)
                detailPane.environment(\.layoutDirection, layoutDirection).frame(width: right).clipped()
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var libraryPane: some View {
        GeometryReader { geometry in
            libraryScroll(in: geometry)
                .padding(.top, usesPanes ? geometry.safeAreaInsets.top : 0)
        }
    }

    private func libraryScroll(in geometry: GeometryProxy) -> some View {
        ScrollView {
            if libraryVM.isLoading && libraryVM.recipes.isEmpty {
                ProgressView().tint(MiseTheme.accent)
                    .frame(maxWidth: .infinity).padding(.top, 80)
            } else if libraryVM.filteredRecipes.isEmpty {
                emptyState
            } else if layout == .grid {
                recipeGrid(metrics: gridMetrics(in: geometry))
            } else {
                recipeListView
            }
        }
        .background(MiseTheme.background)
        .refreshable { await refresh() }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            -(geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, value in
            pullOffset = max(0, value)
        }
        .safeAreaBar(edge: .top) {
            customHeader.overlay(alignment: .bottom) { refreshIndicator }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = selectedRecipeID,
           let recipe = libraryVM.recipes.first(where: { $0.id == id }) {
            RecipeDetailView(recipe: recipe, isPane: true, libraryControls: AnyView(headerButtons),
                             onExpand: { navigationPath.append(id) },
                             onClose: { selectedRecipeID = nil })
                .id(id)
        }
    }

    private func preselectIfNeeded() {
        #if DEBUG
        if !didOpenFirstRecipe,
           ProcessInfo.processInfo.arguments.contains("-MiseOpenFirstRecipe"),
           let recipe = libraryVM.recipes.first {
            didOpenFirstRecipe = true
            selectedRecipeID = recipe.id
            navigationPath = [recipe.id]
            return
        }
        guard usesPanes, !didPreselect, selectedRecipeID == nil,
              ProcessInfo.processInfo.arguments.contains("-MiseSelectFirstRecipe"),
              let recipe = libraryVM.filteredRecipes.first else { return }
        didPreselect = true
        selectedRecipeID = recipe.id
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-MiseCookPage"),
           index + 1 < arguments.count,
           let page = Int(arguments[index + 1]) {
            chairPages[recipe.id] = page
        }
        #endif
    }

    @ViewBuilder
    private func recipeLink<Label: View>(_ recipe: Recipe, @ViewBuilder label: () -> Label) -> some View {
        if usesPanes {
            Button { selectedRecipeID = recipe.id } label: {
                label()
                    .overlay {
                        RoundedRectangle(cornerRadius: MiseTheme.cardRadius)
                            .strokeBorder(MiseTheme.accent.opacity(selectedRecipeID == recipe.id ? 0.5 : 0), lineWidth: 2)
                    }
            }
        } else {
            NavigationLink(value: recipe.id, label: label)
        }
    }

    // MARK: - Custom header (pinned, single line, no background)

    private var customHeader: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recipes")
                        .font(.system(.largeTitle, design: .serif).weight(.bold))
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if libraryVM.hasActiveFilters {
                clearFiltersBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: libraryVM.hasActiveFilters)
    }

    /// Subtitle reads as the total recipe count, switching to a filtered ratio
    /// ("12 of 49") whenever filters are active so the count is meaningful.
    private var subtitle: String {
        if libraryVM.hasActiveFilters {
            return "\(libraryVM.filteredRecipes.count) of \(libraryVM.recipes.count)"
        }
        return "\(libraryVM.recipes.count) recipes"
    }

    /// Prominent CTA pill appearing under the title when any filter is active.
    /// Solid accent (this is a content-layer call to action, not a glass
    /// element — the toolbar rules don't apply).
    private var clearFiltersBar: some View {
        HStack {
            Button {
                libraryVM.clearFilters()
            } label: {
                HStack(spacing: 6) {
                    Text("Show all \(libraryVM.recipes.count) recipes")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(MiseTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    /// Individual native toolbar controls; the system supplies adaptive glass.
    private var headerButtons: some View {
        Group {
            Button {
                showSearch = true
            } label: {
                headerIcon("magnifyingglass")
            }
            .buttonStyle(.plain)

            filterMenu

            Menu {
                Button("Import from link", systemImage: "link") { showImport = true }
                Button("Add manually", systemImage: "square.and.pencil") { showNewRecipe = true }
            } label: {
                headerIcon("plus")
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

    // MARK: - Pull-to-refresh easter egg

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        let start = Date()
        await libraryVM.load()
        // Keep the custom animation legible without making a warm delta refresh
        // feel artificially slow.
        let elapsed = Date().timeIntervalSince(start)
        if elapsed < 0.35 {
            try? await Task.sleep(for: .seconds(0.35 - elapsed))
        }
    }

    /// Whether the pan itself is shown. It waits for a beat of pulling so it
    /// makes a deliberate entrance, rather than looking like it was tucked
    /// behind the header all along.
    private var showPan: Bool {
        isRefreshing || pullOffset > 46
    }

    /// A white band sized to fill the pull/refresh gap below the header —
    /// covers the system spinner (which SwiftUI won't let us hide outright)
    /// from the very start of the pull. The sizzling pan pops in once you've
    /// pulled past `showPan`'s threshold. We stop the band's bottom edge a
    /// few points short of where the cards begin so their rounded corners
    /// and shadows aren't clipped by the background fill.
    @ViewBuilder
    private var refreshIndicator: some View {
        let gap = max(pullOffset, isRefreshing ? 64 : 0)
        let bottomBuffer: CGFloat = 14
        let bandHeight = max(0, gap - bottomBuffer)
        if bandHeight > 0 {
            ZStack {
                Rectangle().fill(MiseTheme.background)
                if showPan {
                    SizzlePan()
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: bandHeight)
            .clipped()
            .offset(y: bandHeight)
            .animation(.spring(response: 0.3, dampingFraction: 0.62), value: showPan)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Search sheet (presented by the magnifyingglass button)

    private var searchSheet: some View {
        NavigationStack {
            List(libraryVM.filteredRecipes) { recipe in
                Button {
                    selectedRecipeID = recipe.id
                    if !usesPanes { navigationPath = [recipe.id] }
                    showSearch = false
                } label: {
                    HStack(spacing: 12) {
                        RecipeImage(
                            cacheID: recipe.id,
                            url: recipe.imageAssetURL ?? recipe.imageURL.flatMap(URL.init),
                            fallbackURL: recipe.imageURL.flatMap(URL.init),
                            revision: recipe.imageRevision,
                            targetSize: 44,
                            iconSize: 14
                        )
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(recipe.title)
                    }
                }
            }
            .searchable(text: $libraryVM.searchText)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)

            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showSearch = false }
                }
            }
        }
    }

    // MARK: - Filter menu (single Menu with nested submenus + inline Pickers)

    private var filterMenu: some View {
        Menu {
            // Show the toggle whenever the current library has contributors
            // other than you — either you're a recipient viewing the shared
            // library (`isShared`) or you're the owner and someone else can
            // write into yours (`libraryShareSummary != nil`).
            if cloudKit.isShared || cloudKit.libraryShareSummary != nil {
                Toggle(isOn: $libraryVM.onlyMine) {
                    Label("Only recipes I added", systemImage: "person.fill")
                }
                Divider()
            }
            Picker("Layout", selection: $layout) {
                Label("Grid", systemImage: "square.grid.2x2").tag(LibraryLayout.grid)
                Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
            }
            .pickerStyle(.inline)

            Menu("Sort") {
                Picker("Sort", selection: $libraryVM.sort) {
                    ForEach(LibrarySort.sortMenuCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                Menu("Macros") {
                    Picker("Macros", selection: $libraryVM.sort) {
                        ForEach(LibrarySort.macroMenuCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
            }

            Menu("Category") {
                Picker("Category", selection: $libraryVM.selectedCategoryID) {
                    Text("All categories").tag(String?.none)
                    ForEach(categoryVM.categories) { cat in
                        Text("\(cat.icon) \(cat.name)").tag(String?.some(cat.id))
                    }
                }
                .pickerStyle(.inline)
                Button {
                    showManageCategories = true
                } label: {
                    Label("Manage…", systemImage: "square.grid.2x2")
                }
            }

            if !libraryVM.allTags.isEmpty {
                Menu("Tag") {
                    Picker("Tag", selection: $libraryVM.selectedTag) {
                        Text("All tags").tag(String?.none)
                        ForEach(libraryVM.allTags, id: \.self) { tag in
                            Text(tag).tag(String?.some(tag))
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            headerIcon(libraryVM.hasActiveFilters
                       ? "line.3.horizontal.decrease.circle.fill"
                       : "line.3.horizontal.decrease")
        }
        .buttonStyle(.plain)
    }

    // MARK: - Grid

    private func gridMetrics(in geometry: GeometryProxy) -> LibraryGridMetrics {
        // Geometry is already inside the system's safe content area.
        let width = max(1, geometry.size.width - 32)
        let bounds = geometry.frame(in: .global)
        let fold: CGRect?
        if foldModel.foldAxis == .vertical, let global = foldModel.foldFrame,
           global.intersects(bounds) {
            fold = global.offsetBy(dx: -bounds.minX - 16, dy: -bounds.minY)
        } else {
            fold = nil
        }
        return LibraryGridMetrics(width: width, division: fold)
    }

    @Environment(\.displayScale) private var thumbnailScale

    private func recipeGrid(metrics: LibraryGridMetrics) -> some View {
        let recipes = libraryVM.filteredRecipes
        let count = metrics.columns.count
        return LazyVStack(spacing: 12) {
            ForEach(0..<((recipes.count + count - 1) / count), id: \.self) { row in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(metrics.columns.indices, id: \.self) { column in
                        let index = row * count + column
                        let slot = metrics.columns[column]
                        if index < recipes.count {
                            gridCard(recipes[index])
                                .frame(width: slot.width)
                        } else {
                            Color.clear.frame(width: slot.width)
                        }
                        if column < count - 1 {
                            Color.clear.frame(width: slot.gapAfter)
                        }
                    }
                }
                .onAppear {
                    let start = min((row + 1) * count, recipes.count)
                    let end = min(start + count * 2, recipes.count)
                    for recipe in recipes[start..<end] {
                        RecipeImageLoader.shared.prefetch(cacheID: recipe.id, url: recipe.imageAssetURL,
                            fallbackURL: recipe.imageURL.flatMap(URL.init), pixelSize: 200 * thumbnailScale)
                    }
                }
            }
        }
        .frame(width: metrics.width)
        .padding(.horizontal, 16)
        .padding(.bottom, 32)
    }

    private func gridCard(_ recipe: Recipe) -> some View {
        recipeLink(recipe) {
            RecipeGridCard(
                recipe: recipe,
                category: libraryVM.category(for: recipe),
                showSharedAttribution: showSharedAttribution(for: recipe)
            )
            .contentShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius))
        }
        .buttonStyle(.plain)
        .contextMenu { recipeContextMenu(for: recipe) }
    }

    /// True when we're in a shared-library context AND this recipe wasn't
    /// added by the local user (uses `wasAddedBy(_:)` to handle CloudKit's
    /// `__defaultOwner__` placeholder, otherwise own-zone recipes would all
    /// look like the partner added them).
    private func showSharedAttribution(for recipe: Recipe) -> Bool {
        let sharedContext = cloudKit.isShared || cloudKit.libraryShareSummary != nil
        guard sharedContext else { return false }
        return !recipe.wasAddedBy(localUserRecordName: cloudKit.localUserRecordName)
    }

    // MARK: - Recipe context menu

    @ViewBuilder
    private func recipeContextMenu(for recipe: Recipe) -> some View {
        Button("Show on HomeView", systemImage: "rectangle.on.rectangle") { homeViewRecipe = recipe }
            .disabled(!HomeViewLink.canShow(recipe))
        Menu {
            Button {
                setCategory(nil, for: recipe)
            } label: {
                if recipe.categoryID == nil {
                    Label("None", systemImage: "checkmark")
                } else {
                    Text("None")
                }
            }
            ForEach(categoryVM.categories) { cat in
                Button {
                    setCategory(cat.id, for: recipe)
                } label: {
                    if recipe.categoryID == cat.id {
                        Label("\(cat.icon) \(cat.name)", systemImage: "checkmark")
                    } else {
                        Text("\(cat.icon) \(cat.name)")
                    }
                }
            }
        } label: {
            Label("Category", systemImage: "tag")
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            Task { await libraryVM.delete(recipe) }
        }
    }

    private func setCategory(_ id: String?, for recipe: Recipe) {
        var updated = recipe
        updated.categoryID = id
        Task { await libraryVM.save(updated) }
    }

    // MARK: - List

    private var recipeListView: some View {
        LazyVStack(spacing: 12) {
            ForEach(libraryVM.filteredRecipes) { recipe in
                recipeLink(recipe) {
                    RecipeRowView(
                        recipe: recipe,
                        category: libraryVM.category(for: recipe),
                        showSharedAttribution: showSharedAttribution(for: recipe)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius))
                }
                .buttonStyle(.plain)
                .contextMenu { recipeContextMenu(for: recipe) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 32)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "fork.knife")
                .font(.system(size: 48))
                .foregroundStyle(MiseTheme.textSecondary)
            Text("No recipes yet")
                .font(.title3.bold())
                .foregroundStyle(MiseTheme.textPrimary)
            Text("Import from Instagram or TikTok, or add manually.")
                .font(.subheadline)
                .foregroundStyle(MiseTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button("Import from link") { showImport = true }
                .buttonStyle(PillButtonStyle(isSelected: true))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

#if DEBUG
private extension LibraryView {
    static let sampleImport = Recipe(
        title: "Creamy Turkey Marinara",
        servings: 4,
        ingredients: [
            Ingredient(name: "extra-virgin olive oil", quantity: 1, unit: "tablespoon"),
            Ingredient(name: "ground turkey", quantity: 1, unit: "pound"),
            Ingredient(name: "whole milk", quantity: 0.5, unit: "cup"),
            Ingredient(name: "chopped basil", quantity: 0.333333, unit: "cup"),
            Ingredient(name: "finely grated Parmesan", quantity: 0.33, unit: "cup"),
            Ingredient(name: "garlic clove finely grated", quantity: 1, unit: ""),
            Ingredient(name: "kosher salt", quantity: 0, unit: ""),
            Ingredient(name: "(24-ounce) jar marinara", quantity: 1, unit: "")
        ],
        steps: [
            Step(text: "Heat the olive oil in a skillet. Season the turkey with salt and brown it, breaking it up as it cooks."),
            Step(text: "Stir in the garlic and marinara. Simmer until the turkey is cooked through."),
            Step(text: "Stir in the milk, basil and Parmesan and warm gently.")
        ]
    )
}
#endif

// Pure layout math: each segment gets the same column count at a vertical fold.
private struct LibraryGridMetrics {
    struct Column {
        let width: CGFloat
        var gapAfter: CGFloat = 12
    }

    let width: CGFloat
    let columns: [Column]

    init(width: CGFloat, division: CGRect?) {
        self.width = max(1, width)
        func count(for span: CGFloat, minimum: Int) -> Int {
            var result = max(minimum, Int(((span + 12) / 202).rounded()))
            while result > minimum && (span - CGFloat(result - 1) * 12) / CGFloat(result) < 140 {
                result -= 1
            }
            return result
        }
        func segment(_ span: CGFloat, count: Int) -> [Column] {
            Array(repeating: Column(width: max(1, (span - CGFloat(count - 1) * 12) / CGFloat(count))), count: count)
        }
        if let division {
            let halfGap = max(12, division.width) / 2
            let left = division.midX - halfGap
            let right = self.width - division.midX - halfGap
            if left > 0, right > 0 {
                let perSide = min(count(for: left, minimum: 1), count(for: right, minimum: 1))
                var first = segment(left, count: perSide)
                first[first.count - 1].gapAfter = halfGap * 2
                columns = first + segment(right, count: perSide)
                return
            }
        }
        columns = segment(self.width, count: count(for: self.width, minimum: 2))
    }
}

// MARK: - Pan sizzle (pull-to-refresh easter egg)

/// A frying pan rattling on the heat with sizzle sparks popping off it.
/// Shown in the pull-to-refresh indicator on the Recipes tab.
private struct SizzlePan: View {
    var body: some View {
        ZStack {
            ForEach(Self.sparks.indices, id: \.self) { i in
                SizzleSparkView(spark: Self.sparks[i])
            }
            Image(systemName: "frying.pan.fill")
                .font(.system(size: 23))
                .foregroundStyle(MiseTheme.textPrimary)
                .modifier(PanShake())
                .offset(y: 9)
        }
        .frame(width: 46, height: 44)
    }

    struct Spark {
        let x: CGFloat
        let size: CGFloat
        let rise: CGFloat
        let drift: CGFloat
        let duration: Double
        let delay: Double
    }

    /// Hand-tuned so the sparks scatter and fire out of sync — a row of evenly
    /// spaced dots just reads as an ellipsis.
    static let sparks: [Spark] = [
        Spark(x: -7, size: 3.0, rise: 17, drift: -6, duration: 0.50, delay: 0.00),
        Spark(x: -3, size: 2.0, rise: 21, drift: -2, duration: 0.44, delay: 0.31),
        Spark(x:  1, size: 3.5, rise: 19, drift:  3, duration: 0.56, delay: 0.16),
        Spark(x:  5, size: 2.5, rise: 21, drift:  8, duration: 0.48, delay: 0.45),
        Spark(x:  8, size: 2.0, rise: 16, drift:  7, duration: 0.42, delay: 0.66),
        Spark(x: -5, size: 2.5, rise: 20, drift: -9, duration: 0.52, delay: 0.54),
    ]
}

/// One sizzle spark: a fleck that pops off the pan, drifts outward and fades,
/// then loops — out of phase with the others.
private struct SizzleSparkView: View {
    let spark: SizzlePan.Spark
    @State private var on = false

    var body: some View {
        Circle()
            .fill(MiseTheme.accent)
            .frame(width: spark.size, height: spark.size)
            .offset(x: on ? spark.x + spark.drift : spark.x,
                    y: on ? -spark.rise : 4)
            .opacity(on ? 0 : 1)
            .scaleEffect(on ? 0.3 : 1)
            .animation(
                .easeOut(duration: spark.duration)
                    .repeatForever(autoreverses: false)
                    .delay(spark.delay),
                value: on
            )
            .onAppear { on = true }
    }
}

/// A fast little rattle — the pan jumping on the heat.
private struct PanShake: ViewModifier {
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(on ? 3 : -3))
            .offset(y: on ? -1 : 1)
            .animation(.easeInOut(duration: 0.1).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

// MARK: - Grid card

struct RecipeGridCard: View {
    let recipe: Recipe
    let category: Category?
    /// Show the "added by the other person" person.fill badge on the photo.
    /// True only when viewing the shared library and the recipe wasn't created
    /// by the local user.
    var showSharedAttribution: Bool = false

    /// Continuous-corner radius for the whole card. The thumbnail's top
    /// corners and the info block's bottom corners share this value so they
    /// stay concentric — the cue for an iOS-26 "single object" card.
    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MiseTheme.cardRadius)
    }

    private var imageURL: URL? {
        recipe.imageAssetURL ?? recipe.imageURL.flatMap(URL.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnail
            info
        }
        .background(MiseTheme.background)
        // Concentric corners with the thumbnail/info block — same radius on
        // both ends of the card.
        .clipShape(cardShape)
        // Separation from a soft shadow instead of the old orange perimeter
        // stroke — orange is now an accent (stars only).
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }

    private var thumbnail: some View {
        RecipeImage(cacheID: recipe.id, url: imageURL, fallbackURL: recipe.imageURL.flatMap(URL.init),
                    revision: recipe.imageRevision, targetSize: 200, iconSize: 26)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .clipped()
            .overlay(alignment: .topLeading)  { attributionBadge }
            .overlay(alignment: .topTrailing) { categoryBadge }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(recipe.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MiseTheme.textPrimary)
                .lineLimit(2, reservesSpace: true)

            if let macros = recipe.macrosPerServing {
                Text("\(Int(macros.calories)) kcal · \(recipe.servings) serv.")
                    .font(.system(size: 12))
                    .foregroundStyle(MiseTheme.textSecondary)
            } else {
                Text("\(recipe.servings) serving\(recipe.servings == 1 ? "" : "s")")
                    .font(.system(size: 12))
                    .foregroundStyle(MiseTheme.textSecondary)
            }

            // Always reserve the rating row's height so every card's text
            // block is identical, rated or not.
            Group {
                if let rating = recipe.rating, rating > 0 {
                    StarsView(rating: rating, size: 10)
                }
            }
            .frame(height: 14, alignment: .leading)
            .padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MiseTheme.background)
    }

    // MARK: - Floating glass controls (the ONLY glass on the card)

    @ViewBuilder
    private var attributionBadge: some View {
        if showSharedAttribution {
            Image(systemName: "person.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(8)
        }
    }

    @ViewBuilder
    private var categoryBadge: some View {
        if let cat = category {
            Text(cat.icon)
                .font(.system(size: 14))
                .frame(width: 30, height: 30)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(8)
        }
    }
}

// MARK: - List row

struct RecipeRowView: View {
    let recipe: Recipe
    let category: Category?
    var showSharedAttribution: Bool = false

    private var imageURL: URL? {
        recipe.imageAssetURL ?? recipe.imageURL.flatMap(URL.init)
    }

    var body: some View {
        HStack(spacing: 14) {
            RecipeImage(cacheID: recipe.id, url: imageURL, fallbackURL: recipe.imageURL.flatMap(URL.init),
                        revision: recipe.imageRevision, targetSize: 72, iconSize: 18)
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if showSharedAttribution {
                        Image(systemName: "person.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 22, height: 22)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .padding(4)
                    }
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(recipe.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MiseTheme.textPrimary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if let cat = category {
                        Text("\(cat.icon) \(cat.name)")
                            .font(.caption)
                            .foregroundStyle(Color(hex: cat.color))
                    }
                    if let macros = recipe.macrosPerServing {
                        Text("\(Int(macros.calories)) kcal")
                            .font(.caption)
                            .foregroundStyle(MiseTheme.textSecondary)
                    }
                }

                if let rating = recipe.rating, rating > 0 {
                    StarsView(rating: rating, size: 11)
                }
            }

            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(MiseTheme.textSecondary)
        }
        .padding(12)
        .background(MiseTheme.background)
        .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius))
        .shadow(color: MiseTheme.cardShadow, radius: 6, y: 2)
    }
}
