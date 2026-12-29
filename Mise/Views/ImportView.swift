import SwiftUI
import UIKit

struct ImportView: View {

    @EnvironmentObject var libraryVM: RecipeLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = RecipeImportViewModel()
    @State private var importedRecipe: Recipe?
    @State private var copiedLink: CopiedLink?

    private enum CopiedLink { case url, text }

    private var urlFieldIsEmpty: Bool {
        vm.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var shouldCheckClipboard: Bool {
        scenePhase == .active && importedRecipe == nil && urlFieldIsEmpty
    }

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

                        if urlFieldIsEmpty {
                            pasteButton.labelStyle(.iconOnly)
                        } else {
                            Button { vm.urlText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .task(id: shouldCheckClipboard) {
                        copiedLink = nil
                        if shouldCheckClipboard { await checkClipboard() }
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
                .disabled(urlFieldIsEmpty || vm.isImporting)

                // State feedback
                switch vm.state {
                case .idle:
                    EmptyView()

                case .importing:
                    VStack(spacing: 8) {
                        Text("Finding recipe…")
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
            .miseAdaptiveToolbar()
            .miseToolbar {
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

    @ViewBuilder
    private var pasteButton: some View {
        switch copiedLink {
        case .url:
            PasteButton(payloadType: URL.self) { urls in
                if let url = urls.first { pasteLink(url.absoluteString) }
            }
        case .text:
            PasteButton(payloadType: String.self) { strings in
                if let text = strings.first { pasteLink(text) }
            }
        case nil:
            EmptyView()
        }
    }

    private func checkClipboard() async {
        // Even detectedValues can prompt for paste permission. Only inspect
        // metadata until the system paste button delivers the content.
        let pasteboard = UIPasteboard.general
        if pasteboard.hasURLs {
            copiedLink = .url
        } else if let matches = try? await pasteboard.detectedPatterns(for: [\.probableWebURL, \.links]),
                  !matches.isEmpty, !Task.isCancelled {
            copiedLink = .text
        }
    }

    private func pasteLink(_ text: String) {
        guard urlFieldIsEmpty, let url = RecipeURL.normalize(text, allowBareDomain: false) else { return }
        vm.urlText = url.absoluteString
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
