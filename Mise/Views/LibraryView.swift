import SwiftUI

enum LibraryLayout: String, CaseIterable {
    case grid, list
    var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}

struct LibraryView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var categoryVM: CategoryViewModel
    @EnvironmentObject var cloudKit: CloudKitService

    @State private var showImport = false
    @State private var showNewRecipe = false
    @State private var showManageCategories = false
    @State private var showSearch = false
    @State private var isRefreshing = false
    @State private var pullOffset: CGFloat = 0
    @AppStorage("libraryLayout") private var layout: LibraryLayout = .grid

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    if libraryVM.isLoading && libraryVM.recipes.isEmpty {
                        ProgressView()
                            .tint(MiseTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 80)
                    } else if libraryVM.filteredRecipes.isEmpty {
                        emptyState
                    } else if layout == .grid {
                        recipeGrid(metrics: gridMetrics(in: geometry))
                            // Report the safe-area width to the scroll view while
                            // placing the full-width mosaic at the screen edges.
                            .padding(.leading, -geometry.safeAreaInsets.leading)
                            .padding(.trailing, -geometry.safeAreaInsets.trailing)
                    } else {
                        recipeListView
                    }
                }
                // Let the mosaic draw beyond the viewport, including beneath
                // the bottom bar. Keep the safeAreaBar host in its safe area.
                .scrollClipDisabled(layout == .grid)
                .background(MiseTheme.background)
                .refreshable { await refresh() }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    -(geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, newValue in
                    pullOffset = max(0, newValue)
                }
                // `.safeAreaBar` (iOS 26) hosts the custom header AND applies the
                // system scroll-edge effect to it, so the title stays legible as
                // recipes scroll under. Never replace this with a manual gradient
                // or background fill — the opaque layer kills the button glass.
                .safeAreaBar(edge: .top) {
                    customHeader
                        .overlay(alignment: .bottom) { refreshIndicator }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .animation(.easeInOut(duration: 0.25), value: isRefreshing)
            .navigationDestination(for: Recipe.self) { RecipeDetailView(recipe: $0) }
            .miseStyle()
            .sheet(isPresented: $showImport) { ImportView() }
            .sheet(isPresented: $showNewRecipe) {
                RecipeEditView(recipe: Recipe(title: ""), onSave: { recipe in
                    Task { await libraryVM.save(recipe) }
                })
            }
            .sheet(isPresented: $showManageCategories) {
                CategoriesView()
            }
            .sheet(isPresented: $showSearch) { searchSheet }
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
                headerButtons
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

    /// Three icon buttons under a single shared glass capsule. The glass is
    /// neutral — only the icons themselves get the orange via
    /// `.foregroundStyle(.orange)`, so the material is never tinted.
    private var headerButtons: some View {
        HStack(spacing: 0) {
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
        .glassEffect(.clear.interactive(), in: .capsule)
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
                NavigationLink(value: recipe) {
                    HStack(spacing: 12) {
                        RecipeImage(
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
            .navigationDestination(for: Recipe.self) { RecipeDetailView(recipe: $0) }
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
        let insets = geometry.safeAreaInsets
        let width = geometry.size.width + insets.leading + insets.trailing
        var divisions: [CGRect] = []
        if #available(iOS 27.1, *) {
            divisions = geometry.reservedRegions(kind: .division).map { $0.frame }
        }
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let fold = divisions.first { $0.height > $0.width && $0.intersects(bounds) }
            .map { $0.offsetBy(dx: insets.leading, dy: 0) }
        return LibraryGridMetrics(width: width, leading: insets.leading,
                                  trailing: insets.trailing, division: fold)
    }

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
                            gridCard(recipes[index], slot: slot)
                                .frame(width: slot.width)
                        } else {
                            Color.clear.frame(width: slot.width)
                        }
                        if column < count - 1 {
                            Color.clear.frame(width: slot.gapAfter)
                        }
                    }
                }
            }
        }
        .frame(width: metrics.width)
        .padding(.bottom, 32)
    }

    private func gridCard(_ recipe: Recipe, slot: LibraryGridMetrics.Column) -> some View {
        NavigationLink(value: recipe) {
            RecipeGridCard(
                recipe: recipe,
                category: libraryVM.category(for: recipe),
                showSharedAttribution: showSharedAttribution(for: recipe),
                leadingInset: slot.leadingInset,
                trailingInset: slot.trailingInset,
                squareLeading: slot.squareLeading,
                squareTrailing: slot.squareTrailing
            )
            // Keep the meaningful hit area outside bars and the fold.
            .contentShape(LibraryCardHitShape(
                leading: slot.leadingInset, trailing: slot.trailingInset,
                squareLeading: slot.squareLeading, squareTrailing: slot.squareTrailing
            ))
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
                NavigationLink(value: recipe) {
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

// Pure layout math: each segment gets the same column count at a vertical fold.
private struct LibraryGridMetrics {
    struct Column {
        let width: CGFloat
        var gapAfter: CGFloat = 12
        var leadingInset: CGFloat = 0
        var trailingInset: CGFloat = 0
        var squareLeading = false
        var squareTrailing = false
    }

    let width: CGFloat
    let columns: [Column]

    init(width: CGFloat, leading: CGFloat, trailing: CGFloat, division: CGRect?) {
        self.width = max(1, width)
        func count(for span: CGFloat, firstInset: CGFloat, lastInset: CGFloat, minimum: Int) -> Int {
            var count = max(minimum, Int(((span + 12) / 202).rounded()))
            while count > minimum && (span - CGFloat(count - 1) * 12) / CGFloat(count)
                - max(firstInset, lastInset) < 140 {
                count -= 1
            }
            return count
        }
        func segment(_ span: CGFloat, count: Int, leading: CGFloat, trailing: CGFloat) -> [Column] {
            let cardWidth = max(1, (span - CGFloat(count - 1) * 12) / CGFloat(count))
            return (0..<count).map { index in
                Column(width: cardWidth, leadingInset: index == 0 ? leading : 0,
                       trailingInset: index == count - 1 ? trailing : 0,
                       squareLeading: index == 0, squareTrailing: index == count - 1)
            }
        }
        if let division,
           division.midX > max(12, division.width) / 2,
           division.midX + max(12, division.width) / 2 < self.width {
            // Center a gutter of at least 12pt on the fold; no card crosses it.
            // Excluding the entire region also keeps badges and text clear of it.
            let halfGap = max(12, division.width) / 2
            let left = division.midX - halfGap
            let right = self.width - division.midX - halfGap
            let perSide = min(count(for: left, firstInset: leading, lastInset: 0, minimum: 1),
                              count(for: right, firstInset: 0, lastInset: trailing, minimum: 1))
            var first = segment(left, count: perSide, leading: leading, trailing: 0)
            first[first.count - 1].gapAfter = halfGap * 2
            columns = first + segment(right, count: perSide, leading: 0, trailing: trailing)
        } else {
            columns = segment(self.width,
                              count: count(for: self.width, firstInset: leading, lastInset: trailing, minimum: 2),
                              leading: leading, trailing: trailing)
        }
    }
}

private struct LibraryCardHitShape: Shape {
    let leading: CGFloat
    let trailing: CGFloat
    let squareLeading: Bool
    let squareTrailing: Bool

    func path(in rect: CGRect) -> Path {
        let visible = CGRect(x: rect.minX + leading, y: rect.minY,
                             width: max(0, rect.width - leading - trailing), height: rect.height)
        return UnevenRoundedRectangle(
            topLeadingRadius: squareLeading ? 0 : 20,
            bottomLeadingRadius: squareLeading ? 0 : 20,
            bottomTrailingRadius: squareTrailing ? 0 : 20,
            topTrailingRadius: squareTrailing ? 0 : 20,
            style: .continuous
        ).path(in: visible)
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
    private let cardRadius: CGFloat = 20
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    var squareLeading = false
    var squareTrailing = false

    private var cardShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: squareLeading ? 0 : cardRadius,
            bottomLeadingRadius: squareLeading ? 0 : cardRadius,
            bottomTrailingRadius: squareTrailing ? 0 : cardRadius,
            topTrailingRadius: squareTrailing ? 0 : cardRadius,
            style: .continuous
        )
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
        RecipeImage(url: imageURL, fallbackURL: recipe.imageURL.flatMap(URL.init),
                    revision: recipe.imageRevision, targetSize: 200, iconSize: 26)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .clipped()
            .overlay(alignment: .topLeading)  { attributionBadge.padding(.leading, leadingInset) }
            .overlay(alignment: .topTrailing) { categoryBadge.padding(.trailing, trailingInset) }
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
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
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
            RecipeImage(url: imageURL, fallbackURL: recipe.imageURL.flatMap(URL.init),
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
