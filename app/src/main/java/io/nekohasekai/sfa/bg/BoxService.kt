package io.nekohasekai.sfa.bg

import io.nekohasekai.libbox.setUIScriptNotificationHandler
import io.nekohasekai.libbox.clearUIScriptNotificationHandler
import io.nekohasekai.libbox.needsUIMITMCA
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.MutableLiveData
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.Notification
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.UIScriptNotificationHandler
import io.nekohasekai.libbox.discardPowerReportDraft
import io.nekohasekai.libbox.newCommandServer
import io.nekohasekai.libbox.promoteOOMDraft
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.R
import io.nekohasekai.sfa.compose.MainActivity
import io.nekohasekai.sfa.constant.Action
import io.nekohasekai.sfa.constant.Alert
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.ProfileContent
import io.nekohasekai.sfa.database.ProfileManager
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.flutter.MitmCertificate
import io.nekohasekai.sfa.ktx.hasPermission
import kotlinx.coroutines.CancellationException
import io.nekohasekai.sfa.utils.AppLanguage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class BoxService(private val service: Service, private val platformInterface: PlatformInterface) : CommandServerHandler {
    internal data class DashboardConfig(
        val server: CommandServer,
        val profileId: Long,
        val content: String,
        val processingGeneration: Long,
    )

    companion object {
        @Volatile private var activeService: BoxService? = null
        internal val currentStatus: Status get() = activeService?.lastStatus ?: Status.Stopped
        internal val isApplyingProfile: Boolean get() = (activeService?.profileApplications?.get() ?: 0) != 0
        private val _processingApplying = MutableStateFlow(false)
        internal val processingApplying = _processingApplying.asStateFlow()
        private val processingGenerations = AtomicLong()
        private val scriptNotificationIds = AtomicInteger(1000)
        @Volatile internal var dashboardServer: CommandServer? = null
            private set
        private val _dashboardConfig = MutableStateFlow<DashboardConfig?>(null)
        internal val dashboardConfig = _dashboardConfig.asStateFlow()
        private const val TAG = "BoxService"
        private const val EXTRA_PRESERVE_STARTED_STATE = "preserve_started_state"
        private const val EXTRA_BOOT_AUTO_START = "boot_auto_start"

        internal suspend fun startNow(fromBoot: Boolean = false) {
            Settings.dataStore.initialize()
            withContext(Dispatchers.IO) {
                Settings.rebuildServiceMode()
            }
            withContext(Dispatchers.Main.immediate) {
                if (currentStatus != Status.Stopped) return@withContext
                val serviceClass = Settings.serviceClass()
                Log.i(TAG, "Starting ${serviceClass.simpleName}")
                val intent = Intent(Application.application, serviceClass).apply {
                    if (fromBoot) putExtra(EXTRA_BOOT_AUTO_START, true)
                }
                ContextCompat.startForegroundService(Application.application, intent)
            }
        }

        @OptIn(DelicateCoroutinesApi::class)
        fun start() = GlobalScope.launch(Dispatchers.Main.immediate) {
            try {
                startNow()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                Log.e(TAG, "Unable to start service", error)
            }
        }

        fun stop() {
            Application.application.sendBroadcast(
                Intent(Action.SERVICE_CLOSE).setPackage(
                    Application.application.packageName,
                ),
            )
        }

        internal fun stopPreservingStartedState() {
            Application.application.sendBroadcast(
                Intent(Action.SERVICE_CLOSE)
                    .setPackage(Application.application.packageName)
                    .putExtra(EXTRA_PRESERVE_STARTED_STATE, true),
            )
        }
    }

    var fileDescriptor: ParcelFileDescriptor? = null

    private val status = MutableLiveData(Status.Stopped)
    @Volatile private var lastStatus = Status.Stopped
    private fun updateStatus(value: Status) { lastStatus = value; status.value = value }
    private val binder = ServiceBinder(status)
    private val notification = ServiceNotification(status, service)
    private val commandServerLock = Any()
    private var commandServer: CommandServer? = null
    private val idleModeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var idleModeUpdates: Channel<Boolean>? = null
    private var idleModeJob: Job? = null

    private var receiverRegistered = false
    private val receiver =
        object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                when (intent.action) {
                    Action.SERVICE_CLOSE -> {
                        stopService(
                            preserveStartedState = intent.getBooleanExtra(EXTRA_PRESERVE_STARTED_STATE, false),
                        )
                    }

                    PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> {
                        serviceUpdateIdleMode()
                    }
                }
            }
        }

    private fun startCommandServer() {
        AppLanguage.applyCoreLocale(service)
        promoteOOMDraft()
        discardPowerReportDraft()
        setUIScriptNotificationHandler(object : UIScriptNotificationHandler {
            override fun onScriptNotification(title: String, subtitle: String, body: String, url: String) {
                sendScriptNotification(title.orEmpty(), subtitle.orEmpty(), body.orEmpty(), url.orEmpty())
            }
        })
        val commandServer = checkNotNull(newCommandServer(this, platformInterface))
        try {
            commandServer.start()
        } catch (e: Throwable) {
            commandServer.use { it.goClose() }
            throw e
        }
        val updates = Channel<Boolean>(Channel.UNLIMITED)
        val job = idleModeScope.launch {
            for (idle in updates) {
                if (idle) {
                    commandServer.pause()
                } else {
                    commandServer.wake()
                }
            }
        }
        synchronized(commandServerLock) {
            this.commandServer = commandServer
            idleModeUpdates = updates
            idleModeJob = job
        }
        dashboardServer = commandServer
    }

    private var lastProfileName = ""
    private var startupJob: Job? = null
    @Volatile private var stopRequested = false
    @Volatile private var bootAutoStart = false
    @Volatile private var serviceGeneration = 0L
    private val profileApplications = AtomicInteger()

    private suspend fun readProfile() = ProfileContent.snapshotMutex.withLock {
        val profile = ProfileManager.get(Settings.selectedProfile) ?: return@withLock null
        val content = File(profile.typed.path).readText()
        if (content.isBlank()) return@withLock null
        profile to content
    }

    private suspend fun startService(generation: Long) {
        try {
            val snapshot = readProfile()
            if (snapshot == null) {
                stopAndAlert(generation, Alert.EmptyConfiguration)
                return
            }
            val (profile, content) = snapshot

            lastProfileName = profile.name
            withContext(Dispatchers.Main) {
                notification.show(lastProfileName, R.string.status_starting)
            }

            DefaultNetworkMonitor.start()

            val server = commandServer ?: return
            try {
                startOrReloadCore(content, generation, File(profile.typed.path).parent.orEmpty())
            } catch (e: Exception) {
                stopAndAlert(generation, Alert.CreateService, e.message, e)
                return
            }

            if (server.needWIFIState()) {
                val wifiPermission =
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        android.Manifest.permission.ACCESS_FINE_LOCATION
                    } else {
                        android.Manifest.permission.ACCESS_BACKGROUND_LOCATION
                    }
                if (!service.hasPermission(wifiPermission)) {
                    stopAndAlert(generation, Alert.RequestLocationPermission)
                    return
                }
            }
            publishDashboardConfig(generation, profile.id, content)

            withContext(Dispatchers.Main) {
                if (stopRequested || generation != serviceGeneration) return@withContext
                notification.show(lastProfileName, R.string.status_started)
                notification.start()
                if (!stopRequested) {
                    bootAutoStart = false
                    updateStatus(Status.Started)
                }
            }
        } catch (e: Exception) {
            stopAndAlert(generation, Alert.StartService, e.message, e)
            return
        }
    }

    override fun serviceStop() {
        notification.close()
        lastStatus = Status.Starting
        status.postValue(Status.Starting)
        val pfd = fileDescriptor
        if (pfd != null) {
            pfd.close()
            fileDescriptor = null
        }
        commandServer?.let(::closeService)
    }

    override fun serviceReload() {
        runBlocking {
            serviceReload0()
        }
    }

    suspend fun serviceReload0() {
        profileApplications.incrementAndGet()
        _processingApplying.value = isApplyingProfile
        try {
            reloadProfile()
        } finally {
            profileApplications.decrementAndGet()
            _processingApplying.value = isApplyingProfile
        }
    }

    private suspend fun reloadProfile() {
        val generation = serviceGeneration
        val snapshot = readProfile()
        if (snapshot == null) {
            stopAndAlert(generation, Alert.EmptyConfiguration)
            error("Selected configuration is missing or empty")
        }
        val (profile, content) = snapshot
        lastProfileName = profile.name
        val server = commandServer ?: return
        try {
            startOrReloadCore(content, generation, File(profile.typed.path).parent.orEmpty())
        } catch (e: Exception) {
            stopAndAlert(generation, Alert.CreateService, e.message, e)
            // Return reload failures to the command client so configuration
            // editors can restore their previous content instead of reporting success.
            throw e
        }

        if (server.needWIFIState()) {
            val wifiPermission =
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    android.Manifest.permission.ACCESS_FINE_LOCATION
                } else {
                    android.Manifest.permission.ACCESS_BACKGROUND_LOCATION
                }
            if (!service.hasPermission(wifiPermission)) {
                // Reload belongs to a save transaction. Report failure so it can restore
                // the previous config; a delayed permission callback must not start it again.
                val error = IllegalStateException("Location permission is required for Wi-Fi rules; grant it before applying this configuration")
                stopAndAlert(generation, Alert.CreateService, error.message, error)
                throw error
            }
        }
        publishDashboardConfig(generation, profile.id, content)
    }

    private suspend fun publishDashboardConfig(generation: Long, profileId: Long, content: String) = withContext(Dispatchers.Main) {
        check(!stopRequested && generation == serviceGeneration) { "Service stopped while applying configuration" }
        dashboardServer = commandServer
        _dashboardConfig.value = DashboardConfig(checkNotNull(commandServer), profileId, content, processingGenerations.incrementAndGet())
    }

    private fun startOrReloadCore(content: String, generation: Long, profileDirectory: String) = synchronized(MitmCertificate.accessLock) {
        check(!stopRequested && generation == serviceGeneration) { "Service start cancelled" }
        val server = checkNotNull(commandServer)
        val base = overrideOptions()
        val material = if (needsUIMITMCA(content)) MitmCertificate(service).material() else null
        if (material != null) server.setUIMITMSigner(material.second) else server.clearUIMITMSigner()
        val overrides = base.copy(
            scriptTimezone = TimeZone.getDefault().id,
            processingDirectory = File(service.noBackupFilesDir, "http-debug/captures").absolutePath,
            processingProfileDirectory = profileDirectory,
            mitmCertificate = material?.first ?: "",
        )
        // The libbox lifecycle prepares the rules/CA, starts the core, then
        // activates profile processing before reporting startup success.
        server.startOrReloadService(content, overrides)
    }

    private fun overrideOptions(): OverrideOptions {
        var includePackage = emptyList<String>()
        var excludePackage = emptyList<String>()
        if (Settings.perAppProxyEnabled) {
            val appList = Settings.getEffectivePerAppProxyList()
            if (Settings.getEffectivePerAppProxyMode() == Settings.PER_APP_PROXY_INCLUDE) {
                includePackage = (appList + Application.application.packageName).toList()
            } else {
                excludePackage = (appList - Application.application.packageName).toList()
            }
        }
        return OverrideOptions(
            autoRedirect = Settings.autoRedirect,
            includePackage = includePackage,
            excludePackage = excludePackage,
            scriptTimezone = "",
            processingDirectory = "",
            processingProfileDirectory = "",
            mitmCertificate = "",
        )
    }

    override fun getSystemProxyStatus(): SystemProxyStatus = if (service is VPNService) {
        SystemProxyStatus(service.systemProxyAvailable, service.systemProxyEnabled)
    } else {
        SystemProxyStatus(available = false, enabled = false)
    }

    override fun setSystemProxyEnabled(enabled: Boolean) {
        serviceReload()
    }

    private fun serviceUpdateIdleMode() {
        idleModeUpdates?.trySend(Application.powerManager.isDeviceIdleMode)
    }

    @OptIn(DelicateCoroutinesApi::class)
    // Main-thread entry shared by explicit stops and startup/reload errors.
    // Only this job may tear down the current instance. In particular, an RPC
    // failure can wake the UI's recovery while error handling is still running.
    private fun stopService(alert: Pair<Alert, String?>? = null, preserveStartedState: Boolean = false) {
        if (stopRequested) return
        if (status.value != Status.Started && status.value != Status.Starting) return
        stopRequested = true
        bootAutoStart = false
        updateStatus(Status.Stopping)
        if (receiverRegistered) {
            service.unregisterReceiver(receiver)
            receiverRegistered = false
        }
        notification.close()
        GlobalScope.launch(Dispatchers.IO) {
            startupJob?.join()
            val pfd = fileDescriptor
            if (pfd != null) {
                pfd.close()
                fileDescriptor = null
            }
            DefaultNetworkMonitor.stop()
            runCatching { closeCommandServer() }
            runCatching { discardPowerReportDraft() }
            runCatching { PowerReportManager.refresh() }
            if (!preserveStartedState) {
                Settings.startedByUser = false
                runCatching { Settings.dataStore.flush() }.onFailure { Log.e(TAG, "Unable to persist stopped state", it) }
            }
            withContext(Dispatchers.Main) {
                alert?.let { (type, message) ->
                    binder.broadcast { callback -> callback.onServiceAlert(type.ordinal, message) }
                }
                updateStatus(Status.Stopped)
                service.stopSelf()
            }
        }
    }

    private suspend fun closeCommandServer() {
        val updates: Channel<Boolean>?
        val job: Job?
        val server: CommandServer?
        synchronized(commandServerLock) {
            updates = idleModeUpdates
            idleModeUpdates = null
            job = idleModeJob
            idleModeJob = null
            server = commandServer
            commandServer = null
        }
        updates?.cancel()
        job?.cancelAndJoin()
        if (server != null) {
            closeService(server)
            server.use {
                it.goClose()
            }
        }
    }

    private fun closeService(server: CommandServer) {
        if (dashboardConfig.value?.server === server) _dashboardConfig.value = null
        if (dashboardServer === server) {
            dashboardServer = null
            clearUIScriptNotificationHandler()
        }
        runCatching {
            server.closeService()
        }.onFailure {
            server.setError("android: close service: ${it.message}")
        }
    }

    private suspend fun stopAndAlert(generation: Long, type: Alert, message: String? = null, cause: Throwable? = null) {
        withContext(Dispatchers.Main) {
            // Do not join teardown here: this can be the startup job that the
            // stop job must join. Recovery waits for its final Stopped callback.
            if (generation == serviceGeneration) {
                // UI alerts are transient. Preserve startup/reload failures
                // in the Android log, including the gomobile exception.
                if (cause != null) {
                    Log.e(TAG, "Service $type failed", cause)
                } else {
                    Log.e(TAG, "Service $type failed: ${message.orEmpty()}")
                }
                stopService(type to message, preserveStartedState = bootAutoStart)
            }
        }
    }

    @OptIn(DelicateCoroutinesApi::class)
    @Suppress("SameReturnValue")
    internal fun onStartCommand(intent: Intent? = null): Int {
        if (status.value != Status.Stopped) return Service.START_NOT_STICKY
        val generation = ++serviceGeneration
        stopRequested = false
        bootAutoStart = intent?.getBooleanExtra(EXTRA_BOOT_AUTO_START, false) == true
        activeService = this
        updateStatus(Status.Starting)
        try {
            notification.show(lastProfileName, R.string.status_starting)
        } catch (e: SecurityException) {
            startupJob = GlobalScope.launch(Dispatchers.IO) {
                stopAndAlert(generation, Alert.StartService, e.message, e)
            }
            return Service.START_NOT_STICKY
        }

        if (!receiverRegistered) {
            ContextCompat.registerReceiver(
                service,
                receiver,
                IntentFilter().apply {
                    addAction(Action.SERVICE_CLOSE)
                    addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
                },
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            receiverRegistered = true
        }

        startupJob = GlobalScope.launch(Dispatchers.IO) {
            Settings.dataStore.initialize()
            Settings.startedByUser = true
            runCatching { Settings.dataStore.flush() }.onFailure { Log.e(TAG, "Unable to persist started state", it) }
            try {
                Application.application.setupLibbox()
                startCommandServer()
            } catch (e: Exception) {
                stopAndAlert(generation, Alert.StartCommandServer, e.message, e)
                return@launch
            }
            startService(generation)
        }
        return Service.START_NOT_STICKY
    }

    internal fun onBind(): IBinder = binder

    internal fun onDestroy() {
        if (activeService === this) activeService = null
        if (commandServer != null && dashboardConfig.value?.server === commandServer) _dashboardConfig.value = null
        if (commandServer != null && dashboardServer === commandServer) {
            dashboardServer = null
            clearUIScriptNotificationHandler()
        }
        val updates = synchronized(commandServerLock) {
            idleModeUpdates.also { idleModeUpdates = null }
        }
        updates?.cancel()
        idleModeScope.cancel()
        binder.close()
    }

    internal fun onRevoke() {
        stopService()
    }

    internal fun sendNotification(notification: Notification) {
        val channel = "notification-${notification.typeID}"
        val builder =
            NotificationCompat.Builder(service, channel).setShowWhen(false)
                .setContentTitle(notification.title).setContentText(notification.body)
                .setOnlyAlertOnce(true).setSmallIcon(R.drawable.ic_menu)
                .setCategory(NotificationCompat.CATEGORY_EVENT)
                .setPriority(NotificationCompat.PRIORITY_HIGH).setAutoCancel(true)
        if (notification.subtitle.isNotBlank()) {
            builder.setContentInfo(notification.subtitle)
        }
        if (notification.openURL.isNotBlank()) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    service,
                    0,
                    Intent(
                        service,
                        MainActivity::class.java,
                    ).apply {
                        setAction(Action.OPEN_URL).setData(Uri.parse(notification.openURL))
                        setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    },
                    ServiceNotification.flags,
                ),
            )
        }
        GlobalScope.launch(Dispatchers.Main) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Application.notification.createNotificationChannel(
                    NotificationChannel(
                        channel,
                        notification.typeName,
                        NotificationManager.IMPORTANCE_HIGH,
                    ),
                )
            }
            Application.notification.notify(notification.identifier, notification.typeID, builder.build())
        }
    }

    internal fun cancelNotification(identifier: String, typeID: Int) {
        GlobalScope.launch(Dispatchers.Main) {
            Application.notification.cancel(identifier, typeID)
        }
    }

    private fun sendScriptNotification(title: String, subtitle: String, body: String, link: String) {
        val channel = "notification-script"
        val resolvedTitle = title.ifBlank { subtitle.ifBlank { "B-box Script" } }
        val builder = NotificationCompat.Builder(service, channel)
            .setContentTitle(resolvedTitle)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setSmallIcon(R.drawable.ic_menu)
            .setCategory(NotificationCompat.CATEGORY_EVENT)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setAutoCancel(true)
        if (subtitle.isNotBlank() && title.isNotBlank()) {
            builder.setSubText(subtitle)
        }
        val parsed = runCatching { Uri.parse(link) }.getOrNull()
        if (parsed != null && parsed.scheme in setOf("http", "https") && !parsed.host.isNullOrBlank()) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    service,
                    0,
                    Intent(service, MainActivity::class.java).apply {
                        setAction(Action.OPEN_URL).setData(parsed)
                        setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    },
                    ServiceNotification.flags,
                ),
            )
        }
        val id = 1000 + (scriptNotificationIds.incrementAndGet() and 0x3f)
        GlobalScope.launch(Dispatchers.Main) {
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Application.notification.createNotificationChannel(
                        NotificationChannel(channel, "Script notifications", NotificationManager.IMPORTANCE_DEFAULT),
                    )
                }
                Application.notification.notify("script", id, builder.build())
            }.onFailure { Log.w(TAG, "Unable to post script notification", it) }
        }
    }

    override fun triggerNativeCrash() {
        Thread {
            Thread.sleep(200)
            throw RuntimeException("debug native crash")
        }.start()
    }

    override fun writeDebugMessage(message: String) {
        Log.d("sing-box", message)
    }

    override fun connectSSHAgent(): Int = -1
}
