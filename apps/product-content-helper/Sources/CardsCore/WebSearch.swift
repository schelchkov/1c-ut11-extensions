import Foundation

public struct SearchHit: Codable {
    public var url: String
    public var title: String
    public var snippet: String
    public init(url: String, title: String, snippet: String = "") {
        self.url = url; self.title = title; self.snippet = snippet
    }
    public func score(for product: Product) -> Int {
        var score = 0
        if SKU.contains(product.article, in: title) { score += 100 }
        if SKU.contains(product.article, in: URL(string: url)?.path ?? "") { score += 70 }
        if SKU.contains(product.article, in: snippet) { score += 20 }
        if BrandIdentity.matches(product.brand, in: title) { score += 30 }
        if BrandIdentity.matches(product.brand, in: snippet) { score += 5 }
        let words = Set(title.folded.matches(#"[\p{L}\p{N}]+"#))
        score += Identity.tokens(product.name, brand: product.brand).filter { words.contains($0) }.count * 3
        return score
    }
    public func isPlausible(for product: Product) -> Bool {
        let branded = BrandIdentity.matches(product.brand, in: title + " " + snippet) ||
            BrandIdentity.matches(product.brand, in: URL(string: url)?.host ?? "")
        if !product.brand.isBlank, SKU.normalized(product.article).count <= 5, !branded { return false }
        if SKU.contains(product.article, in: title) || SKU.contains(product.article, in: snippet) ||
            SKU.contains(product.article, in: URL(string: url)?.path ?? "") { return true }
        return hasModelEvidence(for: product)
    }
    private func hasModelEvidence(for product: Product) -> Bool {
        let words = Set(title.folded.matches(#"[\p{L}\p{N}]+"#))
        let model = Identity.tokens(product.name, brand: product.brand)
        let matched = model.filter { words.contains($0) }
        return matched.count >= 2 && (product.brand.isBlank || BrandIdentity.matches(product.brand, in: title))
    }
    public func hasDirectEvidence(for product: Product) -> Bool {
        SKU.contains(product.article, in: title) || SKU.contains(product.article, in: URL(string: url)?.path ?? "") ||
            hasModelEvidence(for: product)
    }
}

public enum SearchQuery {
    public static func googleImagesURL(for product: Product) -> URL? {
        let query = [product.brand, product.article, product.name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "www.google.com"
        parts.path = "/search"
        parts.queryItems = [
            URLQueryItem(name: "udm", value: "2"),
            URLQueryItem(name: "q", value: query)
        ]
        // Google reads an unescaped plus as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    public static func make(for product: Product) -> [String] {
        let clean = product.name.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var queries: [String] = []
        if !product.article.isBlank {
            queries.append("\(product.brand) \(product.article)".trimmingCharacters(in: .whitespaces))
            if SKU.normalized(product.article).count >= 6 { queries.append(product.article) }
            if let spelling = clean.matches(#"[\p{L}]{1,12}[-_./]?\d[\p{L}\p{N}_./-]*"#)
                .first(where: { SKU.equal($0, product.article) && $0 != product.article }) {
                queries.append("\(product.brand) \(spelling)".trimmingCharacters(in: .whitespaces))
            }
        }
        if !clean.isBlank { queries.append(clean) }
        var seen = Set<String>()
        return queries.map { String($0.prefix(180)) }.filter { seen.insert($0).inserted }
    }
}

public actor WebSearch {
    private let client: HTTPClient
    private let cache: URL
    private struct Cached: Codable { var query: String; var hits: [SearchHit] }
    public init(cache: URL, client: HTTPClient = HTTPClient(timeout: 12)) {
        self.cache = cache; self.client = client
    }
    public static func parse(_ data: Data) throws -> [SearchHit] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["engine_fallback"] as? Bool != true,
              object["ok"] as? Bool != false,
              let rows = object["results"] as? [[String: Any]] else {
            throw CardsError.invalid("Поисковый сервис не вернул список товарных страниц.")
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let address = row["url"] as? String,
                  var components = URLComponents(string: address) else { return nil }
            if components.scheme == "http" {
                components.scheme = "https"
                if components.port == 80 { components.port = nil }
            }
            components.fragment = nil
            components.queryItems = components.queryItems?.filter {
                !$0.name.lowercased().hasPrefix("utm_") && !["gclid", "fbclid"].contains($0.name.lowercased())
            }
            if components.queryItems?.isEmpty == true { components.query = nil }
            guard let url = components.url, (try? PublicURL.validate(url)) != nil,
                  !["pdf", "zip", "xls", "xlsx", "jpg", "jpeg", "png", "webp", "gif"].contains(url.pathExtension.lowercased()),
                  seen.insert(url.absoluteString).inserted else { return nil }
            let title = HTML.plain(row["title"] as? String ?? "")
            guard !title.isBlank else { return nil }
            return SearchHit(url: url.absoluteString, title: title,
                             snippet: HTML.plain((row["snippet"] ?? row["description"]) as? String ?? ""))
        }
    }
    public func results(query: String, russianOnly: Bool = true) async throws -> [SearchHit] {
        let key = query + (russianOnly ? "|ru" : "|all")
        let file = cache.appendingPathComponent(Digest.hex(Data(key.utf8)) + ".search-v2.json")
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < 7 * 24 * 3600,
           let data = try? Data(contentsOf: file), let saved = try? JSONCodec.decode(Cached.self, from: data),
           saved.query == query {
            return saved.hits.filter {
                guard let url = URL(string: $0.url), (try? PublicURL.validate(url)) != nil else { return false }
                return true
            }
        }
        await client.setMinimumDelay(1.1, host: "freeserp.ai")
        var components = URLComponents(string: "https://freeserp.ai/api.php")!
        components.queryItems = [URLQueryItem(name: "index", value: "web"), URLQueryItem(name: "q", value: query),
                                URLQueryItem(name: "size", value: "20"),
                                URLQueryItem(name: "ranking", value: "bm25")]
        if russianOnly { components.queryItems?.append(URLQueryItem(name: "lang", value: "ru")) }
        let (data, _) = try await client.data(components.url!, limit: 2_000_000)
        let hits = try Self.parse(data)
        // An empty or unavailable search is never cached for a week.
        if !hits.isEmpty {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try JSONCodec.encode(Cached(query: query, hits: hits)).write(to: file, options: .atomic)
        }
        return hits
    }
}
