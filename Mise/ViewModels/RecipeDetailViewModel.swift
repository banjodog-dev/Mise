import Foundation
import Combine

@MainActor
final class RecipeDetailViewModel: ObservableObject {

    @Published var recipe: Recipe
    @Published var isFetchingMacros = false
    @Published var macroError: String? = nil

    private let session: URLSession
    private let baseURL: String

    init(recipe: Recipe, session: URLSession = .shared) {
        self.recipe = recipe
        self.session = session
        self.baseURL = ProcessInfo.processInfo.environment["MISE_API_URL"]
            ?? "https://mise-vert.vercel.app"
    }

    var macrosPerServing: MacroSummary? { recipe.macrosPerServing }

    /// Estimate macros via the backend (Claude). Used by the manual button when
    /// import didn't produce macros, or when the user wants to re-estimate.
    func fetchMacros() async {
        guard !recipe.ingredients.isEmpty else {
            macroError = "Add ingredients first."
            return
        }
        isFetchingMacros = true
        macroError = nil
        defer { isFetchingMacros = false }

        do {
            recipe.macrosPerServing = try await requestEstimate()
        } catch {
            macroError = error.localizedDescription
        }
    }

    // MARK: - Private

    private struct EstimateRequest: Encodable {
        let title: String
        let description: String?
        let servings: Int
        let ingredients: [Ing]
        struct Ing: Encodable { let name: String; let quantity: Double; let unit: String }
    }

    private struct EstimateResponse: Decodable {
        let macrosPerServing: Payload
        struct Payload: Decodable {
            let calories: Double
            let protein: Double
            let carbs: Double
            let fat: Double
            let source: String
        }
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    private func requestEstimate() async throws -> MacroSummary {
        guard let url = URL(string: "\(baseURL)/api/estimate-macros") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 35

        let body = EstimateRequest(
            title: recipe.title,
            description: recipe.description,
            servings: recipe.servings,
            ingredients: recipe.ingredients.map {
                .init(name: $0.name, quantity: $0.quantity, unit: $0.unit)
            }
        )
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let bodyPreview = String(data: data, encoding: .utf8)?.prefix(400) ?? ""
        guard (200..<300).contains(status) else {
            if let err = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                throw NSError(domain: "Mise.Estimate", code: status,
                              userInfo: [NSLocalizedDescriptionKey: err.error])
            }
            throw URLError(.badServerResponse)
        }
        let decoded: EstimateResponse
        do {
            decoded = try JSONDecoder().decode(EstimateResponse.self, from: data)
        } catch {
            print("[Estimate] Decode failed: \(error)\nBody: \(bodyPreview)")
            throw NSError(
                domain: "Mise.Estimate", code: 0,
                userInfo: [NSLocalizedDescriptionKey: "Decode failed: \(error.localizedDescription). Body: \(bodyPreview)"]
            )
        }
        let p = decoded.macrosPerServing
        return MacroSummary(
            calories: p.calories,
            protein: p.protein,
            carbs: p.carbs,
            fat: p.fat,
            isEstimated: p.source == "estimated"
        )
    }
}
