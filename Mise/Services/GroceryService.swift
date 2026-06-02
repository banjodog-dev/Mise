import Foundation

/// Client for the backend's AI grocery categoriser (`/api/categorize-groceries`).
final class GroceryService {

    static let baseURL = ProcessInfo.processInfo.environment["MISE_API_URL"]
        ?? "https://mise-vert.vercel.app"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            let name: String
            let section: String
        }
        let items: [Item]
    }

    /// Sends item names to the backend and returns a lowercased-name → section
    /// map. Names the categoriser doesn't return are simply absent.
    func categorize(_ names: [String]) async throws -> [String: GrocerySection] {
        guard !names.isEmpty,
              let url = URL(string: "\(Self.baseURL)/api/categorize-groceries") else {
            return [:]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 35
        request.httpBody = try JSONEncoder().encode(["items": names])

        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(Response.self, from: data)
        var result: [String: GrocerySection] = [:]
        for item in decoded.items {
            result[item.name.lowercased()] = GrocerySection(rawValue: item.section) ?? .other
        }
        return result
    }
}
