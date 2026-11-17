import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CardsCore

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published var workspace: Workspace?
    @Published var selected: String?
    @Published var query = ""
    @Published var brand = ""
    @Published var brandQuery = ""
    @Published var filter = "Все"
    @Published var message = "Импортируйте каталог 1С или Excel, чтобы начать."
    @Published var error: String?
    @Published var busy = false
    @Published var batchCount = 20
    private var job: Task<Void, Never>?
    private var previewAssets: [String: ImageAsset] = [:]
    private var previewJobs: [String: Task<ImageAsset, Error>] = [:]
    let home: URL
    let assets: URL
    let finder: SourceFinder
    let client: HTTPClient

    init() {
        let defaultHome = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ProductCards", isDirectory: true)
        home = ProcessInfo.processInfo.environment["PRODUCT_CARDS_HOME"].map { URL(fileURLWithPath: $0) } ?? defaultHome
        assets = home.appendingPathComponent("images", isDirectory: true)
        client = HTTPClient()
        finder = SourceFinder(cache: home.appendingPathComponent("sources", isDirectory: true), client: client)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: home.appendingPathComponent("preview-cache.json")),
               let cached = try? JSONCodec.decode([String: ImageAsset].self, from: data) { previewAssets = cached }
            let file = home.appendingPathComponent("workspace.json")
            if FileManager.default.fileExists(atPath: file.path) {
                let original = try Data(contentsOf: file)
                var restored = try JSONCodec.decode(Workspace.self, from: original)
                try restored.catalog.validate()
                let changed = restored.engineVersion != 3
                let backup = home.appendingPathComponent("workspace.before-0.2.0.json")
                if changed && !FileManager.default.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .atomic)
                }
                restored.upgradeRules()
                workspace = restored; selected = restored.states.first?.id
                message = "Продолжена сохраненная работа. \(restored.states.count) товаров."
                if changed { save() }
            }
        } catch { self.error = "Не удалось открыть сохраненный проект: \(error.localizedDescription)" }
    }
    var brands: [String] {
        let words = brandQuery.folded.split(whereSeparator: \.isWhitespace)
        return Array(Set(workspace?.states.map { $0.product.brand }.filter { !$0.isEmpty } ?? []))
            .filter { name in words.allSatisfy { name.folded.contains($0) } }.sorted()
    }
    var filtered: [ProductState] {
        let states = workspace?.states ?? []
        let groups = Dictionary(grouping: states.filter { !$0.product.article.isBlank }) {
            "\($0.product.brand.folded)|\($0.product.article.folded)"
        }
        let duplicateIds = Set(groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
        return states.filter { state in
            let p = state.product
            let matchesBrand = brand.isEmpty || p.brand == brand
            let words = query.folded.split(whereSeparator: \.isWhitespace)
            let matchesSearch = words.isEmpty || words.allSatisfy {
                "\(p.name) \(p.article) \(p.code)".folded.contains($0)
            }
            let matchesFilter: Bool
            switch filter {
            case "Подтверждены": matchesFilter = state.draft.approved
            case "Есть подбор": matchesFilter = !state.candidates.isEmpty && !state.draft.approved
            case "Требуют проверки": matchesFilter = !state.notes.isEmpty || state.candidates.contains { !$0.warnings.isEmpty }
            case "Повторяющиеся артикулы": matchesFilter = duplicateIds.contains(state.id)
            case "В наличии": matchesFilter = (p.quantity ?? 0) > 0
            default: matchesFilter = true
            }
            return matchesBrand && matchesSearch && matchesFilter
        }
    }
    var approvedCount: Int { workspace?.states.filter { $0.draft.approved }.count ?? 0 }
    var pendingCount: Int { workspace?.states.filter { $0.draft.approved && $0.exportedFingerprint != $0.draft.fingerprint }.count ?? 0 }
    var selectedState: ProductState? { workspace?.states.first { $0.id == selected } }

    func save() {
        guard let workspace else { return }
        do { try JSONCodec.encode(workspace).write(to: home.appendingPathComponent("workspace.json"), options: .atomic) }
        catch { self.error = "Не удалось сохранить прогресс: \(error.localizedDescription)" }
    }
    func modify(_ id: String, _ body: (inout ProductState) -> Void) {
        guard let i = workspace?.states.firstIndex(where: { $0.id == id }) else { return }
        body(&workspace!.states[i])
        if !workspace!.states[i].draft.approved {
            workspace!.states[i].draft.approval = nil
            workspace!.states[i].draft.confirmedAt = nil
        }
        save()
    }
    func importCatalog() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, UTType(filenameExtension: "xlsx")!]
        panel.message = "Каталог 1С (JSON) или согласованная выгрузка номенклатуры Excel"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadCatalog(url)
    }
    func loadCatalog(_ url: URL) {
        do {
            let catalog = try url.pathExtension.lowercased() == "xlsx" ? ExcelImport.catalog(from: url)
                : JSONCodec.decode(Catalog.self, from: Data(contentsOf: url))
            try catalog.validate()
            var next = Workspace(catalog: catalog)
            // Preserve only drafts attached to the same exact code and identity. Reapproval is required.
            if let previous = workspace,
               previous.catalog.sourceId.isEmpty || previous.catalog.sourceId == catalog.sourceId {
                let old = Dictionary(uniqueKeysWithValues: previous.states.map { ($0.product.code, $0) })
                for i in next.states.indices {
                    let p = next.states[i].product
                    if let found = old[p.code], found.product.name == p.name,
                       found.product.article == p.article, found.product.brand == p.brand {
                        next.states[i].draft = found.draft
                        next.states[i].draft.approval = nil; next.states[i].draft.confirmedAt = nil
                        next.states[i].candidates = found.candidates
                    }
                }
            }
            workspace = next; selected = next.states.first?.id; brand = ""; brandQuery = ""; filter = "Все"; query = ""
            message = "Импортировано \(next.states.count) товаров. " +
                (catalog.sourceId.isEmpty ? "Excel: подбор доступен, для записи потребуется JSON из 1С." : "Каталог с идентификаторами 1С.")
            save()
        } catch { self.error = error.localizedDescription }
    }
    func importStock() {
        guard var catalog = workspace?.catalog else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension: "xlsx")!]
        panel.message = "Отчет «Остатки и доступность товаров»"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ExcelImport.mergeStock(from: url, into: &catalog)
            let products = Dictionary(uniqueKeysWithValues: catalog.products.map { ($0.id, $0) })
            for i in workspace!.states.indices { workspace!.states[i].product = products[workspace!.states[i].id]! }
            workspace!.catalog = catalog
            message = "Остатки сопоставлены. Отсутствующие строки сохранены без подтвержденного количества."
            save()
        } catch { self.error = error.localizedDescription }
    }
    func startSearch(ids: [String]) {
        guard !busy else { return }
        busy = true; error = nil
        job = Task {
            var done = 0
            for id in ids {
                if Task.isCancelled { break }
                guard let p = workspace?.states.first(where: { $0.id == id })?.product else { continue }
                message = "Подбор \(done + 1) из \(ids.count): \(p.name)"
                do {
                    let urls = try await finder.find(p)
                    guard let first = urls.first else { throw CardsError.invalid("Точная страница не найдена. Откройте поиск или укажите адрес.") }
                    let candidate = try await finder.candidate(first, product: p)
                    addCandidate(candidate, to: id)
                } catch is CancellationError { break }
                catch { modify(id) { $0.notes = $0.notes.filter { !$0.hasPrefix("Поиск:") } + ["Поиск: \(error.localizedDescription)"] } }
                done += 1
            }
            message = Task.isCancelled ? "Подбор остановлен. Прогресс сохранен." : "Подбор завершен: \(done) товаров. Проверьте результаты."
            busy = false
        }
    }
    func loadPage(_ address: String, id: String) {
        guard !busy, let p = workspace?.states.first(where: { $0.id == id })?.product,
              let url = URL(string: address) else { error = "Укажите корректный адрес страницы."; return }
        busy = true
        job = Task {
            defer { busy = false }
            do {
                let candidate = try await finder.candidate(url, product: p)
                addCandidate(candidate, to: id); message = "Страница прочитана. Выберите фото и проверьте описание."
            } catch { self.error = error.localizedDescription }
        }
    }
    func addCandidate(_ candidate: Candidate, to id: String) {
        func referenceId(_ value: String?, _ options: [ReferenceOption]) -> String? {
            guard let value, !value.isBlank else { return nil }
            let found = options.filter { $0.name.folded == value.folded }
            return found.count == 1 ? found[0].id : nil
        }
        let brandId = referenceId(candidate.brand, workspace?.catalog.brands ?? [])
        let manufacturerId = referenceId(candidate.manufacturer, workspace?.catalog.manufacturers ?? [])
        let countryId = referenceId(candidate.country, workspace?.catalog.countries ?? [])
        modify(id) { state in
            state.candidates.removeAll { $0.url == candidate.url }; state.candidates.insert(candidate, at: 0)
            state.draft.sourceURL = candidate.url; state.draft.sourceTitle = candidate.title
            state.draft.description = candidate.description; state.draft.identityConfirmed = false
            state.draft.articleCorrectionConfirmed = nil
            state.draft.article = state.product.article.isEmpty ? candidate.article : state.product.article
            if state.product.brandId.isEmpty, let brandId { state.draft.brandId = brandId }
            if state.product.manufacturerId.isEmpty, let manufacturerId { state.draft.manufacturerId = manufacturerId }
            if state.product.countryId.isEmpty, let countryId { state.draft.countryId = countryId }
            if !state.product.description.isBlank { state.draft.fields.removeAll { $0 == "description" } }
        }
    }
    func stop() { job?.cancel() }
    func approve(_ id: String) {
        guard let i = workspace?.states.firstIndex(where: { $0.id == id }) else { return }
        do {
            _ = try Exchange.articleCorrection(catalog: workspace!.catalog, product: workspace!.states[i].product,
                                               draft: workspace!.states[i].draft)
            try workspace!.states[i].draft.approve()
            message = "Карточка подтверждена. Изменение текста или фото отменит подтверждение."
            save()
        } catch { self.error = error.localizedDescription }
    }
    func addImage(_ asset: ImageAsset, id: String) {
        modify(id) { state in
            if !state.draft.images.contains(where: { $0.sha256 == asset.sha256 }) && state.draft.images.count < 6 {
                state.draft.images.append(asset)
            }
        }
    }
    func preview(_ address: String) async throws -> ImageAsset {
        if let asset = previewAssets[address],
           FileManager.default.fileExists(atPath: assets.appendingPathComponent(asset.fileName).path) {
            return asset
        }
        if let running = previewJobs[address] { return try await running.value }
        let task = Task { () throws -> ImageAsset in
            guard let url = URL(string: address) else { throw CardsError.invalid("Некорректный адрес фото.") }
            let (data, _) = try await client.data(url, limit: 8_000_000)
            return try Assets.store(data, source: address, directory: assets)
        }
        previewJobs[address] = task
        defer { previewJobs[address] = nil }
        let asset = try await task.value
        previewAssets[address] = asset
        try JSONCodec.encode(previewAssets).write(to: home.appendingPathComponent("preview-cache.json"), options: .atomic)
        return asset
    }
    func ownPhoto(_ id: String) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.jpeg, .png]; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        do {
            for url in panel.urls.prefix(6) {
                let asset = try Assets.store(Data(contentsOf: url), source: "Личное фото: \(url.lastPathComponent)", directory: assets)
                addImage(asset, id: id)
            }
            modify(id) { if $0.draft.sourceURL.isEmpty { $0.draft.sourceURL = "Личные фотографии пользователя" } }
        } catch { self.error = error.localizedDescription }
    }
    func exportChanges() {
        guard let workspace else { return }
        do {
            let batch = try Exchange.build(catalog: workspace.catalog, states: workspace.states, assets: assets, limit: batchCount)
            let panel = NSSavePanel(); panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Карточки-1С-\(String(batch.batchId.prefix(8))).json"
            panel.message = "Подтвержденные изменения: \(batch.items.count) карточек. Загружайте сначала в тестовую базу."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try JSONCodec.encode(batch).write(to: url, options: .atomic)
            for i in self.workspace!.states.indices {
                if batch.items.contains(where: { $0.id == self.workspace!.states[i].id }) {
                    self.workspace!.states[i].exportedFingerprint = self.workspace!.states[i].draft.fingerprint
                    self.workspace!.states[i].lastBatchId = batch.batchId
                }
            }
            save()
            message = "Сохранен пакет из \(batch.items.count) карточек. Остальные подтвержденные карточки остаются в проекте."
        } catch { self.error = error.localizedDescription }
    }
    func webSearch(_ p: Product) {
        let query = "\(p.brand) \(p.article) \(p.name)"
        var parts = URLComponents(string: "https://yandex.ru/search/")!
        parts.queryItems = [URLQueryItem(name: "text", value: query)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}
