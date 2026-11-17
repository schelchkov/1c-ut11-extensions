import Foundation

public enum HTML {
    public static func decode(_ value: String) -> String {
        var result = value
        for (key, replacement) in ["&amp;": "&", "&quot;": "\"", "&#039;": "'",
                                    "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] {
            result = result.replacingOccurrences(of: key, with: replacement)
        }
        let pattern = #"&#(x[0-9a-fA-F]+|[0-9]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        for m in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let whole = Range(m.range, in: result), let part = Range(m.range(at: 1), in: result) else { continue }
            let token = String(result[part])
            let number = token.hasPrefix("x") ? UInt32(token.dropFirst(), radix: 16) : UInt32(token)
            if let number, let scalar = UnicodeScalar(number) { result.replaceSubrange(whole, with: String(scalar)) }
        }
        return result
    }
    public static func plain(_ value: String) -> String {
        var result = value.replacingOccurrences(of: #"(?is)<(script|style)\b.*?</\1>"#, with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?is)<[^>]+>"#, with: " ", options: .regularExpression)
        return decode(result).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func attributes(_ tag: String) -> [String: String] {
        let pattern = #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        var result: [String: String] = [:]
        for m in regex.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
            guard let key = Range(m.range(at: 1), in: tag) else { continue }
            let n = m.range(at: 2).location == NSNotFound ? 3 : 2
            if let range = Range(m.range(at: n), in: tag) {
                result[tag[key].lowercased()] = decode(String(tag[range]))
            }
        }
        return result
    }
    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
    public static func candidate(from html: String, url: URL, product: Product) throws -> Candidate {
        var meta: [String: String] = [:]
        for tag in html.matches(#"(?s)<meta\b[^>]*>"#) {
            let a = attributes(tag)
            if let key = a["property"] ?? a["name"], let value = a["content"] { meta[key.lowercased()] = value }
        }
        var structured: [[String: Any]] = []
        func collect(_ object: Any) {
            if let list = object as? [Any] { list.forEach(collect) }
            guard let object = object as? [String: Any] else { return }
            let types = (object["@type"] as? [String]) ?? [object["@type"] as? String ?? ""]
            if types.contains(where: { $0.lowercased() == "product" }) { structured.append(object) }
            if let graph = object["@graph"] { collect(graph) }
        }
        for block in html.matches(#"(?is)<script\b[^>]*type\s*=\s*['"]application/ld\+json['"][^>]*>.*?</script>"#) {
            if let raw = capture(#"(?is)>(.*?)</script>"#, in: block),
               let data = raw.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
                collect(object)
            }
        }
        let object = structured.first ?? [:]
        func entityName(_ value: Any?) -> String? {
            if let text = value as? String { return plain(text) }
            if let object = value as? [String: Any], let name = object["name"] as? String { return plain(name) }
            return nil
        }
        let title = plain((object["name"] as? String) ?? meta["og:title"]
                          ?? capture("<h1[^>]*>(.*?)</h1>", in: html)
                          ?? capture("<title[^>]*>(.*?)</title>", in: html) ?? "")
        guard !title.isEmpty else { throw CardsError.invalid("Страница не содержит названия товара.") }
        var imageStrings: [String] = []
        func addImages(_ value: Any?) {
            if let string = value as? String { imageStrings.append(string) }
            else if let list = value as? [Any] { list.forEach { addImages($0) } }
            else if let dict = value as? [String: Any] { addImages(dict["url"] ?? dict["contentUrl"]) }
        }
        addImages(object["image"]); addImages(meta["og:image"])
        // Gallery images are candidates, never silently selected as the product's photo.
        for tag in html.matches(#"(?s)<img\b[^>]*>"#) {
            let a = attributes(tag)
            if let src = a["data-src"] ?? a["src"] {
                let lower = src.lowercased()
                if !["logo", "banner", "icon", "pixel", ".svg", "1x1", "counter", "captcha"]
                    .contains(where: lower.contains) { imageStrings.append(src) }
            }
        }
        var seen = Set<String>()
        let images = imageStrings.compactMap { URL(string: HTML.decode($0), relativeTo: url)?.absoluteURL }
            .filter { $0.scheme == "https" && ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased())
                && seen.insert($0.absoluteString).inserted }
            .prefix(24).map(\.absoluteString)
        let pageText = plain(html)
        let rawArticle = (object["sku"] as? String) ?? (object["mpn"] as? String)
            ?? capture(#"Короткий\s+артикул:\s*([A-Za-zА-Яа-я0-9_-]+)"#, in: pageText)
            ?? capture(#"Артикул:\s*([A-Za-zА-Яа-я0-9_-]+)"#, in: pageText) ?? ""
        let article = rawArticle.contains(where: \.isNumber) ? rawArticle : ""
        let rawDescription = plain((object["description"] as? String) ?? meta["description"] ?? meta["og:description"] ?? "")
        var lines = ["Товар: \(product.name)."]
        if !product.article.isEmpty { lines.append("Артикул: \(product.article).") }
        if !rawDescription.isEmpty {
            let summary = String(rawDescription.prefix(580))
            lines.append(summary)
        }
        if product.name.folded.contains("на розлив") {
            lines.append("Продажа на розлив. Единицу продажи сверить с наименованием и учетом.")
        }
        // The manufacturer instruction for Ln2001 requires an external flushing
        // station. Preserve this restriction even when it is absent from SEO metadata.
        let manufacturerLn2001 = product.brand.folded == "lavr" &&
            article.compactIdentifier == "ln2001" && title.folded.contains("ml101") &&
            (url.host == "lavr.ru" || url.host?.hasSuffix(".lavr.ru") == true)
        if manufacturerLn2001 ||
            product.article.folded == "ln2001" && plain(html).folded.contains("не заливать в топливный бак") {
            lines.append("Не заливать в топливный бак.")
        }
        lines.append("Состояние: новый.")
        var warnings = Identity.warnings(product: product, title: title, article: article)
        if product.name.folded.contains("на розлив") {
            warnings.append("Для розлива используйте свое фото. Заводская канистра не подтверждает способ продажи.")
        }
        if rawDescription.isEmpty { warnings.append("На странице не найдено структурированное описание. Дополните текст по первоисточнику.") }
        if images.isEmpty { warnings.append("Изображения не найдены в HTML. Добавьте фото вручную.") }
        let description = lines.joined(separator: "\n")
        guard description.utf16.count <= 1024 else {
            throw CardsError.invalid("Полученное описание длиннее 1024 символов. Выберите другую страницу или подготовьте текст вручную.")
        }
        return Candidate(url: url.absoluteString, title: title, description: description,
                         article: article, images: images, warnings: warnings,
                         fetchedAt: ISO8601DateFormatter().string(from: Date()),
                         manufacturer: entityName(object["manufacturer"]),
                         country: entityName(object["countryOfOrigin"]), brand: entityName(object["brand"]))
    }
}

public enum Identity {
    private static let ignored = Set(["масло", "моторное", "трансмиссионное", "антифриз", "фильтр",
        "воздушный", "масляный", "салонный", "смазка", "очиститель", "промывка", "на", "розлив", "sae", "синтетическое"])
    public static func tokens(_ name: String, brand: String) -> [String] {
        let withoutAnalogs = name.folded.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\d{1,2}\s*[wW]\s*[- ]?\s*\d{2}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\d+(?:[.,]\d+)?\s*(?:мл|л|кг|гр|г)\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        let brandWords = Set(brand.folded.matches(#"[\p{L}\p{N}]+"#))
        return withoutAnalogs.folded.matches(#"[\p{L}\p{N}]+"#).filter {
            $0.count >= 2 && !ignored.contains($0) && !brandWords.contains($0)
                && (!$0.allSatisfy(\.isNumber) || $0.count >= 3)
        }
    }
    public static func warnings(product: Product, title: String, article: String) -> [String] {
        var result: [String] = []
        let model = tokens(product.name, brand: product.brand)
        let titleWords = Set(title.folded.matches(#"[\p{L}\p{N}]+"#))
        if !model.isEmpty && !model.allSatisfy({ titleWords.contains($0) }) {
            result.append("Не все признаки линейки совпали с заголовком источника. Сверьте модель и вязкость.")
        }
        if !article.isEmpty, !product.article.isEmpty,
           article.compactIdentifier != product.article.compactIdentifier {
            result.append("Артикул источника отличается: \(article). Проверьте фасовку и данные 1С.")
        }
        let viscosityPattern = #"\d{1,2}\s*w\s*[- ]?\s*\d{2}"#
        let localViscosity = product.name.folded.matches(viscosityPattern).map(\.compactIdentifier)
        let sourceViscosity = title.folded.matches(viscosityPattern).map(\.compactIdentifier)
        if !localViscosity.isEmpty, !sourceViscosity.isEmpty,
           Set(localViscosity).isDisjoint(with: sourceViscosity) {
            result.append("Вязкость не совпадает с карточкой 1С.")
        }
        let sourcePackages = title.folded.matches(#"\d+(?:[.,]\d+)?\s*(?:мл|л|кг|гр|г)\b"#)
        let localPackages = product.name.folded.matches(#"\d+(?:[.,]\d+)?\s*(?:мл|л|кг|гр|г)\b"#)
        if sourcePackages.isEmpty && !localPackages.isEmpty {
            result.append("Заголовок источника не подтверждает фасовку. Отдельно сверьте выбранное фото.")
        }
        if !sourcePackages.isEmpty, !localPackages.isEmpty,
           Set(sourcePackages.map(\.compactIdentifier)).isDisjoint(with: localPackages.map(\.compactIdentifier)) {
            result.append("Фасовка заголовка отличается от карточки 1С.")
        }
        return result
    }
    public static func score(product: Product, url: URL) -> Int {
        let text = (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent).folded
        let tokens = tokens(product.name, brand: product.brand)
        let words = Set(text.matches(#"[\p{L}\p{N}]+"#))
        let specifications = Set(["api", "acea", "sn", "sl", "sp", "sm", "cf", "plus", "ilsac", "a5", "b5"])
        let anchors = tokens.map { $0 == "мс" ? "mc" : $0 }.filter {
            !specifications.contains($0) && $0.matches(#"^g\d+$"#).isEmpty &&
            (!$0.matches(#"[a-z]"#).isEmpty || $0.allSatisfy(\.isNumber))
        }
        let article = product.article.compactIdentifier
        let articleMatches = article.count > 3 && text.compactIdentifier.contains(article)
        guard articleMatches || !anchors.isEmpty && anchors.allSatisfy({ words.contains($0) }) else { return 0 }
        let viscosityPattern = #"\d{1,2}\s*w\s*[- ]?\s*\d{2}"#
        let localViscosity = product.name.folded.matches(viscosityPattern).map(\.compactIdentifier)
        let sourceViscosity = text.matches(viscosityPattern).map(\.compactIdentifier)
        if !localViscosity.isEmpty, !sourceViscosity.isEmpty,
           Set(localViscosity).isDisjoint(with: sourceViscosity) { return 0 }
        var score = anchors.count * 6
        if !localViscosity.isEmpty && !sourceViscosity.isEmpty { score += 6 }
        if articleMatches { score += 20 }
        return score
    }
}
