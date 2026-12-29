import SwiftUI
import PhotosUI
import UIKit

struct RecipeEditView: View {

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var categoryVM: CategoryViewModel
    @State private var recipe: Recipe
    @State private var quantityDrafts: [Ingredient.ID: QuantityDraft] = [:]
    @State private var selectedPhoto: PhotosPickerItem? = nil
    @State private var pickedImageURL: URL? = nil  // temp file from picker
    @State private var showCamera = false
    @State private var showLibraryPicker = false
    @State private var newTag: String = ""
    let onSave: (Recipe) -> Void

    init(recipe: Recipe, onSave: @escaping (Recipe) -> Void) {
        _recipe = State(initialValue: recipe)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Photo") {
                    photoSection
                }

                Section("Details") {
                    TextField("Title", text: $recipe.title)
                    TextField("Description", text: Binding(
                        get: { recipe.description ?? "" },
                        set: { recipe.description = $0.isEmpty ? nil : $0 }
                    ), axis: .vertical)
                    .lineLimit(2...4)

                    Stepper("Servings: \(recipe.servings)", value: $recipe.servings, in: 1...100)

                    Picker("Category", selection: $recipe.categoryID) {
                        Text("None").tag(String?.none)
                        ForEach(categoryVM.categories) { cat in
                            Text("\(cat.icon) \(cat.name)").tag(Optional(cat.id))
                        }
                    }
                }

                Section("Tags") {
                    if !recipe.tags.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach(recipe.tags, id: \.self) { tag in
                                HStack(spacing: 4) {
                                    Text(tag).font(.subheadline)
                                    Button {
                                        recipe.tags.removeAll { $0 == tag }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    HStack {
                        TextField("Add a tag", text: $newTag)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit(addTag)
                        Button("Add", action: addTag)
                            .disabled(normalizedNewTag.isEmpty)
                    }
                }

                Section("Ingredients") {
                    ForEach($recipe.ingredients) { $ing in
                        IngredientRow(ingredient: $ing, quantityDraft: $quantityDrafts[ing.id])
                    }
                    .onDelete { offsets in
                        for index in offsets { quantityDrafts[recipe.ingredients[index].id] = nil }
                        recipe.ingredients.remove(atOffsets: offsets)
                    }
                    .onMove { recipe.ingredients.move(fromOffsets: $0, toOffset: $1) }

                    Button("Add ingredient") {
                        // Inherit the previous row's section so the user stays
                        // inside the current component (e.g. "For the dressing")
                        // without an explicit section-picker UI.
                        let prevSection = recipe.ingredients.last?.section
                        recipe.ingredients.append(
                            Ingredient(name: "", quantity: 1, unit: "", section: prevSection)
                        )
                    }
                }

                Section("Steps") {
                    ForEach(Array(recipe.steps.indices), id: \.self) { i in
                        TextField("Step \(i + 1)", text: $recipe.steps[i].text, axis: .vertical)
                            .lineLimit(2...5)
                    }
                    .onDelete { recipe.steps.remove(atOffsets: $0) }
                    .onMove { recipe.steps.move(fromOffsets: $0, toOffset: $1) }

                    Button("Add step") {
                        let prevSection = recipe.steps.last?.section
                        recipe.steps.append(Step(text: "", section: prevSection))
                    }
                }

                Section("Source") {
                    TextField("Instagram, TikTok, or website URL", text: Binding(
                        get: { recipe.sourceURL ?? "" },
                        set: { recipe.sourceURL = $0.isEmpty ? nil : $0 }
                    ))
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle(recipe.title.isEmpty ? "New Recipe" : recipe.title)
            .navigationBarTitleDisplayMode(.inline)
            .miseAdaptiveToolbar()
            .miseToolbar {
                ToolbarItem(placement: .cancellationAction) {
                    MiseToolbarButton(title: "Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    MiseToolbarButton(title: "Save", systemImage: "checkmark") {
                        var toSave = recipe
                        if let picked = pickedImageURL {
                            toSave.imageAssetURL = picked
                            toSave.imageRevision = nil
                            toSave.imageURL = nil  // clear remote URL, use local asset
                        }
                        onSave(toSave)
                        dismiss()
                    }
                    .disabled(recipe.title.isEmpty || quantityDrafts.values.contains { $0.value == nil })
                }
            }
            .toolbar {
                ToolbarItem(placement: .keyboard) {
                    EditButton()
                }
            }
            .onChange(of: selectedPhoto) { _, item in
                Task { await loadPhoto(item) }
            }
        }
    }

    // MARK: - Tags

    private var normalizedNewTag: String {
        newTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func addTag() {
        let tag = normalizedNewTag
        guard !tag.isEmpty, !recipe.tags.contains(tag) else { newTag = ""; return }
        recipe.tags.append(tag)
        newTag = ""
    }

    // MARK: - Photo section

    @ViewBuilder
    private var photoSection: some View {
        let displayURL = pickedImageURL ?? recipe.imageAssetURL ?? recipe.imageURL.flatMap(URL.init)
        VStack(spacing: 8) {
            if let url = displayURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ProgressView()
                }
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Menu {
                // Hidden on devices without a camera (and the simulator) so the
                // option never fails silently when tapped.
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                }
                Button {
                    showLibraryPicker = true
                } label: {
                    Label("Choose from Library", systemImage: "photo.on.rectangle")
                }
                if displayURL != nil {
                    Button(role: .destructive, action: removePhoto) {
                        Label("Remove Photo", systemImage: "trash")
                    }
                }
            } label: {
                Label(displayURL == nil ? "Add Photo" : "Change Photo", systemImage: "photo")
            }
        }
        .photosPicker(isPresented: $showLibraryPicker, selection: $selectedPhoto, matching: .images)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { url in
                if let url { pickedImageURL = url }
            }
            .ignoresSafeArea()
        }
    }

    /// Clears every image field and flags the removal so the save path wipes the
    /// CKAsset server-side (a nil `imageAssetURL` alone reads as "no change").
    private func removePhoto() {
        selectedPhoto = nil
        pickedImageURL = nil
        recipe.imageAssetURL = nil
        recipe.imageRevision = nil
        recipe.imageURL = nil
        recipe.imageRemoved = true
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        // Write to Application Support, not temp dir. Temp files (and CKAsset Caches
        // entries) can be purged by iOS at any time, so they aren't safe to use as
        // the canonical local copy of a saved recipe's image.
        let dest = LocalImageStore.urlForNewImage()
        try? data.write(to: dest)
        pickedImageURL = dest
    }
}

private struct QuantityDraft {
    let text: String
    let value: Double?
}

private struct IngredientRow: View {
    @Binding var ingredient: Ingredient
    @Binding var quantityDraft: QuantityDraft?
    @FocusState private var editingQuantity: Bool

    // Keep the user's spelling until focus leaves, but update the recipe on
    // every valid edit so Save also works with the keyboard still open.
    private var quantityText: Binding<String> {
        Binding(
            get: { quantityDraft?.text ?? QuantityFormatter.fractionString(ingredient.quantity) },
            set: { text in
                let value = QuantityFormatter.parseQuantity(text)
                quantityDraft = QuantityDraft(text: text, value: value)
                if let value { ingredient.quantity = value }
            }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Qty", text: quantityText)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .focused($editingQuantity)
                .onSubmit { editingQuantity = false }
                .onChange(of: editingQuantity) { _, focused in
                    if !focused, quantityDraft?.value != nil { quantityDraft = nil }
                }
                .frame(width: 60)
            if !editingQuantity, let quantityDraft, quantityDraft.value == nil {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .accessibilityLabel("Invalid quantity")
            }
            TextField("Unit", text: $ingredient.unit)
                .frame(width: 60)
            TextField("Name", text: $ingredient.name)
        }
    }
}
