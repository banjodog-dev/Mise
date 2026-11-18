import SwiftUI
import CloudKit

/// Presented inside the Share Extension. Calls the Vercel backend directly
/// (the extension has its own network access) and saves to CloudKit.
struct ShareImportView: View {

    let sourceURL: String
    let onDone: () -> Void
    let onCancel: () -> Void

    @State private var state: ShareImportState = .importing
    @State private var recipe: Recipe? = nil
    @State private var categories: [Category] = []
    @State private var selectedCategoryID: String? = nil
    @State private var editedTags: [String] = []

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .importing:
                    importingView

                case .success(let r):
                    successView(r)

                case .failure(let msg):
                    failureView(msg)

                case .saving:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Saving to your library…")
                            .foregroundStyle(.secondary)
                    }

                case .saved:
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.green)
                        Text("Saved to Mise!")
                            .font(.headline)
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            onDone()
                        }
                    }
                }
            }
            .padding()
            .navigationTitle("Mise — Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
            .task {
                async let categoriesTask: Void = loadCategories()
                await runImport()
                await categoriesTask
            }
        }
    }

    // MARK: - Sub-views

    private var importingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.5)
            Text("Extracting recipe…")
                .font(.headline)
            Text("This can take up to 60 seconds for video posts.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func successView(_ recipe: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Recipe found!", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 6) {
                Text(recipe.title).font(.title3.bold())
                Text("\(recipe.servings) serving\(recipe.servings == 1 ? "" : "s") · \(recipe.ingredients.count) ingredients")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !categories.isEmpty {
                Menu {
                    Button {
                        selectedCategoryID = nil
                    } label: {
                        if selectedCategoryID == nil {
                            Label("No category", systemImage: "checkmark")
                        } else {
                            Text("No category")
                        }
                    }
                    ForEach(categories) { cat in
                        Button {
                            selectedCategoryID = cat.id
                        } label: {
                            if selectedCategoryID == cat.id {
                                Label("\(cat.icon) \(cat.name)", systemImage: "checkmark")
                            } else {
                                Text("\(cat.icon) \(cat.name)")
                            }
                        }
                    }
                } label: {
                    HStack {
                        Label(selectedCategoryName, systemImage: "tag")
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }

            if !editedTags.isEmpty {
                tagsSection
            }

            Button("Save to Mise") {
                Task { await saveRecipe(recipe) }
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)
        }
    }

    /// AI-suggested tags, shown as removable chips so the user can drop any that
    /// don't fit before saving. Adding new tags happens later in the main app.
    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Tags", systemImage: "number")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(editedTags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Text(tag).font(.subheadline)
                            Button {
                                editedTags.removeAll { $0 == tag }
                            } label: {
                                Image(systemName: "xmark.circle.fill").font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.red)
            Text("Couldn't extract a recipe")
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again") {
                state = .importing
                Task { await runImport() }
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Logic

    private var selectedCategoryName: String {
        if let id = selectedCategoryID,
           let cat = categories.first(where: { $0.id == id }) {
            return "\(cat.icon) \(cat.name)"
        }
        return "No category"
    }

    private func loadCategories() async {
        let ck = CloudKitService()
        categories = (try? await ck.fetchCategories()) ?? []
    }

    private func runImport() async {
        state = .importing
        do {
            let service = ImportService()
            let (importedRecipe, _) = try await service.importRecipe(from: sourceURL)
            recipe = importedRecipe
            editedTags = importedRecipe.tags
            state = .success(importedRecipe)
        } catch {
            let hint = RecipeURL.normalize(sourceURL).map { RecipeURL.isSocial($0) ? "" : " Try pasting this link in the Mise app." } ?? ""
            state = .failure(error.localizedDescription + hint)
        }
    }

    private func saveRecipe(_ recipe: Recipe) async {
        state = .saving
        do {
            var toSave = recipe
            toSave.categoryID = selectedCategoryID
            toSave.tags = editedTags
            let ck = CloudKitService()
            try await Task.sleep(for: .milliseconds(500)) // let CK initialise
            _ = try await ck.save(toSave)
            state = .saved
        } catch {
            state = .failure(error.localizedDescription)
        }
    }
}

// MARK: - State

enum ShareImportState {
    case importing
    case success(Recipe)
    case failure(String)
    case saving
    case saved
}
