package io.nekohasekai.sfa.bg

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.BuildConfig
import io.nekohasekai.sfa.R
import io.nekohasekai.sfa.compose.MainActivity
import io.nekohasekai.sfa.mcp.McpConfig
import io.nekohasekai.sfa.mcp.McpServerManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Foreground notification service displaying active MCP server status and a 1-tap Stop action.
 * Ensures transparency whenever an AI agent interface is open and keeps the default process alive.
 */
class McpService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var collectJob: Job? = null
    private var generation = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            McpServerManager.stop()
            stopSelf()
            return START_NOT_STICKY
        }
        intent?.getLongExtra(EXTRA_GENERATION, 0L)?.takeIf { it != 0L }?.let { generation = it }
        if (!McpServerManager.isRunning()) {
            stopSelf()
            return START_NOT_STICKY
        }
        createChannel()
        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                buildNotification(McpServerManager.activePort()),
                foregroundServiceType(),
            )
        } catch (error: Exception) {
            McpServerManager.onServiceStartFailed(generation, error)
            stopSelf()
            return START_NOT_STICKY
        }
        if (collectJob == null) {
            collectJob = scope.launch {
                McpServerManager.state.collect { state ->
                    if (state["running"] != true) {
                        stopSelf()
                    } else {
                        Application.notificationManager.notify(NOTIFICATION_ID, buildNotification(McpServerManager.activePort()))
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        Application.notification.createNotificationChannel(
            NotificationChannel(NOTIFICATION_CHANNEL, getString(R.string.mcp_notification_title), NotificationManager.IMPORTANCE_LOW),
        )
    }

    private fun buildNotification(port: Int) = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL)
        .setShowWhen(false)
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setSmallIcon(R.drawable.ic_menu)
        .setCategory(NotificationCompat.CATEGORY_SERVICE)
        .setPriority(NotificationCompat.PRIORITY_LOW)
        .setContentTitle(getString(R.string.mcp_notification_title))
        .setContentText(getString(R.string.mcp_notification_text, "${McpConfig.LOOPBACK_HOST}:$port"))
        .setContentIntent(
            PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java).setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
                PendingIntent.FLAG_IMMUTABLE,
            ),
        )
        .addAction(
            NotificationCompat.Action.Builder(
                0,
                getText(R.string.stop),
                PendingIntent.getService(
                    this,
                    0,
                    Intent(this, McpService::class.java).setAction(ACTION_STOP),
                    PendingIntent.FLAG_IMMUTABLE,
                ),
            ).build(),
        )
        .build()

    override fun onDestroy() {
        super.onDestroy()
        collectJob?.cancel()
        collectJob = null
        scope.cancel()
        McpServerManager.onServiceDestroyed(generation)
    }

    companion object {
        const val ACTION_STOP = BuildConfig.APPLICATION_ID + ".action.MCP_STOP"
        const val EXTRA_GENERATION = "generation"
        private const val NOTIFICATION_ID = 4
        private const val NOTIFICATION_CHANNEL = "mcp"

        private fun foregroundServiceType() =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
    }
}
