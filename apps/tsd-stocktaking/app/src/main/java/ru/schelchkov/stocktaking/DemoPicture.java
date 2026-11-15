package ru.schelchkov.stocktaking;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import java.io.ByteArrayOutputStream;

/** Clearly marked illustrations for teaching mode, not photographs from 1C. */
final class DemoPicture {
    private DemoPicture() {}
    static byte[] bytes(String key) {
        int category = Integer.parseInt(key.substring("category-".length()));
        int[] colors = {Color.rgb(76, 155, 174), Color.rgb(211, 161, 63), Color.rgb(122, 146, 104), Color.rgb(99, 133, 151)};
        Bitmap bitmap = Bitmap.createBitmap(320, 320, Bitmap.Config.ARGB_8888);
        Canvas canvas = new Canvas(bitmap);
        canvas.drawColor(Color.rgb(238, 245, 242));
        Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        paint.setColor(Color.rgb(214, 228, 220));
        canvas.drawOval(61, 268, 265, 289, paint);
        paint.setColor(colors[Math.floorMod(category, colors.length)]);
        if (category == 3) {
            canvas.drawRoundRect(new RectF(81, 62, 239, 274), 12, 12, paint);
            paint.setColor(Color.rgb(245, 249, 246));
            canvas.drawRect(96, 106, 224, 218, paint);
        } else {
            canvas.drawRoundRect(new RectF(84, 90, 236, 273), 20, 20, paint);
            canvas.drawRoundRect(new RectF(119, 58, 200, 109), 10, 10, paint);
            paint.setColor(Color.rgb(41, 62, 57));
            canvas.drawRoundRect(new RectF(114, 42, 205, 75), 7, 7, paint);
            paint.setColor(Color.rgb(245, 249, 246));
            canvas.drawRoundRect(new RectF(98, 143, 222, 231), 5, 5, paint);
        }
        paint.setColor(Color.rgb(35, 70, 59)); paint.setTextAlign(Paint.Align.CENTER); paint.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        paint.setTextSize(24); canvas.drawText("ДЕМО", 160, 181, paint);
        paint.setTextSize(12); canvas.drawText("УЧЕБНЫЙ ТОВАР", 160, 202, paint);
        try (ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out);
            return out.toByteArray();
        } catch (java.io.IOException error) { throw new IllegalStateException("Не удалось подготовить учебную картинку", error); }
        finally { bitmap.recycle(); }
    }
}
