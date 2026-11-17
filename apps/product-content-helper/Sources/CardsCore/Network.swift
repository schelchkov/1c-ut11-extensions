import Foundation

public enum PublicURL {
    public static func validate(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host != "localhost", host != "metadata.google.internal",
              host.range(of: #"^[0-9.]+$"#, options: .regularExpression) == nil,
              !host.contains(":") else {
            throw CardsError.invalid("Разрешены только публичные HTTPS-адреса без логина и пароля.")
        }
    }
}

public actor HTTPClient {
    private let session: URLSession
    private var lastRequest: [String: Date] = [:]
    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 22; config.timeoutIntervalForResource = 40
        config.httpCookieAcceptPolicy = .never; config.httpShouldSetCookies = false
        config.httpAdditionalHeaders = ["User-Agent": "ProductCardsLocal/0.1 (+manual product review)"]
        session = URLSession(configuration: config)
    }
    public func data(_ url: URL, limit: Int = 4_000_000) async throws -> (Data, String) {
        try PublicURL.validate(url)
        try Task.checkCancellation()
        let host = url.host!.lowercased()
        let slot = max(lastRequest[host] ?? Date(), Date())
        lastRequest[host] = slot.addingTimeInterval(1.1)
        let wait = slot.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        var request = URLRequest(url: url); request.cachePolicy = .returnCacheDataElseLoad
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw CardsError.invalid("Некорректный ответ сайта.") }
        if let final = http.url { try PublicURL.validate(final) }
        guard (200...299).contains(http.statusCode) else {
            throw CardsError.invalid("Сайт \(host) вернул HTTP \(http.statusCode).")
        }
        guard response.expectedContentLength <= Int64(limit) else {
            throw CardsError.invalid("Размер файла превышает допустимый предел.")
        }
        var result = Data()
        for try await byte in bytes {
            result.append(byte)
            if result.count > limit { throw CardsError.invalid("Загрузка остановлена: файл слишком большой.") }
            if result.count % 65_536 == 0 { try Task.checkCancellation() }
        }
        return (result, response.mimeType ?? "")
    }
    public func text(_ url: URL) async throws -> String {
        let (data, mime) = try await data(url)
        guard mime.contains("html") || mime.contains("xml") || mime.contains("text") || mime.isEmpty else {
            throw CardsError.invalid("Адрес не содержит HTML/XML-страницу.")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CardsError.invalid("Источник использует неподдерживаемую кодировку. Укажите другую страницу.")
        }
        return text
    }
}

public struct SourceSite: Sendable {
    public let brand: String
    public let root: String
    public let seeds: [String]
    public func isProductPage(_ url: URL) -> Bool {
        switch brand {
        case "lavr": return url.path.hasPrefix("/production/")
        case "teboil", "sintec": return url.path.hasPrefix("/catalog/") && !url.path.contains("/category/")
        case "вмп-авто": return url.path.hasPrefix("/shop/")
        default: return url.path.split(separator: "/").count == 1
        }
    }
    public static let all = [
        SourceSite(brand: "ravenol", root: "https://catalog.ravenol.ru", seeds: [
            "/motornoe-maslo-ravenol-fo-5w-30/", "/motornoe-maslo-ravenol-fds-5w-30/"]),
        SourceSite(brand: "teboil", root: "https://teboil.ru", seeds: ["/catalog/teboil-gold-fe-0w-20/"]),
        SourceSite(brand: "sintec", root: "https://sinteclubricants.ru", seeds: ["/catalog/antifrizy/sintec_multifreeze/"]),
        SourceSite(brand: "lavr", root: "https://lavr.ru", seeds: [
            "/production/dvigatel-i-sistemy-avtomobilya/sistema-vpryska/promyvka-inzhektornykh-sistem-lavr-ml101-1000ml/"]),
        SourceSite(brand: "вмп-авто", root: "https://smazka.ru", seeds: ["/shop/mc-1000/"])
    ]
}

public actor SourceFinder {
    public let client: HTTPClient
    private var indexes: [String: [URL]] = [:]
    private let cache: URL
    public init(cache: URL, client: HTTPClient = HTTPClient()) {
        self.cache = cache; self.client = client
    }
    public func find(_ product: Product) async throws -> [URL] {
        guard let site = SourceSite.all.first(where: { $0.brand == product.brand.folded }) else {
            throw CardsError.invalid("Для бренда \(product.brand.isEmpty ? "без названия" : product.brand) автоматический источник пока не настроен. Откройте поиск или укажите страницу.")
        }
        let urls = try await index(site).filter { site.isProductPage($0) }
        var ranked: [(url: URL, score: Int)] = []
        for url in urls {
            let score = Identity.score(product: product, url: url) + (site.seeds.contains(url.path) ? 1 : 0)
            if score >= 6 { ranked.append((url: url, score: score)) }
        }
        ranked.sort { a, b in
            if a.score == b.score { return a.url.absoluteString < b.url.absoluteString }
            return a.score > b.score
        }
        return ranked.prefix(4).map { $0.url }
    }
    public func candidate(_ url: URL, product: Product) async throws -> Candidate {
        try await checkRobots(url)
        return try HTML.candidate(from: await client.text(url), url: url, product: product)
    }
    private func checkRobots(_ url: URL) async throws {
        guard let root = URL(string: "/", relativeTo: url)?.absoluteURL,
              let robotsURL = URL(string: "robots.txt", relativeTo: root)?.absoluteURL else { return }
        let file = cache.appendingPathComponent(Digest.hex(Data(robotsURL.absoluteString.utf8)) + ".robots")
        var robots: String
        if let data = try? Data(contentsOf: file), let cached = String(data: data, encoding: .utf8) { robots = cached }
        else {
            do { robots = try await client.text(robotsURL) }
            catch {
                if error.localizedDescription.contains("HTTP 404") { robots = "" }
                else { throw error }
            }
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try Data(robots.utf8).write(to: file, options: .atomic)
        }
        var applies = false
        for raw in robots.components(separatedBy: .newlines) {
            let line = raw.components(separatedBy: "#").first!.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("user-agent:") {
                let value = line.dropFirst(11).trimmingCharacters(in: .whitespaces).lowercased()
                applies = value == "*" || value.contains("productcards")
            }
            if applies && line.lowercased().hasPrefix("disallow:") {
                let path = line.dropFirst(9).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty && !path.contains("*") && url.path.hasPrefix(path) {
                    throw CardsError.invalid("Источник ограничивает автоматическое чтение этого раздела. Используйте ручной подбор.")
                }
            }
        }
    }
    private func index(_ site: SourceSite) async throws -> [URL] {
        if let result = indexes[site.root] { return result }
        let file = cache.appendingPathComponent(Digest.hex(Data(site.root.utf8)) + ".json")
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < 7 * 24 * 3600,
           let data = try? Data(contentsOf: file), let strings = try? JSONDecoder().decode([String].self, from: data),
           strings.count > site.seeds.count {
            let result = strings.compactMap(URL.init(string:)); indexes[site.root] = result; return result
        }
        var result = site.seeds.compactMap { URL(string: site.root + $0) }
        var queue = [URL(string: site.root + "/sitemap.xml")!]
        var visited = Set<String>(); var failures: [String] = []
        while !queue.isEmpty && visited.count < 8 && result.count < 20_000 {
            let url = queue.removeFirst()
            if !visited.insert(url.absoluteString).inserted { continue }
            do {
                try await checkRobots(url)
                let xml = try await client.text(url)
                for loc in xml.matches(#"(?is)<loc\b[^>]*>.*?</loc>"#) {
                    let text = HTML.plain(loc)
                    guard let found = URL(string: text), found.host == URL(string: site.root)?.host else { continue }
                    if found.path.hasSuffix(".xml") { queue.append(found) }
                    else if !found.path.hasSuffix(".jpg") && !found.path.hasSuffix(".png") { result.append(found) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append(error.localizedDescription) }
        }
        // Curated public pages remain useful when sitemap access is unavailable.
        if result.isEmpty { throw CardsError.invalid(failures.joined(separator: "\n")) }
        result = Array(Set(result)).sorted { $0.absoluteString < $1.absoluteString }
        indexes[site.root] = result
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        if result.count > site.seeds.count && failures.isEmpty {
            try JSONEncoder().encode(result.map(\.absoluteString)).write(to: file, options: .atomic)
        }
        return result
    }
}
