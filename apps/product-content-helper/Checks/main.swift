import Foundation
import CardsCore

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CardsError.invalid(message) }
}
func rejects(_ action: () throws -> Void) throws {
    var rejected = false
    do { try action() } catch { rejected = true }
    try expect(rejected, "Ожидался отказ в некорректной операции.")
}
func product(writable: Bool = true) -> Product {
    Product(id: "11111111-1111-1111-1111-111111111111", code: "УТ-001",
            name: "Ravenol Масло моторное FO 5W-30 4л", article: "1111115004",
            brand: "Ravenol", writable: writable)
}
func approved() throws -> ProductState {
    var state = ProductState(product: product())
    state.draft.description = "Моторное масло, фасовка 4 л."
    state.draft.sourceURL = "https://catalog.ravenol.ru/example/"
    state.draft.fields = ["description"]; state.draft.identityConfirmed = true
    try state.draft.approve(); return state
}
func build(_ state: ProductState, source: String = "base", catalogProduct: Product? = nil) throws -> ChangeEnvelope {
    try Exchange.build(catalog: Catalog(sourceId: source, products: [catalogProduct ?? state.product]),
                       states: [state], assets: FileManager.default.temporaryDirectory)
}

let checks: [(String, () throws -> Void)] = [
    ("Повторяющийся артикул исправляется только с отдельным подтверждением", {
        var state = try approved()
        state.draft.fields = ["article"]; state.draft.article = "ПРОВЕРЕННЫЙ-004"
        var peer = state.product; peer.id = "22222222-2222-2222-2222-222222222222"; peer.code = "УТ-002"
        let catalog = Catalog(sourceId: "base", products: [state.product, peer])
        try state.draft.approve()
        try rejects { _ = try Exchange.build(catalog: catalog, states: [state], assets: FileManager.default.temporaryDirectory) }
        state.draft.articleCorrectionConfirmed = true
        try expect(!state.draft.approved, "Изменение согласия не отменило старое подтверждение.")
        try state.draft.approve()
        let envelope = try Exchange.build(catalog: catalog, states: [state], assets: FileManager.default.temporaryDirectory)
        let item = try JSONCodec.decode(ChangeEnvelope.self, from: JSONCodec.encode(envelope)).items[0]
        try expect(item.articleCorrection && item.baseline.article == state.product.article &&
                   item.fields.article == "ПРОВЕРЕННЫЙ-004" && envelope.items.count == 1,
                   "Потеряно исходное значение или затронута другая карточка.")
    }),
    ("Обычный непустой артикул не заменяется", {
        var state = try approved(); state.draft.fields = ["article"]
        state.draft.article = "НОВЫЙ"; state.draft.articleCorrectionConfirmed = true
        try state.draft.approve()
        try rejects { _ = try build(state) }
    }),
    ("Исправление артикула требует страницы источника", {
        var state = try approved(); state.draft.fields = ["article"]; state.draft.article = "НОВЫЙ"
        state.draft.articleCorrectionConfirmed = true; state.draft.sourceURL = "Личное фото"
        var peer = state.product; peer.id = UUID().uuidString; peer.code = "002"
        try state.draft.approve()
        try rejects {
            _ = try Exchange.build(catalog: Catalog(sourceId: "base", products: [state.product, peer]),
                                   states: [state], assets: FileManager.default.temporaryDirectory)
        }
    }),
    ("Неизмененный артикул не выдается за исправление", {
        var state = try approved(); state.draft.fields = ["article"]; state.draft.article = state.product.article
        state.draft.articleCorrectionConfirmed = true
        var peer = state.product; peer.id = UUID().uuidString; peer.code = "002"
        try state.draft.approve()
        try rejects {
            _ = try Exchange.build(catalog: Catalog(sourceId: "base", products: [state.product, peer]),
                                   states: [state], assets: FileManager.default.temporaryDirectory)
        }
    }),
    ("Ограничение Ln2001 сохраняется без инструкции в SEO-тексте", {
        let p = Product(id: "excel:001", code: "001", name: "Lavr ML101 1л", article: "Ln2001", brand: "Lavr")
        let html = """
        <h1>Промывка ML101 LAVR, 1 л</h1>
        <script type="application/ld+json">{"@type":"Product","sku":"Ln2001","description":"Промывка инжектора."}</script>
        """
        let c = try HTML.candidate(from: html, url: URL(string: "https://lavr.ru/production/ml101/")!, product: p)
        try expect(c.description.contains("Не заливать в топливный бак."), "Потеряно существенное ограничение инструкции.")
    }),
    ("Статьи Lavr не выдаются за карточки товара", {
        let site = SourceSite.all.first { $0.brand == "lavr" }!
        try expect(!site.isProductPage(URL(string: "https://lavr.ru/information/obnovlennaya-ml101/")!), "В подбор попала статья.")
        try expect(site.isProductPage(URL(string: "https://lavr.ru/production/engine/ml101/")!), "Пропущен раздел продукции.")
    }),
    ("Пробелы в исходном описании считаются пустым полем", {
        var state = try approved(); state.product.description = "  "
        let result = try build(state)
        try expect(result.items[0].baseline.description == "  ", "Потеряно исходное значение для сверки с 1С.")
    }),
    ("FO не подменяется линейкой Racing Formel или другой вязкостью", {
        let exact = URL(string: "https://catalog.ravenol.ru/motornoe-maslo-ravenol-fo-5w-30/")!
        let wrong = URL(string: "https://catalog.ravenol.ru/motornoe-maslo-dlya-avtogonok-ravenol-rfs-racing-formel-sport-15w-50/")!
        let other = URL(string: "https://catalog.ravenol.ru/motornoe-maslo-ravenol-fo-5w-40/")!
        try expect(Identity.score(product: product(), url: exact) >= 6, "Пропущена точная линейка.")
        try expect(Identity.score(product: product(), url: wrong) == 0, "Подобрана чужая линейка по части слова.")
        try expect(Identity.score(product: product(), url: other) == 0, "Подобрана другая вязкость.")
    }),
    ("Изменение текста отменяет подтверждение", {
        var state = try approved()
        try expect(state.draft.approved, "Подтверждение не сохранилось.")
        state.draft.description += " Изменено."
        try expect(!state.draft.approved, "Старое подтверждение осталось действительным.")
    }),
    ("Непросмотренные данные не экспортируются", {
        var state = try approved(); state.draft.identityConfirmed = false
        try rejects { _ = try build(state) }
    }),
    ("Excel без источника не разрешает запись", {
        try rejects { _ = try build(approved(), source: "") }
    }),
    ("Непустое описание сохраняется", {
        var state = try approved(); state.product.description = "Уже заполнено"
        try rejects { _ = try build(state) }
    }),
    ("Ограничение 1024 символа", {
        var draft = Draft(); draft.identityConfirmed = true; draft.sourceURL = "Личные сведения"
        draft.fields = ["description"]; draft.description = String(repeating: "я", count: 1024)
        try draft.approve(); draft.description += "я"
        try rejects { try draft.approve() }
    }),
    ("Повторяющиеся коды отклоняются", {
        try rejects { try Catalog(sourceId: "base", products: [product(), product()]).validate() }
    }),
    ("Совпадающие артикулы не объединяют карточки", {
        let a = product(); var b = a
        b.id = "22222222-2222-2222-2222-222222222222"; b.code = "УТ-002"; b.name = "Другая линейка"
        let w = Workspace(catalog: Catalog(sourceId: "base", products: [a, b]))
        try expect(w.states.count == 2 && w.states.allSatisfy { !$0.notes.isEmpty }, "Потеряна неоднозначность.")
    }),
    ("Видны конфликты фасовки, вязкости и артикула", {
        let warnings = Identity.warnings(product: product(), title: "Ravenol FO 5W‑40 1 л", article: "другой")
        try expect(warnings.contains { $0.contains("Фасовка") }, "Не замечена другая фасовка.")
        try expect(warnings.contains { $0.contains("Вязкость") }, "Не замечена другая вязкость.")
        try expect(warnings.contains { $0.contains("Артикул") }, "Не замечен другой артикул.")
    }),
    ("HTML читается как данные, трекеры не становятся фотографиями", {
        let html = """
        <meta property="og:title" content="Ravenol FO 5W-30 4л">
        <meta name="description" content="Моторное масло &amp; характеристики.">
        <script type="application/ld+json">{"@type":"Product","sku":"1111115004","image":"https://example.com/oil.jpg","brand":{"name":"Ravenol"},"manufacturer":{"name":"Изготовитель"},"countryOfOrigin":{"name":"Германия"}}</script>
        <img src="https://mc.yandex.ru/watch/123"><script>execute("delete");</script>
        """
        let c = try HTML.candidate(from: html, url: URL(string: "https://example.com/product")!, product: product())
        try expect(c.article == "1111115004" && c.description.contains("& характеристики"), "Не прочитаны структурированные данные.")
        try expect(!c.description.contains("execute") && c.images == ["https://example.com/oil.jpg"], "В описание или фото попали посторонние элементы.")
        try expect(c.manufacturer == "Изготовитель" && c.country == "Германия" && c.brand == "Ravenol", "Потеряны явно указанные сведения об изготовителе/стране.")
    }),
    ("Отклоняются локальные адреса и пароли в URL", {
        for text in ["file:///tmp/data", "http://example.com", "https://127.0.0.1/", "https://localhost/", "https://user:pass@example.com/"] {
            try rejects { try PublicURL.validate(URL(string: text)!) }
        }
        try PublicURL.validate(URL(string: "https://catalog.ravenol.ru/product/")!)
    }),
    ("Справочное значение должно принадлежать каталогу", {
        var state = try approved(); state.draft.fields.append("countryId")
        state.draft.countryId = "33333333-3333-3333-3333-333333333333"
        try state.draft.approve(); try rejects { _ = try build(state) }
    }),
    ("Экспортируется только выбранное поле", {
        let state = try approved(); let result = try build(state)
        try expect(result.items.count == 1 && result.items[0].fields.description == state.draft.description &&
                   result.items[0].fields.article == nil && result.items[0].images.isEmpty, "Экспортированы лишние поля.")
    }),
    ("Измененная исходная карточка отклоняется", {
        let state = try approved(); var changed = state.product; changed.name += " другая"
        try rejects { _ = try build(state, catalogProduct: changed) }
    }),
    ("Следующий пакет пропускает уже сохраненные карточки", {
        var state = try approved(); state.exportedFingerprint = state.draft.fingerprint
        try rejects { _ = try build(state) }
        state.exportedFingerprint = nil
        let repeated = try build(state)
        try expect(repeated.items.count == 1, "Не удалось повторно поставить карточку в очередь.")
    })
]
var failures = 0
for (name, action) in checks {
    do { try action(); print("OK: \(name)") }
    catch { failures += 1; print("ОШИБКА: \(name): \(error.localizedDescription)") }
}
print("Проверок: \(checks.count), ошибок: \(failures).")
exit(failures == 0 ? 0 : 1)
