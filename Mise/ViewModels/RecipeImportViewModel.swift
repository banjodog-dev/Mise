import Foundation
import Combine

enum ImportState {
    case idle
    case importing
    case success(Recipe, String)   // recipe + source tier
    case failure(String)
}

@MainActor
final class RecipeImportViewModel: ObservableObject {

    @Published var urlText: String = ""
    @Published var state: ImportState = .idle

    private let importService: ImportService

    init(importService: ImportService? = nil) {
        self.importService = importService ?? ImportService()
    }

    var isImporting: Bool {
        if case .importing = state { return true }
        return false
    }

    func importRecipe() async {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = RecipeURL.normalize(trimmed) else {
            state = .failure("Paste a recipe website link starting with http:// or https://.")
            return
        }
        urlText = url.absoluteString

        state = .importing
        do {
            let (recipe, source) = try await importService.importRecipe(from: url.absoluteString)
            state = .success(recipe, source)
        } catch {
            state = .failure(error.localizedDescription)
        }
    }

    func reset() {
        urlText = ""
        state = .idle
    }
}
