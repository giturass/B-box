package io.nekohasekai.sfa.bg

import android.content.Context
import android.content.Intent
import android.os.PowerManager
import androidx.core.content.ContextCompat
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.sfa.constant.Action
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.util.TimeZone

@RunWith(AndroidJUnit4::class)
class BoxServiceReceiverTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test fun registeredServiceReceiverRefreshesCurrentZoneForBothClockActions() {
        val observed = mutableListOf<String>()
        var closed = 0
        var idleUpdates = 0
        val receiver = BoxServiceReceiver({ closed++ }, { idleUpdates++ }, { observed += it })
        val filter = receiver.filter()
        for (action in listOf(Action.SERVICE_CLOSE, PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_TIME_CHANGED)) {
            assertTrue("Service receiver omitted $action", filter.hasAction(action))
        }
        ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        val previous = TimeZone.getDefault()
        try {
            // These are protected system actions. Exercise the production
            // receiver entrypoint without forging broadcasts or changing the
            // emulator's clock/zone; only this process's Java default is changed.
            TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
            receiver.onReceive(context, Intent(Intent.ACTION_TIMEZONE_CHANGED))
            TimeZone.setDefault(TimeZone.getTimeZone("Pacific/Honolulu"))
            receiver.onReceive(context, Intent(Intent.ACTION_TIME_CHANGED))
            assertEquals(listOf("Asia/Tokyo", "Pacific/Honolulu"), observed)

            receiver.onReceive(context, Intent(Intent.ACTION_TIME_TICK))
            assertEquals(2, observed.size)
            receiver.onReceive(context, Intent(Action.SERVICE_CLOSE))
            receiver.onReceive(context, Intent(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED))
            assertEquals(1, closed)
            assertEquals(1, idleUpdates)
            assertEquals(2, observed.size)
        } finally {
            TimeZone.setDefault(previous)
            context.unregisterReceiver(receiver)
        }
    }

    @Test fun failedCoreRefreshDoesNotPreventTheNextClockEvent() {
        val observed = mutableListOf<String>()
        val receiver = BoxServiceReceiver({}, {}, { zone ->
            observed += zone
            if (observed.size == 1) error("test core refresh failure")
        })
        val previous = TimeZone.getDefault()
        try {
            TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
            receiver.onReceive(context, Intent(Intent.ACTION_TIME_CHANGED))
            TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"))
            receiver.onReceive(context, Intent(Intent.ACTION_TIMEZONE_CHANGED))
            assertEquals(listOf("UTC", "Asia/Shanghai"), observed)
        } finally {
            TimeZone.setDefault(previous)
        }
    }
}
