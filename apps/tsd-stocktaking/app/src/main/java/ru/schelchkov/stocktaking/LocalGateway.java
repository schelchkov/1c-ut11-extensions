package ru.schelchkov.stocktaking;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import android.database.sqlite.SQLiteStatement;
import org.json.JSONArray;
import org.json.JSONObject;
import ru.schelchkov.stocktaking.core.CsvReport;
import ru.schelchkov.stocktaking.core.DemoCatalog;
import ru.schelchkov.stocktaking.core.Quantity;
import java.math.BigDecimal;
import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/** Isolated teaching database. No 1C connection and no business data. */
final class LocalGateway implements Gateway {
    private final Database helper;
    private final int seedSize;
    private boolean ready;
    LocalGateway(Context context) { this(context, "teaching-stocktaking-v1.db"); }
    LocalGateway(Context context, String databaseName) { this(context, databaseName, DemoCatalog.SIZE); }
    LocalGateway(Context context, String databaseName, int seedSize) {
        if (seedSize < 1 || seedSize > DemoCatalog.SIZE) throw new IllegalArgumentException("Размер учебного каталога");
        this.seedSize = seedSize; helper = new Database(context.getApplicationContext(), databaseName);
    }
    @Override public boolean demo() { return true; }
    @Override public String profile() { return "local-demo-v1"; }
    private static String uuid() { return UUID.randomUUID().toString(); }
    private SQLiteDatabase db() { return helper.getWritableDatabase(); }

    private synchronized void ensureReady() throws Exception {
        if (ready) return;
        SQLiteDatabase database = db();
        if (longValue("SELECT COUNT(*) FROM items", null) == 0) {
            database.beginTransaction();
            try (SQLiteStatement item = database.compileStatement("INSERT INTO items(id,name,article,unit,precision,stock,price,version,category) VALUES(?,?,?,?,?,?,?,1,?)");
                 SQLiteStatement barcode = database.compileStatement("INSERT INTO barcodes(code,item_id) VALUES(?,?)")) {
                for (int i = 0; i < seedSize; i++) {
                    DemoCatalog.Item seed = DemoCatalog.item(i);
                    item.bindString(1, seed.id); item.bindString(2, seed.name); item.bindString(3, seed.article);
                    item.bindString(4, seed.unit); item.bindLong(5, seed.precision);
                    item.bindString(6, Quantity.wire(seed.stock)); item.bindString(7, Quantity.wire(seed.price));
                    item.bindLong(8, seed.category); item.executeInsert(); item.clearBindings();
                    barcode.bindString(1, seed.barcode); barcode.bindString(2, seed.id); barcode.executeInsert(); barcode.clearBindings();
                }
                database.setTransactionSuccessful();
            } finally { database.endTransaction(); }
        }
        if (value("SELECT cycle_id FROM app_state WHERE id=1", null).isEmpty()) {
            database.beginTransaction();
            try { createCycle(); database.setTransactionSuccessful(); }
            finally { database.endTransaction(); }
        }
        ready = true;
    }

    private void createCycle() {
        String cycle = uuid(), day = uuid();
        db().execSQL("INSERT INTO cycles(id,total,done,deferred) VALUES(?,?,0,0)", new Object[]{cycle, longValue("SELECT COUNT(*) FROM items", null)});
        db().execSQL("INSERT INTO days(id,cycle_id,closed,created_at) VALUES(?,?,0,?)", new Object[]{day, cycle, Instant.now().toString()});
        try (Cursor cursor = db().rawQuery("SELECT id FROM items ORDER BY name,id", null);
             SQLiteStatement statement = db().compileStatement("INSERT INTO cycle_items(cycle_id,item_id,seq,status,reason) VALUES(?,?,?,0,'')")) {
            int position = 0;
            while (cursor.moveToNext()) {
                statement.bindString(1, cycle); statement.bindString(2, cursor.getString(0)); statement.bindLong(3, ++position);
                statement.executeInsert(); statement.clearBindings();
            }
        }
        db().execSQL("UPDATE app_state SET cycle_id=?,day_id=?,active_item='' WHERE id=1", new Object[]{cycle, day});
    }
    private String cycle() { return value("SELECT cycle_id FROM app_state WHERE id=1", null); }
    private String day() { return value("SELECT day_id FROM app_state WHERE id=1", null); }
    private boolean dayClosed() { return longValue("SELECT closed FROM days WHERE id=?", new String[]{day()}) != 0; }

    @Override public JSONObject state() throws Exception {
        ensureReady();
        JSONObject state = new JSONObject();
        state.put("protocol", 1).put("environment", "demo").put("warehouse", "Учебный склад").put("employee", "Демо сотрудник");
        state.put("cycleId", cycle()).put("dayId", day()).put("dayClosed", dayClosed());
        state.put("restartSupported", true);
        state.put("manualCountSupported", true);
        try (Cursor cursor = db().rawQuery("SELECT total,done,deferred FROM cycles WHERE id=?", new String[]{cycle()})) {
            if (!cursor.moveToFirst()) throw new IllegalStateException("Нет текущего круга");
            state.put("total", cursor.getInt(0)).put("done", cursor.getInt(1)).put("deferredCount", cursor.getInt(2));
        }
        state.put("lastReportDayId", value("SELECT last_report_day FROM app_state WHERE id=1", null));
        state.put("dayCount", longValue("SELECT COUNT(*) FROM counts WHERE day_id=?", new String[]{day()}));
        if (dayClosed()) return state.put("current", JSONObject.NULL);
        String active = value("SELECT active_item FROM app_state WHERE id=1", null);
        if (!active.isEmpty() && longValue("SELECT COUNT(*) FROM cycle_items WHERE cycle_id=? AND item_id=? AND status<>1", new String[]{cycle(), active}) == 0)
            active = "";
        if (active.isEmpty()) active = value("SELECT item_id FROM cycle_items WHERE cycle_id=? AND status=0 ORDER BY seq LIMIT 1", new String[]{cycle()});
        if (active.isEmpty()) return state.put("current", JSONObject.NULL);
        db().execSQL("UPDATE app_state SET active_item=? WHERE id=1", new Object[]{active});
        return state.put("current", current(active));
    }

    private JSONObject current(String id) throws Exception {
        try (Cursor cursor = db().rawQuery("SELECT i.id,i.name,i.article,i.unit,i.precision,i.stock,i.price,i.version,i.category,c.seq,c.status FROM items i JOIN cycle_items c ON c.item_id=i.id WHERE c.cycle_id=? AND i.id=?", new String[]{cycle(), id})) {
            if (!cursor.moveToFirst()) throw new IllegalStateException("Товар не найден");
            String contextId = uuid();
            db().execSQL("INSERT INTO contexts(id,cycle_id,day_id,item_id,expected,version,created_at) VALUES(?,?,?,?,?,?,?)",
                new Object[]{contextId, cycle(), day(), id, cursor.getString(5), cursor.getLong(7), System.currentTimeMillis()});
            return new JSONObject().put("id", id).put("name", cursor.getString(1)).put("article", cursor.getString(2))
                .put("unit", cursor.getString(3)).put("precision", cursor.getInt(4))
                .put("expected", cursor.getString(5)).put("retailPrice", cursor.getString(6)).put("version", cursor.getLong(7))
                .put("photoKey", "category-" + cursor.getInt(8)).put("photoRevision", "1").put("seq", cursor.getInt(9))
                .put("deferred", cursor.getInt(10) == 2).put("contextId", contextId)
                .put("observedAt", Instant.now().toString())
                .put("demoBarcode", value("SELECT code FROM barcodes WHERE item_id=? ORDER BY code LIMIT 1", new String[]{id}));
        }
    }

    @Override public JSONObject open(String itemId) throws Exception {
        ensureReady();
        if (dayClosed()) throw ApiError.conflict("Сначала продолжите ревизию новым днем");
        if (longValue("SELECT COUNT(*) FROM cycle_items WHERE cycle_id=? AND item_id=? AND status<>1", new String[]{cycle(), itemId}) == 0)
            throw ApiError.conflict("Эта позиция уже сохранена или не относится к текущему кругу");
        db().execSQL("UPDATE app_state SET active_item=? WHERE id=1", new Object[]{itemId});
        return state();
    }

    private JSONObject context(String id) throws Exception {
        try (Cursor cursor = db().rawQuery("SELECT c.item_id,c.expected,c.version,c.created_at,c.cycle_id,c.day_id,i.version,i.precision FROM contexts c JOIN items i ON i.id=c.item_id WHERE c.id=?", new String[]{id})) {
            if (!cursor.moveToFirst()) throw ApiError.conflict("Откройте товар заново: контекст пересчета не найден");
            if (dayClosed() || !cycle().equals(cursor.getString(4)) || !day().equals(cursor.getString(5)))
                throw ApiError.conflict("Дневная часть изменилась. Откройте товар заново");
            if (cursor.getLong(2) != cursor.getLong(6)) throw ApiError.conflict("Во время подсчета было движение товара. Повторите пересчет");
            if (System.currentTimeMillis() - cursor.getLong(3) > 30 * 60 * 1000L)
                throw ApiError.conflict("Проверка остатков устарела. Повторите пересчет");
            if (longValue("SELECT status FROM cycle_items WHERE cycle_id=? AND item_id=?", new String[]{cycle(), cursor.getString(0)}) == 1)
                throw ApiError.conflict("Позиция уже сохранена");
            return new JSONObject().put("itemId", cursor.getString(0)).put("expected", cursor.getString(1))
                .put("version", cursor.getLong(2)).put("precision", cursor.getInt(7));
        }
    }

    @Override public JSONObject scan(String contextId, String code, boolean bindUnknown) throws Exception {
        ensureReady();
        if (code == null || code.length() > 128 || code.trim().isEmpty() || code.matches(".*[\\p{Cntrl}].*"))
            throw new ApiError("BARCODE", "Некорректный штрихкод", true);
        code = code.trim();
        db().beginTransaction();
        try {
            JSONObject current = context(contextId);
            String owner = value("SELECT item_id FROM barcodes WHERE code=?", new String[]{code});
            if (owner.isEmpty() && !bindUnknown)
                return new JSONObject().put("status", "unknown").put("barcode", code);
            if (owner.isEmpty()) {
                db().execSQL("INSERT INTO barcodes(code,item_id) VALUES(?,?)", new Object[]{code, current.getString("itemId")});
                db().execSQL("INSERT INTO barcode_audit(code,item_id,created_at) VALUES(?,?,?)", new Object[]{code, current.getString("itemId"), Instant.now().toString()});
                owner = current.getString("itemId");
            }
            if (!owner.equals(current.getString("itemId")))
                return new JSONObject().put("status", "mismatch").put("otherName", value("SELECT name FROM items WHERE id=?", new String[]{owner}));
            String validation = uuid();
            db().execSQL("INSERT INTO validations(id,context_id,code,item_id) VALUES(?,?,?,?)",
                new Object[]{validation, contextId, code, owner});
            db().setTransactionSuccessful();
            return new JSONObject().put("status", "match").put("validationId", validation).put("barcode", code);
        } finally { db().endTransaction(); }
    }

    @Override public JSONObject confirmWithoutBarcode(String contextId) throws Exception {
        ensureReady();
        db().beginTransaction();
        try {
            String item;
            try (Cursor cursor = db().rawQuery("SELECT item_id,cycle_id,day_id FROM contexts WHERE id=?", new String[]{contextId})) {
                if (!cursor.moveToFirst() || dayClosed() || !cycle().equals(cursor.getString(1)) || !day().equals(cursor.getString(2)))
                    throw ApiError.conflict("Дневная часть изменилась. Откройте товар заново");
                item = cursor.getString(0);
            }
            if (!item.equals(value("SELECT active_item FROM app_state WHERE id=1", null)))
                throw ApiError.conflict("Текущая позиция изменилась");
            db().execSQL("UPDATE contexts SET expected=(SELECT stock FROM items WHERE id=?),version=(SELECT version FROM items WHERE id=?),created_at=? WHERE id=?",
                new Object[]{item, item, System.currentTimeMillis(), contextId});
            JSONObject fresh = context(contextId);
            String proof = uuid();
            db().execSQL("DELETE FROM validations WHERE context_id=?", new Object[]{contextId});
            db().execSQL("INSERT INTO validations(id,context_id,code,item_id) VALUES(?,?,'',?)", new Object[]{proof, contextId, item});
            db().setTransactionSuccessful();
            return new JSONObject().put("status", "match").put("validationId", proof).put("barcode", "")
                .put("verificationMethod", "manual").put("verificationReason", "Нет доступного штрихкода")
                .put("expected", fresh.getString("expected")).put("observedAt", Instant.now().toString());
        } finally { db().endTransaction(); }
    }

    @Override public JSONObject mutate(String kind, JSONObject request) throws Exception {
        ensureReady();
        String operation = request.getString("operationId");
        if (operation.isEmpty() || operation.length() > 100) throw new ApiError("REQUEST", "Нет идентификатора операции", true);
        JSONObject result;
        db().beginTransaction();
        try {
            String previous = value("SELECT payload FROM operations WHERE id=?", new String[]{operation});
            if (!previous.isEmpty()) {
                String previousKind = value("SELECT kind FROM operations WHERE id=?", new String[]{operation});
                if (!previousKind.equals(kind) || !previous.equals(request.toString()))
                    throw new ApiError("IDEMPOTENCY", "Идентификатор уже использован для других данных", true);
                result = new JSONObject(value("SELECT result FROM operations WHERE id=?", new String[]{operation}));
                result.put("duplicate", true);
            } else {
                result = perform(kind, request);
                db().execSQL("INSERT INTO operations(id,kind,payload,result) VALUES(?,?,?,?)",
                    new Object[]{operation, kind, request.toString(), result.toString()});
            }
            db().setTransactionSuccessful();
        } finally { db().endTransaction(); }
        if (!"demo-receipt".equals(kind)) result.put("state", state());
        return result;
    }

    private JSONObject perform(String kind, JSONObject request) throws Exception {
        if ("save".equals(kind)) {
            String contextId = request.getString("contextId");
            JSONObject current = context(contextId);
            String itemId = current.getString("itemId");
            if (longValue("SELECT COUNT(*) FROM validations WHERE id=? AND context_id=? AND item_id=?",
                new String[]{request.getString("validationId"), contextId, itemId}) != 1)
                throw new ApiError("SCAN_REQUIRED", "Сначала подтвердите текущий товар: штрихкодом или без него", true);
            BigDecimal actual = Quantity.parse(request.getString("quantity"), current.getInt("precision"));
            String barcode = value("SELECT code FROM validations WHERE id=?", new String[]{request.getString("validationId")});
            db().execSQL("INSERT INTO counts(operation_id,cycle_id,day_id,item_id,expected,actual,price,barcode,created_at,applied) SELECT ?,?,?,id,?,?,price,?,?,0 FROM items WHERE id=?",
                new Object[]{request.getString("operationId"), cycle(), day(), current.getString("expected"), Quantity.wire(actual), barcode, Instant.now().toString(), itemId});
            long oldStatus = longValue("SELECT status FROM cycle_items WHERE cycle_id=? AND item_id=?", new String[]{cycle(), itemId});
            db().execSQL("UPDATE cycle_items SET status=1,reason='' WHERE cycle_id=? AND item_id=?", new Object[]{cycle(), itemId});
            db().execSQL("UPDATE cycles SET done=done+1,deferred=deferred-? WHERE id=?", new Object[]{oldStatus == 2 ? 1 : 0, cycle()});
            db().execSQL("UPDATE app_state SET active_item='' WHERE id=1");
            return new JSONObject().put("saved", true).put("itemId", itemId);
        }
        if ("defer".equals(kind)) {
            JSONObject current = context(request.getString("contextId"));
            String itemId = current.getString("itemId");
            String reason = request.optString("reason", "recheck");
            if (reason.length() > 160) throw new ApiError("REQUEST", "Слишком длинная причина", true);
            long status = longValue("SELECT status FROM cycle_items WHERE cycle_id=? AND item_id=?", new String[]{cycle(), itemId});
            db().execSQL("UPDATE cycle_items SET status=2,reason=? WHERE cycle_id=? AND item_id=?", new Object[]{reason, cycle(), itemId});
            if (status != 2) db().execSQL("UPDATE cycles SET deferred=deferred+1 WHERE id=?", new Object[]{cycle()});
            db().execSQL("UPDATE app_state SET active_item='' WHERE id=1");
            return new JSONObject().put("deferred", true);
        }
        if ("close-day".equals(kind)) {
            if (!day().equals(request.getString("dayId"))) throw ApiError.conflict("Дневная часть изменилась");
            String closedDay = day();
            if (!dayClosed()) {
                try (Cursor cursor = db().rawQuery("SELECT c.item_id,c.expected,c.actual,i.stock FROM counts c JOIN items i ON i.id=c.item_id WHERE c.day_id=? AND c.applied=0", new String[]{day()});
                     SQLiteStatement update = db().compileStatement("UPDATE items SET stock=?,version=version+1 WHERE id=?")) {
                    while (cursor.moveToNext()) {
                        BigDecimal delta = new BigDecimal(cursor.getString(2)).subtract(new BigDecimal(cursor.getString(1)));
                        BigDecimal stock = new BigDecimal(cursor.getString(3)).add(delta);
                        if (stock.signum() < 0) throw ApiError.conflict("После последующих движений получается отрицательный остаток. Нужна проверка");
                        if (delta.signum() != 0) {
                            update.bindString(1, Quantity.wire(stock)); update.bindString(2, cursor.getString(0));
                            update.executeUpdateDelete(); update.clearBindings();
                        }
                    }
                }
                db().execSQL("UPDATE counts SET applied=1 WHERE day_id=?", new Object[]{day()});
                db().execSQL("UPDATE days SET closed=1 WHERE id=?", new Object[]{day()});
                db().execSQL("UPDATE app_state SET last_report_day=? WHERE id=1", new Object[]{day()});
            }
            return new JSONObject().put("closedDayId", closedDay).put("mode", "demo").put("documents", new JSONArray());
        }
        if ("continue-day".equals(kind)) {
            if (!day().equals(request.optString("dayId"))) throw ApiError.conflict("Дневная часть изменилась");
            if (dayClosed()) {
                String next = uuid();
                db().execSQL("INSERT INTO days(id,cycle_id,closed,created_at) VALUES(?,?,0,?)", new Object[]{next, cycle(), Instant.now().toString()});
                db().execSQL("UPDATE app_state SET day_id=? WHERE id=1", new Object[]{next});
            }
            return new JSONObject().put("continued", true);
        }
        if ("new-cycle".equals(kind)) {
            if (!cycle().equals(request.optString("cycleId"))) throw ApiError.conflict("Круг ревизии изменился");
            boolean restart = Boolean.TRUE.equals(request.opt("restart"));
            if (restart && !day().equals(request.optString("dayId"))) throw ApiError.conflict("Дневная часть изменилась");
            if (!restart && (!dayClosed() || longValue("SELECT total-done FROM cycles WHERE id=?", new String[]{cycle()}) != 0))
                throw ApiError.conflict("Сначала проверьте отложенные позиции и завершите день");
            // Старые cycles/days/counts остаются в БД. Новый день не применяет
            // неприменённые факты старого дня; последний акт также сохраняется.
            createCycle();
            return new JSONObject().put("newCycle", true).put("restarted", restart);
        }
        if ("demo-receipt".equals(kind)) {
            String item = request.getString("itemId");
            String old = value("SELECT stock FROM items WHERE id=?", new String[]{item});
            if (old.isEmpty()) throw new ApiError("REQUEST", "Товар не найден", true);
            db().execSQL("UPDATE items SET stock=?,version=version+1 WHERE id=?", new Object[]{Quantity.wire(new BigDecimal(old).add(BigDecimal.ONE)), item});
            return new JSONObject().put("changed", true);
        }
        throw new ApiError("REQUEST", "Неизвестная операция", true);
    }

    @Override public JSONArray catalog(int after, int limit) throws Exception {
        ensureReady();
        JSONArray items = new JSONArray();
        try (Cursor cursor = db().rawQuery("SELECT i.id,i.name,i.category,c.seq FROM cycle_items c JOIN items i ON i.id=c.item_id WHERE c.cycle_id=? AND c.seq>? ORDER BY c.seq LIMIT ?",
            new String[]{cycle(), Integer.toString(after), Integer.toString(Math.max(1, Math.min(50, limit)))})) {
            while (cursor.moveToNext()) items.put(new JSONObject().put("id", cursor.getString(0)).put("name", cursor.getString(1))
                .put("photoKey", "category-" + cursor.getInt(2)).put("photoRevision", "1").put("seq", cursor.getInt(3)));
        }
        return items;
    }
    @Override public JSONObject deferred(int after) throws Exception {
        ensureReady();
        JSONArray items = new JSONArray(); int last = after;
        try (Cursor cursor = db().rawQuery("SELECT i.id,i.name,c.seq,c.reason FROM cycle_items c JOIN items i ON i.id=c.item_id WHERE c.cycle_id=? AND c.status=2 AND c.seq>? ORDER BY c.seq LIMIT 51",
            new String[]{cycle(), Integer.toString(after)})) {
            while (cursor.moveToNext()) {
                if (items.length() == 50) return new JSONObject().put("items", items).put("nextAfter", last);
                last = cursor.getInt(2);
                items.put(new JSONObject().put("id", cursor.getString(0)).put("name", cursor.getString(1)).put("seq", last).put("reason", cursor.getString(3)));
            }
        }
        return new JSONObject().put("items", items).put("nextAfter", 0);
    }
    @Override public byte[] photo(String key) throws Exception { return DemoPicture.bytes(key); }
    @Override public String report(String dayId) throws Exception {
        ensureReady(); List<CsvReport.Row> rows = new ArrayList<>();
        try (Cursor cursor = db().rawQuery("SELECT c.created_at,i.name,i.unit,c.barcode,c.expected,c.actual,c.price FROM counts c JOIN items i ON i.id=c.item_id WHERE c.day_id=? ORDER BY c.created_at,c.operation_id", new String[]{dayId})) {
            while (cursor.moveToNext()) {
                BigDecimal expected = new BigDecimal(cursor.getString(4)), actual = new BigDecimal(cursor.getString(5));
                if (expected.compareTo(actual) == 0) continue;
                String date = DateTimeFormatter.ofPattern("dd.MM.yyyy HH:mm:ss").withZone(ZoneId.systemDefault()).format(Instant.parse(cursor.getString(0)));
                rows.add(new CsvReport.Row(date, "Демо сотрудник", cursor.getString(1), cursor.getString(2), cursor.getString(3), expected, actual, new BigDecimal(cursor.getString(6))));
            }
        }
        return CsvReport.render(dayId, rows);
    }
    private String value(String sql, String[] parameters) {
        try (Cursor cursor = db().rawQuery(sql, parameters)) { return cursor.moveToFirst() && !cursor.isNull(0) ? cursor.getString(0) : ""; }
    }
    private long longValue(String sql, String[] parameters) {
        try (Cursor cursor = db().rawQuery(sql, parameters)) { return cursor.moveToFirst() ? cursor.getLong(0) : 0; }
    }
    private static final class Database extends SQLiteOpenHelper {
        Database(Context context, String name) { super(context, name, null, 1); setWriteAheadLoggingEnabled(true); }
        @Override public void onConfigure(SQLiteDatabase db) { db.setForeignKeyConstraintsEnabled(true); }
        @Override public void onCreate(SQLiteDatabase db) {
            db.execSQL("CREATE TABLE items(id TEXT PRIMARY KEY,name TEXT NOT NULL,article TEXT NOT NULL,unit TEXT NOT NULL,precision INTEGER NOT NULL,stock TEXT NOT NULL,price TEXT NOT NULL,version INTEGER NOT NULL,category INTEGER NOT NULL)");
            db.execSQL("CREATE TABLE barcodes(code TEXT PRIMARY KEY,item_id TEXT NOT NULL REFERENCES items(id))");
            db.execSQL("CREATE INDEX barcodes_item ON barcodes(item_id)");
            db.execSQL("CREATE TABLE barcode_audit(id INTEGER PRIMARY KEY,code TEXT NOT NULL,item_id TEXT NOT NULL,created_at TEXT NOT NULL)");
            db.execSQL("CREATE TABLE cycles(id TEXT PRIMARY KEY,total INTEGER NOT NULL,done INTEGER NOT NULL,deferred INTEGER NOT NULL)");
            db.execSQL("CREATE TABLE days(id TEXT PRIMARY KEY,cycle_id TEXT NOT NULL REFERENCES cycles(id),closed INTEGER NOT NULL,created_at TEXT NOT NULL)");
            db.execSQL("CREATE TABLE app_state(id INTEGER PRIMARY KEY,cycle_id TEXT NOT NULL,day_id TEXT NOT NULL,active_item TEXT NOT NULL,last_report_day TEXT NOT NULL)");
            db.execSQL("INSERT INTO app_state VALUES(1,'','','','')");
            db.execSQL("CREATE TABLE cycle_items(cycle_id TEXT NOT NULL REFERENCES cycles(id),item_id TEXT NOT NULL REFERENCES items(id),seq INTEGER NOT NULL,status INTEGER NOT NULL,reason TEXT NOT NULL,PRIMARY KEY(cycle_id,item_id))");
            db.execSQL("CREATE UNIQUE INDEX cycle_order ON cycle_items(cycle_id,seq)");
            db.execSQL("CREATE INDEX cycle_status_order ON cycle_items(cycle_id,status,seq)");
            db.execSQL("CREATE TABLE contexts(id TEXT PRIMARY KEY,cycle_id TEXT NOT NULL,day_id TEXT NOT NULL,item_id TEXT NOT NULL,expected TEXT NOT NULL,version INTEGER NOT NULL,created_at INTEGER NOT NULL)");
            db.execSQL("CREATE TABLE validations(id TEXT PRIMARY KEY,context_id TEXT NOT NULL,code TEXT NOT NULL,item_id TEXT NOT NULL)");
            db.execSQL("CREATE TABLE counts(operation_id TEXT PRIMARY KEY,cycle_id TEXT NOT NULL,day_id TEXT NOT NULL,item_id TEXT NOT NULL,expected TEXT NOT NULL,actual TEXT NOT NULL,price TEXT NOT NULL,barcode TEXT NOT NULL,created_at TEXT NOT NULL,applied INTEGER NOT NULL)");
            db.execSQL("CREATE UNIQUE INDEX once_per_cycle ON counts(cycle_id,item_id)");
            db.execSQL("CREATE INDEX day_counts ON counts(day_id,created_at)");
            db.execSQL("CREATE TABLE operations(id TEXT PRIMARY KEY,kind TEXT NOT NULL,payload TEXT NOT NULL,result TEXT NOT NULL)");
        }
        @Override public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
            throw new IllegalStateException("Нужна миграция учебной базы версии " + oldVersion);
        }
    }
}
