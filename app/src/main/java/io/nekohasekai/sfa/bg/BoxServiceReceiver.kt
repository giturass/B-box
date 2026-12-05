package io.nekohasekai.sfa.bg

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import android.util.Log
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.constant.Action
import java.util.TimeZone

/** The service owns registration and unregisters this receiver when it stops. */
internal class BoxServiceReceiver(
    private val closeService: () -> Unit,
    private val updateIdleMode: () -> Unit,
    private val updateScriptTimeZone: (String) -> Unit = { Libbox.setUIScriptTimeZone(it) },
) : BroadcastReceiver() {
    fun filter() = IntentFilter().apply {
        addAction(Action.SERVICE_CLOSE)
        addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
        addAction(Intent.ACTION_TIMEZONE_CHANGED)
        addAction(Intent.ACTION_TIME_CHANGED)
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Action.SERVICE_CLOSE -> closeService()
            PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> updateIdleMode()
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_TIME_CHANGED -> {
                runCatching { updateScriptTimeZone(TimeZone.getDefault().id) }
                    .onFailure { Log.w("BoxService", "Unable to refresh script timezone", it) }
            }
        }
    }
}
