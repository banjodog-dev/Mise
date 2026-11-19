import SwiftUI

// Consecutive items that share a section value, in source order. Items with
// nil section appear in their own group(s) with `section == nil`.
struct SectionGroup<Item> {
    let section: String?
    var items: [Item]
}

func groupBySection<Item>(
    _ items: [Item],
    by keyPath: (Item) -> String?
) -> [SectionGroup<Item>] {
    var groups: [SectionGroup<Item>] = []
    for item in items {
        let s = keyPath(item)
        if !groups.isEmpty, groups[groups.count - 1].section == s {
            groups[groups.count - 1].items.append(item)
        } else {
            groups.append(SectionGroup(section: s, items: [item]))
        }
    }
    return groups
}

struct RecipeDetailView: View {

    @EnvironmentObject private var foldModel: FoldModel
    @AppStorage("unitSystem") private var unitSystem: UnitSystem = .us
    @Environment(\.layoutDirection) private var layoutDirection
    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var groceryVM: GroceryViewModel
    @EnvironmentObject var mealPlanVM: MealPlanViewModel
    @StateObject private var vm: RecipeDetailViewModel
    @State private var showEdit = false
    @State private var showShare = false
    @State private var showHomeView = false
    @StateObject private var homeViewPreparation = HomeViewPreparation()
    @State private var isVisible = false
    @State private var shareItems: [Any] = []
    @State private var addedToList = false
    @State private var addedToPlan = false
    @EnvironmentObject private var cookTimers: CookTimerManager
    @State private var scaledServings: Int
    @State private var isFetchingImage = false
    @State private var fetchImageError: String? = nil
    @State private var visibleHeight: CGFloat = 0
    private let libraryControls: AnyView?
    private let onExpand: (() -> Void)?
    private let onClose: (() -> Void)?
    private let isPane: Bool
    private let importService = ImportService()
    @Environment(\.dismiss) private var dismiss

    init(recipe: Recipe, isPane: Bool = false, libraryControls: AnyView? = nil, onExpand: (() -> Void)? = nil,
         onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.onExpand = onExpand
        self.libraryControls = libraryControls
        self.isPane = isPane
        _vm = StateObject(wrappedValue: RecipeDetailViewModel(recipe: recipe))
        _scaledServings = State(initialValue: max(recipe.servings, 1))
    }

    private var imageURL: URL? {
        vm.recipe.imageAssetURL ?? vm.recipe.imageURL.flatMap(URL.init)
    }

    // MARK: - Serving scale

    private var baseServings: Int { max(vm.recipe.servings, 1) }

    private var isScaled: Bool { scaledServings != baseServings }

    private var scaleFactor: Double { Double(scaledServings) / Double(baseServings) }

    /// The recipe's ingredients with quantities multiplied by the chosen scale.
    private var scaledIngredients: [Ingredient] {
        guard isScaled else { return vm.recipe.ingredients }
        return vm.recipe.ingredients.map {
            var ing = $0
            ing.quantity *= scaleFactor
            return ing
        }
    }

    /// The recipe handed to Cook Mode — carries the scaled ingredient amounts
    /// and serving count so the mise-en-place checklist matches the screen.
    private var cookingRecipe: Recipe {
        guard isScaled else { return vm.recipe }
        var recipe = vm.recipe
        recipe.ingredients = scaledIngredients
        recipe.servings = scaledServings
        return recipe
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MiseTheme.background.ignoresSafeArea()

            GeometryReader { geometry in
                if let columns = detailColumns(in: geometry) {
                    splitContent(columns)
                } else {
                    stackedContent(in: geometry)
                }
            }

        }
        .onAppear {
            isVisible = true
            libraryVM.markOpened(id: vm.recipe.id)
        }
        .onDisappear { isVisible = false }
        .task(id: HomeViewPreparation.Key(vm.recipe)) {
            await homeViewPreparation.prepare(vm.recipe)
        }
        .homeViewActivity(recipe: vm.recipe, link: homeViewPreparation.result(for: vm.recipe),
                          isActive: isVisible && !showHomeView && !showEdit && !showShare)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            visibleHeight = height
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationBarBackButtonHidden(isPane)
        .navigationBarTitleDisplayMode(.inline)
        .miseAdaptiveToolbar()
        .miseToolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let libraryControls { libraryControls }
                if let onExpand {
                    Button("Expand Recipe", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpand)
                }
                Menu {
                    Button("Share Recipe", systemImage: "square.and.arrow.up", action: presentShare)
                    Button("Show on HomeView", systemImage: "rectangle.on.rectangle") { showHomeView = true }
                        .disabled(!HomeViewLink.canShow(vm.recipe))
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button("Edit", systemImage: "square.and.pencil") { showEdit = true }
                if let onClose {
                    Button("Close Recipe", systemImage: "xmark", action: onClose)
                }
            }
        }
        .miseStyle()
        .sheet(isPresented: $showEdit) {
            RecipeEditView(recipe: vm.recipe) { updated in
                vm.recipe = updated
                Task { await libraryVM.save(updated) }
            }
        }
        .sheet(isPresented: $showShare) {
            ShareActivityView(items: shareItems)
        }
        .sheet(isPresented: $showHomeView) {
            HomeViewSheet(recipe: vm.recipe, preparation: homeViewPreparation)
        }
        .onChange(of: vm.recipe.servings) { _, newValue in
            // Editing the recipe's own serving count rebases the scaler.
            scaledServings = max(newValue, 1)
        }
    }

    private func stackedContent(in geometry: GeometryProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // Hero image
                heroImage

                // Content
                VStack(alignment: .leading, spacing: 24) {
                    titleBlock
                    actionButtons
                    if vm.recipe.macrosPerServing != nil || !vm.recipe.ingredients.isEmpty {
                        macroSection
                    }
                    ingredientsSection
                    stepsSection
                }
                .padding(.top, 20)
                .padding(.bottom, 20)
                .padding(.leading, geometry.safeAreaInsets.leading + 20)
                .padding(.trailing, geometry.safeAreaInsets.trailing + 20)
            }
        }
        .ignoresSafeArea(edges: [.top, .horizontal])
    }

    private struct DetailColumns {
        let left: CGFloat
        let gap: CGFloat
        let right: CGFloat
        let isFold: Bool
    }

    private func detailColumns(in geometry: GeometryProxy) -> DetailColumns? {
        let width: CGFloat = geometry.size.width
        let bounds: CGRect = geometry.frame(in: .global)
        if #available(iOS 27.1, *), !isPane, foldModel.posture == .book,
           foldModel.foldAxis == .vertical, let fold = foldModel.foldFrame,
           fold.intersects(bounds) {
            let local: CGRect = fold.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            let right: CGFloat = width - local.maxX
            if local.minX > 0, right > 0 {
                return DetailColumns(left: local.minX, gap: local.width, right: right, isFold: true)
            }
        }
        guard width >= 700 else { return nil }
        let half: CGFloat = (width - 1) / 2
        return DetailColumns(left: half, gap: 1, right: half, isFold: false)
    }

    private var recipeOverview: some View {
        Text(vm.recipe.title)
            .font(.system(.title3, design: .serif, weight: .bold))
            .foregroundStyle(MiseTheme.textPrimary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
    }

    private func splitContent(_ columns: DetailColumns) -> some View {
        // Keep split content inside the safe area; only the stacked hero extends above it.
        VStack(spacing: 0) {
            if !columns.isFold {
                recipeOverview
            }
            HStack(alignment: .top, spacing: 0) {
                if layoutDirection == .rightToLeft {
                    methodColumn.frame(width: columns.left).clipped()
                    Color.clear.frame(width: columns.gap)
                    ingredientColumn(showOverview: columns.isFold)
                        .frame(width: columns.right).clipped()
                } else {
                    ingredientColumn(showOverview: columns.isFold)
                        .frame(width: columns.left).clipped()
                    Color.clear.frame(width: columns.gap)
                    methodColumn.frame(width: columns.right).clipped()
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func ingredientColumn(showOverview: Bool) -> some View {
        VStack(spacing: 0) {
            if showOverview {
                recipeOverview
            }
            ingredientScroll
        }
        .environment(\.layoutDirection, layoutDirection)
    }

    private var ingredientScroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20, pinnedViews: [.sectionHeaders]) {
                Section {
                    VStack(alignment: .leading, spacing: 20) {
                        actionButtons
                        macroSection
                        ingredientContents
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                } header: {
                    ingredientsHeader.padding(20).background(MiseTheme.background)
                }
            }
        }
        .environment(\.layoutDirection, layoutDirection)
    }

    private var methodColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
                Section {
                    methodContents.padding(.horizontal, 20).padding(.bottom, 20)
                } header: {
                    methodHeader.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MiseTheme.background)
                }
            }
        }
        .environment(\.layoutDirection, layoutDirection)
    }

    /// Assembles the share-sheet payload — the openable `.miserecipe` file first
    /// (so a Mise recipient can import it), then the plain text — then presents
    /// the sheet. A file-write failure degrades gracefully to text-only.
    private func presentShare() {
        var items: [Any] = []
        if let file = try? RecipeShare.makeRecipeFile(
            for: vm.recipe,
            category: libraryVM.category(for: vm.recipe)
        ) {
            items.append(file)
        }
        items.append(RecipeShare.plainText(for: vm.recipe))
        shareItems = items
        showShare = true
    }

    // MARK: - Hero image

    private var imageHeroHeight: CGFloat {
        min(300, max(120, visibleHeight * 0.4))
    }

    private var placeholderHeroHeight: CGFloat {
        min(220, max(100, visibleHeight * 0.35))
    }

    private var heroImage: some View {
        heroImage(imageHeight: imageHeroHeight, placeholderHeight: placeholderHeroHeight)
    }

    @ViewBuilder
    private func heroImage(imageHeight: CGFloat, placeholderHeight: CGFloat) -> some View {
        if let url = imageURL {
            let hero = GeometryReader { geometry in
                RecipeImage(cacheID: vm.recipe.id, url: url, fallbackURL: vm.recipe.imageURL.flatMap(URL.init),
                                   revision: vm.recipe.imageRevision,
                                   targetSize: max(geometry.size.width, 300), iconSize: 48)
            }
                .frame(maxWidth: .infinity)
                .frame(height: imageHeight)
                .clipped()
            // Reel thumbnails carry a baked-in play button; tapping the photo
            // opens the source video (or page) the recipe was imported from.
            if let sourceURL = vm.recipe.sourceURL, let source = URL(string: sourceURL) {
                Link(destination: source) { hero }
            } else {
                hero
            }
        } else {
            MiseTheme.surface
                .frame(maxWidth: .infinity)
                .frame(height: placeholderHeight)
                .overlay { placeholderContent }
        }
    }

    // MARK: - Image placeholder

    @ViewBuilder
    private var placeholderContent: some View {
        if isFetchingImage {
            VStack(spacing: 10) {
                ProgressView()
                Text("Fetching photo…")
                    .font(.subheadline)
                    .foregroundStyle(MiseTheme.textSecondary)
            }
        } else if let source = vm.recipe.sourceURL,
                  source.contains("instagram.com") || source.contains("tiktok.com") {
            VStack(spacing: 12) {
                Image(systemName: "fork.knife")
                    .font(.system(size: 36))
                    .foregroundStyle(MiseTheme.textSecondary.opacity(0.3))
                Button {
                    Task { await fetchImage(from: source) }
                } label: {
                    Label("Fetch Photo from Source", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MiseTheme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(MiseTheme.accent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                if let fetchImageError {
                    Text(fetchImageError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
        } else {
            Image(systemName: "fork.knife")
                .font(.system(size: 48))
                .foregroundStyle(MiseTheme.textSecondary.opacity(0.3))
        }
    }

    /// Scrapes the recipe's source post (Instagram or TikTok) for a cover photo
    /// and saves it. Best-effort — both platforms block scraping intermittently.
    private func fetchImage(from sourceURL: String) async {
        isFetchingImage = true
        fetchImageError = nil
        defer { isFetchingImage = false }
        do {
            let localURL = try await importService.fetchThumbnail(forSourceURL: sourceURL)
            vm.recipe.imageAssetURL = localURL
            vm.recipe.imageURL = nil
            vm.recipe.imageRemoved = false
            await libraryVM.save(vm.recipe)
        } catch {
            fetchImageError = error.localizedDescription
        }
    }

    // MARK: - Title block

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(vm.recipe.title)
                .font(.system(size: 28, weight: .bold, design: .serif))
                .foregroundStyle(MiseTheme.textPrimary)

            if let desc = vm.recipe.description {
                Text(desc)
                    .font(.subheadline)
                    .foregroundStyle(MiseTheme.textSecondary)
                    .lineSpacing(3)
            }

            if !vm.recipe.tags.isEmpty {
                TagChipsView(tags: vm.recipe.tags)
                    .padding(.top, 2)
            }

            RatingPicker(rating: Binding(
                get: { vm.recipe.rating },
                set: { newValue in
                    vm.recipe.rating = newValue
                    Task { await libraryVM.save(vm.recipe) }
                }
            ))
            .padding(.top, 2)

            if let sourceURL = vm.recipe.sourceURL, let url = URL(string: sourceURL) {
                Link(destination: url) {
                    Label("Source", systemImage: "arrow.up.right.square")
                        .font(.caption)
                        .foregroundStyle(MiseTheme.accent)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Action buttons

    private var actionButtons: some View {
        HStack(spacing: 12) {
            if !vm.recipe.steps.isEmpty {
                cookButton
            }
            addToPlanButton
        }
    }

    private var addToPlanButton: some View {
        Menu {
            ForEach(next7Days, id: \.self) { day in
                Button(planDayLabel(day)) {
                    addedToPlan = true
                    Task { await mealPlanVM.add(recipe: vm.recipe, date: day) }
                    Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        addedToPlan = false
                    }
                }
            }
        } label: {
            Label(addedToPlan ? "Added to Plan" : "Add to Plan",
                  systemImage: addedToPlan ? "checkmark.circle.fill" : "calendar.badge.plus")
                .font(.headline)
                .lineLimit(1)
                .foregroundStyle(addedToPlan ? .white : MiseTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    addedToPlan ? MiseTheme.accent : MiseTheme.accent.opacity(0.12),
                    in: Capsule()
                )
        }
        .disabled(addedToPlan)
        .animation(.easeInOut(duration: 0.2), value: addedToPlan)
    }

    /// Today plus the next six days — the choices offered when adding this
    /// recipe to the planner.
    private var next7Days: [Date] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
    }

    private func planDayLabel(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    // MARK: - Start cooking

    private var cookButton: some View {
        Button {
            cookTimers.presentedRecipe = cookingRecipe
        } label: {
            Label("Start Cooking", systemImage: "flame.fill")
                .font(.headline)
                .lineLimit(1)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(MiseTheme.accent)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Macros

    @ViewBuilder
    private var macroSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Macros per serving")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(MiseTheme.textPrimary)
                if let macros = vm.macrosPerServing, macros.isEstimated {
                    Text("AI estimated")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MiseTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MiseTheme.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                Spacer()
                if vm.isFetchingMacros {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Estimating…")
                            .font(.caption)
                            .foregroundStyle(MiseTheme.textSecondary)
                    }
                } else if vm.macrosPerServing == nil {
                    Button("Estimate macros") {
                        Task {
                            await vm.fetchMacros()
                            if vm.macrosPerServing != nil {
                                await libraryVM.save(vm.recipe)
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MiseTheme.accent)
                }
            }

            if let macros = vm.macrosPerServing {
                MacroChartView(macros: macros)
            } else if let err = vm.macroError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    // MARK: - Ingredients

    private var ingredientsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ingredientsHeader
            ingredientContents
        }
    }

    private var ingredientsHeader: some View {
        HStack {
            Text("Ingredients")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(MiseTheme.textPrimary)
            Spacer()
            if !vm.recipe.ingredients.isEmpty {
                Button {
                    addedToList = true
                    Task { await groceryVM.addFromRecipe(scaledIngredients) }
                    Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        addedToList = false
                    }
                } label: {
                    Label(addedToList ? "Added to List" : "Add to List",
                          systemImage: addedToList ? "checkmark.circle.fill" : "cart.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(addedToList ? .white : MiseTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(addedToList ? MiseTheme.accent : MiseTheme.accent.opacity(0.12))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(addedToList)
                .animation(.easeInOut(duration: 0.2), value: addedToList)
            }
        }
    }

    private var ingredientContents: some View {
        let groups = groupBySection(scaledIngredients) { $0.section }
        return VStack(alignment: .leading, spacing: 12) {

            if !vm.recipe.ingredients.isEmpty {
                servingsScaler
                unitToggle
            }

            VStack(spacing: 16) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    ingredientGroupCard(group)
                }
            }
        }
    }

    // MARK: - Unit system

    private var unitToggle: some View {
        HStack {
            Spacer()
            Picker("Units", selection: $unitSystem) {
                ForEach(UnitSystem.allCases) { system in
                    Text(system.label).tag(system)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 150)
        }
    }

    // MARK: - Serving scaler

    private var servingsScaler: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Servings")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MiseTheme.textPrimary)
                if isScaled {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { scaledServings = baseServings }
                    } label: {
                        Text("Scaled from \(baseServings) · Reset")
                            .font(.caption)
                            .foregroundStyle(MiseTheme.accent)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("Adjust to scale every ingredient")
                        .font(.caption)
                        .foregroundStyle(MiseTheme.textSecondary)
                }
            }
            Spacer()
            HStack(spacing: 4) {
                stepButton("minus", enabled: scaledServings > 1) {
                    if scaledServings > 1 { scaledServings -= 1 }
                }
                Text("\(scaledServings)")
                    .font(.system(size: 17, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isScaled ? MiseTheme.accent : MiseTheme.textPrimary)
                    .frame(minWidth: 34)
                stepButton("plus", enabled: scaledServings < 99) {
                    if scaledServings < 99 { scaledServings += 1 }
                }
            }
            .padding(4)
            .background(MiseTheme.background, in: Capsule())
            .overlay(Capsule().stroke(MiseTheme.border, lineWidth: 1))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(isScaled ? MiseTheme.accent.opacity(0.08) : MiseTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius, style: .continuous))
        .animation(.easeInOut(duration: 0.2), value: isScaled)
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(enabled ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.3))
                .frame(width: 34, height: 34)
                .background(enabled ? MiseTheme.accent.opacity(0.12) : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func ingredientGroupCard(_ group: SectionGroup<Ingredient>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = group.section {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MiseTheme.textSecondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
            }
            ForEach(group.items) { ing in
                HStack {
                    Text(QuantityFormatter.amount(quantity: ing.quantity, unit: ing.unit, system: unitSystem))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MiseTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 80, alignment: .leading)
                    Text(ing.name)
                        .font(.subheadline)
                        .foregroundStyle(MiseTheme.textPrimary)
                    Spacer()
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)

                if ing.id != group.items.last?.id {
                    Divider().padding(.leading, 14)
                }
            }
        }
        .background(MiseTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius, style: .continuous))
    }

    // MARK: - Steps

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            methodHeader
            methodContents
        }
    }

    private var methodHeader: some View {
        Text("Method")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(MiseTheme.textPrimary)
    }

    private var methodContents: some View {
        let groups = groupBySection(vm.recipe.steps) { $0.section }
        return Group {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    stepGroup(group)
                }
            }
        }
    }

    private func stepGroup(_ group: SectionGroup<Step>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let title = group.section {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MiseTheme.textSecondary)
            }
            // Numbering restarts within each section so a grouped recipe reads
            // like a small set of sub-recipes ("For the dressing: 1, 2, 3").
            ForEach(Array(group.items.enumerated()), id: \.element.id) { i, step in
                HStack(alignment: .top, spacing: 14) {
                    Text("\(i + 1)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(MiseTheme.accent)
                        .clipShape(Circle())
                    Text(step.text)
                        .font(.subheadline)
                        .foregroundStyle(MiseTheme.textPrimary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
