package ru.schelchkov.stocktaking;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.util.LruCache;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class PhotoCache {
    interface Listener { void ready(Bitmap bitmap, String error); }
    private final File directory;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService images = Executors.newSingleThreadExecutor();
    private final ExecutorService catalog = Executors.newSingleThreadExecutor();
    private final LruCache<String, Bitmap> memory = new LruCache<String, Bitmap>(12 * 1024 * 1024) {
        @Override protected int sizeOf(String key, Bitmap value) { return value.getByteCount(); }
    };
    private final Map<String, List<Listener>> waiting = new HashMap<>();
    private String pageProfile = "";
    private int pageStart = -1, pageEnd = -1;
    private boolean pageLoading;
    private JSONArray pageItems = new JSONArray();
    PhotoCache(Context context) { directory = new File(context.getCacheDir(), "thumbnails-v1"); }

    void load(Gateway gateway, String key, String revision, Listener listener) {
        if (key.isEmpty()) { if (listener != null) main.post(() -> listener.ready(null, "Фото отсутствует")); return; }
        String cacheKey = digest(gateway.profile() + "\n" + key + "\n" + revision);
        synchronized (this) {
            Bitmap cached = memory.get(cacheKey);
            if (cached != null) { if (listener != null) main.post(() -> listener.ready(cached, "")); return; }
            List<Listener> listeners = waiting.get(cacheKey);
            if (listeners != null) { if (listener != null) listeners.add(listener); return; }
            listeners = new ArrayList<>(); if (listener != null) listeners.add(listener);
            waiting.put(cacheKey, listeners);
        }
        images.execute(() -> {
            Bitmap bitmap = null; String error = "";
            try {
                if (!directory.isDirectory() && !directory.mkdirs()) throw new java.io.IOException("Нет каталога кеша фото");
                File cachedFile = new File(directory, cacheKey + ".img");
                byte[] bytes;
                if (cachedFile.isFile() && cachedFile.length() <= 1024 * 1024) {
                    bytes = Files.readAllBytes(cachedFile.toPath());
                    if (!cachedFile.setLastModified(System.currentTimeMillis())) Log.d("PhotoCache", "Cache timestamp unchanged");
                } else {
                    bytes = gateway.photo(key);
                    if (bytes.length > 1024 * 1024) throw new java.io.IOException("Сервис вернул слишком большое фото");
                    File temporary = new File(directory, cacheKey + ".tmp");
                    Files.write(temporary.toPath(), bytes);
                    if (!temporary.renameTo(cachedFile)) throw new java.io.IOException("Не удалось сохранить кеш фото");
                    trim();
                }
                BitmapFactory.Options bounds = new BitmapFactory.Options(); bounds.inJustDecodeBounds = true;
                BitmapFactory.decodeByteArray(bytes, 0, bytes.length, bounds);
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0 || bounds.outWidth > 8192 || bounds.outHeight > 8192)
                    throw new java.io.IOException("Неподдерживаемое изображение");
                BitmapFactory.Options options = new BitmapFactory.Options(); options.inSampleSize = 1;
                while (Math.max(bounds.outWidth, bounds.outHeight) / options.inSampleSize > 480) options.inSampleSize *= 2;
                bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
                if (bitmap == null) throw new java.io.IOException("Изображение не прочитано");
                synchronized (PhotoCache.this) { memory.put(cacheKey, bitmap); }
            } catch (Exception failure) {
                Log.w("PhotoCache", "Thumbnail unavailable", failure);
                error = "Фото недоступно";
                File invalid = new File(directory, cacheKey + ".img");
                if (invalid.exists() && !invalid.delete()) Log.d("PhotoCache", "Invalid cache file retained");
            }
            List<Listener> listeners;
            synchronized (PhotoCache.this) { listeners = waiting.remove(cacheKey); }
            final Bitmap result = bitmap; final String message = error;
            if (listeners != null) for (Listener target : listeners) main.post(() -> target.ready(result, message));
        });
    }

    void prefetch(Gateway gateway, int position) {
        JSONArray available = null; boolean fetch = false;
        synchronized (this) {
            if (pageProfile.equals(gateway.profile()) && position >= pageStart && position <= pageEnd) available = pageItems;
            if (!pageLoading && (available == null || position >= pageEnd - 10)) { pageLoading = true; fetch = true; }
        }
        if (available != null) warmNext(gateway, available, position);
        if (!fetch) return;
        catalog.execute(() -> {
            try {
                JSONArray page = gateway.catalog(position, 50);
                int end = page.length() == 0 ? position : page.getJSONObject(page.length() - 1).getInt("seq");
                synchronized (PhotoCache.this) { pageProfile = gateway.profile(); pageStart = position; pageEnd = end; pageItems = page; }
                warmNext(gateway, page, position);
            } catch (Exception failure) { Log.w("PhotoCache", "Prefetch deferred", failure); }
            finally { synchronized (PhotoCache.this) { pageLoading = false; } }
        });
    }
    private void warmNext(Gateway gateway, JSONArray page, int position) {
        try {
            int warmed = 0;
            for (int i = 0; i < page.length() && warmed < 10; i++) {
                JSONObject item = page.getJSONObject(i);
                if (item.getInt("seq") <= position) continue;
                load(gateway, item.optString("photoKey"), item.optString("photoRevision"), null); warmed++;
            }
        } catch (org.json.JSONException error) { Log.w("PhotoCache", "Invalid catalog page", error); }
    }
    private void trim() {
        File[] files = directory.listFiles((dir, name) -> name.endsWith(".img"));
        if (files == null) return;
        Arrays.sort(files, Comparator.comparingLong(File::lastModified));
        long bytes = 0; for (File file : files) bytes += file.length();
        for (int i = 0; i < files.length && (bytes > 32 * 1024 * 1024L || files.length - i > 300); i++) {
            long size = files[i].length(); if (files[i].delete()) bytes -= size;
        }
    }
    static String digest(String value) {
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
            StringBuilder result = new StringBuilder();
            for (byte b : hash) result.append(String.format(java.util.Locale.ROOT, "%02x", b & 0xff));
            return result.toString();
        } catch (java.security.NoSuchAlgorithmException error) { throw new IllegalStateException(error); }
    }
    void close() { catalog.shutdownNow(); images.shutdownNow(); }
}
