package ru.schelchkov.stocktaking;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.content.pm.PackageManager;
import android.os.SystemClock;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.method.DigitsKeyListener;
import android.text.style.RelativeSizeSpan;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import com.google.zxing.integration.android.IntentIntegrator;
import com.google.zxing.integration.android.IntentResult;
import org.json.JSONArray;
import org.json.JSONObject;
import ru.schelchkov.stocktaking.core.FlowGuard;
import ru.schelchkov.stocktaking.core.Quantity;
import java.io.OutputStream;
import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {
    private static final int TEXT_PRIMARY = 0xfff1faf6;
    private static final int TEXT_SECONDARY = 0xffa8bdb6;
    private static final int ACCENT = 0xff72e6c6;
    private static final int BACKGROUND = 0xff0f1715;
    private static final int SURFACE = 0xff192320;
    private static final int SURFACE_ALT = 0xff22302c;
    private static final int ERROR = 0xffff8f82;
    private static final int WARNING = 0xffffc266;
    private static final int EXPORT_REPORT = 210;
    private static final int CAMERA_PERMISSION = 211;
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final FlowGuard guard = new FlowGuard();
    private Gateway gateway, exportGateway;
    private PendingStore pendingStore;
    private PendingStore.Pending unconfirmed;
    private ScannerInput scanner;
    private SharedPreferences preferences;
    private JSONObject state, current;
    private TextView connectionIcon, connectionText, progressText, nameText, articleText, stockText, statusText, scanText;
    private EditText quantity;
    private Button menuButton, demoButton, saveButton, deferButton, dayButton;
    private ProgressBar loading;
    private AlertDialog dialog;
    private boolean busy, resumed;
    private long uiGeneration, lastScanTime;
    private String lastBarcode = "", exportDay = "", draftItem = "", draftText = "", draftCycle = "";
    // Kept only in the Activity state/bundle. The password is not written to preferences.
    private String activeConnectionUrl = "", activeConnectionLogin = "", activeConnectionPassword = "";
    private EditText connectionUrlField, connectionLoginField, connectionPasswordField;
    private boolean qrScanAfterPermission;

    @Override public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        preferences = getSharedPreferences("terminal-v1", MODE_PRIVATE);
        gateway = new LocalGateway(this); pendingStore = new PendingStore(this);
        scanner = new ScannerInput(this, code -> validate(code, false));
        if (savedInstanceState != null) {
            draftItem = savedInstanceState.getString("draftItem", ""); draftText = savedInstanceState.getString("draftText", "");
            draftCycle = savedInstanceState.getString("draftCycle", "");
            activeConnectionUrl = savedInstanceState.getString("activeConnectionUrl", "");
            activeConnectionLogin = savedInstanceState.getString("activeConnectionLogin", "");
            activeConnectionPassword = savedInstanceState.getString("activeConnectionPassword", "");
            if (!activeConnectionUrl.isEmpty()) {
                try {
                    gateway = new HttpGateway(activeConnectionUrl, activeConnectionLogin, activeConnectionPassword);
                } catch (Exception error) {
                    activeConnectionUrl = ""; activeConnectionLogin = ""; activeConnectionPassword = "";
                    android.util.Log.w("Stocktaking", "Не удалось восстановить подключение после изменения конфигурации", error);
                }
            }
        }
        buildScreen();
    }
    @Override protected void onResume() {
        super.onResume(); resumed = true;
        scanner.start(preferences.getString("scannerAction", ScannerInput.DEFAULT_ACTION));
        setConnectionChecking(gateway);
        reload();
    }
    @Override protected void onPause() {
        if (current != null) { draftItem = current.optString("id"); draftText = quantity.getText().toString(); }
        resumed = false; uiGeneration++; scanner.stop(); guard.clear();
        if (dialog != null) { dialog.dismiss(); dialog = null; }
        super.onPause();
    }
    @Override protected void onSaveInstanceState(Bundle out) {
        out.putString("draftItem", current == null ? draftItem : current.optString("id"));
        out.putString("draftText", quantity.getText().toString());
        out.putString("draftCycle", state == null ? draftCycle : state.optString("cycleId"));
        out.putString("activeConnectionUrl", activeConnectionUrl);
        out.putString("activeConnectionLogin", activeConnectionLogin);
        out.putString("activeConnectionPassword", activeConnectionPassword);
        super.onSaveInstanceState(out);
    }
    @Override protected void onDestroy() { io.shutdown(); super.onDestroy(); }

    @Override public boolean dispatchKeyEvent(KeyEvent event) {
        if ((event.getKeyCode() == KeyEvent.KEYCODE_ENTER || event.getKeyCode() == KeyEvent.KEYCODE_NUMPAD_ENTER)
                && (dialog == null || !dialog.isShowing())) {
            // A second Enter must not activate a different button after focus changes.
            if (event.getAction() == KeyEvent.ACTION_UP && event.getRepeatCount() == 0 && !busy
                    && (unconfirmed != null || guard.phase() == FlowGuard.Phase.READY)) primary();
            return true;
        }
        if ((dialog == null || !dialog.isShowing()) &&
                HardwareQuantityKeys.dispatch(event, quantity, !busy && unconfirmed == null && current != null
                    && guard.phase() == FlowGuard.Phase.READY)) return true;
        return super.dispatchKeyEvent(event);
    }

    private void buildScreen() {
        LinearLayout root = column(); root.setBackgroundColor(BACKGROUND);
        root.setPadding(dp(12), dp(8), dp(12), dp(8));
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            android.graphics.Insets bars = insets.getInsets(WindowInsets.Type.systemBars());
            view.setPadding(dp(12) + bars.left, dp(8) + bars.top, dp(12) + bars.right, dp(8) + bars.bottom);
            return insets;
        });
        LinearLayout header = row();
        TextView title = text("Ревизия склада", 21, TEXT_PRIMARY, true);
        header.addView(title, new LinearLayout.LayoutParams(0, dp(36), 1));
        title.setGravity(Gravity.CENTER_VERTICAL);
        menuButton = button("Меню", false); header.addView(menuButton, new LinearLayout.LayoutParams(dp(72), dp(36)));
        menuButton.setId(R.id.terminal_menu);
        menuButton.setOnClickListener(view -> showMenu()); root.addView(header);

        LinearLayout connectionRow = row();
        connectionRow.setPadding(0, dp(2), 0, dp(2));
        connectionIcon = text("○", 21, TEXT_SECONDARY, true);
        connectionIcon.setGravity(Gravity.CENTER);
        connectionRow.addView(connectionIcon, new LinearLayout.LayoutParams(dp(28), dp(30)));
        connectionText = text("1С: не подключена", 12, TEXT_SECONDARY, true);
        connectionRow.addView(connectionText, new LinearLayout.LayoutParams(0, dp(30), 1));
        root.addView(connectionRow);
        setConnectionDisconnected();

        progressText = text("Подготовка каталога…", 13, TEXT_SECONDARY, false); progressText.setPadding(0, dp(5), 0, dp(5)); root.addView(progressText);
        loading = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        loading.setIndeterminate(true); root.addView(loading, new LinearLayout.LayoutParams(-1, dp(3)));

        ScrollView scroll = new ScrollView(this); scroll.setFillViewport(true);
        LinearLayout content = column(); scroll.addView(content); root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        LinearLayout product = column(); product.setPadding(dp(12), dp(10), dp(12), dp(10)); product.setBackground(background(SURFACE, 14));
        nameText = text("Подготовка учебного каталога", 18, TEXT_PRIMARY, true);
        nameText.setMaxLines(8); nameText.setEllipsize(android.text.TextUtils.TruncateAt.END);
        nameText.setLineSpacing(dp(2), 1f);
        nameText.setOnClickListener(view -> {
            if (current != null) show(new AlertDialog.Builder(this).setTitle("Текущий товар")
                .setMessage(current.optString("name") + "\n\n" + articleText.getText() + "\nЕдиница: " + current.optString("unit"))
                .setPositiveButton("Закрыть", null));
        });
        product.addView(nameText, new LinearLayout.LayoutParams(-1, -2));
        articleText = text("", 12, TEXT_SECONDARY, false); articleText.setPadding(0, dp(8), 0, 0); product.addView(articleText);
        content.addView(product);
        stockText = text("", 19, ACCENT, true); stockText.setPadding(dp(8), dp(8), dp(8), dp(6)); content.addView(stockText);
        LinearLayout scanRow = row();
        scanText = text("Сканируйте упаковку", 12, TEXT_SECONDARY, false); scanText.setSingleLine(true); scanText.setEllipsize(android.text.TextUtils.TruncateAt.MIDDLE);
        scanRow.addView(scanText, new LinearLayout.LayoutParams(0, -2, 1));
        demoButton = button("Демокод", false); scanRow.addView(demoButton, new LinearLayout.LayoutParams(dp(90), dp(36))); content.addView(scanRow);
        demoButton.setId(R.id.demo_barcode);
        demoButton.setOnClickListener(view -> { if (current != null) validate(current.optString("demoBarcode"), false); });
        TextView factLabel = text("Фактическое количество", 13, TEXT_SECONDARY, false); factLabel.setPadding(0, dp(6), 0, 0); content.addView(factLabel);
        LinearLayout inputRow = row();
        quantity = new EditText(this); quantity.setId(R.id.actual_quantity);
        quantity.setTextSize(24); quantity.setSingleLine(true); quantity.setSelectAllOnFocus(false);
        quantity.setFocusable(true); quantity.setFocusableInTouchMode(true);
        quantity.setGravity(Gravity.CENTER_VERTICAL); quantity.setPadding(dp(4), dp(4), dp(4), dp(4));
        quantity.setTextColor(TEXT_PRIMARY); quantity.setHintTextColor(TEXT_SECONDARY);
        quantity.setInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_DECIMAL);
        quantity.setKeyListener(DigitsKeyListener.getInstance("0123456789.,"));
        // Preserve a numeric editor type after installing the custom comma/dot filter.
        quantity.setRawInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_DECIMAL);
        quantityHint("Сначала штрихкод"); quantity.setShowSoftInputOnFocus(false);
        quantity.setContentDescription("Фактическое количество");
        android.graphics.Paint.FontMetricsInt metrics = quantity.getPaint().getFontMetricsInt();
        int inputHeight = Math.max(dp(48), metrics.bottom - metrics.top + quantity.getPaddingTop() + quantity.getPaddingBottom() + dp(4));
        inputRow.addView(quantity, new LinearLayout.LayoutParams(0, inputHeight, 1));
        Button keyboard = button("⌨", false); keyboard.setContentDescription("Открыть экранную клавиатуру");
        keyboard.setOnClickListener(view -> {
            if (!quantity.isEnabled()) return;
            quantity.setShowSoftInputOnFocus(true); quantity.requestFocus();
            ((InputMethodManager) getSystemService(INPUT_METHOD_SERVICE)).showSoftInput(quantity, InputMethodManager.SHOW_IMPLICIT);
        });
        inputRow.addView(keyboard, new LinearLayout.LayoutParams(dp(52), inputHeight)); content.addView(inputRow);
        quantity.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) { controls(); }
            @Override public void afterTextChanged(Editable value) {}
        });
        quantity.setOnKeyListener((view, key, event) -> {
            if (key != KeyEvent.KEYCODE_ENTER && key != KeyEvent.KEYCODE_NUMPAD_ENTER) return false;
            if (event.getAction() == KeyEvent.ACTION_UP && event.getRepeatCount() == 0) primary();
            return true;
        });
        quantity.setImeOptions(android.view.inputmethod.EditorInfo.IME_ACTION_DONE);
        quantity.setOnEditorActionListener((view, action, event) -> {
            if (event != null) return false;
            if (action == android.view.inputmethod.EditorInfo.IME_ACTION_DONE) { primary(); return true; }
            return false;
        });
        statusText = text("", 11, TEXT_SECONDARY, false); statusText.setPadding(0, dp(2), 0, dp(2));
        statusText.setMaxLines(2); statusText.setEllipsize(android.text.TextUtils.TruncateAt.END);
        statusText.setGravity(Gravity.CENTER_VERTICAL);
        root.addView(statusText, new LinearLayout.LayoutParams(-1, dp(32)));
        saveButton = button("Повторить загрузку", true); saveButton.setOnClickListener(view -> primary());
        saveButton.setId(R.id.save_count);
        root.addView(saveButton, new LinearLayout.LayoutParams(-1, dp(48)));
        LinearLayout bottom = row();
        deferButton = button("Отложить", false); deferButton.setOnClickListener(view -> defer());
        dayButton = button("Завершить день", false); dayButton.setOnClickListener(view -> finishDayOrExport());
        dayButton.setId(R.id.day_action);
        bottom.addView(deferButton, new LinearLayout.LayoutParams(0, dp(44), 1));
        bottom.addView(dayButton, new LinearLayout.LayoutParams(0, dp(44), 1)); root.addView(bottom);
        setContentView(root); controls();
    }

    private interface Work<T> { T run() throws Exception; }
    private interface Result<T> { void accept(T value) throws Exception; }
    private <T> void task(String message, Work<T> work, Result<T> result) {
        busy = true; status(message, false); controls(); long ticket = ++uiGeneration;
        io.execute(() -> {
            try {
                T value = work.run();
                runOnUiThread(() -> {
                    if (!resumed || isDestroyed() || ticket != uiGeneration) return;
                    busy = false;
                    setConnectionConnected();
                    try { result.accept(value); } catch (Exception error) { failure(error); }
                    controls();
                });
            } catch (Exception error) {
                runOnUiThread(() -> {
                    if (!resumed || isDestroyed() || ticket != uiGeneration) return;
                    busy = false; failure(error); controls();
                });
            }
        });
    }
    private void reload() {
        Gateway target = gateway;
        task("Восстановление ревизии…", () -> {
            PendingStore.Pending pending = pendingStore.get(target.profile());
            if (pending != null) return replay(target, pending);
            return target.state();
        }, this::render);
    }
    private JSONObject replay(Gateway target, PendingStore.Pending pending) throws Exception {
        try {
            JSONObject result = target.mutate(pending.kind, pending.request);
            pendingStore.remove(target.profile());
            return result.getJSONObject("state");
        } catch (ApiError error) {
            if (error.definitelyRejected) pendingStore.remove(target.profile());
            throw new PendingFailure(error, pending, !error.definitelyRejected);
        } catch (Exception error) { throw new PendingFailure(error, pending, true); }
    }
    private void render(JSONObject next) throws Exception {
        if (!next.optString("cycleId").equals(draftCycle)) { draftItem = ""; draftText = ""; }
        else if (current != null && current.optString("id").equals(draftItem)) draftText = quantity.getText().toString();
        draftCycle = next.optString("cycleId");
        state = next; current = next.optJSONObject("current"); unconfirmed = null;
        setConnectionConnected();
        progressText.setText(getString(R.string.progress, next.getInt("done"), next.getInt("total"), next.getInt("deferredCount")));
        demoButton.setVisibility(gateway.demo() ? View.VISIBLE : View.GONE);
        lastBarcode = ""; scanText.setText("Сканируйте упаковку");
        if (current == null) {
            guard.clear(); nameText.setText(next.getBoolean("dayClosed") ? "Дневная часть завершена" : "Основной список пройден");
            articleText.setText(next.getInt("deferredCount") > 0 ? "Остались отложенные позиции для проверки" : "Результаты сохранены");
            stockText.setText(""); quantity.setText("");
            status(next.getBoolean("dayClosed") ? "Можно сохранить акт и продолжить ревизию новым днем" : "Завершите день или откройте отложенные позиции", false);
        } else {
            String id = current.getString("id"); guard.show(id);
            nameText.setText(current.getString("name"));
            String detail = current.optString("article");
            if (!current.optString("characteristic").isEmpty()) detail += "\n" + current.getString("characteristic");
            if (!current.optString("package").isEmpty()) detail += "\nУпаковка: " + current.getString("package");
            articleText.setText(getString(R.string.article_position, detail, current.getInt("seq")));
            stockText.setText(getString(R.string.stock_quantity, Quantity.display(new BigDecimal(current.getString("expected"))), current.getString("unit")));
            quantity.setText(id.equals(draftItem) ? draftText : ""); draftItem = id; draftText = quantity.getText().toString();
            quantityHint("Подтвердите товар");
            status("Проверьте товар по наименованию", false);
        }
        controls();
    }
    private void validate(String barcode, boolean bindUnknown) {
        if (busy || unconfirmed != null || current == null || (dialog != null && dialog.isShowing())) return;
        if (barcode == null) { status("Сканер не передал штрихкод", true); return; }
        String code = barcode.trim();
        if (code.isEmpty()) { status("Сканер не передал штрихкод", true); return; }
        if (!bindUnknown && code.equals(lastBarcode) && SystemClock.elapsedRealtime() - lastScanTime < 400) return;
        if (guard.phase() != FlowGuard.Phase.SCAN && guard.phase() != FlowGuard.Phase.READY) return;
        FlowGuard.Ticket ticket = guard.scan();
        String context = current.optString("contextId"), item = current.optString("id"); Gateway target = gateway;
        if (target == null) { guard.clear(); status("Подключение не настроено", true); return; }
        lastBarcode = code; lastScanTime = SystemClock.elapsedRealtime();
        task(bindUnknown ? "Добавление нового штрихкода…" : "Проверка штрихкода…", () -> target.scan(context, code, bindUnknown), result -> {
            if (!guard.matches(ticket)) return;
            if (result == null) throw new IllegalStateException("Сервис не вернул результат проверки штрихкода");
            if (current == null || !item.equals(current.optString("id")) || !context.equals(current.optString("contextId"))) return;
            String verdict = result.getString("status");
            if ("match".equals(verdict)) {
                String scanLabel = getString(R.string.barcode_checked, code);
                if (!result.optString("package").isEmpty()) scanLabel += " · " + result.optString("package");
                allowCount(ticket, result, scanLabel);
            } else if ("unknown".equals(verdict)) {
                guard.deny(ticket);
                show(new AlertDialog.Builder(this).setTitle("Новый штрихкод")
                    .setMessage("Код " + code + " не найден. Добавить его к товару «" + current.getString("name") + "»? Прежние коды сохранятся.")
                    .setNegativeButton("Проверить товар", (d, which) -> status("Проверьте упаковку и отсканируйте заново", false))
                    .setPositiveButton("Добавить", (d, which) -> {
                        dialog = null;
                        if (current != null && item.equals(current.optString("id")) && context.equals(current.optString("contextId"))) validate(code, true);
                    }));
            } else {
                guard.deny(ticket); status("Отсканирован другой товар. Количество заблокировано", true);
                show(new AlertDialog.Builder(this).setTitle("Проверьте товар")
                    .setMessage("Отсканирован: " + result.optString("otherName", "другая позиция") + "\n\nТекущий: " + current.getString("name") + "\n\nПривязка занятого кода не изменена.")
                    .setPositiveButton("Понятно", null));
            }
        });
    }
    private void allowCount(FlowGuard.Ticket ticket, JSONObject result, String label) throws Exception {
        if (result.has("expected")) {
            BigDecimal measured = new BigDecimal(result.getString("expected"));
            stockText.setText(getString(R.string.stock_quantity, Quantity.display(measured), current.getString("unit")));
            current.put("expected", measured.toPlainString());
        }
        if (!guard.allow(ticket, result.getString("validationId"))) return;
        scanText.setText(label);
        quantityHint(getString(R.string.quantity_hint, current.getString("unit")));
        quantity.setEnabled(true); quantity.requestFocus(); quantity.setSelection(quantity.length());
        quantity.post(() -> {
            if (!busy && current != null && guard.phase() == FlowGuard.Phase.READY) quantity.requestFocus();
        });
        status("Введите фактическое количество и нажмите Enter", false);
    }
    private void confirmWithoutBarcode() {
        if (busy || unconfirmed != null || current == null) return;
        if (!quantity.getText().toString().isEmpty()) { status("Сначала сохраните или очистите введённый факт", true); return; }
        String context = current.optString("contextId"), item = current.optString("id");
        Gateway target = gateway;
        if (!target.demo() && (state == null || !state.optBoolean("manualCountSupported"))) {
            show(new AlertDialog.Builder(this).setTitle("Нужно обновить модуль 1С")
                .setMessage("Для ввода без штрихкода обновите модуль ТСД_Обмен и Windows bridge из комплекта 1.0.2. Товар пока можно отложить.")
                .setNegativeButton("Отложить", (d, which) -> { dialog = null; mutate("defer", object("contextId", context, "reason", "Нет доступного штрихкода")); })
                .setPositiveButton("Понятно", null)); return;
        }
        show(new AlertDialog.Builder(this).setTitle("Пересчёт без штрихкода")
            .setMessage(current.optString("name")
                + "\n" + articleText.getText() + "\nЕдиница: " + current.optString("unit")
                + "\n\nСверьте название и артикул. Факт войдёт в корректировку и акт с пометкой «Без штрихкода».")
            .setNeutralButton("Отмена", null)
            .setNegativeButton("Отложить", (d, which) -> { dialog = null; mutate("defer", object("contextId", context, "reason", "Нет доступного штрихкода")); })
            .setPositiveButton("Подтвердить", (d, which) -> {
                dialog = null;
                if (busy || unconfirmed != null || gateway != target || current == null
                        || !context.equals(current.optString("contextId")) || !item.equals(current.optString("id"))) return;
                if (guard.phase() != FlowGuard.Phase.SCAN && guard.phase() != FlowGuard.Phase.READY) return;
                FlowGuard.Ticket ticket = guard.scan();
                task("Подтверждение товара без штрихкода…", () -> target.confirmWithoutBarcode(context), result -> {
                    if (!guard.matches(ticket) || current == null || !item.equals(current.optString("id")) || !context.equals(current.optString("contextId"))) return;
                    if (result == null || !"match".equals(result.optString("status")) || !"manual".equals(result.optString("verificationMethod")))
                        throw new IllegalStateException("Сервис не подтвердил ввод без штрихкода");
                    allowCount(ticket, result, "✓ Без штрихкода — товар подтверждён");
                });
            }));
    }
    private void primary() {
        if (busy) return;
        if (unconfirmed != null) {
            PendingStore.Pending pending = unconfirmed; Gateway target = gateway;
            task("Проверка неподтвержденной операции…", () -> replay(target, pending), this::render); return;
        }
        if (state == null) { reload(); return; }
        if (current == null) {
            if (state.optBoolean("dayClosed")) {
                if (state.optInt("done") == state.optInt("total")) confirmRestart();
                else mutate("continue-day", object("dayId", state.optString("dayId")));
            } else if (state.optInt("deferredCount") > 0) showDeferred(0); else finishDayOrExport();
            return;
        }
        try {
            BigDecimal actual = Quantity.parse(quantity.getText().toString(), current.getInt("precision"));
            guard.save();
            JSONObject request = new JSONObject().put("contextId", current.getString("contextId"))
                .put("validationId", guard.proof()).put("quantity", Quantity.wire(actual));
            mutate("save", request);
        } catch (Exception error) { quantity.setError(error.getMessage()); quantity.requestFocus(); }
    }
    private void mutate(String kind, JSONObject payload) {
        if (busy || unconfirmed != null) return;
        try {
            payload.put("operationId", UUID.randomUUID().toString()); Gateway target = gateway;
            PendingStore.Pending pending = new PendingStore.Pending(kind, payload);
            task("save".equals(kind) ? "Сохранение результата…" : "Выполнение операции…", () -> {
                pendingStore.put(target.profile(), kind, payload);
                return replay(target, pending);
            }, next -> {
                if ("save".equals(kind) || "new-cycle".equals(kind)) { draftItem = ""; draftText = ""; }
                render(next);
                if ("close-day".equals(kind)) status(gateway.demo() ? "Учебный день завершен. Данные 1С не изменялись" : "День завершен. Акт доступен для сохранения.", false);
                if ("new-cycle".equals(kind)) status("Ревизия начата с первой позиции. Сканируйте товар", false);
            });
        } catch (Exception error) { failure(error); }
    }
    private void defer() {
        if (busy || unconfirmed != null || current == null) return;
        if (!quantity.getText().toString().isEmpty()) {
            show(new AlertDialog.Builder(this).setTitle("Количество еще не сохранено")
                .setMessage("Сохраните факт или очистите поле, прежде чем откладывать позицию.").setPositiveButton("Понятно", null)); return;
        }
        String[] reasons = {"Товар не найден", "Нет доступного штрихкода", "Нужна отдельная проверка"};
        show(new AlertDialog.Builder(this).setTitle("Что делать с товаром?")
            .setItems(reasons, (d, which) -> {
                dialog = null;
                if (which == 1) confirmWithoutBarcode();
                else mutate("defer", object("contextId", current.optString("contextId"), "reason", reasons[which]));
            }).setNegativeButton("Отмена", null));
    }
    private void finishDayOrExport() {
        if (busy || unconfirmed != null || state == null) return;
        if (state.optBoolean("dayClosed")) { exportReport(); return; }
        if (!quantity.getText().toString().isEmpty()) {
            show(new AlertDialog.Builder(this).setTitle("Есть несохраненное количество")
                .setMessage("Сначала сохраните введенный факт или очистите поле.").setPositiveButton("Понятно", null)); return;
        }
        show(new AlertDialog.Builder(this).setTitle(gateway.demo() ? "Завершить учебный день?" : "Завершить тестовый день?")
            .setMessage("Сохранено позиций за день: " + state.optInt("dayCount") + ". Отложенные товары останутся на проверке."
                + (gateway.demo() ? "\n\nИзменятся только учебные остатки внутри приложения. Связи с 1С нет." : "\n\nПри подключении к УТ будут проведены документы в выбранной базе."))
            .setNegativeButton("Продолжить работу", null)
            .setPositiveButton("Завершить", (d, which) -> { dialog = null; mutate("close-day", object("dayId", state.optString("dayId"))); }));
    }
    private void showDeferred(int after) {
        if (busy || state == null || unconfirmed != null) return;
        if (state.optBoolean("dayClosed")) { status("Сначала нажмите «Продолжить ревизию»", true); return; }
        if (!quantity.getText().toString().isEmpty()) { status("Сначала сохраните или очистите введенный факт", true); return; }
        Gateway target = gateway;
        task("Загрузка отложенных позиций…", () -> target.deferred(after), result -> {
            JSONArray items = result.getJSONArray("items"); String[] names = new String[items.length()];
            for (int i = 0; i < items.length(); i++) names[i] = items.getJSONObject(i).getInt("seq") + ". " + items.getJSONObject(i).getString("name");
            AlertDialog.Builder builder = new AlertDialog.Builder(this).setTitle(items.length() == 0 ? "Отложенных позиций нет" : "Выберите позицию")
                .setItems(names, (d, which) -> {
                    dialog = null;
                    try { String id = items.getJSONObject(which).getString("id"); task("Открытие позиции…", () -> target.open(id), this::render); }
                    catch (Exception error) { failure(error); }
                }).setNegativeButton("Закрыть", null);
            int next = result.optInt("nextAfter");
            if (next > 0) builder.setPositiveButton("Следующие 50", (d, which) -> { dialog = null; showDeferred(next); });
            show(builder);
        });
    }
    private void showMenu() {
        if (busy) return;
        String[] entries = gateway.demo()
            ? new String[]{"Отложенные позиции", "Сохранить последний акт CSV", "Настройка сканера", "Подключение к компьютеру", "Начать ревизию сначала", "Ввести факт без штрихкода", "Учебный приход +1 (проверка конфликта)", "О приложении"}
            : new String[]{"Отложенные позиции", "Сохранить последний акт CSV", "Настройка сканера", "Подключение к компьютеру", "Начать ревизию сначала", "Ввести факт без штрихкода", "Учебный режим", "О приложении"};
        show(new AlertDialog.Builder(this).setTitle("Ревизия склада").setItems(entries, (d, which) -> {
            dialog = null;
            switch (which) {
                case 0: showDeferred(0); break;
                case 1: exportReport(); break;
                case 2: scannerSettings(); break;
                case 3: connectionSettings(); break;
                case 4: confirmRestart(); break;
                case 5: confirmWithoutBarcode(); break;
                case 6:
                    if (gateway.demo()) simulateReceipt();
                    else connect(new LocalGateway(this));
                    break;
                default:
                    show(new AlertDialog.Builder(this).setTitle("Версия " + BuildConfig.VERSION_NAME)
                        .setMessage("Первая тестовая версия для UROVO DT40.\n\nДемо: 10 000 учебных товаров, локальное сохранение и CSV.\n\nВ режиме обмена программа на Windows подключается к тестовой УТ. Завершение дня проводит складские документы.")
                        .setPositiveButton("Понятно", null));
            }
        }));
    }
    private void confirmRestart() {
        if (busy || state == null) return;
        if (unconfirmed != null) { status("Сначала повторите отправку неподтверждённой операции", true); return; }
        if (!gateway.demo() && !state.optBoolean("restartSupported")) {
            show(new AlertDialog.Builder(this).setTitle("Нужно обновить модуль 1С")
                .setMessage("Для начала ревизии заново обновите ТСД_Обмен из комплекта 1.0.1 и перезапустите программу обмена.")
                .setPositiveButton("Понятно", null)); return;
        }
        String cycle = state.optString("cycleId"), day = state.optString("dayId");
        Gateway target = gateway;
        show(new AlertDialog.Builder(this).setTitle("Начать ревизию сначала?")
            .setMessage("Подтверждение 1 из 2.\n\nНовый круг начнётся с первой позиции. Проверенные и отложенные товары потребуется пройти заново."
                + "\n\nПроведённые документы и последний акт сохранятся. Результаты незавершённого дня останутся в истории прежнего круга и не будут применены к остаткам. Введённое, но не отправленное количество будет очищено.")
            .setNegativeButton("Отмена", null)
            .setPositiveButton("Далее", (d, which) -> {
                dialog = null;
                show(new AlertDialog.Builder(this).setTitle("Окончательное подтверждение")
                    .setMessage("Подтверждение 2 из 2.\n\nДействительно начать ревизию с первой позиции и обнулить прогресс нового круга?")
                    .setNegativeButton("Отмена", null)
                    .setPositiveButton("Начать сначала", (last, choice) -> {
                        dialog = null;
                        if (busy || unconfirmed != null || gateway != target || state == null
                                || !cycle.equals(state.optString("cycleId")) || !day.equals(state.optString("dayId"))) {
                            status("Ревизия изменилась. Откройте подтверждение заново", true); return;
                        }
                        try { mutate("new-cycle", object("cycleId", cycle, "dayId", day).put("restart", true)); }
                        catch (Exception error) { failure(error); }
                    }));
            }));
    }
    private void scannerSettings() {
        EditText action = input("Action события сканера"); action.setText(preferences.getString("scannerAction", ScannerInput.DEFAULT_ACTION));
        LinearLayout content = paddedColumn();
        content.addView(text("В ScanWedge нужен вывод через Intent, без вывода в клавиатуру. Поля: barcode_string либо barcode (байты) и length. Программа не меняет общие настройки сканера.", 14, TEXT_PRIMARY, false));
        content.addView(action);
        show(new AlertDialog.Builder(this).setTitle("Аппаратный сканер").setView(content)
            .setNegativeButton("Отмена", null).setPositiveButton("Сохранить action", (d, which) -> {
                String value = action.getText().toString().trim();
                if (value.isEmpty() || value.length() > 180) { status("Некорректный action сканера", true); return; }
                preferences.edit().putString("scannerAction", value).apply(); scanner.start(value);
                status("Прием событий сканера включен", false);
            }));
    }
    private void connectionSettings() {
        connectionSettings(null, null, null);
    }
    private void connectionSettings(String presetUrl, String presetLogin, String presetPassword) {
        LinearLayout fields = paddedColumn();
        fields.addView(text("Введите адрес и пароль из окна программы «Ревизия склада» на компьютере или считайте QR-код.", 13, TEXT_PRIMARY, false));
        connectionUrlField = input("Адрес из окна на компьютере"); connectionUrlField.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        connectionUrlField.setText(presetUrl == null ? preferences.getString("testUrl", "") : presetUrl); fields.addView(connectionUrlField);
        connectionLoginField = input("Пользователь"); connectionLoginField.setText(presetLogin == null ? preferences.getString("testLogin", "tsd") : presetLogin); fields.addView(connectionLoginField);
        connectionPasswordField = input("Пароль"); connectionPasswordField.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        if (presetPassword != null) connectionPasswordField.setText(presetPassword);
        fields.addView(connectionPasswordField);
        Button scanQr = button("Считать QR-код камерой", false); scanQr.setOnClickListener(view -> {
            if (dialog != null) { dialog.dismiss(); dialog = null; }
            startQrScan();
        });
        fields.addView(scanQr);
        show(new AlertDialog.Builder(this).setTitle("Подключение к компьютеру").setView(fields).setNegativeButton("Отмена", null)
            .setPositiveButton("Подключить", (d, which) -> {
                dialog = null;
                try {
                    String url = connectionUrlField.getText().toString().trim();
                    String login = connectionLoginField.getText().toString();
                    String password = connectionPasswordField.getText().toString();
                    Gateway target = new HttpGateway(url, login, password);
                    activeConnectionUrl = url; activeConnectionLogin = login; activeConnectionPassword = password;
                    preferences.edit().putString("testUrl", url).putString("testLogin", login).apply();
                    connect(target);
                } catch (Exception error) { failure(error); }
            }));
    }

    private void startQrScan() {
        if (android.os.Build.VERSION.SDK_INT >= 23 && checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            qrScanAfterPermission = true;
            requestPermissions(new String[]{Manifest.permission.CAMERA}, CAMERA_PERMISSION);
            return;
        }
        try {
            IntentIntegrator integrator = new IntentIntegrator(this);
            integrator.setCaptureActivity(UrovoCaptureActivity.class);
            integrator.setDesiredBarcodeFormats("QR_CODE");
            integrator.setPrompt("Наведите камеру на QR-код из Windows-программы");
            integrator.setBeepEnabled(false); integrator.setOrientationLocked(false); integrator.initiateScan();
        } catch (RuntimeException error) {
            qrScanAfterPermission = false;
            failure(new IllegalStateException("Не удалось открыть камеру для QR-кода: " + message(error), error));
        }
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode != CAMERA_PERMISSION) return;
        boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
        boolean continueScan = qrScanAfterPermission; qrScanAfterPermission = false;
        if (granted && continueScan) startQrScan();
        else if (!granted) status("Разрешите доступ к камере для считывания QR-кода", true);
    }

    @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        IntentResult scan = IntentIntegrator.parseActivityResult(requestCode, resultCode, data);
        if (scan != null) {
            String scanError = data == null ? "" : data.getStringExtra("TSD_QR_ERROR");
            if (scanError != null && !scanError.isEmpty()) {
                status("Камера DT40 не открылась: " + scanError, true);
                return;
            }
            if (scan.getContents() == null) { status("Сканирование QR отменено", false); return; }
            try {
                JSONObject payload = new JSONObject(scan.getContents());
                if (!"tsd-connection".equals(payload.optString("type")) || payload.optInt("version", 0) != 1)
                    throw new IllegalArgumentException("Это не QR-код подключения ТСД");
                String url = payload.optString("url").trim();
                String login = payload.optString("login", "tsd");
                String password = payload.optString("password");
                if (url.isEmpty() || password.isEmpty()) throw new IllegalArgumentException("В QR-коде нет адреса или пароля");
                status("QR считан. Нажмите «Подключить»", false);
                connectionSettings(url, login, password);
            } catch (Exception error) { failure(error); }
            return;
        }
        if (requestCode == EXPORT_REPORT && resultCode == RESULT_OK && data != null && data.getData() != null && exportGateway != null) {
            android.net.Uri uri = data.getData(); Gateway target = exportGateway; String day = exportDay;
            io.execute(() -> {
                try (OutputStream out = getContentResolver().openOutputStream(uri, "wt")) {
                    if (out == null) throw new java.io.IOException("Не удалось открыть файл");
                    out.write(target.report(day).getBytes(StandardCharsets.UTF_8));
                    runOnUiThread(() -> Toast.makeText(this, "Акт сохранен", Toast.LENGTH_LONG).show());
                } catch (Exception error) { runOnUiThread(() -> { if (!isDestroyed()) failure(error); }); }
            });
            return;
        }
        super.onActivityResult(requestCode, resultCode, data);
    }
    private void connect(Gateway target) {
        if (busy) return;
        if (current != null && !quantity.getText().toString().isEmpty() && unconfirmed == null) {
            status("Сначала сохраните или очистите введенный факт", true); return;
        }
        if (target instanceof LocalGateway) {
            activeConnectionUrl = ""; activeConnectionLogin = ""; activeConnectionPassword = "";
        }
        gateway = target; current = null; state = null; guard.clear(); unconfirmed = null;
        nameText.setText("Подключение…"); articleText.setText(""); stockText.setText(""); quantity.setText("");
        setConnectionChecking(target);
        task("Подключение и восстановление прогресса…", () -> {
            PendingStore.Pending pending = pendingStore.get(target.profile());
            return pending == null ? target.state() : replay(target, pending);
        }, next -> { gateway = target; draftItem = ""; draftText = ""; render(next); });
    }
    private void simulateReceipt() {
        if (busy || current == null || unconfirmed != null) return;
        Gateway target = gateway; String item = current.optString("id");
        task("Учебное движение…", () -> target.mutate("demo-receipt", object("operationId", UUID.randomUUID().toString(), "itemId", item)), result ->
            status("Учебный приход +1 выполнен. При сохранении старого замера ожидается конфликт", true));
    }
    private void exportReport() {
        if (busy || state == null) return;
        exportDay = state.optString("lastReportDayId");
        if (exportDay.isEmpty()) { status("Сначала завершите дневную часть", true); return; }
        exportGateway = gateway;
        Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("text/csv").addCategory(Intent.CATEGORY_OPENABLE)
            .putExtra(Intent.EXTRA_TITLE, "Акт_" + (gateway.demo() ? "демо_" : "тест_") + LocalDateTime.now().format(DateTimeFormatter.ofPattern("yyyyMMdd_HHmmss")) + ".csv");
        startActivityForResult(intent, EXPORT_REPORT);
    }
    private void failure(Exception error) {
        android.util.Log.e("Stocktaking", "Operation failed", error);
        if (error instanceof PendingFailure) {
            PendingFailure pending = (PendingFailure) error;
            if (pending.keep) {
                setConnectionFailure(pending.getCause());
                unconfirmed = pending.pending; guard.clear();
                status("Нет подтверждения: " + message(pending.getCause()) + ". Нажмите «Повторить отправку»; новая запись не создастся.", true);
                controls(); return;
            }
            unconfirmed = null;
            error = pending.getCause() instanceof Exception ? (Exception) pending.getCause() : error;
        }
        setConnectionFailure(error);
        guard.clear(); status(message(error), true); controls();
        if (error instanceof ApiError && "CONFLICT".equals(((ApiError) error).code)) {
            show(new AlertDialog.Builder(this).setTitle("Нужен повторный пересчет").setMessage(error.getMessage())
                .setPositiveButton("Обновить позицию", (d, which) -> { dialog = null; reload(); }));
        } else if (current != null) {
            guard.show(current.optString("id"));
        }
    }
    private static String message(Throwable error) { return error == null || error.getMessage() == null ? "Неизвестная ошибка" : error.getMessage(); }
    private void setConnectionChecking(Gateway target) {
        if (connectionIcon == null || target == null || target.demo()) {
            setConnectionDisconnected();
            return;
        }
        connectionIcon.setText("◌"); connectionIcon.setTextColor(WARNING);
        connectionIcon.setContentDescription("Подключение к 1С проверяется");
        connectionText.setText("1С: проверка подключения…"); connectionText.setTextColor(TEXT_SECONDARY);
        connectionText.setContentDescription("Подключение к 1С проверяется");
    }
    private void setConnectionConnected() {
        if (connectionIcon == null || gateway == null || gateway.demo()) {
            setConnectionDisconnected();
            return;
        }
        connectionIcon.setText("●"); connectionIcon.setTextColor(ACCENT);
        connectionIcon.setContentDescription("Подключение к 1С активно");
        connectionText.setText("1С: подключена"); connectionText.setTextColor(ACCENT);
        connectionText.setContentDescription("Подключение к 1С активно");
    }
    private void setConnectionDisconnected() {
        if (connectionIcon == null) return;
        connectionIcon.setText("○"); connectionIcon.setTextColor(TEXT_SECONDARY);
        connectionIcon.setContentDescription("Подключение к 1С неактивно");
        connectionText.setText("1С: не подключена"); connectionText.setTextColor(TEXT_SECONDARY);
        connectionText.setContentDescription("Подключение к 1С неактивно");
    }
    private void setConnectionFailure(Throwable error) {
        if (gateway == null || gateway.demo()) return;
        Throwable cause = error;
        while (cause instanceof PendingFailure && cause.getCause() != null) cause = cause.getCause();
        if (cause instanceof ApiError && !"AUTH".equals(((ApiError) cause).code)) {
            setConnectionConnected();
        } else {
            setConnectionDisconnected();
        }
    }
    private void controls() {
        if (saveButton == null) return;
        loading.setVisibility(busy ? View.VISIBLE : View.INVISIBLE); menuButton.setEnabled(!busy);
        boolean ready = !busy && unconfirmed == null && current != null && guard.phase() == FlowGuard.Phase.READY;
        quantity.setEnabled(ready);
        demoButton.setEnabled(!busy && unconfirmed == null && current != null);
        deferButton.setEnabled(!busy && unconfirmed == null && current != null);
        dayButton.setEnabled(!busy && unconfirmed == null && state != null);
        dayButton.setText(state != null && state.optBoolean("dayClosed") ? "Сохранить акт CSV" : "Завершить день");
        if (unconfirmed != null) { saveButton.setText("Повторить отправку"); saveButton.setEnabled(!busy); }
        else if (current != null) { saveButton.setEnabled(false); }
        else {
            String title = "Повторить загрузку";
            if (state != null) title = state.optBoolean("dayClosed")
                ? (state.optInt("done") == state.optInt("total") ? "Начать новый круг" : "Продолжить ревизию")
                : (state.optInt("deferredCount") > 0 ? "Открыть отложенные" : "Завершить день");
            saveButton.setText(title); saveButton.setEnabled(!busy);
        }
        // ENT сохраняет факт. Экранная кнопка нужна только для восстановления
        // обмена и действий на экране без текущего товара (продолжение дня).
        saveButton.setVisibility(current != null && unconfirmed == null ? View.GONE : View.VISIBLE);
    }
    private void status(String value, boolean error) { statusText.setText(value); statusText.setTextColor(error ? ERROR : TEXT_SECONDARY); }
    private void show(AlertDialog.Builder builder) {
        if (dialog != null) dialog.dismiss();
        AlertDialog nextDialog = builder.create(); dialog = nextDialog;
        nextDialog.setOnDismissListener(d -> { if (dialog == nextDialog) dialog = null; });
        nextDialog.show();
    }
    private LinearLayout column() { LinearLayout view = new LinearLayout(this); view.setOrientation(LinearLayout.VERTICAL); return view; }
    private LinearLayout row() { LinearLayout view = new LinearLayout(this); view.setOrientation(LinearLayout.HORIZONTAL); view.setGravity(Gravity.CENTER_VERTICAL); return view; }
    private LinearLayout paddedColumn() { LinearLayout view = column(); view.setPadding(dp(18), dp(8), dp(18), dp(4)); return view; }
    private TextView text(String value, int size, int color, boolean bold) {
        TextView view = new TextView(this); view.setText(value); view.setTextSize(size); view.setTextColor(color);
        if (bold) view.setTypeface(Typeface.DEFAULT, Typeface.BOLD); return view;
    }
    private Button button(String title, boolean primary) {
        Button view = new Button(this); view.setText(title); view.setAllCaps(false); view.setTextSize(primary ? 17 : 13);
        view.setMaxLines(1); view.setHorizontallyScrolling(false); view.setEllipsize(android.text.TextUtils.TruncateAt.END);
        view.setPadding(dp(8), dp(4), dp(8), dp(4));
        view.setAutoSizeTextTypeUniformWithConfiguration(primary ? 13 : 10, primary ? 17 : 13, 1, TypedValue.COMPLEX_UNIT_SP);
        view.setTextColor(primary ? Color.WHITE : ACCENT);
        if (primary) {
            android.graphics.drawable.StateListDrawable states = new android.graphics.drawable.StateListDrawable();
            states.addState(new int[]{-android.R.attr.state_enabled}, background(0xff394943, 12));
            states.addState(new int[]{}, background(0xff148f77, 12)); view.setBackground(states);
        } else view.setBackground(background(SURFACE_ALT, 12));
        view.setMinHeight(dp(44)); return view;
    }
    private void quantityHint(String value) {
        SpannableString hint = new SpannableString(value);
        hint.setSpan(new RelativeSizeSpan(14f / 24f), 0, hint.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        quantity.setHint(hint);
    }
    private EditText input(String hint) { EditText view = new EditText(this); view.setSingleLine(true); view.setHint(hint); view.setTextSize(16); return view; }
    private GradientDrawable background(int color, int radius) { GradientDrawable result = new GradientDrawable(); result.setColor(color); result.setCornerRadius(dp(radius)); return result; }
    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }
    private static JSONObject object(String... parts) {
        JSONObject object = new JSONObject();
        try { for (int i = 0; i < parts.length; i += 2) object.put(parts[i], parts[i + 1]); }
        catch (org.json.JSONException error) { throw new IllegalArgumentException(error); }
        return object;
    }
    private static final class PendingFailure extends Exception {
        final PendingStore.Pending pending; final boolean keep;
        PendingFailure(Throwable cause, PendingStore.Pending pending, boolean keep) { super(cause); this.pending = pending; this.keep = keep; }
    }
}
