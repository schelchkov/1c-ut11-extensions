package ru.schelchkov.stocktaking;

import android.util.Base64;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;

/** Test transport. A compatible 1C adapter is a separate, unfinished stage. */
final class HttpGateway implements Gateway {
    private final String base, username, authorization, profile;
    private volatile boolean checked;
    HttpGateway(String url, String username, String password) throws Exception {
        URI uri = new URI(url.trim());
        if (uri.getHost() == null || uri.getUserInfo() != null || uri.getQuery() != null || uri.getFragment() != null)
            throw new IllegalArgumentException("Укажите адрес сервиса без логина, запроса и фрагмента");
        boolean https = "https".equalsIgnoreCase(uri.getScheme());
        if (!https && !(BuildConfig.DEBUG && "http".equalsIgnoreCase(uri.getScheme()) && testHttpAddress(uri.getHost())))
            throw new IllegalArgumentException("Нужен HTTPS. В тестовой сборке HTTP доступен для локального IP или IPv4 Tailscale");
        String value = uri.toASCIIString();
        while (value.endsWith("/")) value = value.substring(0, value.length() - 1);
        this.base = value; this.username = username;
        authorization = username.isEmpty() && password.isEmpty() ? "" :
            "Basic " + Base64.encodeToString((username + ":" + password).getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP);
        profile = PhotoCache.digest(base + "\n" + username);
    }
    private static boolean testHttpAddress(String host) {
        if ("localhost".equalsIgnoreCase(host) || "::1".equals(host)) return true;
        if (!host.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}")) return false;
        String[] parts = host.split("\\."); int[] values = new int[4];
        for (int i = 0; i < 4; i++) { values[i] = Integer.parseInt(parts[i]); if (values[i] > 255) return false; }
        int first = values[0], second = values[1];
        boolean tailscaleRange = first == 100 && second >= 64 && second <= 127;
        return tailscaleRange || first == 10 || first == 127
            || (first == 192 && second == 168)
            || (first == 172 && second >= 16 && second <= 31);
    }
    private void check() throws Exception {
        if (checked) return;
        JSONObject info = json("GET", "/v1/info", null);
        if (info.optInt("protocol") != 1 || !"test".equals(info.optString("environment")))
            throw new ApiError("PROTOCOL", "Эта сборка подключается только к совместимому тестовому сервису протокола 1", true);
        checked = true;
    }
    @Override public JSONObject state() throws Exception { check(); return json("GET", "/v1/state", null); }
    @Override public JSONObject open(String itemId) throws Exception { check(); return json("POST", "/v1/open", new JSONObject().put("itemId", itemId)); }
    @Override public JSONObject scan(String contextId, String barcode, boolean bindUnknown) throws Exception {
        // Явное false нужно также для совместимости с модулем manual-01,
        // который ошибочно отклонял запрос при отсутствии withoutBarcode.
        check(); return json("POST", "/v1/scan", new JSONObject().put("contextId", contextId).put("barcode", barcode).put("bindUnknown", bindUnknown).put("withoutBarcode", false));
    }
    @Override public JSONObject confirmWithoutBarcode(String contextId) throws Exception {
        check(); return json("POST", "/v1/scan", new JSONObject().put("contextId", contextId).put("withoutBarcode", true));
    }
    @Override public JSONObject mutate(String kind, JSONObject request) throws Exception {
        check();
        if (!kind.matches("[a-z-]+")) throw new IllegalArgumentException("Неверная операция");
        return json("POST", "/v1/operations/" + kind, request);
    }
    @Override public JSONArray catalog(int after, int limit) throws Exception {
        check(); return json("GET", "/v1/catalog?after=" + after + "&limit=" + Math.min(50, limit), null).getJSONArray("items");
    }
    @Override public JSONObject deferred(int after) throws Exception { check(); return json("GET", "/v1/deferred?after=" + after, null); }
    @Override public byte[] photo(String key) throws Exception {
        check();
        if (!key.matches("[a-zA-Z0-9_-]{1,100}")) throw new IllegalArgumentException("Неверный идентификатор фото");
        return request("GET", "/v1/photos/" + key, null);
    }
    @Override public String report(String dayId) throws Exception {
        check(); return new String(request("GET", "/v1/reports/" + URLEncoder.encode(dayId, "UTF-8") + ".csv", null), StandardCharsets.UTF_8);
    }
    @Override public String profile() { return "test-http-" + profile; }
    @Override public boolean demo() { return false; }
    private JSONObject json(String method, String path, JSONObject body) throws Exception {
        return new JSONObject(new String(request(method, path, body), StandardCharsets.UTF_8));
    }
    private byte[] request(String method, String path, JSONObject body) throws Exception {
        HttpURLConnection connection = (HttpURLConnection) new URI(base + path).toURL().openConnection();
        connection.setRequestMethod(method); connection.setConnectTimeout(4000); connection.setReadTimeout(path.equals("/v1/state") || path.startsWith("/v1/operations/") ? 180000 : 15000);
        connection.setInstanceFollowRedirects(false);
        connection.setRequestProperty("Accept", "application/json, image/*, text/csv");
        if (!authorization.isEmpty()) connection.setRequestProperty("Authorization", authorization);
        try {
            if (body != null) {
                byte[] bytes = body.toString().getBytes(StandardCharsets.UTF_8);
                connection.setDoOutput(true); connection.setFixedLengthStreamingMode(bytes.length);
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
                try (java.io.OutputStream output = connection.getOutputStream()) { output.write(bytes); }
            }
            int status = connection.getResponseCode();
            boolean success = status >= 200 && status < 300;
            byte[] response;
            try (InputStream input = success ? connection.getInputStream() : connection.getErrorStream()) { response = limited(input, path.startsWith("/v1/reports/") ? 16 * 1024 * 1024 : 1024 * 1024); }
            if (!success) {
                String message = "Сервис ответил HTTP " + status, code = "HTTP";
                if (response.length > 0) {
                    String rawResponse = new String(response, StandardCharsets.UTF_8);
                    if (BuildConfig.DEBUG) android.util.Log.e("HttpGateway", "HTTP " + status + " " + path + " response=" + rawResponse);
                    try { JSONObject error = new JSONObject(rawResponse); message = error.optString("message", message); code = error.optString("code", code); }
                    catch (org.json.JSONException malformed) { android.util.Log.w("HttpGateway", "Non-JSON error response, HTTP " + status); }
                }
                // Authentication failure cannot resolve an earlier uncertain write.
                throw new ApiError(code, message, status >= 400 && status < 500 && status != 401 && status != 403);
            }
            return response;
        } finally { connection.disconnect(); }
    }
    private static byte[] limited(InputStream input, int limit) throws Exception {
        if (input == null) return new byte[0];
        try (ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192]; int read;
            while ((read = input.read(buffer)) != -1) {
                if (out.size() + read > limit) throw new java.io.IOException("Ответ превышает допустимый размер");
                out.write(buffer, 0, read);
            }
            return out.toByteArray();
        }
    }
}
