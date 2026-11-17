import Foundation
import CardsCore
private struct ProbeResult: Codable {
    var product: Product
    var candidates: [Candidate]
    var draft: Draft
}

@main
struct CardsTool {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.count == 3 && args[0] == "image" {
                guard let url = URL(string: args[1]) else { throw CardsError.invalid("Некорректный адрес фото.") }
                let (data, _) = try await HTTPClient().data(url, limit: 8_000_000)
                let asset = try Assets.store(data, source: args[1], directory: URL(fileURLWithPath: args[2]))
                print(String(data: try JSONCodec.encode(asset), encoding: .utf8)!)
                return
            }
            guard args.count >= 2 else {
                print("cards-tool inspect <catalog.xlsx|json>\ncards-tool probe <catalog.xlsx|json> <code>\ncards-tool workspace <catalog.xlsx> <stock.xlsx> <output-directory>")
                return
            }
            let url = URL(fileURLWithPath: args[1])
            let catalog = try url.pathExtension == "xlsx" ? ExcelImport.catalog(from: url)
                : JSONCodec.decode(Catalog.self, from: Data(contentsOf: url))
            try catalog.validate()
            switch args[0] {
            case "coverage":
                guard args.count == 3 else { throw CardsError.invalid("Укажите файл отчета JSON.") }
                let groups = Dictionary(grouping: catalog.products, by: \.brand)
                let rows: [[String: Any]] = groups.keys.sorted().map { brand in
                    let products = groups[brand]!
                    let sample = products.first { !$0.article.isBlank } ?? products[0]
                    return ["brand": brand, "products": products.count,
                            "route": SourceSite.all.contains { $0.matchesBrand(brand) } ? "catalog_and_web" : "web",
                            "query": SearchQuery.make(for: sample)]
                }
                let covered = catalog.products.filter { !SearchQuery.make(for: $0).isEmpty }.count
                let report: [String: Any] = ["products": catalog.products.count, "with_search_plan": covered,
                    "brands": groups.keys.filter { !$0.isBlank }.count, "rows": rows]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: args[2]), options: .atomic)
                print("План поиска: \(covered) / \(catalog.products.count) товаров; \(groups.keys.filter { !$0.isBlank }.count) брендов.")
            case "inspect":
                print("Товаров: \(catalog.products.count); без артикула: \(catalog.products.filter { $0.article.isEmpty }.count); без бренда: \(catalog.products.filter { $0.brand.isEmpty }.count)")
            case "workspace":
                guard args.count == 4 else { throw CardsError.invalid("Нужны два XLSX и каталог результата.") }
                var merged = catalog
                try ExcelImport.mergeStock(from: URL(fileURLWithPath: args[2]), into: &merged)
                let home = URL(fileURLWithPath: args[3])
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                try JSONCodec.encode(Workspace(catalog: merged)).write(to: home.appendingPathComponent("workspace.json"), options: .atomic)
                print("Сохранено \(merged.products.count) товаров; сопоставлено \(merged.products.filter { $0.stockPresent == true }.count).")
            case "probe", "enrich":
                guard args.count == 3, let product = catalog.products.first(where: { $0.code == args[2] }) else {
                    throw CardsError.invalid("Укажите существующий код товара.")
                }
                let cache = FileManager.default.temporaryDirectory.appendingPathComponent("product-cards-probe")
                let finder = SourceFinder(cache: cache)
                let candidates = try await finder.recommendations(product)
                if args[0] == "enrich" {
                    var state = ProductState(product: product)
                    for c in candidates { Enrichment.fill(c, state: &state, catalog: catalog) }
                    print(String(data: try JSONCodec.encode(ProbeResult(product: product, candidates: candidates, draft: state.draft)), encoding: .utf8)!)
                    return
                }
                print("Кандидаты: \(candidates.map(\.url))")
                if let candidate = candidates.first {
                    print(String(data: try JSONCodec.encode(candidate), encoding: .utf8)!)
                }
            default: throw CardsError.invalid("Неизвестная команда.")
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
