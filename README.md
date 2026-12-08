# Расширения для 1С:Управление торговлей 11

Проект разработки расширений для **1С:Предприятие 8.3.22.1750** и **УТ 11.5.12.64**. Основная конфигурация остается типовой.

База клиент-серверная, используется тонкий клиент, режим совместимости — **8.3.17**. Разработка и проверка выполняются на тестовой базе.

## Разработанные расширения

| Расширение | Версия | Что делает | Скачать и исходники |
| --- | --- | --- | --- |
| **Поиск аналогов по артикулу** (`ПА_ПоискАналогов`) | **0.1.2** | Четыре кнопки в два ряда в подборе товаров РМК: ROSSKO, Яндекс и Google ищут по бренду и артикулу; Автотранзит — по артикулу с аналогами. | **[Скачать .cfe](https://github.com/schelchkov/1c-ut11-extensions/releases/download/article-analogs/v0.1.2/pa-article-analogs-0.1.2.cfe)** · [Release](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/article-analogs%2Fv0.1.2) · [Исходники](src/article-analogs/designer/) |
| **Быстрая печать ценников и этикеток** (`БПЦ_БыстраяПечать`) | **0.1.0** | Этикетка выделенной строки РМК; ценник и этикетка из подбора в чек ККМ. Одна позиция, количество 1, цена из подбора, персональные макеты, ручная печать. | **[Скачать .cfe](https://github.com/schelchkov/1c-ut11-extensions/releases/download/quick-label-printing/v0.1.0/bpc-quick-label-printing-0.1.0.cfe)** · [Release](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/quick-label-printing%2Fv0.1.0) · [Исходники](src/quick-label-printing/designer/) |
| **Поиск по фрагментам в РМК** (`ПФ_ПоискПоФрагментам`) | **0.1.2** | Фрагменты названия дополняют обычный поиск, включая артикул. Переключатель изначально включён, состояние общее для рабочего места. Исправлены права кассира на настройки. | **[Скачать .cfe](https://github.com/schelchkov/1c-ut11-extensions/releases/download/fragment-search/v0.1.2/pf-fragment-search-0.1.2.cfe)** · [Release](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/fragment-search%2Fv0.1.2) · [Исходники](src/fragment-search/designer/) |
| **Карточки товаров** (`КТ_КарточкиТоваров`) | **0.1.1** | Выгрузка каталога в помощник на Mac, проверка и загрузка подтверждённых фото и описаний, возврат по исходному пакету. Исправлено открытие диалога выбора файла. | **[Скачать .cfe](https://github.com/schelchkov/1c-ut11-extensions/releases/download/product-cards-extension/v0.1.1/product-cards-extension-0.1.1.cfe)** · [Release](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/product-cards-extension%2Fv0.1.1) · [Исходники](src/product-cards-extension/designer/) |
| **Ревизия склада через ТСД** (`ТСД_РевизияСклада`) | **0.1.0**, комплект **0.2.0-dev** | Обмен с Urovo DT40 через Windows, пересчет и оформление складских расхождений. Версия для тестовой базы. | [Скачать .cfe](https://github.com/schelchkov/1c-ut11-extensions/releases/download/tsd-stocktaking-suite/v0.2.0-dev/TsdStock.cfe) · [Выпуск](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/tsd-stocktaking-suite/v0.2.0-dev) · [Исходники](src/tsd-stocktaking/) |

Поиск аналогов 0.1.2 **успешно установлен в рабочую базу 12 ноября 2026 года**. Пользователь подтвердил работу всех четырёх кнопок; ранее подтвердил проверку на тестовой базе. Подписи второго ряда: «Найти в Яндекс >>>» и «Найти в Google >>>». [Результат установки](docs/install/article-analogs-production.md). Код при фиксации результата не менялся.

Установочные `.cfe`, манифесты и `SHA256SUMS` доступны в **[GitHub Releases](https://github.com/schelchkov/1c-ut11-extensions/releases)**. Вложения имеют короткие имена с версией; их байты совпадают с проверенными файлами из `dist/`. Предыдущая [версия аналогов 0.1.1](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/article-analogs%2Fv0.1.1) сохранена отдельным выпуском. Бинарные `.cfe` в историю Git не включаются.

Быстрая печать 0.1.0 **успешно установлена в рабочую базу 12 ноября 2026 года**. Пользователь подтвердил: все три кнопки работают, макеты и цена подставляются правильно. [Результат установки](docs/install/quick-label-printing-production.md). Получены `.cfe` и 46 файлов выгрузки; [манифест](docs/releases/quick-label-printing-0.1.0.json) закрепляет файл размером 102 619 байт. Версия, бинарный файл и тег выпуска сохранены.

Поиск по фрагментам 0.1.0 **успешно проверен пользователем на тестовой базе 13 ноября 2026 года**. Получены настоящий `.cfe` (60 775 байт) и 27 файлов выгрузки; агент сверил код, структуру регистра, UUID заимствований и контрольные суммы. [Манифест](docs/releases/fragment-search-0.1.0.json), [описание проверок](docs/releases/fragment-search-0.1.0.md), [подключение и возврат](docs/install/fragment-search-production.md). **Работа под кассиром также подтверждена:** после включения «Использовать основные роли для всех пользователей» и повторного входа ошибка чтения исчезла, переключатель работает и состояние сохраняется. Код и версия не менялись. Численные замеры скорости не предоставлены; установка в рабочую базу отдельно не подтверждена.

**Поиск по фрагментам 0.1.2 — текущая проверенная версия.** 13 ноября 2026 года пользователь подтвердил успешную проверку после исправления поиска по артикулу и прав кассира. Получены `.cfe` **57 605 байт** и **28 файлов выгрузки**. Пример приемки: `Ln2001` → `Lavr Промывка инжекторной системы бензинового двигателя ML101 1л`. [Описание и проверки](docs/releases/fragment-search-0.1.2.md), [манифест](docs/releases/fragment-search-0.1.2.json), [подключение и возврат](docs/install/fragment-search-production.md). Предыдущая [0.1.0](https://github.com/schelchkov/1c-ut11-extensions/releases/tag/fragment-search%2Fv0.1.0) сохранена; 0.1.1 с ошибкой прав не выпускалась. Численные замеры скорости отдельно не предоставлены; рабочая установка отдельно не подтверждена.

**Ревизия склада для Urovo DT40 · 0.2.0-dev.** Склад выбирается по названию в программе для Windows. ТСД получает остаток при сканировании. Комплект предназначен для ручной проверки на тестовой копии УТ. [Скачать APK](https://github.com/schelchkov/1c-ut11-extensions/releases/download/tsd-stocktaking-suite/v0.2.0-dev/TsdStock.apk) · [Скачать полный комплект](https://github.com/schelchkov/1c-ut11-extensions/releases/download/tsd-stocktaking-suite/v0.2.0-dev/TSD-Windows-1C-0.2.0-dev.zip) · [Файлы в main](downloads/tsd-stocktaking/) · [Инструкция](apps/tsd-bridge/README.md).

## Материалы

Расширение **Карточки товаров 0.1.1** проверено пользователем в тестовой базе 25 ноября 2026 года. Оно работает с помощником для macOS **0.4.0-dev**. [Установка и проверка обмена](docs/install/product-cards-extension-0.1.1.md) · [Манифест](docs/releases/product-cards-extension-0.1.1.json).

- [Инструкции проекта](AGENTS.md).
- [Подтвержденные условия и открытые вопросы](docs/project-context.md).
- [Требования: поиск аналогов](docs/extensions/article-analogs.md).
- [Требования: поиск по фрагментам и права кассира](docs/extensions/fragment-search-0.1.2.md).
- [Сценарии проверки](docs/testing/article-analogs.md).
- [Сборка и подключение](docs/install/article-analogs.md).
- [Исследование выгрузки](docs/research/article-analogs.md).
- [Подготовка исходников из тестовой базы](docs/source-export.md).
- [Порядок объединения веток и публикации Releases](docs/releases/README.md).

Типовые исходники для анализа и исходные снимки пользовательских выгрузок размещаются локально в `reference/` и не отправляются в GitHub. Проверенные выгрузки расширений хранятся в `src/<расширение>/designer/`. После проверки ветки объединяются в `main`, создается Release с описанием и `.cfe`, реестр выше обновляется.
