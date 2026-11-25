import Foundation
import CryptoKit

public enum CardsError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

public struct ReferenceOption: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct Product: Codable, Identifiable, Equatable {
    public var isBulk: Bool { !name.folded.matches(#"\bна\s+р[оа]злив\b"#).isEmpty }
    public var id: String
    public var code: String
    public var name: String
    public var article: String
    public var brand: String
    public var brandId: String
    public var manufacturer: String
    public var manufacturerId: String
    public var country: String
    public var countryId: String
    public var unit: String
    public var description: String
    public var imageIds: [String]
    public var quantity: Double?
    public var stockPresent: Bool?
    public var writable: Bool

    public init(id: String, code: String, name: String, article: String = "",
                brand: String = "", brandId: String = "", manufacturer: String = "",
                manufacturerId: String = "", country: String = "", countryId: String = "",
                unit: String = "", description: String = "", imageIds: [String] = [],
                quantity: Double? = nil, stockPresent: Bool? = nil, writable: Bool = false) {
        self.id = id; self.code = code; self.name = name; self.article = article
        self.brand = brand; self.brandId = brandId; self.manufacturer = manufacturer
        self.manufacturerId = manufacturerId; self.country = country; self.countryId = countryId
        self.unit = unit; self.description = description; self.imageIds = imageIds
        self.quantity = quantity; self.stockPresent = stockPresent; self.writable = writable
    }
}

public struct Catalog: Codable {
    public var format = "product-cards-catalog"
    public var version = 1
    public var sourceId: String
    public var exportId: String
    public var createdAt: String
    public var products: [Product]
    public var brands: [ReferenceOption]
    public var manufacturers: [ReferenceOption]
    public var countries: [ReferenceOption]

    public init(sourceId: String, products: [Product], brands: [ReferenceOption] = [],
                manufacturers: [ReferenceOption] = [], countries: [ReferenceOption] = []) {
        self.sourceId = sourceId; self.exportId = UUID().uuidString.lowercased()
        self.createdAt = ISO8601DateFormatter().string(from: Date()); self.products = products
        self.brands = brands; self.manufacturers = manufacturers; self.countries = countries
    }

    public func duplicateProducts(for product: Product) -> [Product] {
        guard !product.article.isBlank else { return [] }
        return products.filter {
            $0.brand.folded == product.brand.folded && $0.article.folded == product.article.folded
        }
    }

    public func validate() throws {
        guard format == "product-cards-catalog", version == 1 else {
            throw CardsError.invalid("Неизвестный формат каталога. Нужен экспорт версии 1.")
        }
        guard products.count <= 30_000,
              Set(products.map(\.id)).count == products.count,
              Set(products.map(\.code)).count == products.count else {
            throw CardsError.invalid("В каталоге повторяются идентификаторы или коды товаров.")
        }
        for p in products {
            guard !p.code.isEmpty, !p.name.isEmpty else {
                throw CardsError.invalid("В каталоге есть товар без кода или наименования.")
            }
            if p.writable {
                guard UUID(uuidString: p.id) != nil, !sourceId.isEmpty else {
                    throw CardsError.invalid("Нет идентификатора базы или ссылки товара для записи в 1С.")
                }
            }
        }
        for options in [brands, manufacturers, countries] {
            guard options.allSatisfy({ UUID(uuidString: $0.id) != nil }),
                  Set(options.map(\.id)).count == options.count else {
                throw CardsError.invalid("Некорректные идентификаторы справочника в пакете.")
            }
        }
    }
}

public struct ImageAsset: Codable, Identifiable, Equatable {
    public var id: String
    public var fileName: String
    public var sha256: String
    public var sourceURL: String
    public var mime: String
    public var bytes: Int
}

public struct Candidate: Codable, Identifiable {
    public var id: String { url }
    public var displayPriority: Int {
        (match?.score ?? 0) * 10 + (images.isEmpty ? 0 : 1)
    }
    public var url: String
    public var title: String
    public var description: String
    public var article: String
    public var images: [String]
    public var warnings: [String]
    public var fetchedAt: String
    public var manufacturer: String?
    public var country: String?
    public var brand: String?
    public var match: MatchAssessment? = nil
}

public struct Draft: Codable, Equatable {
    public var description = ""
    public var article = ""
    public var brandId = ""
    public var manufacturerId = ""
    public var countryId = ""
    public var brandSuggestion: String?
    public var manufacturerSuggestion: String?
    public var countrySuggestion: String?
    public var fieldSources: [String: String]?
    public var declinedFields: [String]?
    public var sourceURL = ""
    public var sourceTitle = ""
    public var images: [ImageAsset] = []
    public var fields: [String] = ["description", "image"]
    public var identityConfirmed = false
    public var articleCorrectionConfirmed: Bool?
    public var approval: String?
    public var confirmedAt: String?

    public init() {}
    public var fingerprint: String {
        var unsigned = self
        unsigned.approval = nil; unsigned.confirmedAt = nil
        return Digest.hex((try? JSONCodec.encode(unsigned)) ?? Data())
    }
    public var approved: Bool { identityConfirmed && approval == fingerprint }
    public mutating func approve() throws {
        guard identityConfirmed else {
            throw CardsError.invalid("Сначала сверьте товар, фасовку и изображение.")
        }
        guard !sourceURL.isEmpty else {
            throw CardsError.invalid("Укажите страницу источника или пояснение для своего фото.")
        }
        guard !fields.isEmpty else { throw CardsError.invalid("Выберите поля для загрузки.") }
        if fields.contains("description") {
            guard !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  description.utf16.count <= 1024 else {
                throw CardsError.invalid("Описание должно содержать от 1 до 1024 символов.")
            }
        }
        if fields.contains("image") && images.isEmpty {
            throw CardsError.invalid("Выберите основное фото или отключите загрузку фото.")
        }
        if fields.contains("article") && (article.isBlank || article.utf16.count > 50) {
            throw CardsError.invalid("Артикул должен содержать от 1 до 50 символов.")
        }
        for key in ["brandId", "manufacturerId", "countryId"] where fields.contains(key) {
            let value = key == "brandId" ? brandId : (key == "manufacturerId" ? manufacturerId : countryId)
            guard UUID(uuidString: value) != nil else {
                throw CardsError.invalid("Выберите существующее значение справочника.")
            }
        }
        guard Set(images.map(\.sha256)).count == images.count else {
            throw CardsError.invalid("В подборке повторяется одно изображение.")
        }
        confirmedAt = ISO8601DateFormatter().string(from: Date())
        approval = fingerprint
    }
}

public struct ProductState: Codable, Identifiable {
    public var id: String { product.id }
    public var product: Product
    public var draft: Draft
    public var candidates: [Candidate]
    public var notes: [String]
    public var exportedFingerprint: String?
    public var lastBatchId: String?
    public var lookupVersion: String?
    public var lastLookupAt: String?
    public var lookupStatus: String?
    public init(product: Product) {
        self.product = product; draft = Draft(); candidates = []; notes = []
        if product.description.isBlank { draft.description = ProductDescription.make(for: product) }
    }
    public mutating func approveDraft() throws {
        var next = draft
        if next.sourceURL.isBlank && next.fields == ["description"] &&
            next.description == ProductDescription.make(for: product) {
            next.sourceURL = "Каталог 1С"
        }
        try next.approve()
        draft = next
    }
}

public struct Workspace: Codable {
    public var engineVersion: Int? = 4
    public var catalog: Catalog
    public var states: [ProductState]
    public init(catalog: Catalog) {
        self.catalog = catalog; self.states = catalog.products.map(ProductState.init)
        let groups = Dictionary(grouping: catalog.products.filter { !$0.article.isEmpty }) {
            "\($0.brand.folded)|\($0.article.folded)"
        }
        for i in states.indices {
            let p = states[i].product
            if !p.article.isEmpty && (groups["\(p.brand.folded)|\(p.article.folded)"]?.count ?? 0) > 1 {
                states[i].notes.append("Бренд и артикул повторяются у другой карточки. Проверьте серию товара.")
            }
        }
    }
    public mutating func upgradeRules() {
        let previous = engineVersion ?? 0
        guard previous < 4 else { return }
        for i in states.indices {
            if previous < 2 && !states[i].candidates.isEmpty {
                states[i].draft.approval = nil; states[i].draft.confirmedAt = nil
                states[i].notes.append("Обновлены правила сопоставления. Повторите подбор и подтверждение.")
            }
            if previous < 3 && states[i].product.isBulk {
                states[i].draft.description = states[i].draft.description.replacingOccurrences(
                    of: "Продажа на розлив. Единицу продажи сверить с наименованием и учетом.",
                    with: "Продажа на розлив. Цена за 1 литр; 1 шт. в учете = 1 л.")
                states[i].draft.approval = nil; states[i].draft.confirmedAt = nil
                states[i].notes.append("Подтверждено правило для розлива: 1 шт. = 1 л. Проверьте обновленный текст.")
            }
            let p = states[i].product
            let d = states[i].draft
            guard p.description.isBlank && !d.approved else { continue }
            if d.description.isBlank {
                states[i].draft.description = ProductDescription.make(for: p)
            } else if states[i].candidates.contains(where: { $0.description == d.description }) {
                states[i].draft.description = ProductDescription.updatingLegacy(d.description, for: p)
            }
        }
        engineVersion = 4
    }
}

public enum JSONCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try e.encode(value)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

public enum Digest {
    public static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var folded: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ru_RU"))
            .lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "[‐‑‒–—−]", with: "-", options: .regularExpression)
    }
    var compactIdentifier: String { folded.filter { $0.isLetter || $0.isNumber } }
    func matches(_ pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap {
            Range($0.range, in: self).map { String(self[$0]) }
        }
    }
}
