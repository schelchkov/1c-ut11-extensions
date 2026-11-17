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
    ("Описания новых брендов читаются из содержимого карточек", {
        let avHTML = "<h1>Биты PH1</h1><meta name='description' content='Реклама магазина'><div class='catalog-element-properties-detail-item-name'>Артикул</div><div class='catalog-element-properties-detail-item-value'>AV-881121</div><div class='catalog-element-properties-detail-item-name'>Размер</div><div class='catalog-element-properties-detail-item-value'>PH1</div>"
        let av = try HTML.candidate(from: avHTML, url: URL(string: "https://avsteel.ru/catalog/344/3206/")!, product: product())
        try expect(av.article == "AV-881121" && av.description.contains("Размер: PH1") && !av.description.contains("Реклама магазина"), "Взята реклама вместо свойств.")
        let avs = try HTML.candidate(from: "<h1>Герметик</h1><div class='page-product_description characteristics left list-unstyled'>Устраняет течи радиатора.<div>Все характеристики</div></div>",
                                     url: URL(string: "https://avs-auto.ru/product/sealant/")!, product: product())
        try expect(avs.description.contains("Устраняет течи радиатора."), "Потеряно описание AVS.")
        let zic = try HTML.candidate(from: "<h1>ZIC X5</h1><div class='scd-text'><span>Масло</span><p>Для бензиновых двигателей.</p></div><span class='scd-si-descr'>132622</span>",
                                     url: URL(string: "https://zicoil.ru/products/x5/oil.html")!,
                                     product: Product(id: "1", code: "1", name: "ZIC X5 1л", article: "132622", brand: "ZIC"))
        try expect(zic.article == "132622" && zic.description.contains("Для бензиновых двигателей."), "Потеряны свойства ZIC.")
        let kerry = try HTML.candidate(from: #"<script type="application/ld+json">{"@type":"Product","name":"Жидкий ключ","additionalProperty":[{"name":"Объём","value":"335 мл"}]}</script>"#,
                                      url: URL(string: "https://kerry.ru/products/key/")!,
                                      product: Product(id: "1", code: "1", name: "Kerry Жидкий ключ 355мл", brand: "Kerry"))
        try expect(kerry.title.contains("335 мл") && kerry.warnings.contains { $0.contains("Фасовка") }, "Пропущена другая фасовка в структурированных свойствах.")
    }),
    ("Розлив любого бренда означает один литр за штуку", {
        for name in ["Kixx GX5 10W-40 1л на розлив", "Другая марка Антифриз 1 л на разлив"] {
            let p = Product(id: "excel:1", code: "1", name: name, unit: "шт")
            let c = try HTML.candidate(from: "<h1>Описание товара</h1>", url: URL(string: "https://example.com/item")!, product: p)
            try expect(p.isBulk && c.description.contains("1 шт. в учете = 1 л.") && p.unit == "шт", "Потеряно правило розлива или изменена единица.")
        }
        try expect(!Product(id: "2", code: "2", name: "Масло 1л в канистре").isBulk, "Заводская фасовка стала розливом.")
    }),
    ("Обновление розлива сохраняет правки и повторно запрашивает подтверждение", {
        var state = try approved(); state.product.name += " на розлив"
        state.draft.description = "Мой текст.\nПродажа на розлив. Единицу продажи сверить с наименованием и учетом."
        try state.draft.approve()
        var workspace = Workspace(catalog: Catalog(sourceId: "base", products: [state.product]))
        workspace.engineVersion = 2; workspace.states = [state]
        workspace.upgradeRules()
        try expect(workspace.states[0].draft.description.hasPrefix("Мой текст.") && !workspace.states[0].draft.approved &&
                   workspace.states[0].draft.description.contains("1 шт. в учете = 1 л."), "Обновление потеряло правки или сохранило старое подтверждение.")
        let count = workspace.states[0].notes.count
        workspace.upgradeRules()
        try expect(workspace.states[0].notes.count == count, "Миграция повторилась.")
    }),
    ("Robots учитывает шаблоны, разрешения и паузу производителя", {
        let rules = RobotsPolicy("User-agent: *\nDisallow: /search/\nDisallow: /*?q=*\nDisallow: /files/\nAllow: /files/photos/\nCrawl-delay: 20\nSitemap: https://example.com/map.xml")
        try expect(!rules.allows(URL(string: "https://example.com/search/?q=SKU")!) &&
                   !rules.allows(URL(string: "https://example.com/catalog/?q=SKU")!) &&
                   rules.allows(URL(string: "https://example.com/files/photos/item.jpg")!) &&
                   rules.crawlDelay == 20 && rules.sitemaps.count == 1, "Неверно прочитаны ограничения источника.")
    }),
    ("Группы robots нескольких агентов не теряют ограничения", {
        let rules = RobotsPolicy("User-agent: Googlebot\nDisallow: /\nUser-agent: *\nUser-agent: Otherbot\nDisallow: /private/\n")
        try expect(rules.allows(URL(string: "https://example.com/catalog/")!) &&
                   !rules.allows(URL(string: "https://example.com/private/data")!), "Перепутаны группы агентов.")
    }),
    ("Открытый индекс производителя различает похожие артикулы", {
        let text = "- [Жидкий ключ](https://kerry.ru/products/key/): артикул KR-940; категория: Смазки\n- [Другое средство](https://kerry.ru/products/other/): артикул KR-940-2; категория: Смазки"
        let records = SourceRecord.markdown(text)
        let exact = records.filter { $0.article.compactIdentifier == "KR940".compactIdentifier }
        try expect(records.count == 2 && exact.count == 1 && exact[0].url.hasSuffix("/key/"), "Подменен суффикс артикула.")
    }),
    ("Товарные ссылки новых брендов отделяются от разделов и чужих сайтов", {
        let av = SourceSite.all.first { $0.brand == "av steel" }!
        let avs = SourceSite.all.first { $0.brand == "avs" }!
        let lukoil = SourceSite.all.first { $0.brand == "лукойл" }!
        try expect(av.matchesBrand("AVSteel") && av.isProductPage(URL(string: "https://avsteel.ru/catalog/344/3206/")!) &&
                   !av.isProductPage(URL(string: "https://avsteel.ru/catalog/344/")!) &&
                   !av.owns(URL(string: "https://avsteel.ru.example.com/catalog/344/3206/")!) &&
                   avs.isProductPage(URL(string: "https://avs-auto.ru/product/item/")!) &&
                   lukoil.isProductPage(URL(string: "https://lukoil-masla.ru/ru/products/ProductCard/product")!), "Сломана адресация источников.")
    }),
    ("Фотографии соседних товаров не примешиваются к основному фото", {
        let html = "<h1>Товар</h1><meta property='og:image' content='https://example.com/main.webp'><img src='/neighbor.jpg'>"
        let c = try HTML.candidate(from: html, url: URL(string: "https://example.com/product")!, product: product())
        try expect(c.images == ["https://example.com/main.webp"], "Подмешано изображение соседнего товара.")
        let fallback = try HTML.candidate(from: "<h1>Товар</h1><meta property='og:image' content='/logo.png'><img src='/item.png'><img src='/upload/resize_cache/123/item.png'>",
                                         url: URL(string: "https://example.com/product")!, product: product())
        try expect(fallback.images == ["https://example.com/item.png"], "Логотип помешал подбору фотографии.")
    }),
    ("Цвет и температура антифриза требуют сверки", {
        let p = Product(id: "1", code: "1", name: "Totachi Антифриз зеленый Super Long Life Coolant -40С 1л", brand: "Totachi")
        try expect(Identity.score(product: p, url: URL(string: "https://totachi.com/catalog/coolants/super-long-life-coolant-red-37-c/")!) == 0, "Подобран другой цвет.")
        let warnings = Identity.warnings(product: p, title: "SUPER LONG LIFE COOLANT GREEN (-37°C)", article: "")
        try expect(warnings.contains { $0.contains("Температурный") }, "Не замечена другая температура.")
        let same = Identity.warnings(product: p, title: "SUPER LONG LIFE COOLANT GREEN (-40°C)", article: "")
        try expect(!same.contains { $0.contains("Температурный") }, "Одинаковая температура выдана за конфликт.")
    }),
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
print("Версия: \(AppVersion.value)")
for (name, action) in checks {
    do { try action(); print("OK: \(name)") }
    catch { failures += 1; print("ОШИБКА: \(name): \(error.localizedDescription)") }
}
print("Проверок: \(checks.count), ошибок: \(failures).")
exit(failures == 0 ? 0 : 1)
