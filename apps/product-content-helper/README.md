# Карточки 1С

Нативный помощник macOS для подтверждения фото и описаний товаров УТ 11.5.12.64. SwiftUI/AppKit, Foundation, CryptoKit; без сторонних библиотек и платных сервисов. Данные локальны.

Сборка из корня:

    python3 tools/build_product_cards.py --output dist/product-content-helper/0.1.0-dev

Автономные проверки после сборки:

    apps/product-content-helper/.build/release/cards-checks

cards-tool читает каталог, сопоставляет согласованные выгрузки и проверяет источники, не подключаясь к 1С.

[Архитектура](../../docs/extensions/product-content-helper.md), [инструкция](../../docs/install/product-content-helper-0.1.0-dev.md).
