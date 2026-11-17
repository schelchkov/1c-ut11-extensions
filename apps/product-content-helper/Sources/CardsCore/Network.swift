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
    private var delays: [String: Double] = [:]
    public func setMinimumDelay(_ delay: Double, host: String) {
        delays[host] = max(1.1, delay)
    }
    public init(timeout: TimeInterval = 22) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout; config.timeoutIntervalForResource = max(timeout, timeout * 1.8)
        config.httpCookieAcceptPolicy = .never; config.httpShouldSetCookies = false
        config.httpAdditionalHeaders = ["User-Agent": "ProductCardsLocal/0.3 (+manual product review)",
                                        "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.5"]
        session = URLSession(configuration: config)
    }
    public func data(_ url: URL, limit: Int = 4_000_000) async throws -> (Data, String) {
        try PublicURL.validate(url)
        try Task.checkCancellation()
        let host = url.host!.lowercased()
        // A cancelled selection must not reserve a future request slot.
        // Recheck after each suspension because the actor can serve another page.
        while let previous = lastRequest[host] {
            let wait = previous.addingTimeInterval(delays[host] ?? 1.1).timeIntervalSinceNow
            if wait <= 0 { break }
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        lastRequest[host] = Date()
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
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) else {
            throw CardsError.invalid("Источник использует неподдерживаемую кодировку. Укажите другую страницу.")
        }
        return text
    }
}

public struct SourceSite: Sendable {
    public let brand: String
    public let root: String
    public let seeds: [String]
    public var searchPath: String? = nil
    public var textIndexPath: String? = nil
    public var entryPaths: [String] = []
    public func matchesBrand(_ value: String) -> Bool { brand.compactIdentifier == value.compactIdentifier }
    public func owns(_ url: URL) -> Bool {
        url.host?.lowercased().replacingOccurrences(of: "www.", with: "") ==
            URL(string: root)?.host?.lowercased().replacingOccurrences(of: "www.", with: "")
    }
    public func isProductPage(_ url: URL) -> Bool {
        switch brand {
        case "lavr": return url.path.hasPrefix("/production/")
        case "teboil", "sintec": return url.path.hasPrefix("/catalog/") && !url.path.contains("/category/")
        case "вмп-авто": return url.path.hasPrefix("/shop/")
        case "av steel": return !url.path.matches(#"^/catalog/\d+/\d+/?$"#).isEmpty
        case "avs": return url.path.hasPrefix("/product/")
        case "zic": return url.path.hasPrefix("/products/") && url.pathExtension.lowercased() == "html"
        case "kerry": return url.path.hasPrefix("/products/") && url.path.split(separator: "/").count == 2
        case "лукойл": return url.path.folded.contains("/products/productcard/")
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
        SourceSite(brand: "вмп-авто", root: "https://smazka.ru", seeds: ["/shop/mc-1000/"]),
        SourceSite(brand: "av steel", root: "https://avsteel.ru", seeds: [], searchPath: "/search/"),
        SourceSite(brand: "avs", root: "https://avs-auto.ru", seeds: []),
        SourceSite(brand: "zic", root: "https://zicoil.ru", seeds: ["/products/sinteticheskie/zic-x9-5W-30.html"]),
        SourceSite(brand: "kerry", root: "https://kerry.ru", seeds: [], textIndexPath: "/llms-full.txt"),
        SourceSite(brand: "лукойл", root: "https://lukoil-masla.ru", seeds: [
            "/ru/products/ProductCard/lukoil-genesis-armortech-5w-40"],
            entryPaths: ["/ru/products/ForPassengerCars/motornye-masla/genesis"])
    ]
}

public actor SourceFinder {
    public let client: HTTPClient
    private var indexes: [String: [URL]] = [:]
    private var policies: [String: RobotsPolicy] = [:]
    private var textIndexes: [String: [SourceRecord]] = [:]
    private let cache: URL
    private let webSearch: WebSearch
    public init(cache: URL, client: HTTPClient = HTTPClient()) {
        self.cache = cache; self.client = client; self.webSearch = WebSearch(cache: cache.appendingPathComponent("search"))
    }
    public func find(_ product: Product) async throws -> [URL] {
        try await recommendations(product).compactMap { URL(string: $0.url) }
    }
    public func recommendations(_ product: Product,
                                onFound: (@Sendable (Candidate) async -> Void)? = nil) async throws -> [Candidate] {
        var candidates: [Candidate] = []; var errors: [String] = []
        var seen = Set<String>()
        if let site = SourceSite.all.first(where: { $0.matchesBrand(product.brand) }) {
            do {
                for url in try await catalogURLs(product, site: site).prefix(2) {
                    try Task.checkCancellation()
                    if !seen.insert(url.absoluteString).inserted { continue }
                    var found = try await candidate(url, product: product)
                    found.match = MatchAssessment.assess(product: product, candidate: found)
                    candidates.append(found)
                    try Task.checkCancellation()
                    await onFound?(found)
                    if found.match?.canAutofill == true { break }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { errors.append(error.localizedDescription) }
        }
        // Search is available for every brand, including blank brands and those
        // without an individual catalogue adapter.
        let needsMore = candidates.first(where: { $0.match?.canAutofill == true }).map {
            ($0.manufacturer ?? "").isBlank || ($0.country ?? "").isBlank
        } ?? true
        if needsMore {
            let queries = SearchQuery.make(for: product)
            var pageBudget = 6
            func enough() -> Bool {
                let strong = candidates.filter { $0.match?.canAutofill == true }
                let complete = strong.contains { !($0.manufacturer ?? "").isBlank } &&
                    strong.contains { !($0.country ?? "").isBlank }
                return complete || strong.count >= 2
            }
            for (queryIndex, query) in queries.enumerated() {
                try Task.checkCancellation()
                if pageBudget == 0 { break }
                do {
                    let hits = try await webSearch.results(query: query, russianOnly: queryIndex == 0).sorted {
                        let a = $0.score(for: product), b = $1.score(for: product)
                        return a == b ? $0.url < $1.url : a > b
                    }
                    var attempts = 0
                    let direct = hits.filter { $0.hasDirectEvidence(for: product) }
                    let choices = direct.isEmpty && queryIndex == queries.count - 1 ? hits : direct
                    for hit in choices where hit.isPlausible(for: product) {
                        guard attempts < 4 else { break }
                        guard pageBudget > 0 else { break }
                        guard seen.insert(hit.url).inserted, let url = URL(string: hit.url) else { continue }
                        attempts += 1; pageBudget -= 1
                        do {
                            var found = try await candidate(url, product: product)
                            found.match = MatchAssessment.assess(product: product, candidate: found)
                            candidates.append(found)
                            try Task.checkCancellation()
                            await onFound?(found)
                            if enough() { break }
                        } catch is CancellationError { throw CancellationError() }
                        catch { errors.append(error.localizedDescription) }
                    }
                    if enough() { break }
                } catch is CancellationError { throw CancellationError() }
                catch { errors.append(error.localizedDescription) }
            }
        }
        if candidates.isEmpty && !errors.isEmpty {
            throw CardsError.invalid("Поиск не завершен: " + errors.prefix(2).joined(separator: " "))
        }
        // Prefer a page with a product photo when identity confidence is equal.
        return candidates.enumerated().sorted {
            let a = $0.element.displayPriority, b = $1.element.displayPriority
            return a == b ? $0.offset < $1.offset : a > b
        }.prefix(4).map(\.element)
    }
    private func catalogURLs(_ product: Product, site: SourceSite) async throws -> [URL] {
        if site.searchPath != nil {
            let found = try await search(site, product: product)
            if !found.isEmpty { return found }
        }
        if site.textIndexPath != nil {
            let records = try await textIndex(site)
            let exact = records.filter {
                !$0.article.isEmpty && $0.article.compactIdentifier == product.article.compactIdentifier
            }
            if !exact.isEmpty { return exact.compactMap { URL(string: $0.url) } }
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
        var result = try HTML.candidate(from: await cachedPublicText(url), url: url, product: product)
        if (result.brand ?? "").isBlank,
           SourceSite.all.contains(where: { $0.owns(url) && $0.matchesBrand(product.brand) }) {
            result.brand = product.brand
        }
        result.match = MatchAssessment.assess(product: product, candidate: result)
        return result
    }
    func publicText(_ url: URL) async throws -> String {
        try await checkRobots(url)
        return try await client.text(url)
    }
    func cachedPublicText(_ url: URL) async throws -> String {
        let file = cache.appendingPathComponent(Digest.hex(Data(url.absoluteString.utf8)) + ".page")
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < 24 * 3600, let text = try? String(contentsOf: file, encoding: .utf8) {
            return text
        }
        let text = try await publicText(url)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        return text
    }
    private func textIndex(_ site: SourceSite) async throws -> [SourceRecord] {
        if let known = textIndexes[site.root] { return known }
        guard let path = site.textIndexPath, let url = URL(string: site.root + path) else { return [] }
        let text = try await cachedPublicText(url)
        let result = SourceRecord.markdown(text).filter {
            guard let link = URL(string: $0.url) else { return false }
            return site.owns(link) && site.isProductPage(link)
        }
        textIndexes[site.root] = result
        return result
    }
    private func policy(_ url: URL) async throws -> RobotsPolicy {
        guard let root = URL(string: "/", relativeTo: url)?.absoluteURL,
              let robotsURL = URL(string: "robots.txt", relativeTo: root)?.absoluteURL else { return RobotsPolicy("") }
        if let known = policies[robotsURL.absoluteString] { return known }
        let file = cache.appendingPathComponent(Digest.hex(Data(robotsURL.absoluteString.utf8)) + ".robots")
        var robots: String
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(date) < 24 * 3600,
           let data = try? Data(contentsOf: file), let cached = String(data: data, encoding: .utf8) { robots = cached }
        else {
            do { robots = try await client.text(robotsURL) }
            catch {
                if error.localizedDescription.contains("HTTP 404") { robots = "" }
                else { throw error }
            }
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try Data(robots.utf8).write(to: file, options: .atomic)
        }
        let result = RobotsPolicy(robots)
        policies[robotsURL.absoluteString] = result
        if let host = url.host { await client.setMinimumDelay(result.crawlDelay, host: host) }
        return result
    }
    private func checkRobots(_ url: URL) async throws {
        guard try await policy(url).allows(url) else {
            throw CardsError.invalid("Источник ограничивает автоматическое чтение этого раздела. Используйте ручной подбор.")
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
        let base = URL(string: site.root)!
        let advertised = try await policy(base).sitemaps.compactMap(URL.init(string:)).filter(site.owns)
        var queue = advertised.isEmpty ? [URL(string: site.root + "/sitemap.xml")!] : advertised
        var visited = Set<String>(); var failures: [String] = []
        while !queue.isEmpty && visited.count < 16 && result.count < 25_000 {
            let url = queue.removeFirst()
            if !visited.insert(url.absoluteString).inserted { continue }
            do {
                try await checkRobots(url)
                let xml = try await client.text(url)
                for loc in xml.matches(#"(?is)<loc\b[^>]*>.*?</loc>"#) {
                    let text = HTML.plain(loc)
                    guard var components = URLComponents(string: text),
                          let original = components.url, site.owns(original) else { continue }
                    components.scheme = "https"
                    guard let found = components.url else { continue }
                    if found.path.hasSuffix(".xml") { queue.append(found) }
                    else if !found.path.hasSuffix(".jpg") && !found.path.hasSuffix(".png") { result.append(found) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failures.append(error.localizedDescription) }
        }
        for path in site.entryPaths {
            let url = URL(string: site.root + path)!
            try await checkRobots(url)
            let html = try await client.text(url)
            result += SourceRecord.links(in: html, base: url).compactMap { URL(string: $0.url) }
                .filter { site.owns($0) && site.isProductPage($0) }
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
