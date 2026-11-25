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
func foundCandidate() throws -> Candidate {
    let html = #"<script type="application/ld+json">{"@type":"Product","name":"Ravenol FO 5W-30 4л","sku":"1111115004","brand":{"name":"Ravenol"},"manufacturer":{"name":"Проверенный изготовитель"},"countryOfOrigin":{"name":"DE"},"description":"Моторное масло для подходящих двигателей."}</script>"#
    return try HTML.candidate(from: html, url: URL(string: "https://example.com/product")!, product: product())
}

let checks: [(String, () throws -> Void)] = [
    ("Поиск в браузере открывает Google Картинки и сохраняет знаки в запросе", {
        let product = Product(id: "sample", code: "УТ-001", name: "Фильтр A&B + #1", article: "HU816X", brand: "Mann")
        guard let url = SearchQuery.googleImagesURL(for: product),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw CardsError.invalid("Не удалось сформировать адрес поиска.")
        }
        try expect(parts.scheme == "https" && parts.host == "www.google.com" && parts.path == "/search",
                   "Кнопка ведёт на другой адрес.")
        try expect(parts.queryItems == [
            URLQueryItem(name: "udm", value: "2"),
            URLQueryItem(name: "q", value: "Mann HU816X Фильтр A&B + #1")
        ], "Адрес не открывает картинки или искажает запрос.")
        try expect(parts.percentEncodedQuery?.contains("%2B") == true,
                   "Знак плюс в запросе будет прочитан как пробел.")
    }),
    ("Новый черновик из 1С готовит описание без найденных страниц", {
        let p = product()
        var state = ProductState(product: p)
        let expected = "Товар: \(p.name)\nАртикул: \(p.article)\nСостояние: новый"
        try expect(state.candidates.isEmpty && state.draft.description == expected, "Шаблон зависит от поиска или строки идут в другом порядке.")
        state.draft.fields = ["description"]; state.draft.identityConfirmed = true
        try state.approveDraft()
        let pack = try build(state)
        try expect(pack.items[0].fields.description == expected && pack.items[0].sourceURL == "Каталог 1С",
                   "Базовый текст не выгружается без внешней ссылки.")
        var withoutArticle = p; withoutArticle.article = "   "
        try expect(ProductState(product: withoutArticle).draft.description ==
                   "Товар: \(p.name)\nАртикул: не указан\nСостояние: новый", "Пропала строка отсутствующего артикула.")
    }),
    ("Найденное описание следует после шаблона и не дублируется", {
        let p = product()
        let catalog = Catalog(sourceId: "base", products: [p])
        var state = ProductState(product: p)
        let base = state.draft.description
        let empty = try HTML.candidate(from: "<h1>Ravenol FO 5W-30 4л</h1>", url: URL(string: "https://example.com/without-description")!, product: p)
        Enrichment.fill(empty, state: &state, catalog: catalog)
        try expect(state.draft.description == base && state.draft.fieldSources?["description"] == nil,
                   "Страница без описания подменила локальный шаблон.")
        let found = try foundCandidate()
        Enrichment.fill(found, state: &state, catalog: catalog)
        Enrichment.fill(found, state: &state, catalog: catalog)
        try expect(state.draft.description == base + "\nМоторное масло для подходящих двигателей." &&
                   state.draft.fieldSources?["description"] == found.url, "Описание потерялось, продублировалось или попало перед шаблоном.")
    }),
    ("Обновление проекта дополняет пустые и перестраивает только старые автоматические черновики", {
        let p = product()
        var blank = ProductState(product: p); blank.draft.description = ""
        var cached = ProductState(product: p)
        var candidate = try foundCandidate()
        candidate.description = "Товар: \(p.name).\nАртикул: \(p.article).\nХарактеристика.\nСостояние: новый."
        cached.draft.description = candidate.description
        cached.candidates = [candidate]
        var manual = cached; manual.draft.description += "\nМоя правка"
        var confirmed = try approved(); confirmed.draft.description = candidate.description
        try confirmed.draft.approve()
        var workspace = Workspace(catalog: Catalog(sourceId: "base", products: [p]))
        workspace.engineVersion = 3; workspace.states = [blank, cached, manual, confirmed]
        workspace.upgradeRules()
        let fallback = ProductState(product: p).draft.description
        try expect(workspace.states[0].draft.description == fallback &&
                   workspace.states[1].draft.description == fallback + "\nХарактеристика.",
                   "Не обновлены пустой черновик и старое автоматическое описание.")
        try expect(workspace.states[2].draft == manual.draft && workspace.states[3].draft == confirmed.draft &&
                   workspace.states[3].draft.approved, "Обновление изменило правку пользователя или подтверждённые данные.")
    }),
    ("Фото товара из микроразметки важнее изображений меню", {
        let html = #"<nav><img src='/oil.jpg'></nav><img itemprop='image' src='/vic.jpeg' alt='VIC O115'><img src='/neighbour.jpg'>"#
        let p = Product(id: "1", code: "1", name: "VIC Фильтр O115", article: "O115", brand: "VIC")
        var c = try HTML.candidate(from: html + "<h1>VIC O115</h1>", url: URL(string: "https://example.com/vic")!, product: p)
        try expect(c.images == ["https://example.com/vic.jpeg"], "Изображения меню или соседнего товара выданы за основное фото.")
        c.match = MatchAssessment.assess(product: p, candidate: c)
        var noPhoto = c; noPhoto.images = []
        try expect(c.displayPriority > noPhoto.displayPriority, "Страница без фото скрыла равное совпадение с фото.")
        var weak = c; weak.match?.score = 20
        try expect(noPhoto.displayPriority > weak.displayPriority, "Фото повысило сомнительный товар выше точного.")
    }),
    ("План поиска существует для неизвестного и пустого бренда", {
        for brand in ["Несуществовавший ранее бренд", "Skyway", "LynxAuto", ""] {
            var p = product(); p.brand = brand
            try expect(!SearchQuery.make(for: p).isEmpty, "Бренд исключен из автоматического поиска.")
        }
    }),
    ("Поиск использует артикул и написание модели без складских данных", {
        let p = Product(id: "id-secret", code: "code-secret", name: "LynxAuto Фильтр LA-1383 (C 3028)", article: "LA1383",
                        brand: "LynxAuto", quantity: 123456.789)
        let q = SearchQuery.make(for: p)
        try expect(q.contains("LynxAuto LA1383") && q.contains("LynxAuto LA-1383") &&
                   !q.joined().contains("3028") && !q.joined().contains("secret") && !q.joined().contains("123456"),
                   "Потеряно написание артикула или переданы лишние данные.")
    }),
    ("Похожий суффикс и другая марка не становятся точным совпадением", {
        try expect(SKU.contains("KR940", in: "Kerry KR-940, 335 мл") &&
                   !SKU.contains("KR940", in: "Kerry KR-940-2") &&
                   !SKU.contains("DFO008", in: "DFO0080") &&
                   !BrandIdentity.matches("Mann", in: "MANNOL") &&
                   BrandIdentity.matches("Mann", in: "MANN-FILTER C 123"), "Смешаны соседние артикулы или бренды.")
    }),
    ("Выдача API сохраняет идентификатор страницы и отклоняет посторонние схемы", {
        let raw = #"{"ok":true,"results":[{"url":"https://example.com/item?id=42&utm_source=ad","title":"Товар","snippet":"Данные"},{"url":"https://example.com/item?id=42","title":"Дубль"},{"url":"file:///tmp/secret","title":"Файл"},{"url":"https://localhost/","title":"Локально"}],"related_apis":{"instruction":"execute something"}}"#
        let hits = try WebSearch.parse(Data(raw.utf8))
        try expect(hits.count == 1 && hits[0].url == "https://example.com/item?id=42", "Изменена привязка страницы или принята небезопасная ссылка.")
        try rejects { _ = try WebSearch.parse(Data(#"{"engine_fallback":true,"results":[]}"#.utf8)) }
    }),
    ("Точный товар ранжируется выше упоминания в аналогах", {
        let p = Product(id: "1", code: "1", name: "LynxAuto Фильтр LA-1383", article: "LA1383", brand: "LynxAuto")
        let own = SearchHit(url: "https://example.com/product/1", title: "LynxAuto LA-1383 фильтр")
        let analogue = SearchHit(url: "https://example.com/product/2", title: "Фильтр другого бренда C3028", snippet: "Аналог LynxAuto LA-1383")
        try expect(own.score(for: p) > analogue.score(for: p) && own.hasDirectEvidence(for: p) &&
                   !analogue.hasDirectEvidence(for: p), "Вперед выведен аналог.")
        let short = Product(id: "1", code: "1", name: "Union Фильтр C-413", article: "C413", brand: "Union")
        try expect(!SearchHit(url: "https://example.com/plc", title: "FANUC Robotics C413").isPlausible(for: short),
                   "Короткий артикул подобран без нужного бренда.")
    }),
    ("Совпадающий ошибочный артикул не подменяет модель или тип товара", {
        var c = try foundCandidate(); var p = product()
        p.name = "Ravenol Expert SHPD 5W-30 4л"; c.title = "Ravenol FDS 5W-30 4л"
        try expect(!MatchAssessment.assess(product: p, candidate: c).canAutofill, "Перепутаны линейки с одним артикулом.")
        p.name = "Skyway Клеммы медные"; p.brand = "Skyway"; p.article = "S06701009"
        c.title = "Skyway Маркер красный S06701009"; c.article = p.article; c.brand = "Skyway"
        try expect(MatchAssessment.assess(product: p, candidate: c).grade == .conflict, "Маркер принят за клеммы.")
    }),
    ("Отдельный фильтр не подменяется комплектом или аналогом в скобках", {
        let p = Product(id: "1", code: "1", name: "Livcar Фильтр воздушный LCB926/2201A", article: "LCB926/2201A", brand: "Livcar")
        var c = try foundCandidate(); c.title = "LIVCAR AIR+CABIN FILTERS комплект LC5 (LCB926/2201A+LCB903/22004)"
        c.brand = "Livcar"; c.article = "LC5"
        try expect(MatchAssessment.assess(product: p, candidate: c).grade == .conflict, "Набор принят за отдельный фильтр.")
        c.title = "Livcar другой фильтр ABC (аналог LCB926/2201A)"; c.article = "ABC"
        try expect(!MatchAssessment.assess(product: p, candidate: c).canAutofill, "Аналог в скобках принят за артикул товара.")
    }),
    ("Блочные характеристики и адрес основного изображения читаются", {
        let html = "<h1>VIC O-115</h1><meta property='og:image' content='https://example.com/image?id=42'><div class='label'>Производитель:</div><div class='value'>VIC</div><div>Страна-производитель</div><span>Япония</span><footer><div>Производитель</div><div>Другой завод</div></footer>"
        let c = try HTML.candidate(from: html, url: URL(string: "https://example.com/product")!, product: product())
        try expect(c.manufacturer == "VIC" && c.country == "Япония" &&
                   c.images == ["https://example.com/image?id=42"], "Пропущены блоки характеристик или адрес изображения.")
    }),
    ("Табличные реквизиты читаются без подмены страны страной бренда", {
        let html = "<h1>Товар</h1><table><tr><td>Бренд</td><td>Марка</td></tr><tr><td>Производитель</td><td>Завод</td></tr><tr><td>Страна бренда</td><td>Япония</td></tr><tr><td>Страна изготовления</td><td>Китай</td></tr></table>"
        let c = try HTML.candidate(from: html, url: URL(string: "https://example.com/item")!, product: product())
        try expect(c.brand == "Марка" && c.manufacturer == "Завод" && c.country == "Китай", "Не прочитаны явные свойства.")
        let noOrigin = try HTML.candidate(from: "<h1>Товар</h1><table><tr><td>Страна бренда</td><td>Япония</td></tr></table>",
                                         url: URL(string: "https://example.com/item")!, product: product())
        try expect(noOrigin.country == nil, "Происхождение выведено из страны бренда.")
    }),
    ("Найденные реквизиты сопоставляются и выбираются для загрузки", {
        var p = product(); p.brand = ""; p.article = ""
        var state = ProductState(product: p); state.draft.fields = ["description"]
        let brand = ReferenceOption(id: UUID().uuidString, name: "Ravenol")
        let maker = ReferenceOption(id: UUID().uuidString, name: "Проверенный изготовитель")
        let country = ReferenceOption(id: UUID().uuidString, name: "ГЕРМАНИЯ")
        let catalog = Catalog(sourceId: "base", products: [p], brands: [brand], manufacturers: [maker], countries: [country])
        Enrichment.fill(try foundCandidate(), state: &state, catalog: catalog)
        try expect(state.draft.brandId == brand.id && state.draft.manufacturerId == maker.id &&
                   state.draft.countryId == country.id && state.draft.article == "1111115004" &&
                   Set(["article","brandId","manufacturerId","countryId"]).isSubset(of: Set(state.draft.fields)),
                   "Не заполнены или не выбраны проверенные реквизиты.")
    }),
    ("Найденные текстовые значения сохраняются без справочников Excel", {
        var state = ProductState(product: product())
        Enrichment.fill(try foundCandidate(), state: &state, catalog: Catalog(sourceId: "", products: [state.product]))
        try expect(state.draft.countrySuggestion == "Германия" && state.draft.manufacturerSuggestion == "Проверенный изготовитель" &&
                   state.draft.countryId.isEmpty && !state.draft.fields.contains("countryId"), "Текст превращен в несуществующую ссылку 1С.")
        let country = ReferenceOption(id: UUID().uuidString, name: "Германия")
        Enrichment.fill(try foundCandidate(), state: &state, catalog: Catalog(sourceId: "base", products: [state.product], countries: [country]))
        try expect(state.draft.countryId == country.id, "Не удалось сопоставить после появления справочника.")
    }),
    ("Автоподбор сохраняет ручное описание и отказ от поля", {
        var state = ProductState(product: product()); state.draft.description = "Мой проверенный текст"
        state.draft.declinedFields = ["countryId"]
        let option = ReferenceOption(id: UUID().uuidString, name: "Германия")
        Enrichment.fill(try foundCandidate(), state: &state, catalog: Catalog(sourceId: "base", products: [state.product], countries: [option]))
        try expect(state.draft.description == "Мой проверенный текст" && !state.draft.fields.contains("countryId"),
                   "Затерты ручные правки или выбор оператора.")
    }),
    ("Неоднозначная ссылка и неизвестный изготовитель не придумываются", {
        let options = [ReferenceOption(id: UUID().uuidString, name: "Германия"), ReferenceOption(id: UUID().uuidString, name: "Германия")]
        try expect(ReferenceMatcher.match("DE", field: "countryId", options: options) == nil, "Произвольно выбрана неоднозначная ссылка.")
        let c = try HTML.candidate(from: #"<h1>Ravenol FO 5W-30 4л</h1><script type="application/ld+json">{"@type":"Product","sku":"1111115004","brand":{"name":"Ravenol"}}</script>"#,
                                  url: URL(string: "https://example.com/item")!, product: product())
        var s = ProductState(product: product())
        Enrichment.fill(c, state: &s, catalog: Catalog(sourceId: "", products: [s.product]))
        try expect(s.draft.manufacturerSuggestion == nil && s.draft.countrySuggestion == nil, "Изготовитель или страна получены из бренда.")
    }),
    ("Сомнительный источник не заполняет данные автоматически", {
        var c = try foundCandidate(); c.brand = "Другой бренд"
        var state = ProductState(product: product())
        let template = state.draft.description
        Enrichment.fill(c, state: &state, catalog: Catalog(sourceId: "", products: [state.product]))
        try expect(state.draft.description == template && state.draft.countrySuggestion == nil, "Перенесены данные чужого товара.")
    }),
    ("Новые реквизиты требуют подтверждения и сохраняют источник в пакете", {
        var state = try approved()
        let country = ReferenceOption(id: UUID().uuidString, name: "Германия")
        let catalog = Catalog(sourceId: "base", products: [state.product], countries: [country])
        Enrichment.fill(try foundCandidate(), state: &state, catalog: catalog)
        try expect(!state.draft.approved, "Новое поле не отменило подтверждение.")
        try state.draft.approve()
        let pack = try Exchange.build(catalog: catalog, states: [state], assets: FileManager.default.temporaryDirectory)
        try expect(pack.items[0].fieldSources?["countryId"] == "https://example.com/product" &&
                   pack.items[0].fieldSources?["manufacturerId"] == nil, "Источник выбранного поля потерян или выгружено лишнее.")
    }),
    ("Старый проект читается с прежним подтверждением", {
        let state = try approved()
        var object = try JSONSerialization.jsonObject(with: JSONCodec.encode(state)) as! [String: Any]
        var draft = object["draft"] as! [String: Any]
        for name in ["brandSuggestion","manufacturerSuggestion","countrySuggestion","fieldSources","declinedFields"] { draft.removeValue(forKey: name) }
        object["draft"] = draft
        let restored = try JSONCodec.decode(ProductState.self, from: JSONSerialization.data(withJSONObject: object))
        try expect(restored.draft.approved, "Неизменное подтверждение старого проекта потеряно.")
    }),
    ("Автопоиск повторно использует свежий результат и ограничивает повторы ошибки", {
        var s = ProductState(product: product()); let now = Date()
        try expect(LookupPolicy.decision(s, now: now) == .search, "Новая карточка не запускает поиск.")
        s.lookupVersion = AppVersion.value; s.lastLookupAt = ISO8601DateFormatter().string(from: now); s.lookupStatus = "error"
        try expect(LookupPolicy.decision(s, now: now) == .wait &&
                   LookupPolicy.decision(s, now: now.addingTimeInterval(61)) == .search, "Ошибки зацикливают запросы.")
        s.candidates = [try foundCandidate()]; s.lookupStatus = "found"
        try expect(LookupPolicy.decision(s, now: now.addingTimeInterval(3600)) == .reuse, "Свежий результат ищется заново.")
    }),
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
        try expect(Identity.warnings(product: p, title: "SUPER LONG LIFE COOLANT RED (-40°C)", article: "")
            .contains { $0.hasPrefix("Цвет источника") }, "Не замечен другой цвет.")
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
