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
    private var jobToken: UUID?
    private var automaticProduct: String?
    private var pendingAutomatic: String?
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
                let previousVersion = restored.engineVersion
                restored.upgradeRules()
                let changed = restored.engineVersion != previousVersion
                let backup = home.appendingPathComponent("workspace.before-0.4.1.json")
                if changed && !FileManager.default.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .atomic)
                }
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
        cancelLookup()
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
        if automaticProduct != nil { cancelLookup() }
        guard !busy else { return }
        busy = true; error = nil
        let token = UUID(); jobToken = token
        job = Task {
            defer { finishLookup(token) }
            var done = 0
            for id in ids {
                if Task.isCancelled { break }
                guard let p = workspace?.states.first(where: { $0.id == id })?.product else { continue }
                message = "Подбор \(done + 1) из \(ids.count): \(p.name)"
                do {
                    try await lookup(id)
                } catch is CancellationError { break }
                catch { recordLookupError(id, error) }
                done += 1
            }
            if jobToken == token {
                message = Task.isCancelled ? "Подбор остановлен. Прогресс сохранен." : "Подбор завершен: \(done) товаров. Проверьте результаты."
            }
        }
    }
    func cardOpened(_ id: String) {
        if automaticProduct != nil { cancelLookup() }
        guard let current = workspace?.states.first(where: { $0.id == id }) else { return }
        if busy { pendingAutomatic = id; return }
        if !current.candidates.isEmpty {
            let catalog = workspace!.catalog
            var filled = current
            for candidate in current.candidates { Enrichment.fill(candidate, state: &filled, catalog: catalog) }
            if filled.draft != current.draft { modify(id) { $0.draft = filled.draft } }
        }
        guard LookupPolicy.decision(current) == .search else { return }
        let token = UUID(); jobToken = token; automaticProduct = id; busy = true
        job = Task {
            defer { finishLookup(token) }
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
                try Task.checkCancellation()
                guard selected == id else { return }
                message = "Автоматический подбор: \(current.product.name)"
                try await lookup(id)
                if jobToken == token {
                    let found = workspace?.states.first { $0.id == id }?.lookupStatus == "found"
                    message = found ? "Подбор завершен. Проверьте найденные данные." : "Требуется сверка результата: точное совпадение пока не подтверждено."
                }
            } catch is CancellationError {
                if jobToken == token { message = "Автоматический подбор остановлен." }
            } catch {
                if jobToken == token {
                    recordLookupError(id, error)
                    message = "Не удалось подобрать точную карточку. Можно повторить поиск или указать страницу."
                }
            }
        }
    }
    func cardClosed(_ id: String) {
        if automaticProduct == id { cancelLookup() }
    }
    private func lookup(_ id: String) async throws {
        guard let product = workspace?.states.first(where: { $0.id == id })?.product,
              let exportId = workspace?.catalog.exportId else { return }
        let token = jobToken
        let candidates = try await finder.recommendations(product, onFound: { [weak self] candidate in
            await self?.receivePartial(candidate, id: id, exportId: exportId, token: token)
        })
        try Task.checkCancellation()
        guard workspace?.catalog.exportId == exportId else { return }
        let catalog = workspace!.catalog
        modify(id) { state in
            state.lookupVersion = AppVersion.value
            state.lastLookupAt = ISO8601DateFormatter().string(from: Date())
            state.lookupStatus = candidates.contains { $0.match?.canAutofill == true } ? "found" : "review"
            state.notes.removeAll { $0.hasPrefix("Поиск:") }
            if candidates.isEmpty {
                state.lookupStatus = "not_found"
                state.notes.append("Поиск: надежное совпадение не найдено. Уточните артикул или укажите страницу.")
            } else {
                state.candidates = candidates
                for candidate in candidates { Enrichment.fill(candidate, state: &state, catalog: catalog) }
            }
        }
    }
    private func receivePartial(_ candidate: Candidate, id: String, exportId: String, token: UUID?) {
        guard !Task.isCancelled, jobToken == token, workspace?.catalog.exportId == exportId,
              let catalog = workspace?.catalog else { return }
        modify(id) { state in
            state.candidates.removeAll { $0.url == candidate.url }
            let index = state.candidates.firstIndex { $0.displayPriority < candidate.displayPriority }
                ?? state.candidates.endIndex
            state.candidates.insert(candidate, at: index)
            Enrichment.fill(candidate, state: &state, catalog: catalog)
        }
    }
    private func recordLookupError(_ id: String, _ error: Error) {
        modify(id) {
            $0.lookupVersion = AppVersion.value; $0.lastLookupAt = ISO8601DateFormatter().string(from: Date())
            $0.lookupStatus = "error"
            $0.notes.removeAll { $0.hasPrefix("Поиск:") }
            $0.notes.append("Поиск: \(error.localizedDescription)")
        }
    }
    private func finishLookup(_ token: UUID) {
        guard jobToken == token else { return }
        jobToken = nil; busy = false; automaticProduct = nil
        if let next = pendingAutomatic, next == selected {
            pendingAutomatic = nil; cardOpened(next)
        }
    }
    private func cancelLookup() {
        job?.cancel(); jobToken = nil; automaticProduct = nil; pendingAutomatic = nil; busy = false
    }
    func loadPage(_ address: String, id: String) {
        if automaticProduct != nil { cancelLookup() }
        guard !busy, let p = workspace?.states.first(where: { $0.id == id })?.product,
              let url = URL(string: address) else { error = "Укажите корректный адрес страницы."; return }
        busy = true
        let token = UUID(); jobToken = token
        job = Task {
            defer { finishLookup(token) }
            do {
                let candidate = try await finder.candidate(url, product: p)
                try Task.checkCancellation()
                addCandidate(candidate, to: id); message = "Страница прочитана. Выберите фото и проверьте описание."
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    func addCandidate(_ candidate: Candidate, to id: String) {
        guard let catalog = workspace?.catalog else { return }
        modify(id) { state in
            state.candidates.removeAll { $0.url == candidate.url }; state.candidates.insert(candidate, at: 0)
            Enrichment.fill(candidate, state: &state, catalog: catalog, explicitlyChosen: true)
        }
    }
    func useCandidate(_ id: String) {
        guard let c = workspace?.states.first(where: { $0.id == id })?.candidates.first else { return }
        addCandidate(c, to: id)
    }
    func stop() { job?.cancel(); pendingAutomatic = nil }
    func approve(_ id: String) {
        guard let i = workspace?.states.firstIndex(where: { $0.id == id }) else { return }
        do {
            _ = try Exchange.articleCorrection(catalog: workspace!.catalog, product: workspace!.states[i].product,
                                               draft: workspace!.states[i].draft)
            try workspace!.states[i].approveDraft()
            message = "Карточка подтверждена. Изменение текста или фото отменит подтверждение."
            save()
        } catch { self.error = error.localizedDescription }
    }
    func addImage(_ asset: ImageAsset, id: String) {
        modify(id) { state in
            if !state.draft.images.contains(where: { $0.sha256 == asset.sha256 }) && state.draft.images.count < 6 {
                state.draft.images.append(asset)
                if let source = state.candidates.first(where: { $0.images.contains(asset.sourceURL) }) {
                    state.draft.sourceURL = source.url; state.draft.sourceTitle = source.title
                    var sources = state.draft.fieldSources ?? [:]; sources["image"] = source.url
                    state.draft.fieldSources = sources
                }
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
