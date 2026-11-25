import Foundation

public enum ReferenceMatcher {
    public static func countryName(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count == 2, value.allSatisfy(\.isLetter),
           let name = Locale(identifier: "ru_RU").localizedString(forRegionCode: value.uppercased()) { return name }
        return value
    }
    public static func match(_ text: String, field: String, options: [ReferenceOption]) -> String? {
        guard !text.isBlank, !options.isEmpty else { return nil }
        var names = [text]
        if field == "countryId" {
            names.append(countryName(text))
            for code in Locale.Region.isoRegions.map(\.identifier) {
                let en = Locale(identifier: "en").localizedString(forRegionCode: code) ?? ""
                let ru = Locale(identifier: "ru").localizedString(forRegionCode: code) ?? ""
                if text.folded == en.folded || text.folded == ru.folded { names += [ru, en, code] }
            }
        }
        let found = options.filter { option in
            names.contains { field == "brandId" ? BrandIdentity.equal($0, option.name) :
                (field == "countryId" ? countryKey($0) == countryKey(option.name) :
                    $0.compactIdentifier == option.name.compactIdentifier) }
        }
        return found.count == 1 ? found[0].id : nil
    }
    private static func countryKey(_ value: String) -> String {
        let key = value.compactIdentifier
        return ["российскаяфедерация":"россия", "сша":"соединенныештаты",
                "соединенныештатыамерики":"соединенныештаты",
                "кореяреспублика":"республикакорея", "южнаякорея":"республикакорея"][key] ?? key
    }
}

public enum Enrichment {
    public static func fill(_ candidate: Candidate, state: inout ProductState, catalog: Catalog,
                            explicitlyChosen: Bool = false) {
        let match = candidate.match ?? MatchAssessment.assess(product: state.product, candidate: candidate)
        guard explicitlyChosen || match.canAutofill else { return }
        let p = state.product
        var d = state.draft
        var sources = d.fieldSources ?? [:]
        func select(_ field: String) {
            if !(d.declinedFields ?? []).contains(field), !d.fields.contains(field) { d.fields.append(field) }
        }
        if d.sourceURL.isBlank || explicitlyChosen { d.sourceURL = candidate.url; d.sourceTitle = candidate.title }
        if !p.description.isBlank { d.fields.removeAll { $0 == "description" } }
        if p.description.isBlank && !d.approved {
            let base = ProductDescription.make(for: p)
            let enriched = ProductDescription.updatingLegacy(candidate.description, for: p)
            if d.description == base && !enriched.isBlank && enriched != base {
                d.description = enriched
                sources["description"] = candidate.url
            }
        }
        if p.article.isBlank && d.article.isBlank && !candidate.article.isBlank && candidate.article.utf16.count <= 50 {
            d.article = candidate.article; sources["article"] = candidate.url; select("article")
        }
        var brand = candidate.brand
        if (brand ?? "").isBlank {
            let names = Set(catalog.products.map(\.brand).filter { !$0.isBlank })
                .filter { BrandIdentity.matches($0, in: candidate.title) }
            if names.count == 1 { brand = names.first }
        }
        let fields: [(String, String, WritableKeyPath<Draft, String>, WritableKeyPath<Draft, String?>, String?, [ReferenceOption])] = [
            ("brandId", p.brandId, \.brandId, \.brandSuggestion, brand, catalog.brands),
            ("manufacturerId", p.manufacturerId, \.manufacturerId, \.manufacturerSuggestion, candidate.manufacturer, catalog.manufacturers),
            ("countryId", p.countryId, \.countryId, \.countrySuggestion, candidate.country, catalog.countries)
        ]
        for (field, existing, idKey, nameKey, proposed, options) in fields where existing.isEmpty && d[keyPath: idKey].isBlank {
            let knownName = field == "brandId" ? p.brand : (field == "manufacturerId" ? p.manufacturer : p.country)
            if !knownName.isBlank { continue }
            if (d[keyPath: nameKey] ?? "").isBlank, let proposed, !proposed.isBlank {
                d[keyPath: nameKey] = field == "countryId" ? ReferenceMatcher.countryName(proposed) : proposed
                sources[field] = candidate.url
            }
            if d[keyPath: idKey].isBlank, let name = d[keyPath: nameKey],
               let id = ReferenceMatcher.match(name, field: field, options: options) {
                d[keyPath: idKey] = id; select(field)
            }
        }
        if !sources.isEmpty { d.fieldSources = sources }
        state.draft = d
    }
}
