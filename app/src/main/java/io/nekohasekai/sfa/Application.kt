package io.nekohasekai.sfa

import android.app.Application
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.util.Log
import androidx.core.content.getSystemService
import androidx.work.WorkManager
import com.google.mlkit.common.MlKit
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.setup
import io.nekohasekai.sfa.bg.AppChangeReceiver
import io.nekohasekai.sfa.bg.CrashReportManager
import io.nekohasekai.sfa.bg.OOMReportManager
import io.nekohasekai.sfa.bg.PowerReportManager
import io.nekohasekai.sfa.bg.UpdateProfileWork
import io.nekohasekai.sfa.backend.tools.TaildropFiles
import io.nekohasekai.sfa.constant.Bugs
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.utils.AppLanguage
import io.nekohasekai.sfa.utils.AppLifecycleObserver
import io.nekohasekai.sfa.vendor.PackageQueryManager
import io.nekohasekai.sfa.flutter.BoxActivity
import io.nekohasekai.sfa.flutter.BoxBackend
import io.nekohasekai.sfa.flutter.UiProcess
import io.nekohasekai.sfa.flutter.UiProcessLifecycle
import io.nekohasekai.sfa.flutter.ipc.BoxUiService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.io.File
import io.nekohasekai.libbox.reloadSetupOptions as libboxReloadSetupOptions
import io.nekohasekai.sfa.Application as BoxApplication

class Application : Application() {
    private val setupAccess = Mutex()
    private val workingDirAccess = Any()
    @Volatile private var workingDir: File? = null
    private var setupCompleted = false

    override fun attachBaseContext(base: Context?) {
        super.attachBaseContext(base)
        application = this
    }

    override fun onCreate() {
        super.onCreate()
        if (UiProcess.isUiProcess(this)) {
            CrashReportManager.installUi(filesDir, "$packageName:ui")
            // The default-process MlKitInitProvider does not run for Flutter's camera process.
            MlKit.initialize(this)
            UiProcessLifecycle.install(this, BoxActivity::prepareProcessExit)
            return
        }
        BoxUiService.createBackend = ::BoxBackend
        AppLifecycleObserver.register(this)

        AppLanguage.applyCoreLocale(this)

        filesDir.mkdirs()
        cacheDir.mkdirs()
        installWorkingDir()

        @Suppress("OPT_IN_USAGE")
        GlobalScope.launch(Dispatchers.IO) {
            Settings.dataStore.initialize()
            PackageQueryManager.registerListeners()
            WorkManager.getInstance(this@Application).cancelUniqueWork("AutoUpdate")
            WorkManager.getInstance(this@Application).cancelUniqueWork("UpdateNodes")
            runCatching {
                setupLibbox()
            }.onFailure {
                Log.w("Application", "setup libbox: ${it.message}")
            }
            UpdateProfileWork.reconfigureUpdater()
            TaildropFiles.cleanCache()
        }

        registerReceiver(
            AppChangeReceiver(),
            IntentFilter().apply {
                addAction(Intent.ACTION_PACKAGE_ADDED)
                addAction(Intent.ACTION_PACKAGE_REPLACED)
                addAction(Intent.ACTION_PACKAGE_REMOVED)
                addDataScheme("package")
            },
        )
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!UiProcess.isUiProcess(this)) AppLanguage.applyCoreLocale(this, newConfig)
    }

    private fun installWorkingDir(): File? {
        workingDir?.let { return it }
        synchronized(workingDirAccess) {
            workingDir?.let { return it }
            val dir = getExternalFilesDir(null) ?: return null
            dir.mkdirs()
            CrashReportManager.install(dir, filesDir)
            OOMReportManager.install(dir)
            PowerReportManager.install(dir)
            workingDir = dir
            return dir
        }
    }

    suspend fun setupLibbox() = setupAccess.withLock {
        if (setupCompleted) return@withLock
        val dir = awaitExternalStorageDir(
            maxAttempts = WORKING_DIR_WAIT_ATTEMPTS,
            retryDelayMillis = WORKING_DIR_WAIT_INTERVAL_MS,
            resolve = ::installWorkingDir,
        ) ?: error("android: external storage unavailable")
        setup(createSetupOptions(filesDir, dir, cacheDir))
        setupCompleted = true
    }

    fun reloadSetupOptions() {
        val dir = getExternalFilesDir(null) ?: return
        libboxReloadSetupOptions(createSetupOptions(filesDir, dir, cacheDir))
    }

    private fun createSetupOptions(baseDir: File, workingDir: File, tempDir: File): SetupOptions = SetupOptions(
        basePath = baseDir.path,
        workingPath = workingDir.path,
        tempPath = tempDir.path,
        fixAndroidStack = Bugs.fixAndroidStack,
        commandServerListenPort = 0,
        commandServerSecret = "",
        logMaxLines = 3000,
        debug = BuildConfig.DEBUG,
        crashReportSource = "Application",
        appVersion = BuildConfig.VERSION_CODE.toString(),
        appMarketingVersion = BuildConfig.VERSION_NAME,
        oomKillerEnabled = Settings.oomKillerEnabled,
        oomKillerDisabled = Settings.oomKillerDisabled,
        oomMemoryLimit = Settings.oomMemoryLimitMB.toLong() * 1024L * 1024L,
        powerReportEnabled = Settings.powerReportEnabled,
        platformMetadata = JSONObject().apply {
            put("os", "Android " + Build.VERSION.RELEASE)
            put("sdk", Build.VERSION.SDK_INT)
            put("manufacturer", Build.MANUFACTURER)
            put("model", Build.MODEL)
        }.toString(),
    )

    companion object {
        private const val WORKING_DIR_WAIT_ATTEMPTS = 20
        private const val WORKING_DIR_WAIT_INTERVAL_MS = 250L
        lateinit var application: BoxApplication
        val notification by lazy { application.getSystemService<NotificationManager>()!! }
        val connectivity by lazy { application.getSystemService<ConnectivityManager>()!! }
        val packageManager by lazy { application.packageManager }
        val powerManager by lazy { application.getSystemService<PowerManager>()!! }
        val notificationManager by lazy { application.getSystemService<NotificationManager>()!! }
        val wifiManager by lazy { application.getSystemService<WifiManager>()!! }
    }
}

internal suspend fun awaitExternalStorageDir(
    maxAttempts: Int,
    retryDelayMillis: Long,
    resolve: () -> File?,
): File? {
    require(maxAttempts > 0) { "maxAttempts must be positive" }
    repeat(maxAttempts) { attempt ->
        resolve()?.let { return it }
        if (attempt + 1 < maxAttempts) {
            delay(retryDelayMillis)
        }
    }
    return null
}
