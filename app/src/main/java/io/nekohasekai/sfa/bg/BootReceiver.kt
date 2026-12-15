package io.nekohasekai.sfa.bg

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.Settings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class BootStartHandler(
    private val initializeSettings: suspend () -> Unit,
    private val isStartedByUser: () -> Boolean,
    private val selectedProfile: () -> Long,
    private val currentStatus: () -> Status,
    private val startService: suspend () -> Unit,
    private val logInfo: (String) -> Unit = {},
    private val logError: (String, Throwable) -> Unit = { _, _ -> },
) {
    private val mutex = Mutex()

    suspend fun handle(action: String?): Boolean {
        if (action == null || action !in SUPPORTED_ACTIONS) return false
        return mutex.withLock {
            try {
                initializeSettings()
                if (!isStartedByUser()) {
                    logInfo("Skipping auto-start for $action: service was not running")
                    return@withLock false
                }
                val status = currentStatus()
                if (status != Status.Stopped) {
                    logInfo("Skipping auto-start for $action: service is $status")
                    return@withLock false
                }
                if (selectedProfile() == -1L) {
                    logInfo("Skipping auto-start for $action: no profile selected")
                    return@withLock false
                }
                logInfo("Auto-starting service for $action")
                startService()
                true
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                logError("Unable to start service for $action", error)
                false
            }
        }
    }

    companion object {
        internal const val TAG = "BootReceiver"
        internal val SUPPORTED_ACTIONS = setOf(
            "android.intent.action.BOOT_COMPLETED",
            "android.intent.action.MY_PACKAGE_REPLACED",
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON",
        )
    }
}

class BootReceiver : BroadcastReceiver() {
    @OptIn(DelicateCoroutinesApi::class)
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action !in BootStartHandler.SUPPORTED_ACTIONS) return
        val pendingResult = goAsync()
        GlobalScope.launch(Dispatchers.IO) {
            try {
                handler.handle(action)
            } finally {
                try {
                    Settings.dataStore.flush()
                } catch (error: Exception) {
                    Log.e(BootStartHandler.TAG, "Unable to persist service state", error)
                } finally {
                    pendingResult.finish()
                }
            }
        }
    }

    companion object {
        private val handler = BootStartHandler(
            initializeSettings = Settings.dataStore::initialize,
            isStartedByUser = { Settings.startedByUser },
            selectedProfile = { Settings.selectedProfile },
            currentStatus = { BoxService.currentStatus },
            startService = { BoxService.startNow(fromBoot = true) },
            logInfo = { Log.i(BootStartHandler.TAG, it) },
            logError = { message, error -> Log.e(BootStartHandler.TAG, message, error) },
        )
    }
}
