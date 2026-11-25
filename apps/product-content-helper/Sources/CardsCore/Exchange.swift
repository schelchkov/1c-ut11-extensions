import Foundation
import ImageIO

public struct PatchFields: Codable {
    public var description: String?
    public var article: String?
    public var brandId: String?
    public var manufacturerId: String?
    public var countryId: String?
}
public struct TransferImage: Codable {
    public var fileName: String
    public var mime: String
    public var sha256: String
    public var base64: String
    public var sourceURL: String? = nil
}
public struct ChangeItem: Codable {
    public var id: String
    public var code: String
    public var baseline: Product
    public var fields: PatchFields
    public var images: [TransferImage]
    public var sourceURL: String
    public var confirmedAt: String
    public var articleCorrection: Bool
    public var fieldSources: [String: String]? = nil
}
public struct ChangeEnvelope: Codable {
    public var format = "product-cards-changes"
    public var version = 1
    public var batchId = UUID().uuidString.lowercased()
    public var sourceId: String
    public var catalogExportId: String
    public var items: [ChangeItem]
}

public enum Assets {
    public static func store(_ data: Data, source: String, directory: URL) throws -> ImageAsset {
        guard data.count <= 8_000_000,
              let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0, width <= 12_000, height <= 12_000, width * height <= 40_000_000 else {
            throw CardsError.invalid("Нужен корректный JPG/PNG до 8 МБ и 40 мегапикселей.")
        }
        var storedData = data
        var isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let isJPEG = data.starts(with: [0xFF, 0xD8, 0xFF])
        let isWebP = data.starts(with: [0x52, 0x49, 0x46, 0x46]) && data.count > 12 &&
            data[8..<12].elementsEqual([0x57, 0x45, 0x42, 0x50])
        guard isPNG || isJPEG || isWebP else { throw CardsError.invalid("Поддержаны JPG, PNG и WebP. Для 1С WebP преобразуется локально.") }
        if isWebP {
            isPNG = properties[kCGImagePropertyHasAlpha as String] as? Bool == true
            let result = NSMutableData()
            let type = isPNG ? "public.png" : "public.jpeg"
            guard let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
                  let destination = CGImageDestinationCreateWithData(result, type as CFString, 1, nil) else {
                throw CardsError.invalid("Не удалось преобразовать фотографию WebP.")
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(destination), result.length <= 8_000_000 else {
                throw CardsError.invalid("Не удалось подготовить JPG/PNG до 8 МБ.")
            }
            storedData = result as Data
        }
        let hash = Digest.hex(storedData); let ext = isPNG ? "png" : "jpg"
        let fileName = hash + "." + ext
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try storedData.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        return ImageAsset(id: hash, fileName: fileName, sha256: hash, sourceURL: source,
                          mime: isPNG ? "image/png" : "image/jpeg", bytes: storedData.count)
    }
}

public enum Exchange {
    public static func articleCorrection(catalog: Catalog, product: Product, draft: Draft) throws -> Bool {
        guard draft.fields.contains("article"), !product.article.isBlank else { return false }
        guard catalog.duplicateProducts(for: product).count > 1,
              draft.articleCorrectionConfirmed == true,
              draft.article.folded != product.article.folded else {
            throw CardsError.invalid("Для исправления повторяющегося артикула нужны новое значение и отдельное подтверждение.")
        }
        guard let source = URL(string: draft.sourceURL) else {
            throw CardsError.invalid("Для исправления артикула укажите страницу источника.")
        }
        try PublicURL.validate(source)
        return true
    }

    public static func build(catalog: Catalog, states: [ProductState], assets: URL, limit: Int = 20) throws -> ChangeEnvelope {
        try catalog.validate()
        guard !catalog.sourceId.isEmpty else {
            throw CardsError.invalid("Excel подходит для подбора. Для записи сначала получите JSON-каталог из обработки 1С и импортируйте его в помощник.")
        }
        let approved = states.filter { $0.draft.approved && $0.exportedFingerprint != $0.draft.fingerprint }.prefix(min(limit, 20))
        guard !approved.isEmpty else { throw CardsError.invalid("Нет подтвержденных карточек для загрузки.") }
        var items: [ChangeItem] = []; var total = 0
        for state in approved {
            let p = state.product; let d = state.draft
            guard catalog.products.contains(p) else {
                throw CardsError.invalid("Исходные данные карточки не совпадают с каталогом.")
            }
            guard p.writable, UUID(uuidString: p.id) != nil else {
                throw CardsError.invalid("У товара \(p.code) нет ссылки 1С. Импортируйте свежий JSON-каталог.")
            }
            let correctingArticle = try articleCorrection(catalog: catalog, product: p, draft: d)
            if d.fields.contains("description") && !p.description.isBlank ||
                d.fields.contains("brandId") && !p.brandId.isEmpty ||
                d.fields.contains("manufacturerId") && !p.manufacturerId.isEmpty ||
                d.fields.contains("countryId") && !p.countryId.isEmpty {
                throw CardsError.invalid("У \(p.code) выбранное поле уже заполнено. Снимите флажок; существующие значения не заменяются.")
            }
            for (field, value, refs) in [
                ("brandId", d.brandId, catalog.brands),
                ("manufacturerId", d.manufacturerId, catalog.manufacturers),
                ("countryId", d.countryId, catalog.countries)
            ] where d.fields.contains(field) {
                guard refs.contains(where: { $0.id == value }) else {
                    throw CardsError.invalid("Значение справочника не относится к экспортированному каталогу.")
                }
            }
            var transfer: [TransferImage] = []
            if d.fields.contains("image") {
                guard p.imageIds.isEmpty else { throw CardsError.invalid("У \(p.code) уже есть изображения. Нужна отдельная проверка.") }
                for image in d.images {
                    guard image.fileName == image.sha256 + ".jpg" || image.fileName == image.sha256 + ".png" else {
                        throw CardsError.invalid("Некорректное имя изображения.")
                    }
                    let data = try Data(contentsOf: assets.appendingPathComponent(image.fileName))
                    guard Digest.hex(data) == image.sha256 else { throw CardsError.invalid("Файл фотографии изменился после подтверждения.") }
                    total += data.count
                    guard total <= 20_000_000 else { throw CardsError.invalid("Пакет больше 20 МБ изображений. Уменьшите количество карточек.") }
                    transfer.append(TransferImage(fileName: image.fileName, mime: image.mime,
                                                  sha256: image.sha256, base64: data.base64EncodedString(),
                                                  sourceURL: image.sourceURL))
                }
            }
            let fields = PatchFields(
                description: d.fields.contains("description") ? d.description : nil,
                article: d.fields.contains("article") ? d.article : nil,
                brandId: d.fields.contains("brandId") ? d.brandId : nil,
                manufacturerId: d.fields.contains("manufacturerId") ? d.manufacturerId : nil,
                countryId: d.fields.contains("countryId") ? d.countryId : nil)
            items.append(ChangeItem(id: p.id, code: p.code, baseline: p, fields: fields,
                                    images: transfer, sourceURL: d.sourceURL, confirmedAt: d.confirmedAt!,
                                    articleCorrection: correctingArticle,
                                    fieldSources: d.fieldSources?.filter { d.fields.contains($0.key) }))
        }
        return ChangeEnvelope(sourceId: catalog.sourceId, catalogExportId: catalog.exportId, items: items)
    }
}
