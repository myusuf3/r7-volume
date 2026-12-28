package io.github.myusuf3.r7volume.helper;

import android.app.Activity;
import android.graphics.Typeface;
import android.os.Bundle;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Starts the helper and shows the pairing code. FiiO force-stops every app in the recent list when the mode
 * changes, so this must never leave a task behind.
 */
public final class PairActivity extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        HelperService.start(this);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setGravity(Gravity.CENTER);
        page.addView(text("R7 Volume is running", 20, false));
        page.addView(text(PairingCode.forDisplay(HelperService.pairingCode(this)), 28, true));
        page.addView(text("On your Mac, choose \u201cPair with R7\u2026\u201d in the R7 Volume menu and type this code.", 16, false));
        setContentView(page);
    }

    private TextView text(String value, int size, boolean code) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(size);
        view.setGravity(Gravity.CENTER);
        view.setPadding(32, 24, 32, 24);
        if (code) view.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        return view;
    }

    @Override
    protected void onPause() {
        super.onPause();
        finishAndRemoveTask();
    }
}
