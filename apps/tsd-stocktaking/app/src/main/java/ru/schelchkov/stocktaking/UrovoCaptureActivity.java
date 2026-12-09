package ru.schelchkov.stocktaking;

import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import com.journeyapps.barcodescanner.CaptureActivity;
import com.journeyapps.barcodescanner.DecoratedBarcodeView;
import com.journeyapps.barcodescanner.camera.CameraSettings;

/** Camera screen tuned for DT40 firmware. */
public final class UrovoCaptureActivity extends CaptureActivity {
    private static final String TAG = "UrovoCapture";

    @Override protected DecoratedBarcodeView initializeContent() {
        DecoratedBarcodeView view = super.initializeContent();
        view.getBarcodeView().setUseTextureView(false);
        CameraSettings settings = view.getCameraSettings();
        settings.setRequestedCameraId(0);
        settings.setAutoFocusEnabled(true);
        settings.setContinuousFocusEnabled(true);
        view.setCameraSettings(settings);
        return view;
    }

    @Override protected void onCreate(Bundle state) {
        try { super.onCreate(state); }
        catch (RuntimeException error) { fail(error); }
    }

    @Override protected void onResume() {
        try { super.onResume(); }
        catch (RuntimeException error) { fail(error); }
    }

    private void fail(RuntimeException error) {
        Log.e(TAG, "Не удалось открыть камеру QR", error);
        if (isFinishing()) return;
        Intent result = new Intent();
        result.putExtra("TSD_QR_ERROR", error.getClass().getSimpleName() + ": " + String.valueOf(error.getMessage()));
        setResult(RESULT_CANCELED, result);
        finish();
    }
}
