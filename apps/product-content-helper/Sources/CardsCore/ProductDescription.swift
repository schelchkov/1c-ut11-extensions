import Foundation

enum ProductDescription {
    private static let bulkNote = "Продажа на розлив. Цена за 1 литр; 1 шт. в учете = 1 л."

    static func make(for product: Product, details: String = "", instruction: String? = nil) -> String {
        let notes = [product.isBulk ? bulkNote : nil, instruction].compactMap { $0 }
        return withHeader(for: product, details: details, notes: notes)
    }

    static func updatingLegacy(_ text: String, for product: Product) -> String {
        // Cached pages from 0.4.0-dev placed the condition after the details.
        var prefix = "Товар: \(product.name).\n"
        if !product.article.isEmpty { prefix += "Артикул: \(product.article).\n" }
        let suffix = "Состояние: новый."
        guard text.hasPrefix(prefix), text.hasSuffix(suffix) else { return text }
        let body = text.dropFirst(prefix.count).dropLast(suffix.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return withHeader(for: product, details: body, notes: [])
    }

    private static func withHeader(for product: Product, details: String, notes: [String]) -> String {
        func oneLine(_ value: String) -> String {
            value.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        let article = oneLine(product.article)
        let heading = "Товар: \(oneLine(product.name))\nАртикул: \(article.isEmpty ? "не указан" : article)\nСостояние: новый"
        let footer = notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")
        let available = 1024 - (heading + footer).utf16.count - 1
        var excerpt = ""
        var remaining = available
        for character in details {
            let size = character.utf16.count
            guard size <= remaining else { break }
            excerpt.append(character)
            remaining -= size
        }
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        return heading + (trimmed.isEmpty ? "" : "\n" + trimmed) + footer
    }
}
