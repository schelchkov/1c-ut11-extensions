package ru.schelchkov.stocktaking;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.graphics.BitmapFactory;
import org.json.JSONObject;
import ru.schelchkov.stocktaking.core.DemoCatalog;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.util.UUID;

/** Runs against real Android SQLite and platform APIs, without a test dependency. */
public final class SmokeInstrumentation extends Instrumentation {
    private int checks;
    private Bundle arguments;
    @Override public void onCreate(Bundle args) { arguments = args; super.onCreate(args); start(); }
    @Override public void onStart() {
        Bundle result = new Bundle();
        try {
            if (arguments != null && (arguments.containsKey("uiOnly") || arguments.containsKey("probeInput"))) {
                uiScenario(arguments.containsKey("probeInput"), result);
            } else {
                testHttpAddresses();
                localScenario();
                restartScenario();
                manualCountScenario();
                rollingPhotoScenario();
                if (arguments != null && arguments.containsKey("bridgeBase")) bridgeScenario(arguments.getString("bridgeBase"));
                if (arguments != null && arguments.containsKey("testBase")) networkScenario(arguments.getString("testBase"));
            }
            result.putString("stream", "\nAndroid checks passed: " + checks + "\n");
            result.putInt("checks", checks); finish(Activity.RESULT_OK, result);
        } catch (Throwable error) {
            StringWriter stack = new StringWriter(); error.printStackTrace(new PrintWriter(stack));
            result.putString("stream", "\nFAILED\n" + stack); finish(Activity.RESULT_CANCELED, result);
        }
    }
    private void check(boolean condition, String name) { checks++; if (!condition) throw new AssertionError(name); }
    private void testHttpAddresses() throws Exception {
        for (String host : new String[]{"100.64.0.1", "100.85.10.20", "100.127.255.254", "192.168.1.25", "10.0.2.2"}) {
            check(new HttpGateway("http://" + host + ":8080/uttest/hs/stocktaking", "", "").profile().startsWith("test-http-"),
                "HTTP test address accepted: " + host);
        }
        for (String host : new String[]{"100.63.255.255", "100.128.0.1", "100.85.256.20", "example.com", "8.8.8.8"}) {
            boolean rejected = false;
            try { new HttpGateway("http://" + host, "", ""); }
            catch (IllegalArgumentException expected) { rejected = true; }
            check(rejected, "HTTP address rejected: " + host);
        }
        check(new HttpGateway("https://example.com", "", "").profile().startsWith("test-http-"),
            "HTTPS remains available");
    }
    private interface Action { void run() throws Exception; }
    private void rejects(String code, Action action) throws Exception {
        try { action.run(); throw new AssertionError("Ожидалась ошибка " + code); }
        catch (ApiError error) { check(code.equals(error.code), "Код ошибки: " + error.code); }
    }
    private JSONObject request() throws Exception { return new JSONObject().put("operationId", UUID.randomUUID().toString()); }
    private void uiScenario(boolean probeOnly, Bundle results) throws Exception {
        android.content.Intent intent = new android.content.Intent().setClassName(getTargetContext().getPackageName(),
            "ru.schelchkov.stocktaking.MainActivity").addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK);
        Activity activity = startActivitySync(intent);
        android.widget.EditText[] input = new android.widget.EditText[1];
        android.widget.Button[] report = new android.widget.Button[1];
        boolean[] loaded = new boolean[1];
        long deadline = android.os.SystemClock.elapsedRealtime() + 20000;
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            runOnMainSync(() -> {
                android.view.View root = activity.getWindow().getDecorView();
                input[0] = firstInput(root);
                report[0] = findButton(root, "Завершить день", "Сохранить акт CSV");
                loaded[0] = report[0] != null && report[0].isEnabled();
            });
            if (input[0] != null && loaded[0]) break;
            Thread.sleep(50);
        }
        if (input[0] == null || !loaded[0]) throw new AssertionError("UI was not loaded");
        runOnMainSync(() -> report[0].setText("Сохранить акт CSV"));
        Thread.sleep(200); waitForIdleSync();
        Bundle measurements = new Bundle();
        runOnMainSync(() -> {
            android.widget.EditText q = input[0]; android.widget.Button b = report[0];
            measurements.putInt("inputType", q.getInputType());
            measurements.putString("csvText", b.getText().toString());
            measurements.putFloat("fontScale", getTargetContext().getResources().getConfiguration().fontScale);
            measurements.putFloat("hintWidth", android.text.Layout.getDesiredWidth(q.getHint(), q.getPaint()));
            measurements.putInt("inputInnerWidth", q.getWidth() - q.getPaddingLeft() - q.getPaddingRight());
            android.graphics.Paint.FontMetricsInt metrics = q.getPaint().getFontMetricsInt();
            measurements.putInt("textHeight", metrics.bottom - metrics.top);
            measurements.putInt("inputInnerHeight", q.getHeight() - q.getPaddingTop() - q.getPaddingBottom());
            if (b.getLayout() != null) {
                measurements.putInt("csvLines", b.getLayout().getLineCount());
                measurements.putInt("csvEllipsis", b.getLayout().getEllipsisCount(0));
                measurements.putFloat("csvLineWidth", b.getLayout().getLineWidth(0));
            }
            measurements.putInt("csvInnerWidth", b.getWidth() - b.getPaddingLeft() - b.getPaddingRight());
        });
        JSONObject json = new JSONObject();
        for (String key : measurements.keySet()) json.put(key, measurements.get(key));
        results.putString("uiMeasurements", json.toString());
        if (!probeOnly) {
            int type = measurements.getInt("inputType");
            check((type & android.text.InputType.TYPE_MASK_CLASS) == android.text.InputType.TYPE_CLASS_NUMBER, "Числовой тип поля");
            check((type & android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL) != 0, "Признак дробного количества сохранен");
            check("Сохранить акт CSV".equals(measurements.getString("csvText")), "Измеряется полная подпись акта");
            check(measurements.getFloat("hintWidth") <= measurements.getInt("inputInnerWidth"), "Подсказка помещается по ширине");
            check(measurements.getInt("textHeight") <= measurements.getInt("inputInnerHeight"), "Количество помещается по высоте");
            check(measurements.getInt("csvLines") == 1 && measurements.getInt("csvEllipsis") == 0, "Текст акта целиком в одной строке");
            check(measurements.getFloat("csvLineWidth") <= measurements.getInt("csvInnerWidth") + 1, "Текст акта помещается по ширине");
        }
        runOnMainSync(activity::finish);
    }
    private android.widget.EditText firstInput(android.view.View view) {
        if (view instanceof android.widget.EditText) return (android.widget.EditText) view;
        if (view instanceof android.view.ViewGroup) {
            android.view.ViewGroup group = (android.view.ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                android.widget.EditText found = firstInput(group.getChildAt(i));
                if (found != null) return found;
            }
        }
        return null;
    }
    private android.widget.Button findButton(android.view.View view, String... labels) {
        if (view instanceof android.widget.Button)
            for (String label : labels) if (label.contentEquals(((android.widget.Button) view).getText())) return (android.widget.Button) view;
        if (view instanceof android.view.ViewGroup) {
            android.view.ViewGroup group = (android.view.ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                android.widget.Button found = findButton(group.getChildAt(i), labels);
                if (found != null) return found;
            }
        }
        return null;
    }
    private JSONObject saveRequest(JSONObject item, String validation, String quantity) throws Exception {
        return request().put("contextId", item.getString("contextId")).put("validationId", validation).put("quantity", quantity);
    }
    private JSONObject match(Gateway gateway, JSONObject item) throws Exception {
        return gateway.scan(item.getString("contextId"), item.getString("demoBarcode"), false);
    }
    private void localScenario() throws Exception {
        Context context = getTargetContext();
        String database = "instrumentation-teaching-v1.db";
        context.deleteDatabase(database);
        Gateway gateway = new LocalGateway(context, database);
        JSONObject initial = gateway.state(), first = initial.getJSONObject("current");
        check(initial.getInt("total") == 10000, "Все 10 000 позиций");
        check(initial.getInt("done") == 0, "Пустой прогресс");
        check(first.getInt("seq") == 1, "Начало алфавитного обхода");
        rejects("SCAN_REQUIRED", () -> gateway.mutate("save", saveRequest(first, "missing", "2")));
        check(gateway.state().getInt("done") == 0, "Нет записи без сканирования");
        JSONObject matched = match(gateway, first);
        check("match".equals(matched.getString("status")), "Правильный штрихкод");
        JSONObject foreign = gateway.scan(first.getString("contextId"), DemoCatalog.item(1).barcode, false);
        check("mismatch".equals(foreign.getString("status")), "Чужой штрихкод");
        String freshCode = "9999000012345";
        check("unknown".equals(gateway.scan(first.getString("contextId"), freshCode, false).getString("status")), "Неизвестный код");
        check("match".equals(gateway.scan(first.getString("contextId"), freshCode, true).getString("status")), "Добавлен новый код");
        check("match".equals(match(gateway, first).getString("status")), "Старый код сохранен");
        JSONObject firstSave = saveRequest(first, matched.getString("validationId"), "2.375");
        JSONObject afterFirst = gateway.mutate("save", firstSave);
        check(afterFirst.getJSONObject("state").getInt("done") == 1, "Дробный факт сохранен");
        check(gateway.mutate("save", firstSave).getBoolean("duplicate"), "Повтор идентифицирован");
        JSONObject changed = new JSONObject(firstSave.toString()).put("quantity", "3");
        rejects("IDEMPOTENCY", () -> gateway.mutate("save", changed));
        JSONObject second = gateway.state().getJSONObject("current");
        check(second.getInt("seq") == 2, "Следующая позиция");
        JSONObject afterDeferred = gateway.mutate("defer", request().put("contextId", second.getString("contextId")).put("reason", "Нет товара"));
        check(afterDeferred.getJSONObject("state").getInt("done") == 1, "Отложенная не считается пересчитанной");
        check(afterDeferred.getJSONObject("state").getInt("deferredCount") == 1, "Отложенная сохранена");
        Gateway restarted = new LocalGateway(context, database);
        check(restarted.state().getJSONObject("current").getInt("seq") == 3, "Прогресс после повторного открытия базы");
        check(restarted.deferred(0).getJSONArray("items").length() == 1, "Список отложенных");
        JSONObject secondAgain = restarted.open(second.getString("id")).getJSONObject("current");
        JSONObject secondProof = match(restarted, secondAgain);
        restarted.mutate("save", saveRequest(secondAgain, secondProof.getString("validationId"), "1.125"));
        check(restarted.state().getInt("deferredCount") == 0, "Позиция снята с отложенных");
        JSONObject third = restarted.state().getJSONObject("current"), thirdProof = match(restarted, third);
        restarted.mutate("demo-receipt", request().put("itemId", third.getString("id")));
        rejects("CONFLICT", () -> restarted.mutate("save", saveRequest(third, thirdProof.getString("validationId"), "3")));
        check(restarted.state().getInt("done") == 2, "Конфликт не изменил прогресс");
        JSONObject thirdFresh = restarted.state().getJSONObject("current");
        check("4".equals(thirdFresh.getString("expected")), "Новый учетный остаток");
        restarted.mutate("save", saveRequest(thirdFresh, match(restarted, thirdFresh).getString("validationId"), "3"));
        JSONObject beforeClose = restarted.state();
        JSONObject close = request().put("dayId", beforeClose.getString("dayId"));
        JSONObject closed = restarted.mutate("close-day", close);
        check(closed.getJSONObject("state").getBoolean("dayClosed"), "День закрыт");
        check(restarted.mutate("close-day", close).getBoolean("duplicate"), "Повтор закрытия не применяет разницы дважды");
        String report = restarted.report(closed.getString("closedDayId"));
        check(report.contains("ДЕМОНСТРАЦИЯ"), "Акт явно учебный");
        check(report.contains("Недостача в розничных ценах;231,56"), "Итог потерь без взаимозачета");
        check(report.contains("Излишки в розничных ценах;238,69"), "Итог излишков");
        check(report.contains("Сальдо (излишки минус недостача);7,13"), "Итоговое сальдо");
        JSONObject continued = restarted.mutate("continue-day", request().put("dayId", beforeClose.getString("dayId"))).getJSONObject("state");
        check(continued.getJSONObject("current").getInt("seq") == 4, "Следующий день продолжает круг");
        rejects("CONFLICT", () -> restarted.mutate("new-cycle", request()));
        JSONArrayCheck(restarted);
        byte[] image = restarted.photo("category-0");
        BitmapFactory.Options options = new BitmapFactory.Options(); options.inJustDecodeBounds = true;
        BitmapFactory.decodeByteArray(image, 0, image.length, options);
        check(options.outWidth == 320 && options.outHeight == 320 && image.length < 100_000, "Уменьшенное фото");
        String pendingName = "instrumentation-pending-v1.db"; context.deleteDatabase(pendingName);
        PendingStore store = new PendingStore(context, pendingName);
        store.put("profile-a", "save", firstSave);
        check(store.get("profile-b") == null, "Операции разных подключений изолированы");
        check(store.get("profile-a").request.getString("operationId").equals(firstSave.getString("operationId")), "Идентификатор переживает чтение с диска");
        store.remove("profile-a"); check(store.get("profile-a") == null, "Подтвержденная операция удалена из очереди");
        store.close();
        String smallName = "instrumentation-complete-cycle.db"; context.deleteDatabase(smallName);
        Gateway small = new LocalGateway(context, smallName, 4);
        String firstCycle = small.state().getString("cycleId");
        JSONObject pausedItem = small.state().getJSONObject("current");
        small.mutate("defer", request().put("contextId", pausedItem.getString("contextId")).put("reason", "Проверка"));
        JSONObject paused = small.open(pausedItem.getString("id"));
        small.mutate("close-day", request().put("dayId", paused.getString("dayId")));
        JSONObject resumed = small.mutate("continue-day", request().put("dayId", paused.getString("dayId"))).getJSONObject("state");
        check(resumed.getJSONObject("current").getInt("seq") == 1 && resumed.getInt("deferredCount") == 1,
            "Следующий день возвращает выбранную отложенную позицию");
        for (int i = 0; i < 4; i++) {
            JSONObject item = small.state().getJSONObject("current");
            small.mutate("save", saveRequest(item, match(small, item).getString("validationId"), item.getString("expected")));
        }
        JSONObject complete = small.state();
        check(complete.isNull("current") && complete.getInt("done") == 4, "Полный круг действительно заканчивается");
        small.mutate("close-day", request().put("dayId", complete.getString("dayId")));
        JSONObject newCycle = small.mutate("new-cycle", request().put("cycleId", firstCycle)).getJSONObject("state");
        check(newCycle.getInt("done") == 0 && newCycle.getJSONObject("current").getInt("seq") == 1, "Новый круг с начала");
        check(!firstCycle.equals(newCycle.getString("cycleId")), "История предыдущего круга отделена");
    }
    private void JSONArrayCheck(Gateway gateway) throws Exception {
        org.json.JSONArray page = gateway.catalog(9950, 50);
        check(page.length() == 50, "Порция у конца каталога");
        check(page.getJSONObject(49).getInt("seq") == 10000, "Последняя позиция");
        check(gateway.catalog(10000, 50).length() == 0, "Конец каталога без повторения");
    }
    private void bridgeScenario(String url) throws Exception {
        Gateway bridge = new HttpGateway(url, "tsd", "terminalpass");
        String day = bridge.state().getString("dayId");
        JSONObject scan = bridge.scan("fixture-context", "00123", false);
        check("7.25".equals(scan.getString("expected")), "Остаток через программу Windows");
        check("unknown".equals(bridge.scan("fixture-context", "new-code", false).getString("status")), "Неизвестный физический штрихкод проходит обычную проверку");
        check("new-proof".equals(bridge.scan("fixture-context", "new-code", true).getString("validationId")), "Подтверждённое добавление передаёт withoutBarcode=false");
        JSONObject manual = bridge.confirmWithoutBarcode("fixture-context");
        check("9.75".equals(manual.getString("expected")) && "manual".equals(manual.getString("verificationMethod")), "Ручное подтверждение через программу Windows");
        JSONObject closed = bridge.mutate("close-day", request().put("dayId", day));
        check(closed.getJSONArray("documents").length() == 1, "Ответ на завершение дня через программу Windows");
        check(bridge.report(day).contains("Недостача;150"), "Проверка суммы акта через программу Windows");
    }

    private void networkScenario(String url) throws Exception {
        Gateway remote = new HttpGateway(url, "", "");
        JSONObject state = remote.state(), current = state.getJSONObject("current");
        check(state.getInt("total") == 10000, "HTTP-каталог");
        JSONObject proof = match(remote, current);
        JSONObject save = saveRequest(current, proof.getString("validationId"), current.getString("expected"));
        JSONObject result = remote.mutate("save", save);
        check(result.getJSONObject("state").getInt("done") == state.getInt("done") + 1, "HTTP-сохранение");
        check(remote.mutate("save", save).optBoolean("duplicate"), "HTTP-повтор идемпотентен");
        check(remote.catalog(0, 50).length() == 50, "HTTP-порция");
        check(remote.photo("category-0").length > 0, "HTTP-фото");
    }
    private void restartScenario() throws Exception {
        Context context = getTargetContext(); String database = "instrumentation-restart-v1.db";
        context.deleteDatabase(database);
        Gateway g = new LocalGateway(context, database, 8);
        JSONObject s = g.state(), first = s.getJSONObject("current");
        String oldCycle = s.getString("cycleId");
        g.mutate("save", saveRequest(first, match(g, first).getString("validationId"), first.getString("expected")));
        JSONObject closed = g.mutate("close-day", request().put("dayId", s.getString("dayId")));
        String reportDay = closed.getString("closedDayId"), report = g.report(reportDay);
        s = g.mutate("continue-day", request().put("dayId", reportDay)).getJSONObject("state");
        JSONObject second = s.getJSONObject("current");
        String stock = second.getString("expected");
        g.mutate("save", saveRequest(second, match(g, second).getString("validationId"), "20"));
        s = g.state();
        g.mutate("defer", request().put("contextId", s.getJSONObject("current").getString("contextId")).put("reason", "Проверка"));
        String day = s.getString("dayId");
        rejects("CONFLICT", () -> g.mutate("new-cycle", request().put("cycleId", oldCycle)));
        rejects("CONFLICT", () -> g.mutate("new-cycle", request().put("cycleId", oldCycle).put("dayId", "old-day").put("restart", true)));
        JSONObject restart = request().put("cycleId", oldCycle).put("dayId", day).put("restart", true);
        JSONObject result = g.mutate("new-cycle", restart).getJSONObject("state");
        check(!oldCycle.equals(result.getString("cycleId")), "Начало заново создаёт новый круг");
        check(result.getInt("done") == 0 && result.getInt("deferredCount") == 0 && result.getInt("dayCount") == 0, "Новый прогресс пустой");
        check(result.getJSONObject("current").getInt("seq") == 1, "Новый круг начинается с первой позиции");
        check(reportDay.equals(result.getString("lastReportDayId")) && report.equals(g.report(reportDay)), "Предыдущий акт сохранён");
        check(stock.equals(g.open(second.getString("id")).getJSONObject("current").getString("expected")), "Незавершённый факт не меняет остаток при начале заново");
        JSONObject replay = g.mutate("new-cycle", restart);
        check(replay.optBoolean("duplicate") && result.getString("cycleId").equals(replay.getJSONObject("state").getString("cycleId")), "Повтор не создаёт ещё один круг");
        rejects("CONFLICT", () -> g.scan(second.getString("contextId"), second.getString("demoBarcode"), false));
        JSONObject active = g.state();
        g.mutate("close-day", request().put("dayId", active.getString("dayId")));
        g.mutate("continue-day", request().put("dayId", active.getString("dayId")));
        check(stock.equals(g.open(second.getString("id")).getJSONObject("current").getString("expected")), "Закрытие нового дня не применяет старые факты");
    }

    private void manualCountScenario() throws Exception {
        Context context = getTargetContext(); String database = "instrumentation-manual-v1.db";
        context.deleteDatabase(database);
        Gateway g = new LocalGateway(context, database, 8);
        JSONObject initial = g.state(), first = initial.getJSONObject("current");
        JSONObject barcodeProof = match(g, first);
        g.mutate("demo-receipt", request().put("itemId", first.getString("id")));
        JSONObject manual = g.confirmWithoutBarcode(first.getString("contextId"));
        check("manual".equals(manual.getString("verificationMethod")) && manual.getString("barcode").isEmpty(), "Ручное подтверждение без фиктивного кода");
        check("1".equals(manual.getString("expected")), "Остаток обновлён при ручном подтверждении");
        rejects("SCAN_REQUIRED", () -> g.mutate("save", saveRequest(first, barcodeProof.getString("validationId"), "2")));
        JSONObject saved = saveRequest(first, manual.getString("validationId"), "2.375");
        check(g.mutate("save", saved).getJSONObject("state").getInt("done") == 1, "Ручной дробный факт сохранён");
        check(g.mutate("save", saved).optBoolean("duplicate"), "Повтор ручного факта идемпотентен");
        g.mutate("demo-receipt", request().put("itemId", first.getString("id")));
        JSONObject second = g.state().getJSONObject("current");
        JSONObject proof = g.confirmWithoutBarcode(second.getString("contextId"));
        rejects("SCAN_REQUIRED", () -> g.mutate("save", saveRequest(second, "wrong-proof", "0")));
        g.mutate("save", saveRequest(second, proof.getString("validationId"), "0"));
        JSONObject third = g.state().getJSONObject("current");
        g.mutate("defer", request().put("contextId", third.getString("contextId")).put("reason", "Нет доступного штрихкода"));
        JSONObject reopened = g.open(third.getString("id")).getJSONObject("current");
        g.mutate("save", saveRequest(reopened, g.confirmWithoutBarcode(reopened.getString("contextId")).getString("validationId"), reopened.getString("expected")));
        check(g.state().getInt("deferredCount") == 0, "Ручной пересчёт снимает позицию с отложенных");
        JSONObject fourth = g.state().getJSONObject("current");
        JSONObject fourthProof = g.confirmWithoutBarcode(fourth.getString("contextId"));
        g.mutate("demo-receipt", request().put("itemId", fourth.getString("id")));
        rejects("CONFLICT", () -> g.mutate("save", saveRequest(fourth, fourthProof.getString("validationId"), "0")));
        check(g.state().getInt("done") == 3, "Движение после ручного подтверждения блокирует сохранение");
        JSONObject beforeClose = g.state();
        g.mutate("close-day", request().put("dayId", beforeClose.getString("dayId")));
        String report = g.report(beforeClose.getString("dayId"));
        check(report.contains("Без штрихкода") && report.contains("Излишки в розничных ценах;138,19"), "Ручное расхождение включено в акт и итог");
        g.mutate("continue-day", request().put("dayId", beforeClose.getString("dayId")));
        // Уже сохранённые позиции открываем SQL-проверкой: корректировка должна
        // добавить разницу к текущему остатку, сохранив последующий приход.
        try (android.database.sqlite.SQLiteDatabase db = android.database.sqlite.SQLiteDatabase.openDatabase(context.getDatabasePath(database).getPath(), null, android.database.sqlite.SQLiteDatabase.OPEN_READONLY);
             android.database.Cursor c = db.rawQuery("SELECT stock FROM items WHERE id=?", new String[]{first.getString("id")})) {
            check(c.moveToFirst() && "3.375".equals(c.getString(0)), "Корректировка учла ручной факт и последующий приход");
            try (android.database.Cursor n = db.rawQuery("SELECT COUNT(*) FROM barcodes", null)) {
                check(n.moveToFirst() && n.getInt(0) == 8, "Ручной ввод не создаёт штрихкодов");
            }
        }
    }

    private void rollingPhotoScenario() throws Exception {
        java.util.Set<String> downloaded = java.util.Collections.synchronizedSet(new java.util.HashSet<>());
        java.util.concurrent.atomic.AtomicInteger catalogCalls = new java.util.concurrent.atomic.AtomicInteger();
        byte[] image = DemoPicture.bytes("category-0"); String profile = "photo-test-" + UUID.randomUUID();
        Gateway fixture = new Gateway() {
            public JSONObject state() { throw new UnsupportedOperationException(); }
            public JSONObject open(String id) { throw new UnsupportedOperationException(); }
            public JSONObject scan(String id, String code, boolean bind) { throw new UnsupportedOperationException(); }
            public JSONObject confirmWithoutBarcode(String id) { throw new UnsupportedOperationException(); }
            public JSONObject mutate(String kind, JSONObject body) { throw new UnsupportedOperationException(); }
            public org.json.JSONArray catalog(int after, int limit) throws Exception {
                catalogCalls.incrementAndGet(); org.json.JSONArray page = new org.json.JSONArray();
                for (int i = after + 1; i <= after + limit; i++)
                    page.put(new JSONObject().put("seq", i).put("photoKey", "photo-" + i).put("photoRevision", "1"));
                return page;
            }
            public JSONObject deferred(int after) { throw new UnsupportedOperationException(); }
            public byte[] photo(String key) { downloaded.add(key); return image; }
            public String report(String day) { throw new UnsupportedOperationException(); }
            public String profile() { return profile; }
            public boolean demo() { return false; }
        };
        PhotoCache cache = new PhotoCache(getTargetContext());
        try {
            cache.prefetch(fixture, 1);
            long deadline = android.os.SystemClock.elapsedRealtime() + 5000;
            while (!downloaded.contains("photo-11") && android.os.SystemClock.elapsedRealtime() < deadline) Thread.sleep(10);
            check(downloaded.contains("photo-11"), "Предзагружены первые десять фото");
            cache.prefetch(fixture, 12);
            deadline = android.os.SystemClock.elapsedRealtime() + 5000;
            while (!downloaded.contains("photo-22") && android.os.SystemClock.elapsedRealtime() < deadline) Thread.sleep(10);
            check(downloaded.contains("photo-22"), "Окно фото движется внутри порции из 50 карточек");
            check(catalogCalls.get() == 1, "Для продвижения внутри порции не запрашивается каталог заново");
        } finally { cache.close(); }
    }
}
