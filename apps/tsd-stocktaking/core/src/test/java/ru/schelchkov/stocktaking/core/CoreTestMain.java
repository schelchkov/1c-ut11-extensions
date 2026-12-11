package ru.schelchkov.stocktaking.core;

import java.math.BigDecimal;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

public final class CoreTestMain {
    private static int checks;
    private static void check(boolean result, String name) {
        checks++;
        if (!result) throw new AssertionError(name);
    }
    private static void rejects(String value, int precision) {
        try { Quantity.parse(value, precision); throw new AssertionError("Принято недопустимое количество: " + value); }
        catch (IllegalArgumentException expected) { checks++; }
    }
    public static void main(String[] args) {
        check(Quantity.wire(Quantity.parse("12,375", 3)).equals("12.375"), "Точность литров");
        check(Quantity.wire(Quantity.parse(".125", 3)).equals("0.125"), "Дробь без целой части");
        check(Quantity.wire(Quantity.parse("0", 0)).equals("0"), "Явный ноль");
        check(Quantity.wire(Quantity.parse("12.000", 0)).equals("12"), "Незначащие нули");
        for (String bad : Arrays.asList("", "-1", "1e3", "1,2.3", "NaN", "1 000", "+1", "1234567890123", "1;2"))
            rejects(bad, 3);
        rejects("1.001", 0); rejects("0.0001", 3);
        FlowGuard guard = new FlowGuard();
        guard.show("a");
        FlowGuard.Ticket oldScan = guard.scan();
        guard.show("b");
        check(!guard.allow(oldScan, "old-proof"), "Поздний ответ не разблокирует другой товар");
        FlowGuard.Ticket newScan = guard.scan();
        check(guard.allow(newScan, "proof-b"), "Текущий код разрешен");
        check(!guard.allow(newScan, "repeat-proof"), "Повторный ответ отклонен");
        FlowGuard.Ticket save = guard.save();
        try { guard.save(); throw new AssertionError("Повторное сохранение"); }
        catch (IllegalStateException expected) { checks++; }
        check(guard.saveFailed(save), "Ошибка записи обработана");
        check(guard.phase() == FlowGuard.Phase.SCAN && guard.proof().isEmpty(), "После ошибки нужна повторная проверка");
        FlowGuard.Ticket rejected = guard.scan();
        check(guard.deny(rejected) && guard.phase() == FlowGuard.Phase.SCAN, "Чужой код оставляет блокировку");
        guard.clear();
        check(!guard.allow(rejected, "x"), "Ответ после закрытия экрана игнорируется");
        String report = CsvReport.render("day", Arrays.asList(
            new CsvReport.Row("2026-11-15", "Тест", "=опасная;строка", "л", "000123", new BigDecimal("10"), new BigDecimal("8"), new BigDecimal("100.50")),
            new CsvReport.Row("2026-11-15", "Тест", "Товар", "кг", "123", BigDecimal.ZERO, new BigDecimal("1.5"), new BigDecimal("10"))
        ));
        check(report.contains("Недостача в розничных ценах;201"), "Итог потерь");
        check(report.contains("Излишки в розничных ценах;15"), "Итог излишков");
        check(report.contains("Сальдо (излишки минус недостача);-186"), "Отдельное сальдо");
        check(report.contains("\"'=опасная;строка\""), "Текст не превращается в формулу");
        String manualReport = CsvReport.render("manual-day", Arrays.asList(
            new CsvReport.Row("2026-12-11", "Тест", "Без этикетки", "л", "", new BigDecimal("10"), new BigDecimal("8.5"), new BigDecimal("100")),
            new CsvReport.Row("2026-12-11", "Тест", "Весовой", "кг", "", new BigDecimal("2"), new BigDecimal("3.25"), new BigDecimal("40"))
        ));
        check(manualReport.contains("Без штрихкода"), "Пометка ручного подтверждения в акте");
        check(manualReport.contains("Недостача в розничных ценах;150") && manualReport.contains("Излишки в розничных ценах;50"), "Ручной факт включён в суммы");
        Set<String> barcodes = new HashSet<>();
        for (int i = 0; i < DemoCatalog.SIZE; i++) {
            DemoCatalog.Item item = DemoCatalog.item(i);
            check(barcodes.add(item.barcode), "Уникальность демокодов");
            check(item.barcode.equals(DemoCatalog.ean13(item.barcode.substring(0, 12))), "Контрольная цифра");
        }
        check(barcodes.size() == 10000, "Полный демокаталог");
        System.out.println("Core checks passed: " + checks);
    }
}
