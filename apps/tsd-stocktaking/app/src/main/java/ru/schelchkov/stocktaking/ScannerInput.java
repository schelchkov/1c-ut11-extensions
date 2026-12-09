package ru.schelchkov.stocktaking;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import java.nio.charset.StandardCharsets;
import java.util.function.Consumer;

/** Documented UROVO Intent output. Does not change global scanner settings. */
final class ScannerInput {
    static final String DEFAULT_ACTION = "android.intent.ACTION_DECODE_DATA";
    private final Context context;
    private final Consumer<String> decoded;
    private boolean registered;
    ScannerInput(Context context, Consumer<String> decoded) { this.context = context; this.decoded = decoded; }
    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            try {
                if (intent == null) return;
                String text = intent.getStringExtra("barcode_string");
                if (text == null) {
                    byte[] bytes = intent.getByteArrayExtra("barcode");
                    if (bytes == null || bytes.length > 4096) return;
                    int length = Math.max(0, Math.min(bytes.length, intent.getIntExtra("length", bytes.length)));
                    text = new String(bytes, 0, length, StandardCharsets.UTF_8);
                }
                while (text.endsWith("\r") || text.endsWith("\n")) text = text.substring(0, text.length() - 1);
                if (!text.isEmpty() && text.length() <= 128) decoded.accept(text);
            } catch (RuntimeException error) {
                android.util.Log.e("StocktakingScanner", "Ошибка обработки события сканера", error);
            }
        }
    };
    void start(String action) {
        stop();
        IntentFilter filter = new IntentFilter(action.isEmpty() ? DEFAULT_ACTION : action);
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED);
        else context.registerReceiver(receiver, filter);
        registered = true;
    }
    void stop() { if (registered) { context.unregisterReceiver(receiver); registered = false; } }
}
