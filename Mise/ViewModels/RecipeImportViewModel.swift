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

    @Published var urlText: String = "" {
        didSet {
            // A previous result belongs only to the link that produced it.
            guard oldValue != urlText else { return }
            switch state {
            case .success, .failure: state = .idle
            case .idle, .importing: break
            }
        }
    }
    @Published var state: ImportState = .idle

    private static let invalidLink = ImportState.failure("Paste a recipe website link starting with http:// or https://.")
    private let importService: ImportService

    init(importService: ImportService? = nil) {
        self.importService = importService ?? ImportService()
    }

    var isImporting: Bool {
        if case .importing = state { return true }
        return false
    }

    var urlFieldIsEmpty: Bool {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func pasteLinks(_ items: [String]) {
        guard urlFieldIsEmpty, !isImporting else { return }
        for item in items {
            if let url = RecipeURL.normalize(item, allowBareDomain: false) {
                urlText = url.absoluteString
                return
            }
        }
        state = Self.invalidLink
    }

    func importRecipe() async {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let url = RecipeURL.normalize(trimmed) else {
            state = Self.invalidLink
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
