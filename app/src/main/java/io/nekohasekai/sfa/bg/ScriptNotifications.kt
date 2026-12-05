package io.nekohasekai.sfa.bg

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import io.nekohasekai.libbox.Notification
import io.nekohasekai.sfa.R
import io.nekohasekai.sfa.compose.MainActivity
import io.nekohasekai.sfa.constant.Action

/** Static attachments are already fetched through the core's routed HTTP client. */
internal object ScriptNotifications {
    private val handler = Handler(Looper.getMainLooper())
    private val expirations = mutableMapOf<Pair<String, Int>, Any>()
    internal const val clipboardAction = "io.nekohasekai.sfa.SCRIPT_NOTIFICATION_COPY"
    internal const val clipboardText = "script_clipboard_text"

    internal fun channel(notification: Notification): String =
        "notification-${notification.typeID}" + if (notification.typeID == 900 && !notification.sound) "-silent" else ""

    internal fun image(data: ByteArray?): Bitmap? {
        if (data == null || data.isEmpty()) return null
        require(data.size <= 2 * 1024 * 1024) { "Notification image exceeds 2 MiB" }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0 && bounds.outWidth.toLong() * bounds.outHeight <= 16_777_216) {
            "Notification attachment is not a supported image or exceeds 16 megapixels"
        }
        var sample = 1
        while (bounds.outWidth / sample > 2048 || bounds.outHeight / sample > 2048) sample *= 2
        return requireNotNull(BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })) {
            "Unable to decode notification image"
        }
    }

    internal fun build(context: Context, value: Notification): android.app.Notification {
        val builder = NotificationCompat.Builder(context, channel(value)).setShowWhen(false)
            .setContentTitle(value.title).setContentText(value.body)
            .setOnlyAlertOnce(true).setSmallIcon(R.drawable.ic_menu)
            .setCategory(NotificationCompat.CATEGORY_EVENT)
            .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true)
        if (!value.subtitle.isNullOrBlank()) builder.setContentInfo(value.subtitle)
        if (value.typeID == 900) {
            if (value.sound) builder.setDefaults(android.app.Notification.DEFAULT_SOUND) else builder.setSilent(true)
        }
        if (value.autoDismiss) builder.setTimeoutAfter(10_000)
        image(value.mediaData)?.let { bitmap ->
            builder.setStyle(NotificationCompat.BigPictureStyle().bigPicture(bitmap).setSummaryText(value.body))
        }
        if (value.action == "clipboard") {
            val text = value.clipboardText.orEmpty()
            require(text.toByteArray(Charsets.UTF_8).size <= 64 * 1024) { "Notification clipboard text is too large" }
            builder.setSubText(context.getString(R.string.script_notification_copy))
                .setContentText(text.take(120))
                .setContentIntent(PendingIntent.getBroadcast(context, 0,
                    Intent(context, ScriptNotificationClipboardReceiver::class.java)
                        .setAction(clipboardAction)
                        .setData(Uri.Builder().scheme("bbox-notification").authority("clipboard")
                            .appendPath(value.typeID.toString()).appendPath(value.identifier).build())
                        .putExtra(clipboardText, text),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else if (!value.openURL.isNullOrBlank()) {
            val uri = Uri.parse(value.openURL)
            require(uri.scheme in setOf("http", "https") && !uri.host.isNullOrBlank() && uri.userInfo == null) { "Invalid notification URL" }
            builder.setContentIntent(PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java).setAction(Action.OPEN_URL).setData(uri)
                    .setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT), ServiceNotification.flags))
        }
        return builder.build()
    }

    fun post(context: Context, value: Notification) {
        // Decode before posting so malformed media is returned to the script.
        val notification = build(context, value)
        handler.post {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26) {
                val channel = NotificationChannel(channel(value), value.typeName, NotificationManager.IMPORTANCE_HIGH)
                if (value.typeID == 900 && !value.sound) {
                    channel.setSound(null, null)
                    channel.enableVibration(false)
                }
                manager.createNotificationChannel(channel)
            }
            val key = value.identifier to value.typeID
            expirations.remove(key)
            manager.notify(value.identifier, value.typeID, notification)
            if (value.autoDismiss && Build.VERSION.SDK_INT < 26) {
                val token = Any()
                expirations[key] = token
                handler.postDelayed({
                    if (expirations[key] === token) {
                        expirations.remove(key)
                        manager.cancel(key.first, key.second)
                    }
                }, 10_000)
            }
        }
    }

    fun cancel(context: Context, identifier: String, typeID: Int) {
        handler.post {
            expirations.remove(identifier to typeID)
            context.getSystemService(NotificationManager::class.java).cancel(identifier, typeID)
        }
    }
}

/** Only the immutable PendingIntent created above can reach this receiver externally. */
class ScriptNotificationClipboardReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ScriptNotifications.clipboardAction) return
        val text = intent.getStringExtra(ScriptNotifications.clipboardText) ?: return
        if (text.toByteArray(Charsets.UTF_8).size > 64 * 1024) return
        context.getSystemService(ClipboardManager::class.java)
            .setPrimaryClip(ClipData.newPlainText(context.getString(R.string.script_notification_copy), text))
    }
}
