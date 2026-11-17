import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// XLSX is read only. Process receives arguments directly; no shell or workbook formulas run.
public enum ExcelImport {
    public static func catalog(from url: URL) throws -> Catalog {
        let rows = try readSheet(url)
        var products: [Product] = []
        for row in rows {
            guard let raw = row["A"],
                  let regex = try? NSRegularExpression(pattern: #",\s*((?:УТ|00)-\d+)\s*,\s*"#),
                  let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let full = Range(match.range, in: raw), let codeRange = Range(match.range(at: 1), in: raw) else {
                continue
            }
            let code = String(raw[codeRange])
            products.append(Product(id: "excel:\(code)", code: code,
                name: String(raw[..<full.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                article: (row["F"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                brand: (row["G"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                unit: (row["E"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                description: String(raw[full.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        guard !products.isEmpty else {
            throw CardsError.invalid("Не найден список номенклатуры. Импортируйте JSON обработки или согласованную выгрузку Excel.")
        }
        let result = Catalog(sourceId: "", products: products)
        try result.validate()
        return result
    }

    public static func mergeStock(from url: URL, into catalog: inout Catalog) throws {
        let rows = try readSheet(url)
        var quantities: [String: Double?] = [:]
        var articles: [String: String] = [:]
        for row in rows {
            guard let raw = row["D"], row["G"] != nil, raw != "Номенклатура, Характеристика" else { continue }
            let name = (raw.hasSuffix(", ") ? String(raw.dropLast(2)) : raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if articles[name] != nil {
                throw CardsError.invalid("В отчете повторяется товар \(name). Нужен отдельный учет характеристик.")
            }
            articles[name] = (row["A"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            quantities[name] = .some(row["H"].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) })
        }
        let counts = Dictionary(grouping: catalog.products, by: \.name)
        guard counts.values.allSatisfy({ $0.count == 1 }) else {
            throw CardsError.invalid("Наименования каталога повторяются; остатки по имени сопоставить нельзя.")
        }
        for i in catalog.products.indices {
            let p = catalog.products[i]
            if let article = articles[p.name] {
                guard article == p.article else {
                    throw CardsError.invalid("Артикул в отчете отличается: \(p.code). Остатки не загружены.")
                }
                catalog.products[i].stockPresent = true
                catalog.products[i].quantity = quantities[p.name] ?? nil
            } else {
                catalog.products[i].stockPresent = false
                catalog.products[i].quantity = nil
            }
        }
    }

    private static func unzip(_ file: URL, entry: String) throws -> Data {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", file.path, entry]
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = Pipe()
        try process.run()
        var data = Data()
        while true {
            let block = pipe.fileHandleForReading.readData(ofLength: 65_536)
            if block.isEmpty { break }
            data.append(block)
            if data.count > 32_000_000 {
                process.terminate()
                throw CardsError.invalid("Лист Excel слишком большой для этой версии.")
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // A workbook may contain only inline strings, with no sharedStrings entry.
            if entry == "xl/sharedStrings.xml" { return Data() }
            throw CardsError.invalid("Не удалось прочитать XLSX. Файл должен быть обычной книгой Excel.")
        }
        return data
    }

    private static func readSheet(_ file: URL) throws -> [[String: String]] {
        let sharedData = try unzip(file, entry: "xl/sharedStrings.xml")
        let shared = SharedStringsParser()
        if !sharedData.isEmpty {
            let parser = XMLParser(data: sharedData); parser.delegate = shared
            guard parser.parse() else { throw CardsError.invalid("Поврежден словарь строк XLSX.") }
        }
        let parser = XMLParser(data: try unzip(file, entry: "xl/worksheets/sheet1.xml"))
        let sheet = SheetParser(strings: shared.values); parser.delegate = sheet
        guard parser.parse() else { throw CardsError.invalid("Поврежден первый лист XLSX.") }
        return sheet.rows
    }
}

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var values: [String] = []
    var current = ""; var inText = false
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        if name == "si" { current = "" }
        if name == "t" { inText = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inText { current += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "t" { inText = false }
        if name == "si" { values.append(current) }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    var rows: [[String: String]] = []
    var row: [String: String] = [:]
    var column = ""; var kind = ""; var text = ""; var inValue = false
    let strings: [String]
    init(strings: [String]) { self.strings = strings }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        if name == "row" { row = [:] }
        if name == "c" {
            column = (attributes["r"] ?? "").filter(\.isLetter)
            kind = attributes["t"] ?? ""; text = ""
        }
        if name == "v" || name == "t" { inValue = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inValue { text += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "v" || name == "t" { inValue = false }
        if name == "c" {
            if kind == "s", let i = Int(text), strings.indices.contains(i) { row[column] = strings[i] }
            else if kind != "e" && !text.isEmpty { row[column] = text }
        }
        if name == "row" { rows.append(row) }
    }
}
