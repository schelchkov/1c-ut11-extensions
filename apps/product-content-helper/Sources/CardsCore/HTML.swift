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
        let object = structured.first(where: {
            SKU.equal(product.article, ($0["mpn"] ?? $0["sku"]) as? String ?? "")
        }) ?? structured.first ?? [:]
        let facts = labeledFacts(html, properties: object["additionalProperty"] as? [[String: Any]] ?? [])
        func entityName(_ value: Any?) -> String? {
            if let text = value as? String { return plain(text) }
            if let object = value as? [String: Any], let name = object["name"] as? String { return plain(name) }
            return nil
        }
        var title = plain((object["name"] as? String) ?? meta["og:title"]
                          ?? capture("<h1[^>]*>(.*?)</h1>", in: html)
                          ?? capture("<title[^>]*>(.*?)</title>", in: html) ?? "")
        guard !title.isEmpty else { throw CardsError.invalid("Страница не содержит названия товара.") }
        let volumeNames = Set(["объем", "объём", "фасовка"].map(\.folded))
        let properties = object["additionalProperty"] as? [[String: Any]] ?? []
        if title.folded.matches(#"\d+(?:[.,]\d+)?\s*(?:мл|л|кг|г|ml|l|kg|g)\b"#).isEmpty,
           let volume = properties.first(where: { volumeNames.contains(($0["name"] as? String ?? "").folded) })?["value"] as? String,
           !volume.folded.matches(#"\d+(?:[.,]\d+)?\s*(?:мл|л|кг|г|ml|l|kg|g)\b"#).isEmpty {
            title += " — " + plain(volume)
        }
        var imageStrings: [String] = []
        func addImages(_ value: Any?) {
            if let string = value as? String { imageStrings.append(string) }
            else if let list = value as? [Any] { list.forEach { addImages($0) } }
            else if let dict = value as? [String: Any] { addImages(dict["url"] ?? dict["contentUrl"]) }
        }
        addImages(object["image"]); addImages(meta["og:image"])
        if imageStrings.isEmpty {
            // Microdata identifies the product image; navigation and related
            // products must not displace it when JSON-LD/OpenGraph are absent.
            for tag in html.matches(#"(?is)<(?:img|meta|link)\b[^>]*>"#) {
                let a = attributes(tag)
                if (a["itemprop"] ?? "").split(separator: " ").contains("image"),
                   let src = a["content"] ?? a["data-src"] ?? a["src"] ?? a["href"] {
                    imageStrings.append(src); break
                }
            }
        }
        let primaryStrings = imageStrings
        imageStrings = []
        // Gallery images are candidates, never silently selected as the product's photo.
        let imageBody = html.replacingOccurrences(of: #"(?is)<(header|nav|footer|aside)\b.*?</\1>"#,
                                                  with: "", options: .regularExpression)
        for tag in imageBody.matches(#"(?s)<img\b[^>]*>"#) {
            let a = attributes(tag)
            if let src = a["data-src"] ?? a["data-lazy-src"] ?? a["data-original"] ?? a["src"] {
                let lower = src.lowercased()
                if !["logo", "banner", "icon", "pixel", ".svg", "1x1", "counter", "captcha"]
                    .contains(where: lower.contains) { imageStrings.append(src) }
            }
        }
        func validImages(_ strings: [String], allowProxy: Bool = false) -> [String] {
            var seen = Set<String>()
            let urls = strings.compactMap { URL(string: HTML.decode($0), relativeTo: url)?.absoluteURL }
                .filter { link in
                    link.scheme == "https" && (allowProxy || ["jpg", "jpeg", "png", "webp"].contains(link.pathExtension.lowercased())) &&
                    !["logo", "logotype", "banner", "empty_basket", "my_ozon", "counter", "captcha"]
                        .contains(where: link.absoluteString.lowercased().contains) &&
                    seen.insert(link.absoluteString).inserted
                }
            let originals = Set(urls.filter { !$0.path.contains("/resize_cache/") }
                .map { ($0.host ?? "") + "|" + $0.lastPathComponent })
            return urls.filter {
                !$0.path.contains("/resize_cache/") || !originals.contains(($0.host ?? "") + "|" + $0.lastPathComponent)
            }.prefix(24).map(\.absoluteString)
        }
        let primaryImages = validImages(primaryStrings, allowProxy: true)
        let images = primaryImages.isEmpty ? validImages(imageStrings) : primaryImages
        let pageText = plain(html)
        let details = sourceDetails(html, url: url, product: product)
        let rawArticle = details.article ?? (object["mpn"] as? String) ?? (object["sku"] as? String) ?? facts["article"]
            ?? capture(#"<[^>]+itemprop\s*=\s*['"]sku['"][^>]*>(.*?)</"#, in: html).map(plain)
            ?? capture(#"Короткий\s+артикул:\s*([A-Za-zА-Яа-я0-9_-]+)"#, in: pageText)
            ?? capture(#"Артикул:\s*([A-Za-zА-Яа-я0-9_-]+)"#, in: pageText) ?? ""
        let article = rawArticle.contains(where: \.isNumber) ? rawArticle : ""
        let productDescription = details.description ?? (object["description"] as? String)
            ?? capture(#"<(?:div|section)[^>]*itemprop\s*=\s*['"]description['"][^>]*>(.*?)</(?:div|section)>"#, in: html)
        var rawDescription = plain(productDescription ?? meta["description"] ?? meta["og:description"] ?? "")
        if productDescription == nil && ["купить", "доставка", "по цене", "интернет-магазин", "закажите"]
            .contains(where: rawDescription.folded.contains) {
            rawDescription = facts["_details"] ?? ""
        }
        var lines = ["Товар: \(product.name)."]
        if !product.article.isEmpty { lines.append("Артикул: \(product.article).") }
        if !rawDescription.isEmpty {
            let summary = String(rawDescription.prefix(580))
            lines.append(summary)
        }
        if product.isBulk {
            lines.append("Продажа на розлив. Цена за 1 литр; 1 шт. в учете = 1 л.")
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
        if product.isBulk {
            warnings.append("Товар продается на розлив: 1 шт. = 1 л. Фото заводской тары требует отдельной сверки способа продажи.")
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
                         manufacturer: entityName(object["manufacturer"]) ?? facts["manufacturer"],
                         country: entityName(object["countryOfOrigin"]) ?? facts["country"],
                         brand: entityName(object["brand"]) ?? facts["brand"])
    }

    private static func labeledFacts(_ html: String, properties: [[String: Any]]) -> [String: String] {
        let aliases: [String: String] = [
            "бренд":"brand", "торговаямарка":"brand", "brand":"brand",
            "изготовитель":"manufacturer", "производитель":"manufacturer", "manufacturer":"manufacturer",
            "странапроизводства":"country", "странаизготовитель":"country",
            "странапроизводитель":"country",
            "странаизготовления":"country", "странавыпуска":"country", "countryofmanufacture":"country",
            "странапроисхождения":"country", "countryoforigin":"country", "madein":"country",
            "артикулпроизводителя":"article", "номерпроизводителя":"article",
            "кодпроизводителя":"article", "mpn":"article", "артикул":"article"
        ]
        var result: [String: String] = [:]
        var technical: [String] = []
        func add(_ name: String, _ value: String) {
            let label = plain(name).compactIdentifier
            let clean = plain(value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isBlank, clean.utf16.count <= 160 else { return }
            if ["длина","ширина","высота","материал","размер","размеры","объем","масса","вес",
                "вязкость","назначение","тип","цвет","резьба","диаметр"].contains(label),
               technical.count < 6 {
                technical.append("\(plain(name)): \(clean).")
            }
            guard let key = aliases[label], result[key] == nil else { return }
            result[key] = clean
        }
        for property in properties {
            if let name = property["name"] as? String, let value = property["value"] as? String { add(name, value) }
        }
        // Only labelled product properties are used. A brand's home country,
        // the seller's address and page footer contacts are not origin evidence.
        let body = html.replacingOccurrences(of: #"(?is)<(?:script|style)\b.*?</(?:script|style)>"#,
                                            with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?is)<(?:footer|aside)\b.*?</(?:footer|aside)>"#,
                                  with: "", options: .regularExpression)
        for row in body.matches(#"(?is)<tr\b[^>]*>.*?</tr>"#) {
            let cells = row.matches(#"(?is)<(?:th|td)\b[^>]*>.*?</(?:th|td)>"#).map(plain)
            if cells.count >= 2 { add(cells[0], cells[1]) }
        }
        let pattern = #"(?is)<dt\b[^>]*>(.*?)</dt>\s*<dd\b[^>]*>(.*?)</dd>"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            for m in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
                if let a = Range(m.range(at: 1), in: body), let b = Range(m.range(at: 2), in: body) {
                    add(String(body[a]), String(body[b]))
                }
            }
        }
        let siblings = #"(?is)<(div|span|strong|b|label)\b[^>]*>\s*([^<>]{1,70})\s*</\1>\s*<(?:div|span|strong|a)\b[^>]*>(.*?)</(?:div|span|strong|a)>"#
        if let regex = try? NSRegularExpression(pattern: siblings) {
            for m in regex.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
                if let a = Range(m.range(at: 2), in: body), let b = Range(m.range(at: 3), in: body) {
                    add(String(body[a]), String(body[b]))
                }
            }
        }
        if !technical.isEmpty { result["_details"] = String(technical.joined(separator: " ").prefix(400)) }
        return result
    }

    private static func sourceDetails(_ html: String, url: URL, product: Product) -> (article: String?, description: String?) {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        if host == "avsteel.ru" {
            let pattern = #"<div[^>]*class=['"][^'"]*catalog-element-properties-detail-item-name[^'"]*['"][^>]*>(.*?)</div>.*?<div[^>]*class=['"][^'"]*catalog-element-properties-detail-item-value[^'"]*['"][^>]*>(.*?)</div>"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return (nil, nil) }
            var article: String?; var facts: [String] = []
            for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let a = Range(match.range(at: 1), in: html), let b = Range(match.range(at: 2), in: html) else { continue }
                let name = plain(String(html[a])); let value = plain(String(html[b]))
                if name.folded == "артикул" { article = value }
                else if !name.isEmpty && !value.isEmpty { facts.append("\(name): \(value).") }
            }
            return (article, facts.isEmpty ? nil : facts.prefix(6).joined(separator: " "))
        }
        if host == "avs-auto.ru" {
            let description = capture(#"<div[^>]*class=['"][^'"]*page-product_description characteristics left[^'"]*['"][^>]*>(.*?)<div\b"#, in: html).map(plain)
            return (nil, description)
        }
        if host == "zicoil.ru" {
            let description = capture(#"<div[^>]*class=['"]scd-text['"][^>]*>.*?<p[^>]*>(.*?)</p>"#, in: html).map(plain)
            let labels = html.matches(#"(?is)<span[^>]*class=['"]scd-si-descr['"][^>]*>.*?</span>"#).map(plain)
            let article = labels.first { $0.compactIdentifier == product.article.compactIdentifier && !$0.isBlank }
            return (article, description)
        }
        return (nil, nil)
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
        let temperature = #"-\s*\d{1,3}\s*°?\s*[cс]\b"#
        let localTemperature = product.name.folded.matches(temperature).map { $0.replacingOccurrences(of: "с", with: "c").compactIdentifier }
        let sourceTemperature = title.folded.matches(temperature).map { $0.replacingOccurrences(of: "с", with: "c").compactIdentifier }
        if !localTemperature.isEmpty, !sourceTemperature.isEmpty,
           Set(localTemperature).isDisjoint(with: sourceTemperature) {
            result.append("Температурный показатель отличается от карточки 1С. Не подтверждайте характеристики без сверки.")
        }
        func colors(_ text: String) -> Set<String> {
            let words = Set(text.folded.matches(#"[\p{L}]+"#))
            let names = [
                "red":["красный","красная","красное","красные","red"],
                "green":["зеленый","зеленая","зеленое","зеленые","green"],
                "blue":["синий","синяя","синее","синие","blue"],
                "yellow":["желтый","желтая","желтое","желтые","yellow"],
                "pink":["розовый","розовая","розовое","розовые","pink"],
                "white":["белый","белая","белое","белые","white"],
                "black":["черный","черная","черное","черные","black"]
            ]
            return Set(names.compactMap { key, values in
                values.contains(where: { words.contains($0.folded) }) ? key : nil
            })
        }
        let localColors = colors(product.name), sourceColors = colors(title)
        if localColors.count == 1, sourceColors.count == 1, localColors.isDisjoint(with: sourceColors) {
            result.append("Цвет источника отличается от карточки 1С.")
        }
        return result
    }
    public static func score(product: Product, url: URL) -> Int {
        let text = (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent).folded
        let tokens = tokens(product.name, brand: product.brand)
        let words = Set(text.matches(#"[\p{L}\p{N}]+"#))
        let specifications = Set(["api", "acea", "sn", "sl", "sp", "sm", "cf", "plus", "ilsac", "sq", "gf"])
        let anchors = tokens.map { $0 == "мс" ? "mc" : $0 }.filter {
            !specifications.contains($0) && $0.matches(#"^(?:g|[abc])\d+$"#).isEmpty &&
            (!$0.matches(#"[a-z]"#).isEmpty || $0.allSatisfy(\.isNumber))
        }
        let article = product.article.compactIdentifier
        let articleMatches = article.count > 3 && text.compactIdentifier.contains(article)
        guard articleMatches || !anchors.isEmpty && anchors.allSatisfy({ words.contains($0) }) else { return 0 }
        for (russian, english) in [("красный", "red"), ("зеленый", "green"), ("синий", "blue"), ("желтый", "yellow"), ("розовый", "pink")] {
            if product.name.folded.contains(russian.folded) {
                let others = Set(["red", "green", "blue", "yellow", "pink"]).subtracting([english])
                if !words.isDisjoint(with: others) { return 0 }
            }
        }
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
