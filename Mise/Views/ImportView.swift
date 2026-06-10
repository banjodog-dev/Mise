import SwiftUI

struct ImportView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm = RecipeImportViewModel()
    @State private var importedRecipe: Recipe?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // URL input
                VStack(alignment: .leading, spacing: 8) {
                    Label("Recipe URL", systemImage: "link")
                        .font(.headline)
                    HStack {
                        TextField("Paste a link — Instagram, TikTok, or a recipe site", text: $vm.urlText)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(12)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                        if !vm.urlText.isEmpty {
                            Button { vm.urlText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // Import button
                Button {
                    Task { await vm.importRecipe() }
                } label: {
                    Group {
                        if vm.isImporting {
                            HStack {
                                ProgressView()
                                Text("Importing…")
                            }
                        } else {
                            Text("Import Recipe")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(vm.urlText.isEmpty || vm.isImporting)

                // State feedback
                switch vm.state {
                case .idle:
                    EmptyView()

                case .importing:
                    VStack(spacing: 8) {
                        Text("Analysing post…")
                            .foregroundStyle(.secondary)
                        Text("This can take up to 60 seconds for video posts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                case .success(let recipe, let source):
                    VStack(spacing: 12) {
                        Label("Recipe found via \(sourceName(source))", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(recipe.title)
                            .font(.headline)
                        Button("Review & Save") {
                            importedRecipe = recipe
                        }
                        .buttonStyle(.borderedProminent)
                    }

                case .failure(let message):
                    VStack(spacing: 8) {
                        Label("Import failed", systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Try again") { vm.reset() }
                            .buttonStyle(.bordered)
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Import Recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(item: $importedRecipe) { recipe in
                RecipeEditView(recipe: recipe) { saved in
                    Task {
                        await libraryVM.save(saved)
                        dismiss()
                    }
                }
            }
        }
    }

    private func sourceName(_ source: String) -> String {
        switch source {
        case "caption": return "caption"
        case "audio":   return "audio transcription"
        case "website": return "the website"
        default:        return source
        }
    }
}
