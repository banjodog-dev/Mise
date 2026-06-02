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

    init(importService: ImportService = ImportService()) {
        self.importService = importService
    }

    var isImporting: Bool {
        if case .importing = state { return true }
        return false
    }

    func importRecipe() async {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        state = .importing
        do {
            let (recipe, source) = try await importService.importRecipe(from: trimmed)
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
