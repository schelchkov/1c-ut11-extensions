package ru.schelchkov.stocktaking.core;

import java.math.BigDecimal;
import java.util.Locale;

public final class DemoCatalog {
    public static final int SIZE = 10_000;
    public static final class Item {
        public final String id, name, unit, barcode, article;
        public final int precision, category, position;
        public final BigDecimal stock, price;
        Item(int index) {
            int categorySize = SIZE / 4;
            category = Math.min(3, index / categorySize);
            String[] names = {"Антифриз учебный", "Масло учебное", "Смазка учебная", "Фильтр учебный"};
            String[] units = {"л", "л", "кг", "шт."};
            position = index + 1;
            id = "demo-" + position;
            name = names[category] + " " + String.format(Locale.ROOT, "%05d", position);
            article = String.format(Locale.ROOT, "DEMO-%05d", position);
            unit = units[category]; precision = category == 3 ? 0 : 3;
            barcode = ean13("460" + String.format(Locale.ROOT, "%09d", position));
            stock = index % 11 == 0 ? BigDecimal.ZERO : new BigDecimal(Integer.toString(1 + index % 21));
            price = new BigDecimal(Integer.toString(100 + index % 100 * 15) + ".50");
        }
    }
    private DemoCatalog() {}
    public static Item item(int index) {
        if (index < 0 || index >= SIZE) throw new IllegalArgumentException("Позиция вне каталога");
        return new Item(index);
    }
    public static String ean13(String twelveDigits) {
        if (twelveDigits == null || !twelveDigits.matches("[0-9]{12}"))
            throw new IllegalArgumentException("Для EAN-13 нужны 12 цифр");
        int sum = 0;
        for (int i = 0; i < 12; i++) sum += (twelveDigits.charAt(i) - '0') * (i % 2 == 0 ? 1 : 3);
        return twelveDigits + (10 - sum % 10) % 10;
    }
}
