package ru.schelchkov.stocktaking.core;

import java.math.BigDecimal;
import java.util.regex.Pattern;

/** Exact user quantities. Never use a binary floating point value for stock. */
public final class Quantity {
    private static final Pattern NUMBER = Pattern.compile("(?:[0-9]{1,12}(?:[.,][0-9]{1,6})?|[.,][0-9]{1,6})");
    private Quantity() {}

    public static BigDecimal parse(String input, int precision) {
        if (precision < 0 || precision > 6) throw new IllegalArgumentException("Неверная точность единицы");
        String value = input == null ? "" : input.trim();
        if (!NUMBER.matcher(value).matches())
            throw new IllegalArgumentException("Введите неотрицательное количество цифрами");
        BigDecimal result = new BigDecimal(value.replace(',', '.'));
        if (Math.max(0, result.stripTrailingZeros().scale()) > precision)
            throw new IllegalArgumentException("Для этой единицы допустимо знаков после запятой: " + precision);
        return result.stripTrailingZeros();
    }

    public static String wire(BigDecimal value) {
        return value.stripTrailingZeros().toPlainString();
    }

    public static String display(BigDecimal value) {
        return wire(value).replace('.', ',');
    }
}
