package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.setUICaptureThrottle
import io.nekohasekai.libbox.setUICaptureBreakpoints
import io.nekohasekai.libbox.resolveUICaptureBreakpoint
import io.nekohasekai.libbox.releaseUICaptureBreakpoints
import io.nekohasekai.libbox.readUICaptureThrottle
import io.nekohasekai.libbox.readUICapturePausedMessage
import io.nekohasekai.libbox.readUICaptureBreakpoints
import io.nekohasekai.libbox.openUICapture
import io.nekohasekai.libbox.newUICaptureInjectTask
import io.nekohasekai.libbox.importUICaptureHAR
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.utils.CommandTarget
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.io.Closeable
import java.io.File
import java.io.InputStream

internal interface CaptureCallNative : Closeable {
    fun cancel()
}

/** One blocking native call per request ID; cancellation reaches JNI without holding recording locks. */
internal open class CaptureCallTasks<N : CaptureCallNative>(
    private val name: String,
    private val cancelled: String,
    private val localSession: () -> Long,
    private val checkSession: (Long) -> Unit,
    private val createTask: () -> N,
) : Closeable {
    private class Call<N : CaptureCallNative>(val job: Job) {
        private val access = Any()
        private var native: N? = null
        private var closed = false

        fun attach(task: N) = synchronized(access) {
            check(native == null) { "A request already owns a task" }
            native = task
            if (closed) task.cancel()
        }

        fun cancel() {
            synchronized(access) {
                if (closed) return
                closed = true
                native?.cancel()
            }
        }

        fun close() = synchronized(access) {
            if (!closed) {
                closed = true
                native?.cancel()
            }
            native?.close()
            native = null
        }
    }

    private val access = Any()
    private val pending = mutableMapOf<String, Call<N>>()
    private var closed = false

    protected suspend fun <T> perform(requestId: String, work: (N) -> T): T = coroutineScope {
        require(requestId.isNotBlank() && requestId.length <= 128 && requestId.none { it.isISOControl() }) { "Invalid $name request ID" }
        val owner = coroutineContext
        val session = localSession()
        val call = synchronized(access) {
            check(!closed) { "Capture $name is closed" }
            require(requestId !in pending) { "This $name request is already running" }
            Call<N>(owner.job).also { pending[requestId] = it }
        }
        try {
            withCaptureBodyCancellation(call::cancel) {
                withContext(Dispatchers.IO) {
                    owner.ensureActive()
                    checkSession(session)
                    val native = createTask()
                    call.attach(native)
                    owner.ensureActive()
                    checkSession(session)
                    val result = try { work(native) }
                        catch (failure: Exception) { owner.ensureActive(); throw failure }
                    owner.ensureActive()
                    checkSession(session)
                    result
                }
            }
        } finally {
            synchronized(access) { if (pending[requestId] === call) pending.remove(requestId) }
            call.close()
        }
    }

    fun cancel(requestId: String): Boolean {
        val call = synchronized(access) { pending[requestId] } ?: return false
        cancel(call)
        return true
    }

    private fun cancel(call: Call<N>) {
        call.job.cancel(CancellationException(cancelled))
        call.cancel()
    }

    fun cancelAll() {
        val calls = synchronized(access) { pending.values.toList() }
        calls.forEach(::cancel)
    }

    override fun close() {
        synchronized(access) { closed = true }
        cancelAll()
    }
}

internal interface CaptureInjectNative : CaptureCallNative {
    fun inject(streamId: String, direction: String, opcode: Int, dataBase64: String)
}

/** A stream write can block until its flow accepts the bytes. */
internal class CaptureInjectTasks(
    localSession: () -> Long = CommandTarget::localSession,
    checkSession: (Long) -> Unit = CommandTarget::requireLocalSession,
    createTask: () -> CaptureInjectNative = {
        val task = checkNotNull(newUICaptureInjectTask())
        object : CaptureInjectNative {
            override fun inject(streamId: String, direction: String, opcode: Int, dataBase64: String) {
                task.inject(streamId, direction, opcode, dataBase64)
            }
            override fun cancel() = task.goClose()
            override fun close() = task.close()
        }
    },
) : CaptureCallTasks<CaptureInjectNative>("injection", "Stream injection cancelled", localSession, checkSession, createTask) {
    suspend fun inject(requestId: String, streamId: String, direction: String, opcode: Int, dataBase64: String): Boolean {
        require(streamId.isNotBlank()) { "Missing stream ID" }
        require(direction == "client" || direction == "server") { "Invalid stream direction" }
        require(opcode in 0..2) { "Invalid stream opcode" }
        return perform(requestId) { it.inject(streamId, direction, opcode, dataBase64); true }
    }
}

internal interface CaptureReplayNative : CaptureCallNative {
    fun replay(id: String, optionsJSON: String): String
    fun compose(optionsJSON: String): String
}

/** A replay lasts until its response ends; it is bound to the service instance that created it. */
internal class CaptureReplayTasks(
    localSession: () -> Long = CommandTarget::localSession,
    checkSession: (Long) -> Unit = CommandTarget::requireLocalSession,
    createTask: () -> CaptureReplayNative = {
        val server = BoxService.dashboardServer ?: error("Start the local service before replaying a request")
        val task = checkNotNull(server.newUICaptureReplayTask())
        object : CaptureReplayNative {
            override fun replay(id: String, optionsJSON: String): String = task.replay(id, optionsJSON)
            override fun compose(optionsJSON: String): String = task.compose(optionsJSON)
            override fun cancel() = task.goClose()
            override fun close() = task.close()
        }
    },
) : CaptureCallTasks<CaptureReplayNative>("replay", "Request replay cancelled", localSession, checkSession, createTask) {
    suspend fun replay(requestId: String, id: String, optionsJSON: String): String {
        require(id.isNotBlank()) { "Missing request ID" }
        return perform(requestId) { it.replay(id, optionsJSON) }
    }

    suspend fun compose(requestId: String, optionsJSON: String): String {
        return perform(requestId) { it.compose(optionsJSON) }
    }
}

/** History reads depend on saved records; active stream writes and replays have their own lifetime. */
internal class CaptureTasks(
    private val bodies: CaptureBodyReaders,
    private val injections: CaptureInjectTasks,
    private val replays: CaptureReplayTasks,
) : Closeable {
    fun clearRecords(clear: () -> Unit) {
        bodies.cancelAll()
        clear()
    }

    fun cancelAll() {
        bodies.cancelAll()
        injections.cancelAll()
        replays.cancelAll()
    }

    override fun close() {
        bodies.close()
        injections.close()
        replays.close()
    }
}

internal interface CaptureBreakpointNative {
    fun read(): String
    fun set(configJSON: String): String
    fun release(): String
    fun detail(id: String): String
    fun resolve(id: String, decisionJSON: String)
}

internal object LibboxCaptureBreakpoints : CaptureBreakpointNative {
    override fun read(): String = readUICaptureBreakpoints()
    override fun set(configJSON: String): String = setUICaptureBreakpoints(configJSON)
    override fun release(): String = releaseUICaptureBreakpoints()
    override fun detail(id: String): String = readUICapturePausedMessage(id)
    override fun resolve(id: String, decisionJSON: String) = resolveUICaptureBreakpoint(id, decisionJSON)
}

/**
 * Breakpoint rules are persisted locally (always disabled across restarts),
 * while the enabled toggle and paused queue remain process state of the local core.
 */
internal class CaptureBreakpointBridge(
    private val localSession: () -> Long = CommandTarget::localSession,
    private val checkSession: (Long) -> Unit = CommandTarget::requireLocalSession,
    private val native: CaptureBreakpointNative = LibboxCaptureBreakpoints,
    private val store: CaptureBreakpointStore? = null,
) {
    private val restoreLock = Any()
    @Volatile private var restored = false

    private fun extractConfig(snapshotJSON: String): JsonObject? = runCatching {
        (Json.parseToJsonElement(snapshotJSON) as? JsonObject)?.get("config") as? JsonObject
    }.getOrNull()

    private fun restoreIfNeeded() {
        val persistence = store ?: return
        if (restored) return
        synchronized(restoreLock) {
            if (restored) return
            val current = runCatching { extractConfig(native.read()) }.getOrNull()
            val hasRules = ((current?.get("rules") as? JsonArray)?.size ?: 0) > 0
            val alreadyEnabled = runCatching { current?.get("enabled")?.jsonPrimitive?.booleanOrNull == true }.getOrDefault(false)
            if (!hasRules && !alreadyEnabled) {
                persistence.loadDisabledRules()?.let { saved ->
                    runCatching { native.set(saved) }
                }
            }
            restored = true
        }
    }

    private suspend fun <T> runLocal(work: () -> T): T {
        val session = localSession()
        return withContext(Dispatchers.IO) {
            checkSession(session)
            val result = work()
            checkSession(session)
            result
        }
    }

    suspend fun read(): String = runLocal {
        restoreIfNeeded()
        native.read()
    }

    suspend fun set(configJSON: String): String = runLocal {
        val snapshot = native.set(configJSON)
        restored = true
        store?.let { persistence ->
            extractConfig(snapshot)?.let { normalized ->
                persistence.saveRules(normalized.toString())
            }
        }
        snapshot
    }

    suspend fun release(): String = runLocal { native.release() }

    suspend fun detail(id: String): String {
        require(id.isNotBlank()) { "Missing paused message ID" }
        return runLocal { native.detail(id) }
    }

    suspend fun resolve(id: String, decisionJSON: String): Boolean {
        require(id.isNotBlank()) { "Missing paused message ID" }
        return runLocal {
            native.resolve(id, decisionJSON)
            true
        }
    }
}

internal interface CaptureThrottleNative {
    fun read(): String
    fun set(configJSON: String): String
}

internal object LibboxCaptureThrottle : CaptureThrottleNative {
    override fun read(): String = readUICaptureThrottle()
    override fun set(configJSON: String): String = setUICaptureThrottle(configJSON)
}

/**
 * Throttling presets/parameters persist locally (always disabled across
 * restarts), while active shaping remains process state of the local core.
 */
internal class CaptureThrottleBridge(
    private val localSession: () -> Long = CommandTarget::localSession,
    private val checkSession: (Long) -> Unit = CommandTarget::requireLocalSession,
    private val native: CaptureThrottleNative = LibboxCaptureThrottle,
    private val store: CaptureThrottleStore? = null,
) {
    private val restoreLock = Any()
    @Volatile private var restored = false

    private fun parseConfig(raw: String): JsonObject? = runCatching {
        Json.parseToJsonElement(raw) as? JsonObject
    }.getOrNull()

    private fun isDefault(config: JsonObject?): Boolean {
        if (config == null) return true
        val enabled = runCatching { config["enabled"]?.jsonPrimitive?.booleanOrNull == true }.getOrDefault(false)
        val preset = runCatching { config["preset"]?.jsonPrimitive?.content.orEmpty() }.getOrDefault("")
        val download = runCatching { config["downloadKBps"]?.jsonPrimitive?.content?.toIntOrNull() ?: 0 }.getOrDefault(0)
        val upload = runCatching { config["uploadKBps"]?.jsonPrimitive?.content?.toIntOrNull() ?: 0 }.getOrDefault(0)
        val latency = runCatching { config["latencyMs"]?.jsonPrimitive?.content?.toIntOrNull() ?: 0 }.getOrDefault(0)
        val hosts = (config["hosts"] as? JsonArray)?.size ?: 0
        return !enabled && preset.isEmpty() && download == 0 && upload == 0 && latency == 0 && hosts == 0
    }

    private fun restoreIfNeeded() {
        val persistence = store ?: return
        if (restored) return
        synchronized(restoreLock) {
            if (restored) return
            val current = runCatching { parseConfig(native.read()) }.getOrNull()
            if (isDefault(current)) {
                persistence.loadDisabledConfig()?.let { saved ->
                    runCatching { native.set(saved) }
                }
            }
            restored = true
        }
    }

    private suspend fun <T> runLocal(work: () -> T): T {
        val session = localSession()
        return withContext(Dispatchers.IO) {
            checkSession(session)
            val result = work()
            checkSession(session)
            result
        }
    }

    suspend fun read(): String = runLocal {
        restoreIfNeeded()
        native.read()
    }

    suspend fun set(configJSON: String): String = runLocal {
        val normalized = native.set(configJSON)
        restored = true
        store?.saveConfig(normalized)
        normalized
    }
}

internal interface CaptureHarImportNative {
    fun openStore(capturesDir: String)
    fun importHar(path: String): String
}

internal object LibboxCaptureHarImport : CaptureHarImportNative {
    override fun openStore(capturesDir: String) = openUICapture(capturesDir)
    override fun importHar(path: String): String = importUICaptureHAR(path)
}

internal class CaptureHarImportBridge(
    private val localSession: () -> Long = CommandTarget::localSession,
    private val checkSession: (Long) -> Unit = CommandTarget::requireLocalSession,
    private val native: CaptureHarImportNative = LibboxCaptureHarImport,
    private val maxBytes: Long = 64L * 1024L * 1024L,
) {
    suspend fun importStream(tempDir: File, capturesDir: File, openStream: () -> InputStream?): String {
        val session = localSession()
        return withContext(Dispatchers.IO) {
            checkSession(session)
            check(tempDir.isDirectory || tempDir.mkdirs()) { "Unable to create capture directory" }
            val temp = File.createTempFile("import-har-", ".tmp", tempDir)
            try {
                openStream()?.use { input ->
                    temp.outputStream().use { output ->
                        val buffer = ByteArray(16 * 1024)
                        var copied = 0L
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            copied += n
                            require(copied <= maxBytes) { "HAR file exceeds the 64 MiB import limit" }
                            output.write(buffer, 0, n)
                        }
                    }
                } ?: error("Unable to open HAR file")
                checkSession(session)
                native.openStore(capturesDir.absolutePath)
                val result = native.importHar(temp.absolutePath)
                checkSession(session)
                result
            } finally {
                temp.delete()
            }
        }
    }
}
