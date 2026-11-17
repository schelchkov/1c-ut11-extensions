import Foundation

public struct SourceRecord: Codable {
    public var url: String
    public var title: String
    public var article: String
    public var context: String?

    public static func markdown(_ text: String) -> [SourceRecord] {
        let pattern = #"(?mi)^-\s+\[([^\]]+)\]\((https://[^)]+)\):\s*артикул\s+([^;\r\n]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            func part(_ n: Int) -> String {
                Range(match.range(at: n), in: text).map { String(text[$0]) } ?? ""
            }
            return SourceRecord(url: HTML.decode(part(2)), title: HTML.plain(part(1)),
                                article: HTML.plain(part(3)))
        }
    }

    public static func links(in html: String, base: URL) -> [SourceRecord] {
        let pattern = #"(?is)<a\b[^>]*>.*?</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match in
            guard let range = Range(match.range, in: html) else { return nil }
            let anchor = String(html[range])
            guard let end = anchor.firstIndex(of: ">") else { return nil }
            let attributes = HTML.attributes(String(anchor[...end]))
            guard let href = attributes["href"], let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.scheme == "https", var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
            components.query = nil; components.fragment = nil
            guard let clean = components.url else { return nil }
            let after = String(html[range.upperBound...].prefix(1100))
            return SourceRecord(url: clean.absoluteString, title: HTML.plain(anchor),
                                article: attributes["data-article"] ?? attributes["data-sku"] ?? "",
                                context: HTML.plain(after))
        }
    }
}

extension SourceFinder {
    func search(_ site: SourceSite, product: Product) async throws -> [URL] {
        guard let path = site.searchPath, !product.article.isBlank else { return [] }
        var query = product.article
        if site.brand == "av steel", query.compactIdentifier.hasPrefix("av") {
            query = "AV-" + query.compactIdentifier.dropFirst(2)
        }
        var components = URLComponents(string: site.root + path)!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        let url = components.url!
        let html = try await cachedPublicText(url)
        var seen = Set<String>()
        return SourceRecord.links(in: html, base: url).filter { record in
            guard let link = URL(string: record.url), site.owns(link), site.isProductPage(link) else { return false }
            let evidence = record.title + " " + record.article + " " + (record.context ?? "")
            return evidence.compactIdentifier.contains(product.article.compactIdentifier) &&
                seen.insert(record.url).inserted
        }.prefix(4).compactMap { URL(string: $0.url) }
    }

}
