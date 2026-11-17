import Foundation
import CardsCore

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
            case "probe":
                guard args.count == 3, let product = catalog.products.first(where: { $0.code == args[2] }) else {
                    throw CardsError.invalid("Укажите существующий код товара.")
                }
                let cache = FileManager.default.temporaryDirectory.appendingPathComponent("product-cards-probe")
                let finder = SourceFinder(cache: cache)
                let urls = try await finder.find(product)
                print("Кандидаты: \(urls.map(\.absoluteString))")
                if let url = urls.first {
                    let candidate = try await finder.candidate(url, product: product)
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
