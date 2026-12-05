package io.nekohasekai.sfa.bg

import android.app.Notification as AndroidNotification
import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.telephony.TelephonyManager
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.Notification
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream

@RunWith(AndroidJUnit4::class)
class ScriptPlatformTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test fun environmentUsesCurrentAndroidLocaleAndUnknownRadioStaysUnknown() {
        val platform = JSONObject(ScriptPlatformInfo.read(context))
        val environment = platform.getJSONObject("environment")
        assertEquals("Android", environment.getString("system"))
        assertEquals(context.resources.configuration.locales[0].toLanguageTag(), environment.getString("language"))
        val cellular = platform.getJSONObject("cellular-data")
        assertTrue(cellular.has("carrier"))
        assertTrue(cellular.has("radio"))
        assertEquals("", ScriptPlatformInfo.radioName(null))
        assertEquals("", ScriptPlatformInfo.radioName(TelephonyManager.NETWORK_TYPE_UNKNOWN))
        assertEquals("LTE", ScriptPlatformInfo.radioName(TelephonyManager.NETWORK_TYPE_LTE))
    }

    private fun notification() = Notification().apply {
        identifier = "script-platform-test"
        typeID = 900
        typeName = "Script"
        title = "Title"
        subtitle = "Subtitle"
        body = "Body"
        sound = true
    }

    @Test fun notificationBindingsSupportMediaClipboardSilentAndExpiry() {
        val value = notification().apply {
            action = "clipboard"
            clipboardText = "copy preview"
            autoDismiss = true
            sound = false
            mediaMIME = "image/png"
            mediaURL = "https://example.test/image.png"
            mediaData = ByteArrayOutputStream().use { output ->
                Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888).apply {
                    compress(Bitmap.CompressFormat.PNG, 100, output)
                    recycle()
                }
                output.toByteArray()
            }
        }
        val built = ScriptNotifications.build(context, value)
        assertEquals("copy preview", built.extras.getCharSequence(AndroidNotification.EXTRA_TEXT).toString())
        assertNotNull(built.extras.getCharSequence(AndroidNotification.EXTRA_SUB_TEXT))
        assertNotNull(built.contentIntent)
        assertTrue(built.flags and AndroidNotification.FLAG_AUTO_CANCEL != 0)
        assertTrue(ScriptNotifications.channel(value).endsWith("-silent"))
        if (Build.VERSION.SDK_INT >= 26) assertEquals(10_000L, built.timeoutAfter)
        // Non-script users of the shared libbox.Notification preserve their sound.
        value.sound = true
        assertFalse(ScriptNotifications.channel(value).endsWith("-silent"))
        if (Build.VERSION.SDK_INT < 26) {
            assertTrue(ScriptNotifications.build(context, value).defaults and AndroidNotification.DEFAULT_SOUND != 0)
        }
        value.sound = false
        value.typeID = 1
        assertFalse(ScriptNotifications.channel(value).endsWith("-silent"))
        val info = context.packageManager.getReceiverInfo(android.content.ComponentName(context, ScriptNotificationClipboardReceiver::class.java), 0)
        assertFalse(info.exported)
        assertNotNull(ScriptNotifications.image(value.mediaData))
    }

    @Test fun malformedOrOversizedMediaAndUnsafeUrlsAreRejectedBeforePosting() {
        for (bytes in listOf(byteArrayOf(1, 2, 3), ByteArray(2 * 1024 * 1024 + 1))) {
            assertTrue(runCatching { ScriptNotifications.build(context, notification().apply { mediaData = bytes }) }.isFailure)
        }
        for (url in listOf("file:///data/private", "https://user:password@example.test/", "https:///missing")) {
            assertTrue(runCatching { ScriptNotifications.build(context, notification().apply { openURL = url }) }.isFailure)
        }
    }

    @Test fun actualMitmBindingDistinguishesHostPortAndUnknownApplicationScope() {
        val content = """{"experimental":{"mitm":{"enabled":true,"hosts":["-blocked.test","*.test"],"ports":[443],"packages":["allowed.app"]}}}"""
        fun inspect(url: String, packages: String = "") = JSONObject(Libbox.checkUIMITMTarget(content, url, packages))
        assertTrue(inspect("https://allowed.test/").getBoolean("matched"))
        assertTrue(inspect("https://allowed.test/").getBoolean("packageRestricted"))
        assertFalse(inspect("https://blocked.test/").getBoolean("matched"))
        assertFalse(inspect("https://allowed.test:8443/").getBoolean("matched"))
        assertFalse(inspect("https://allowed.test/", "[]").getBoolean("matched"))
        assertTrue(inspect("https://allowed.test/", """["allowed.app"]""").getBoolean("matched"))
    }
}
