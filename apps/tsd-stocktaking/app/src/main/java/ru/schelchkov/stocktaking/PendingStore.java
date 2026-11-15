package ru.schelchkov.stocktaking;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import org.json.JSONObject;

/** Written before a request; removed only after a confirmed outcome. No passwords. */
final class PendingStore extends SQLiteOpenHelper {
    static final class Pending {
        final String kind; final JSONObject request;
        Pending(String kind, JSONObject request) { this.kind = kind; this.request = request; }
    }
    PendingStore(Context context) { this(context, "pending-operations-v1.db"); }
    PendingStore(Context context, String name) { super(context.getApplicationContext(), name, null, 1); }
    @Override public void onCreate(SQLiteDatabase db) { db.execSQL("CREATE TABLE pending(profile TEXT PRIMARY KEY,kind TEXT NOT NULL,body TEXT NOT NULL)"); }
    @Override public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) { throw new IllegalStateException("Нужна миграция очереди"); }
    void put(String profile, String kind, JSONObject request) {
        ContentValues values = new ContentValues(); values.put("profile", profile); values.put("kind", kind); values.put("body", request.toString());
        getWritableDatabase().insertOrThrow("pending", null, values);
    }
    Pending get(String profile) throws Exception {
        try (Cursor cursor = getReadableDatabase().rawQuery("SELECT kind,body FROM pending WHERE profile=?", new String[]{profile})) {
            return cursor.moveToFirst() ? new Pending(cursor.getString(0), new JSONObject(cursor.getString(1))) : null;
        }
    }
    void remove(String profile) { getWritableDatabase().delete("pending", "profile=?", new String[]{profile}); }
}
