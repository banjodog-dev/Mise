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

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @EnvironmentObject var groceryVM: GroceryViewModel
    @EnvironmentObject var mealPlanVM: MealPlanViewModel
    @StateObject private var vm: RecipeDetailViewModel
    @State private var showEdit = false
    @State private var showShare = false
    @State private var shareItems: [Any] = []
    @State private var addedToList = false
    @State private var addedToPlan = false
    @State private var showCookMode = false
    @State private var scaledServings: Int
    @State private var isFetchingImage = false
    @State private var fetchImageError: String? = nil
    private let importService = ImportService()
    @Environment(\.dismiss) private var dismiss

    init(recipe: Recipe) {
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
                    .padding(20)
                }
            }
            .ignoresSafeArea(edges: .top)

            // Floating nav bar — real glass to match the recipe-card badges
            // and toolbar capsules. Never tint the glass body; the glyph
            // carries the colour.
            HStack {
                Button {
                    dismiss()
                } label: {
                    floatingNavIcon("chevron.left")
                }
                Spacer()
                detailActionPill
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .navigationBarHidden(true)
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
        .fullScreenCover(isPresented: $showCookMode) {
            CookModeView(recipe: cookingRecipe)
        }
        .onChange(of: vm.recipe.servings) { _, newValue in
            // Editing the recipe's own serving count rebases the scaler.
            scaledServings = max(newValue, 1)
        }
    }

    private func floatingNavIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(MiseTheme.textPrimary)
            .frame(width: 38, height: 38)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    // Share + Edit share one glass capsule — the two-button pill vocabulary the
    // library header uses (LibraryView.headerButtons). The glass body stays
    // untinted; the glyphs carry the colour.
    private var detailActionPill: some View {
        HStack(spacing: 0) {
            Button(action: presentShare) {
                pillIcon("square.and.arrow.up")
            }
            .buttonStyle(.plain)

            Button {
                showEdit = true
            } label: {
                pillIcon("square.and.pencil")
            }
            .buttonStyle(.plain)
        }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func pillIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(MiseTheme.textPrimary)
            .frame(width: 38, height: 38)
            .contentShape(Rectangle())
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

    @ViewBuilder
    private var heroImage: some View {
        if let url = imageURL {
            let hero = RecipeImage(url: url, fallbackURL: vm.recipe.imageURL.flatMap(URL.init),
                                   revision: vm.recipe.imageRevision, targetSize: 430, iconSize: 48)
                .frame(maxWidth: .infinity)
                .frame(height: 300)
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
                .frame(height: 220)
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
            showCookMode = true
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
        let groups = groupBySection(scaledIngredients) { $0.section }
        return VStack(alignment: .leading, spacing: 12) {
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

            if !vm.recipe.ingredients.isEmpty {
                servingsScaler
            }

            VStack(spacing: 16) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    ingredientGroupCard(group)
                }
            }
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
                    Text("\(formatQty(ing.quantity)) \(ing.unit)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MiseTheme.textSecondary)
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
        let groups = groupBySection(vm.recipe.steps) { $0.section }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Method")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(MiseTheme.textPrimary)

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

    private func formatQty(_ q: Double) -> String {
        if q.truncatingRemainder(dividingBy: 1) == 0 { return "\(Int(q))" }
        // Round scaled amounts to 2 decimals, then drop trailing zeros.
        return String(format: "%g", (q * 100).rounded() / 100)
    }
}
