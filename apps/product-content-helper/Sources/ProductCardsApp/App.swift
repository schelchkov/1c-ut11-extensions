import SwiftUI
import AppKit
import CardsCore

@main
struct ProductCardsApp: App {
    @StateObject private var store = WorkspaceStore()
    var body: some Scene {
        WindowGroup("Карточки 1С") {
            MainView().environmentObject(store)
                .frame(minWidth: 1120, minHeight: 700)
                .onAppear { NSApplication.shared.setActivationPolicy(.regular); NSApplication.shared.activate(ignoringOtherApps: true) }
                .onOpenURL { store.loadCatalog($0) }
        }
        .defaultSize(width: 1340, height: 830)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Импортировать каталог…", action: store.importCatalog).keyboardShortcut("o")
                Button("Импортировать остатки…", action: store.importStock).disabled(store.workspace == nil)
                Divider()
                Button("Экспортировать подтвержденное…", action: store.exportChanges).keyboardShortcut("e")
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var store: WorkspaceStore
    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                sidebar.frame(minWidth: 190, idealWidth: 220, maxWidth: 280)
                productList.frame(minWidth: 320, idealWidth: 380)
                Group {
                    if let state = store.selectedState { DetailView(state: state).id(state.id) }
                    else { emptyState }
                }.frame(minWidth: 560)
            }
            Divider()
            HStack(spacing: 10) {
                if store.busy { ProgressView().controlSize(.small); Button("Остановить", action: store.stop) }
                Text(store.message).font(.caption).lineLimit(2).textSelection(.enabled)
                Spacer()
                Text("Локальный проект · \(AppVersion.value)").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
        }
        .toolbar {
            ToolbarItemGroup {
                Button(action: store.importCatalog) { Label("Каталог", systemImage: "square.and.arrow.down") }
                    .disabled(store.busy)
                Button(action: store.importStock) { Label("Остатки", systemImage: "shippingbox") }
                    .disabled(store.workspace == nil || store.busy)
                Spacer()
                Picker("За один раз", selection: $store.batchCount) {
                    ForEach([1, 5, 10, 20], id: \.self) { Text("\($0)").tag($0) }
                }.frame(width: 100)
                Button {
                    store.startSearch(ids: Array(store.filtered.filter { !$0.draft.approved }.prefix(store.batchCount).map(\.id)))
                } label: { Label("Подобрать", systemImage: "sparkle.magnifyingglass") }
                    .disabled(store.workspace == nil || store.busy)
                Button(action: store.exportChanges) { Label("В 1С", systemImage: "square.and.arrow.up") }
                    .disabled(store.pendingCount == 0 || store.busy)
            }
        }
        .onChange(of: store.brand) { _ in store.selected = store.filtered.first?.id }
        .alert("Требуется внимание", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("Понятно") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("КАРТОЧКИ ТОВАРОВ").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 20).padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(store.workspace?.states.count ?? 0)").font(.system(size: 32, weight: .semibold, design: .rounded))
                Text("в каталоге").font(.caption).foregroundStyle(.secondary)
                Text("Подтверждено: \(store.approvedCount)").font(.subheadline).padding(.top, 6)
                Text("В следующий пакет: \(store.pendingCount)").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 16)
            Divider()
            Picker("Показать", selection: $store.filter) {
                ForEach(["Все", "Есть подбор", "Требуют проверки", "Повторяющиеся артикулы", "Подтверждены", "В наличии"], id: \.self) { Text($0) }
            }.pickerStyle(.radioGroup).padding(.horizontal, 16)
            Divider()
            Text("БРЕНД").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 16)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Найти бренд", text: $store.brandQuery).textFieldStyle(.plain)
                if !store.brandQuery.isEmpty {
                    Button { store.brandQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(7).background(.background, in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 12)
            if !store.brand.isEmpty {
                HStack {
                    Text(store.brand).font(.caption).lineLimit(1)
                    Spacer()
                    Button("Сбросить") { store.brand = "" }.controlSize(.small)
                }.padding(.horizontal, 16)
            }
            List(selection: $store.brand) {
                Text("Все бренды").tag("")
                ForEach(store.brands, id: \.self) { Text($0).tag($0) }
            }.listStyle(.sidebar)
        }.background(Color(nsColor: .controlBackgroundColor))
    }
    private var productList: some View {
        VStack(spacing: 0) {
            TextField("Название, артикул или код", text: $store.query)
                .textFieldStyle(.roundedBorder).padding(12)
            HStack { Text("Найдено: \(store.filtered.count)").font(.caption).foregroundStyle(.secondary); Spacer() }
                .padding(.horizontal, 14).padding(.bottom, 8)
            List(selection: $store.selected) {
                ForEach(store.filtered) { state in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            Text(state.product.name).font(.system(size: 13, weight: .medium)).lineLimit(3)
                            Spacer(minLength: 4)
                            if state.draft.approved { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if !state.notes.isEmpty { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange) }
                        }
                        HStack {
                            Text(state.product.article.isEmpty ? "Без артикула" : state.product.article)
                            Spacer()
                            Text(state.product.code)
                        }.font(.caption).foregroundStyle(.secondary)
                        if !state.candidates.isEmpty {
                            Text(state.draft.approved ? "Подтверждено" : "Подбор найден · нужен просмотр")
                                .font(.caption2).foregroundStyle(state.draft.approved ? .green : .blue)
                        }
                    }.padding(.vertical, 7).tag(state.id)
                }
            }.listStyle(.inset)
        }
    }
    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Фото и описания для 1С").font(.title2.weight(.semibold))
            Text("Импортируйте каталог, подберите материалы\nи подтвердите изменения перед загрузкой.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Импортировать каталог", action: store.importCatalog).buttonStyle(.borderedProminent)
            Text("Бесплатные источники · прогресс хранится на вашем Mac").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DetailView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let state: ProductState
    @State private var address = ""
    @State private var detailsExpanded = true
    private var current: ProductState { store.workspace?.states.first { $0.id == state.id } ?? state }
    private var p: Product { current.product }
    private var d: Draft { current.draft }
    private var duplicates: [Product] { store.workspace?.catalog.duplicateProducts(for: p) ?? [] }
    private func text(_ key: WritableKeyPath<Draft, String>) -> Binding<String> {
        Binding(get: { current.draft[keyPath: key] }, set: { value in
            store.modify(state.id) {
                $0.draft[keyPath: key] = value
                if key == \Draft.article || key == \Draft.sourceURL { $0.draft.articleCorrectionConfirmed = nil }
            }
        })
    }
    private func flag(_ field: String) -> Binding<Bool> {
        Binding(get: { d.fields.contains(field) }, set: { checked in
            store.modify(state.id) {
                $0.draft.fields.removeAll { $0 == field }
                var declined = $0.draft.declinedFields ?? []
                declined.removeAll { $0 == field }
                if checked { $0.draft.fields.append(field) } else { declined.append(field) }
                $0.draft.declinedFields = declined.isEmpty ? nil : declined
            }
        })
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(p.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                    HStack {
                        Text(p.code)
                        Text("·")
                        Text(p.article.isEmpty ? "Артикул не заполнен" : p.article)
                        Spacer()
                        Text(p.quantity.map { "В наличии: \($0.formatted()) \(p.unit)" } ?? "Остаток не подтвержден")
                    }.font(.caption).foregroundStyle(.secondary)
                    if !p.writable {
                        Label("Каталог из Excel: доступен подбор. Для записи потребуется JSON из обработки 1С.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !current.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(current.notes, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption) }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }
                if p.isBulk {
                    Label("Продажа на розлив: 1 шт. = 1 л. Остаток указан в литрах.", systemImage: "drop")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Найти автоматически") { store.startSearch(ids: [state.id]) }.disabled(store.busy)
                    Button("Поиск в браузере") { store.openImageSearch(p) }
                        .help("Открыть Google Картинки")
                    Spacer()
                    Button("Свое фото…") { store.ownPhoto(state.id) }
                }
                if d.approved && current.exportedFingerprint == d.fingerprint {
                    HStack {
                        Label("Пакет сохранен. Загрузка в 1С выполняется отдельно.", systemImage: "shippingbox")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Вернуть в очередь") {
                            store.modify(state.id) { $0.exportedFingerprint = nil; $0.lastBatchId = nil }
                        }.controlSize(.small)
                    }
                }
                HStack {
                    TextField("https://… — страница товара", text: $address).textFieldStyle(.roundedBorder)
                    Button("Прочитать") { store.loadPage(address, id: state.id) }.disabled(store.busy || address.isEmpty)
                }.onAppear { address = d.sourceURL.hasPrefix("https://") ? d.sourceURL : "" }
                if let candidate = current.candidates.first {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Найденный источник").font(.headline)
                        Text(candidate.title).font(.subheadline).textSelection(.enabled)
                        if !candidate.article.isBlank {
                            Text("Артикул источника: \(candidate.article)").font(.caption).textSelection(.enabled)
                        }
                        if let url = URL(string: candidate.url) { Link("Открыть страницу товара", destination: url) }
                        ForEach(candidate.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                        if let match = candidate.match {
                            ForEach(match.reasons, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                            if !match.canAutofill {
                                Button("Использовать этот источник после сверки") { store.useCandidate(state.id) }
                            }
                        }
                        if p.isBulk {
                            Text("Фото производителя показаны для сверки товара. Проверьте, что выбранное изображение корректно отражает продажу на розлив.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(Array(candidate.images.prefix(6)), id: \.self) { url in
                                RemotePhoto(address: url, productId: state.id)
                            }
                        }
                    }.padding(14).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                }
                if !d.images.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Выбранные фотографии").font(.headline)
                        ForEach(Array(d.images.enumerated()), id: \.element.id) { index, asset in
                            HStack(spacing: 14) {
                                LocalPhoto(url: store.assets.appendingPathComponent(asset.fileName))
                                    .frame(width: 110, height: 90)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(index == 0 ? "Основное изображение" : "Дополнительное изображение").font(.subheadline)
                                    Text("\((Double(asset.bytes) / 1_000_000).formatted(.number.precision(.fractionLength(2)))) МБ")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if index > 0 {
                                        Button("Сделать основным") { store.modify(state.id) { $0.draft.images.remove(at: index); $0.draft.images.insert(asset, at: 0) } }
                                    }
                                }
                                Spacer()
                                Button { store.modify(state.id) { $0.draft.images.removeAll { $0.id == asset.id } } } label: { Image(systemName: "trash") }
                            }
                        }
                    }
                }
                Toggle("Загрузить выбранные фотографии", isOn: flag("image")).disabled(!p.imageIds.isEmpty)
                if d.images.isEmpty {
                    Text("Фотографии пока не выбраны. Для загрузки только текста снимите флажок фото.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    Toggle("Заполнить описание", isOn: flag("description")).font(.headline).disabled(!p.description.isBlank)
                    Spacer()
                    Text("\(d.description.utf16.count) / 1024").font(.caption.monospacedDigit())
                        .foregroundStyle(d.description.utf16.count > 1024 ? .red : .secondary)
                }
                TextEditor(text: text(\.description)).font(.system(size: 13)).frame(minHeight: 175)
                    .padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                if duplicates.count > 1 {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Исправление повторяющегося артикула").font(.headline)
                        ForEach(duplicates) { item in
                            Text("\(item.code): \(item.name)").font(.caption).textSelection(.enabled)
                        }
                        Text("Текущий артикул: \(p.article). Совпадение само по себе не доказывает ошибку. Проверьте источник и фасовку каждого товара.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Заменить артикул этой карточки", isOn: flag("article"))
                        TextField("Проверенный новый артикул", text: text(\.article)).textFieldStyle(.roundedBorder)
                        if let candidate = current.candidates.first, !candidate.article.isBlank {
                            Button("Взять артикул источника") {
                                store.modify(state.id) {
                                    $0.draft.article = candidate.article
                                    $0.draft.articleCorrectionConfirmed = nil
                                }
                            }
                        }
                        Toggle("Проверил новый артикул по странице источника", isOn: Binding(
                            get: { d.articleCorrectionConfirmed == true },
                            set: { value in store.modify(state.id) { $0.draft.articleCorrectionConfirmed = value } }))
                    }.padding(14).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
                DisclosureGroup("Недостающие реквизиты", isExpanded: $detailsExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        if p.article.isBlank { HStack {
                            Toggle("Артикул", isOn: flag("article")).frame(width: 150, alignment: .leading).disabled(!p.article.isBlank)
                            TextField(p.article.isEmpty ? "Подтвержденный артикул" : p.article, text: text(\.article))
                                .disabled(!p.article.isBlank).textFieldStyle(.roundedBorder)
                        } }
                        referenceRow("Бренд", field: "brandId", key: \.brandId, nameKey: \.brandSuggestion,
                                     options: store.workspace?.catalog.brands ?? [], existing: p.brandId, existingName: p.brand)
                        referenceRow("Изготовитель", field: "manufacturerId", key: \.manufacturerId, nameKey: \.manufacturerSuggestion,
                                     options: store.workspace?.catalog.manufacturers ?? [], existing: p.manufacturerId, existingName: p.manufacturer)
                        referenceRow("Страна", field: "countryId", key: \.countryId, nameKey: \.countrySuggestion,
                                     options: store.workspace?.catalog.countries ?? [], existing: p.countryId, existingName: p.country)
                        Text("Значения выбираются из справочников экспортированной базы. Новые элементы не создаются.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 10)
                }
                TextField("Источник сведений / личное фото", text: text(\.sourceURL)).textFieldStyle(.roundedBorder)
                Toggle("Сверил товар, фасовку и выбранные фотографии", isOn: Binding(
                    get: { d.identityConfirmed }, set: { value in store.modify(state.id) { $0.draft.identityConfirmed = value } }))
                HStack {
                    Button(d.approved ? "Подтверждено" : "Подтвердить карточку") { store.approve(state.id) }
                        .buttonStyle(.borderedProminent).disabled(d.approved)
                    Spacer()
                    if d.approved { Label("Готово к пакету", systemImage: "checkmark.circle").foregroundStyle(.green) }
                }
                Text("Любое изменение выбранных полей или фотографий потребует нового подтверждения.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }.onAppear { store.cardOpened(state.id) }
            .onDisappear { store.cardClosed(state.id) }
    }
    private func referenceRow(_ title: String, field: String, key: WritableKeyPath<Draft, String>,
                              nameKey: WritableKeyPath<Draft, String?>, options: [ReferenceOption],
                              existing: String, existingName: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Toggle(title, isOn: flag(field)).frame(width: 150, alignment: .leading)
                    .disabled(!existing.isEmpty || options.isEmpty)
                if !existing.isEmpty || !existingName.isBlank {
                    Text(existingName.isBlank ? options.first(where: { $0.id == existing })?.name ?? "Уже заполнено" : existingName)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                } else if !options.isEmpty {
                    Picker(title, selection: text(key)) {
                        Text("Не выбрано").tag("")
                        ForEach(options) { Text($0.name).tag($0.id) }
                    }.labelsHidden()
                } else {
                    TextField("Пока не найдено", text: Binding(
                        get: { d[keyPath: nameKey] ?? "" },
                        set: { value in store.modify(state.id) {
                            $0.draft[keyPath: nameKey] = value.isBlank ? nil : value
                            $0.draft.fieldSources?.removeValue(forKey: field)
                        } })).textFieldStyle(.roundedBorder)
                }
            }
            if let proposed = d[keyPath: nameKey], !proposed.isBlank, existing.isEmpty {
                if !options.isEmpty && d[keyPath: key].isEmpty {
                    Text("Найдено: \(proposed). Выберите соответствие в справочнике.").font(.caption).foregroundStyle(.secondary)
                } else if options.isEmpty && existingName.isBlank {
                    Text("Значение найдено. Для записи нужна выгрузка справочников из 1С.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let address = d.fieldSources?[field], let url = URL(string: address), url.scheme == "https" {
                Link("Источник значения", destination: url).font(.caption)
            }
        }
    }
}

struct LocalPhoto: View {
    let url: URL
    @State private var showingPhoto = false
    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Button { showingPhoto = true } label: {
                Image(nsImage: image).resizable().scaledToFit().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Увеличить фото")
            .accessibilityLabel("Увеличить фото")
            .sheet(isPresented: $showingPhoto) { PhotoViewer(image: image) }
        }
        else { Image(systemName: "photo").foregroundStyle(.secondary) }
    }
}

struct RemotePhoto: View {
    @EnvironmentObject private var store: WorkspaceStore
    let address: String
    let productId: String
    @State private var asset: ImageAsset?
    @State private var problem: String?
    @State private var loading = true
    var body: some View {
        VStack(spacing: 7) {
            if let asset {
                LocalPhoto(url: store.assets.appendingPathComponent(asset.fileName)).frame(height: 112)
                Button("Выбрать") { store.addImage(asset, id: productId) }.controlSize(.small)
            } else if loading {
                ProgressView().frame(height: 112)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo").font(.title2)
                    Button("Повторить") { Task { await load() } }.controlSize(.small)
                }.frame(maxWidth: .infinity).frame(height: 112)
            }
            if let problem { Text(problem).font(.caption2).foregroundStyle(.orange).lineLimit(3) }
        }.padding(7).background(.background, in: RoundedRectangle(cornerRadius: 8))
            .task(id: address) { await load() }
    }
    @MainActor private func load() async {
        guard asset == nil else { return }
        loading = true; problem = nil
        defer { loading = false }
        do {
            let downloaded = try await store.preview(address)
            try Task.checkCancellation()
            asset = downloaded
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
