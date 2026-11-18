import Foundation

/// One input rule for pasted links, shared text, and service callers.
enum RecipeURL {
    static func normalize(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Extract the first HTTP link or bare domain, including links inside prose.
        let patterns = [#"https?://[^\s<>\"\u0000-\u001f]+"#,
                        #"(?i)(?<![@\w/:])(?:www\.)?[a-z0-9](?:[a-z0-9-]*\.)+[a-z]{2,}(?::\d+)?(?:[/?#][^\s<>\"]*)?"#]
        let ranges = patterns.compactMap { trimmed.range(of: $0, options: [.regularExpression, .caseInsensitive]) }
            .sorted { $0.lowerBound < $1.lowerBound }
        for range in ranges {
            var candidate = String(trimmed[range])
            while let last = candidate.last, ".,;!?>\"'".contains(last) { candidate.removeLast() }
            while candidate.last == ")", candidate.filter({ $0 == ")" }).count > candidate.filter({ $0 == "(" }).count { candidate.removeLast() }
            while candidate.last == "]", candidate.filter({ $0 == "]" }).count > candidate.filter({ $0 == "[" }).count { candidate.removeLast() }
            if !candidate.lowercased().hasPrefix("http://") && !candidate.lowercased().hasPrefix("https://") {
                candidate = "https://" + candidate
            }
            guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { continue }
            return url
        }
        return nil
    }

    static func isSocial(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return ["instagram.com", "tiktok.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
