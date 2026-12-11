package io.nekohasekai.sfa.vendor

import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process
import android.os.SystemClock
import android.util.Log
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.BuildConfig
import io.nekohasekai.sfa.bg.RootClient
import io.nekohasekai.sfa.constant.SettingsKey
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.database.preference.KeyValueEntity
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.runBlocking

object PackageQueryManager {
    private const val TAG = "PackageQueryManager"
    private const val SNAPSHOT_RELOAD_INTERVAL = 10_000L
    private const val PER_USER_UID_RANGE = 100_000

    val strategy: PackageQueryStrategy
        get() = strategy(queryMode.value)

    private fun strategy(mode: String): PackageQueryStrategy = when {
        BuildConfig.FLAVOR == "play" -> PackageQueryStrategy.UserSelected(mode)
        else -> PackageQueryStrategy.Direct
    }

    private val _queryMode = MutableStateFlow(Settings.perAppProxyPackageQueryMode)
    val queryMode: StateFlow<String> = _queryMode

    fun registerListeners() {
        ShizukuPackageManager.registerListeners()
        _queryMode.value = Settings.perAppProxyPackageQueryMode
    }

    fun unregisterListeners() {
        ShizukuPackageManager.unregisterListeners()
    }

    suspend fun requestShizukuPermission(): Boolean = ShizukuPackageManager.requestPermission()

    suspend fun checkRootAvailable(): Boolean = RootClient.checkRootAvailable()

    suspend fun setQueryMode(mode: String) {
        require(mode in setOf(Settings.PACKAGE_QUERY_MODE_ROOT, Settings.PACKAGE_QUERY_MODE_SHIZUKU))
        Settings.dataStore.putBatchConfirmed(listOf(KeyValueEntity(SettingsKey.PER_APP_PROXY_PACKAGE_QUERY_MODE).put(mode)))
        refreshQueryMode()
    }

    fun refreshQueryMode() {
        _queryMode.value = Settings.perAppProxyPackageQueryMode
        invalidateCache()
    }

    suspend fun getInstalledPackages(flags: Int, mode: String = queryMode.value): List<PackageInfo> = when (val s = strategy(mode)) {
        is PackageQueryStrategy.UserSelected -> when (s.mode) {
            Settings.PACKAGE_QUERY_MODE_ROOT -> RootClient.getInstalledPackages(flags)
            else -> ShizukuPackageManager.getInstalledPackages(flags)
        }
        is PackageQueryStrategy.Direct -> getPackagesViaPackageManager(flags)
    }

    private fun getPackagesViaPackageManager(flags: Int): List<PackageInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        Application.packageManager.getInstalledPackages(
            PackageManager.PackageInfoFlags.of(flags.toLong()),
        )
    } else {
        @Suppress("DEPRECATION")
        Application.packageManager.getInstalledPackages(flags)
    }

    private class PackageSnapshot(packages: List<PackageInfo>) {
        val applications: Map<String, ApplicationInfo> = packages
            .mapNotNull { info -> info.applicationInfo?.let { info.packageName to it } }
            .toMap()
        val packagesByUid: Map<Int, List<String>> = applications.values
            .groupBy({ it.uid }, { it.packageName })
    }

    private val snapshotLock = Any()

    @Volatile
    private var snapshot: PackageSnapshot? = null

    @Volatile
    private var snapshotLoadedAt = 0L

    fun invalidateCache() {
        snapshotLoadedAt = 0L
        snapshot = null
    }

    fun getPackagesForUid(uid: Int): List<String> {
        val strategy = strategy
        Application.packageManager.getPackagesForUid(uid)?.let { return it.toList() }
        if (strategy is PackageQueryStrategy.Direct) return emptyList()
        querySnapshot(strategy, false)?.packagesByUid?.get(uid)?.let { return it }
        val appId = uid % PER_USER_UID_RANGE
        if (appId < Process.FIRST_APPLICATION_UID || appId > Process.LAST_APPLICATION_UID) return emptyList()
        return querySnapshot(strategy, true)?.packagesByUid?.get(uid).orEmpty()
    }

    fun getApplicationInfo(packageName: String): ApplicationInfo? {
        val strategy = strategy
        try {
            return Application.packageManager.getApplicationInfo(packageName, 0)
        } catch (_: PackageManager.NameNotFoundException) {
        }
        if (strategy is PackageQueryStrategy.Direct) return null
        querySnapshot(strategy, false)?.applications?.get(packageName)?.let { return it }
        return querySnapshot(strategy, true)?.applications?.get(packageName)
    }

    private fun querySnapshot(strategy: PackageQueryStrategy, reload: Boolean): PackageSnapshot? {
        val current = snapshot
        if (current != null && !reload) return current
        if (!isSnapshotSourceReady(strategy)) return current
        synchronized(snapshotLock) {
            val latest = snapshot
            if (latest != null && latest !== current) return latest
            val loadedAt = snapshotLoadedAt
            val now = SystemClock.elapsedRealtime()
            if (loadedAt != 0L && now - loadedAt < SNAPSHOT_RELOAD_INTERVAL) return latest
            snapshotLoadedAt = now
            val packages = try {
                loadSnapshotPackages(strategy)
            } catch (e: Exception) {
                Log.w(TAG, "load package snapshot", e)
                null
            } ?: return latest
            return PackageSnapshot(packages).also { snapshot = it }
        }
    }

    private fun isSnapshotSourceReady(strategy: PackageQueryStrategy): Boolean = when (strategy) {
        is PackageQueryStrategy.UserSelected -> when (strategy.mode) {
            Settings.PACKAGE_QUERY_MODE_ROOT -> RootClient.rootGranted
            else -> ShizukuAccess.isAvailable() && ShizukuAccess.checkPermission()
        }
        is PackageQueryStrategy.Direct -> false
    }

    private fun loadSnapshotPackages(strategy: PackageQueryStrategy): List<PackageInfo>? = when (strategy) {
        is PackageQueryStrategy.UserSelected -> when (strategy.mode) {
            Settings.PACKAGE_QUERY_MODE_ROOT ->
                if (RootClient.rootGranted) runBlocking { RootClient.getInstalledPackages(0) } else null
            else -> runBlocking { ShizukuPackageManager.getInstalledPackages(0) }
        }
        is PackageQueryStrategy.Direct -> null
    }
}
