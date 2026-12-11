package ru.schelchkov.stocktaking.core;

import java.math.BigDecimal;
import java.math.RoundingMode;
import java.util.List;

public final class CsvReport {
    public static final class Row {
        public final String date, employee, name, unit, barcode;
        public final BigDecimal expected, actual, price;
        public Row(String date, String employee, String name, String unit, String barcode,
                   BigDecimal expected, BigDecimal actual, BigDecimal price) {
            this.date = date; this.employee = employee; this.name = name; this.unit = unit; this.barcode = barcode;
            this.expected = expected; this.actual = actual; this.price = price;
        }
    }
    private CsvReport() {}
    public static String render(String dayId, List<Row> rows) {
        StringBuilder csv = new StringBuilder("\uFEFFДЕМОНСТРАЦИЯ. Данные 1С не изменялись\r\n");
        csv.append("Дневная часть;").append(text(dayId)).append("\r\n");
        csv.append("Дата;Сотрудник;Номенклатура;Единица;Штрихкод;По учету;Факт;Разница;Розничная цена;Недостача;Излишек;Примечание\r\n");
        BigDecimal lossTotal = BigDecimal.ZERO, surplusTotal = BigDecimal.ZERO;
        for (Row row : rows) {
            BigDecimal difference = row.actual.subtract(row.expected);
            BigDecimal loss = money(difference.negate().max(BigDecimal.ZERO).multiply(row.price));
            BigDecimal surplus = money(difference.max(BigDecimal.ZERO).multiply(row.price));
            csv.append(text(row.date)).append(';').append(text(row.employee)).append(';').append(text(row.name)).append(';');
            csv.append(text(row.unit)).append(';').append(text(row.barcode)).append(';');
            csv.append(Quantity.display(row.expected)).append(';').append(Quantity.display(row.actual)).append(';');
            csv.append(Quantity.display(difference)).append(';').append(Quantity.display(money(row.price))).append(';');
            csv.append(Quantity.display(loss)).append(';').append(Quantity.display(surplus)).append(';');
            csv.append(text(row.barcode == null || row.barcode.isEmpty() ? "Без штрихкода: товар подтверждён вручную" : "")).append("\r\n");
            lossTotal = lossTotal.add(loss); surplusTotal = surplusTotal.add(surplus);
        }
        csv.append("\r\nНедостача в розничных ценах;").append(Quantity.display(lossTotal)).append("\r\n");
        csv.append("Излишки в розничных ценах;").append(Quantity.display(surplusTotal)).append("\r\n");
        csv.append("Сальдо (излишки минус недостача);").append(Quantity.display(surplusTotal.subtract(lossTotal))).append("\r\n");
        return csv.toString();
    }
    private static BigDecimal money(BigDecimal value) { return value.setScale(2, RoundingMode.HALF_UP); }
    private static String text(String value) {
        String result = value == null ? "" : value;
        if (!result.isEmpty() && "=+-@\t\r".indexOf(result.charAt(0)) >= 0) result = "'" + result;
        return "\"" + result.replace("\"", "\"\"") + "\"";
    }
}
