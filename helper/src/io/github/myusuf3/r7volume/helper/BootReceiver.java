package io.github.myusuf3.r7volume.helper;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Starts the helper after the R7 restarts or the helper is updated. */
public final class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        HelperService.start(context);
    }
}
