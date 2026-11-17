import Foundation

public struct MatchAssessment: Codable, Equatable {
    public enum Grade: String, Codable { case exact, model, uncertain, conflict }
    public var grade: Grade
    public var score: Int
    public var reasons: [String]
    public var canAutofill: Bool { grade == .exact || grade == .model }

    public static func assess(product: Product, candidate: Candidate) -> MatchAssessment {
        let title = candidate.title
        func isKit(_ text: String) -> Bool {
            !text.folded.matches(#"\b(?:комплект|набор|kit|set)\b"#).isEmpty ||
                text.folded.contains("air+cabin")
        }
        if !isKit(product.name), isKit(title) {
            return MatchAssessment(grade: .conflict, score: -100,
                                   reasons: ["В источнике комплект, а в 1С отдельный товар."])
        }
        let identityTitle = title.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        let brand = product.brand.isBlank ||
            BrandIdentity.matches(product.brand, in: identityTitle) ||
            candidate.brand.map { BrandIdentity.equal($0, product.brand) } == true ||
            candidate.manufacturer.map { BrandIdentity.equal($0, product.brand) } == true
        if let sourceBrand = candidate.brand, !sourceBrand.isBlank, !product.brand.isBlank,
           !BrandIdentity.equal(sourceBrand, product.brand) {
            return MatchAssessment(grade: .conflict, score: -100, reasons: ["Бренд источника отличается от бренда карточки."])
        }
        let hard = Identity.warnings(product: product, title: title, article: candidate.article).filter {
            $0.hasPrefix("Вязкость не совпадает") || $0.hasPrefix("Температурный") || $0.hasPrefix("Цвет источника") ||
                !product.isBulk && $0.hasPrefix("Фасовка заголовка отличается")
        }
        if !hard.isEmpty { return MatchAssessment(grade: .conflict, score: -100, reasons: hard) }
        func kind(_ text: String) -> String? {
            let t = text.folded
            for (key, stems) in [
                ("filter", ["фильтр", "filter"]), ("oil", ["масло", " oil"]),
                ("coolant", ["антифриз", "coolant"]), ("bulb", ["лампа", "автоламп", "bulb"]),
                ("marker", ["маркер", "marker"]), ("terminal", ["клемм", "terminal"])
            ] where stems.contains(where: t.contains) { return key }
            return nil
        }
        if let wanted = kind(product.name), let found = kind(title), wanted != found {
            return MatchAssessment(grade: .conflict, score: -100, reasons: ["Тип товара источника отличается от карточки 1С."])
        }
        let sameArticle = !product.article.isBlank && (
            SKU.equal(product.article, candidate.article) || SKU.contains(product.article, in: identityTitle))
        let identifiers = Identity.tokens(product.name, brand: product.brand).filter {
            $0.range(of: #"[a-z]"#, options: .regularExpression) != nil &&
                !["api", "acea", "sn", "sp", "sl", "sm", "cf", "sq", "ilsac", "gf", "plus", "gl"].contains($0) &&
                $0.matches(#"^[abcg]\d+$"#).isEmpty &&
                $0.matches(#"^\d+(?:v|w|mm|ml|kg|g)$"#).isEmpty &&
                !SKU.normalized(product.article).contains(SKU.normalized($0))
        }
        let titleWords = Set(identityTitle.folded.matches(#"[\p{L}\p{N}]+"#))
        if sameArticle && !identifiers.isEmpty && !identifiers.contains(where: titleWords.contains) {
            return MatchAssessment(grade: .uncertain, score: 15,
                                   reasons: ["Артикул совпал, но обозначение модели отличается. Требуется сверка."])
        }
        if brand && sameArticle {
            return MatchAssessment(grade: .exact, score: 100, reasons: [])
        }
        let model = Identity.tokens(product.name, brand: product.brand).filter {
            !["api", "acea", "sn", "sp", "sl", "sm", "cf", "sq", "ilsac", "мм", "шт", "комплект"].contains($0) &&
                $0.matches(#"^[abcg]\d+$"#).isEmpty
        }
        let words = Set(identityTitle.folded.matches(#"[\p{L}\p{N}]+"#))
        let matches = model.filter { words.contains($0) }
        let distinctive = model.contains { $0.count >= 4 || $0.range(of: #"[a-z].*\d|\d.*[a-z]"#, options: .regularExpression) != nil }
        if brand && distinctive && !model.isEmpty && matches.count == model.count {
            if !product.article.isBlank && !candidate.article.isBlank && !SKU.equal(product.article, candidate.article) {
                return MatchAssessment(grade: .uncertain, score: 25,
                                       reasons: ["Модель похожа, но артикул источника другой. Сверьте товар перед переносом."])
            }
            return MatchAssessment(grade: .model, score: 70, reasons: ["Совпала модель; отдельно сверьте артикул и фасовку."])
        }
        return MatchAssessment(grade: .uncertain, score: brand ? 20 : 0,
                               reasons: ["Точное совпадение товара не подтверждено. Реквизиты автоматически не перенесены."])
    }
}

public enum SKU {
    public static func normalized(_ value: String) -> String {
        let lookalikes: [Character: Character] = ["а":"a","в":"b","е":"e","к":"k","м":"m","н":"h","о":"o",
                                                 "р":"p","с":"c","т":"t","х":"x","у":"y"]
        return String(value.folded.map { lookalikes[$0] ?? $0 }).filter { $0.isLetter || $0.isNumber }
    }
    public static func equal(_ a: String, _ b: String) -> Bool {
        !a.isBlank && !b.isBlank && normalized(a) == normalized(b)
    }
    public static func contains(_ article: String, in text: String) -> Bool {
        let value = normalized(article)
        guard value.count >= 3 else { return false }
        let pieces = value.map { NSRegularExpression.escapedPattern(for: String($0)) }
        let pattern = #"(?<![\p{L}\p{N}])"# + pieces.joined(separator: #"[-_./\s]*"#) +
            #"(?![\p{L}\p{N}]|[-_/][\p{L}\p{N}])"#
        let lookalikes: [Character: Character] = ["а":"a","в":"b","е":"e","к":"k","м":"m","н":"h","о":"o",
                                                 "р":"p","с":"c","т":"t","х":"x","у":"y"]
        let normalizedText = String(text.folded.map { lookalikes[$0] ?? $0 })
        return normalizedText.range(of: pattern, options: .regularExpression) != nil
    }
}

public enum BrandIdentity {
    public static func canonical(_ value: String) -> String {
        let key = value.compactIdentifier
        let aliases = ["mannfilter":"mann", "манн":"mann", "lukoil":"лукоил", "vmpauto":"вмпавто",
                       "вмпавто":"вмпавто", "lynx":"lynxauto", "ликвимоли":"liquimoly"]
        return aliases[key] ?? key
    }
    public static func equal(_ a: String, _ b: String) -> Bool {
        !a.isBlank && !b.isBlank && canonical(a) == canonical(b)
    }
    public static func matches(_ brand: String, in text: String) -> Bool {
        guard !brand.isBlank else { return false }
        let expected = canonical(brand)
        let words = text.folded.matches(#"[\p{L}\p{N}]+"#)
        for start in words.indices {
            for length in 1...min(4, words.count - start) {
                if canonical(words[start..<(start + length)].joined()) == expected { return true }
            }
        }
        return false
    }
}
