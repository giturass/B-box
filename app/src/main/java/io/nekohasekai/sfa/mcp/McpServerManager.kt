package io.nekohasekai.sfa.mcp

import android.content.Intent
import androidx.core.content.ContextCompat
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.BuildConfig
import io.nekohasekai.sfa.bg.McpService
import io.nekohasekai.sfa.utils.CommandTarget
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File

/**
 * Default-process singleton managing the local MCP server lifecycle, settings, and audit stream.
 * Survives Flutter :ui process exits so AI agents remain connected while the user switches apps.
 */
internal object McpServerManager {
    private val access = Any()
    @Volatile private var onProfilesChangedCallback: (() -> Unit)? = null

    private val store by lazy {
        McpConfigStore(File(Application.application.noBackupFilesDir, "mcp"))
    }
    private val auditLog by lazy {
        McpAuditLog(limit = 100, onChange = ::publish)
    }
    private val executor by lazy {
        McpBackendExecutor(Application.application) {
            onProfilesChangedCallback?.invoke()
        }
    }
    private lateinit var server: McpHttpServer
    private var initialized = false
    private var lastError: String? = null
    private var runGeneration = 0L

    private val _state = MutableStateFlow<Map<String, Any?>>(emptyMap())
    val state = _state.asStateFlow()

    private fun ensureInit() {
        synchronized(access) {
            if (initialized) return
            lateinit var httpServer: McpHttpServer
            val protocol = McpProtocol(
                serverVersion = BuildConfig.VERSION_NAME,
                configProvider = { store.load() },
                executor = executor,
                auditLog = auditLog,
                createSession = { httpServer.createSession() },
            )
            httpServer = McpHttpServer(
                configProvider = { store.load() },
                protocol = protocol,
                auditLog = auditLog,
                onSessionsChanged = { publish() },
            )
            server = httpServer
            initialized = true
        }
        publish()
    }

    fun setOnProfilesChanged(callback: (() -> Unit)?) {
        onProfilesChangedCallback = callback
    }

    fun snapshot(): Map<String, Any?> {
        ensureInit()
        return buildSnapshot()
    }

    private fun buildSnapshot(): Map<String, Any?> = synchronized(access) {
        val config = store.load()
        val running = initialized && server.isRunning
        val activePort = if (running) server.boundPort else config.port
        val activeConfig = if (activePort == config.port) config else config.copy(port = activePort)
        mapOf(
            "running" to running,
            "activeSessions" to if (running) server.activeSessionCount() else 0,
            "error" to lastError,
            "config" to activeConfig.toWire(includeToken = false),
            "audit" to auditLog.snapshot(50).map { it.toWire() },
        )
    }

    private fun publish() {
        if (!initialized) return
        _state.value = buildSnapshot()
    }

    fun start(): Map<String, Any?> {
        require(!CommandTarget.isRemote) { "MCP server is only available for the local service" }
        ensureInit()
        val port: Int
        val generation: Long
        synchronized(access) {
            if (server.isRunning) return buildSnapshot()
            val config = store.load()
            try {
                port = server.start(config.port)
                generation = ++runGeneration
                lastError = null
            } catch (error: Exception) {
                lastError = error.message ?: error.toString()
                publish()
                throw error
            }
        }
        try {
            val intent = Intent(Application.application, McpService::class.java)
                .putExtra(McpService.EXTRA_GENERATION, generation)
            ContextCompat.startForegroundService(Application.application, intent)
        } catch (error: Exception) {
            synchronized(access) {
                if (runGeneration == generation && server.isRunning) {
                    server.close()
                    executor.clearPlaceholders()
                }
                lastError = error.message ?: error.toString()
            }
            auditLog.record("server", null, "error", "Failed to start foreground service: ${lastError.orEmpty()}")
            publish()
            throw error
        }
        auditLog.record("server", null, "ok", "Started on ${McpConfig.LOOPBACK_HOST}:$port")
        publish()
        return buildSnapshot()
    }

    fun stop(): Map<String, Any?> {
        ensureInit()
        val wasRunning: Boolean
        synchronized(access) {
            wasRunning = server.isRunning
            if (wasRunning) {
                server.close()
                executor.clearPlaceholders()
                lastError = null
            }
        }
        if (wasRunning) {
            auditLog.record("server", null, "ok", "Stopped")
            runCatching {
                Application.application.stopService(Intent(Application.application, McpService::class.java))
            }
        }
        publish()
        return buildSnapshot()
    }

    fun updateConfig(args: Map<String, Any?>): Map<String, Any?> {
        require(!CommandTarget.isRemote) { "MCP server is only available for the local service" }
        ensureInit()
        var reboundPort: Int? = null
        synchronized(access) {
            val current = store.load()
            val requestedPort = (args["port"] as? Number)?.toInt() ?: current.port
            require(requestedPort in McpConfig.MIN_PORT..McpConfig.MAX_PORT) {
                "Port must be between ${McpConfig.MIN_PORT} and ${McpConfig.MAX_PORT}"
            }
            val updated = current.copy(
                port = requestedPort,
                redactSensitiveData = args["redactSensitiveData"] as? Boolean ?: current.redactSensitiveData,
                allowCaptureRead = args["allowCaptureRead"] as? Boolean ?: current.allowCaptureRead,
                allowConfigRead = args["allowConfigRead"] as? Boolean ?: current.allowConfigRead,
                allowAppControl = args["allowAppControl"] as? Boolean ?: current.allowAppControl,
                allowConfigWrite = args["allowConfigWrite"] as? Boolean ?: current.allowConfigWrite,
            )
            if (server.isRunning && requestedPort != server.boundPort) {
                try {
                    reboundPort = server.rebind(requestedPort) { boundPort ->
                        store.update { updated.copy(port = boundPort) }
                    }
                    lastError = null
                } catch (error: Exception) {
                    lastError = error.message ?: error.toString()
                    publish()
                    throw error
                }
            } else {
                store.update { updated }
            }
            if (!updated.allowConfigRead) {
                executor.clearPlaceholders()
            }
        }
        if (reboundPort != null) {
            auditLog.record("server", null, "ok", "Rebound to ${McpConfig.LOOPBACK_HOST}:$reboundPort")
        }
        publish()
        return buildSnapshot()
    }

    fun rotateToken(): Map<String, Any?> {
        require(!CommandTarget.isRemote) { "MCP server is only available for the local service" }
        ensureInit()
        synchronized(access) {
            store.rotateToken()
            server.invalidateAllSessions()
            executor.clearPlaceholders()
        }
        auditLog.record("auth", null, "ok", "Bearer token rotated")
        publish()
        return buildSnapshot()
    }

    fun readCredentials(): Map<String, Any?> {
        require(!CommandTarget.isRemote) { "MCP server is only available for the local service" }
        ensureInit()
        val config = store.load()
        return mapOf(
            "token" to config.token,
            "endpoint" to config.endpointUrl,
            "clientConfig" to config.clientConfigJson(),
        )
    }

    fun clearAudit(): Map<String, Any?> {
        ensureInit()
        auditLog.clear()
        return buildSnapshot()
    }

    fun onServiceStartFailed(generation: Long, error: Throwable) {
        val shouldRecord = synchronized(access) {
            if (generation != 0L && generation == runGeneration && initialized) {
                if (server.isRunning) {
                    server.close()
                    executor.clearPlaceholders()
                }
                lastError = error.message ?: error.toString()
                true
            } else {
                false
            }
        }
        if (shouldRecord) {
            auditLog.record("server", null, "error", "Foreground service failed: ${lastError.orEmpty()}")
            publish()
        }
    }

    fun onServiceDestroyed(generation: Long) {
        val shouldStop = synchronized(access) {
            generation != 0L && generation == runGeneration && initialized && server.isRunning
        }
        if (shouldStop) stop()
    }

    fun activePort(): Int = synchronized(access) {
        if (initialized && server.isRunning) server.boundPort else store.load().port
    }

    fun isRunning(): Boolean = synchronized(access) {
        initialized && server.isRunning
    }
}
