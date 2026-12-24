package io.nekohasekai.sfa.mcp

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Hardened loopback-only HTTP/1.1 Streamable MCP server.
 *
 * Security controls:
 * - Binds strictly to 127.0.0.1 (never LAN/0.0.0.0).
 * - Rejects non-loopback Host headers (DNS rebinding protection).
 * - Rejects cross-origin browser requests (Origin header validation; no CORS wildcards).
 * - Enforces mandatory Bearer token authentication with constant-time comparison.
 * - Rate-limits failed authentication attempts (sliding window lockout).
 * - Bounds header size (16 KiB), body size (2 MiB), socket timeout (30 s), and concurrency (16).
 */
internal class McpHttpServer(
    private val configProvider: () -> McpConfig,
    private val protocol: McpProtocol,
    private val auditLog: McpAuditLog,
    private val onSessionsChanged: (Int) -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis,
) : Closeable {
    companion object {
        private const val MAX_HEADER_BYTES = 16 * 1024
        private const val MAX_BODY_BYTES = 2 * 1024 * 1024
        private const val SOCKET_TIMEOUT_MS = 30_000
        private const val MAX_CONCURRENT_REQUESTS = 16
        private const val MAX_SESSIONS = 32
        private const val SESSION_IDLE_TTL_MS = 30 * 60 * 1000L
        private const val AUTH_WINDOW_MS = 60_000L
        private const val MAX_AUTH_FAILURES_PER_WINDOW = 10
        private val JSON = Json { prettyPrint = false }
    }

    private val sessions = ConcurrentHashMap<String, Long>()
    private val authFailures = ArrayDeque<Long>()
    private val authLock = Any()
    private val concurrency = Semaphore(MAX_CONCURRENT_REQUESTS)
    private val lifecycleLock = Any()

    private var serverSocket: ServerSocket? = null
    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null

    val isRunning: Boolean
        get() = synchronized(lifecycleLock) { serverSocket?.isClosed == false }

    val boundPort: Int
        get() = synchronized(lifecycleLock) { serverSocket?.localPort ?: 0 }

    fun activeSessionCount(): Int {
        pruneExpiredSessions()
        return sessions.size
    }

    fun createSession(): String {
        pruneExpiredSessions()
        while (sessions.size >= MAX_SESSIONS) {
            val oldest = sessions.entries.minByOrNull { it.value }?.key ?: break
            sessions.remove(oldest)
        }
        val id = UUID.randomUUID().toString()
        sessions[id] = now()
        onSessionsChanged(sessions.size)
        return id
    }

    fun invalidateAllSessions() {
        val hadSessions = sessions.isNotEmpty()
        sessions.clear()
        if (hadSessions) onSessionsChanged(0)
    }

    fun start(port: Int): Int {
        synchronized(lifecycleLock) {
            check(serverSocket == null || serverSocket?.isClosed == true) { "MCP server is already running" }
            val socket = bindLoopbackSocket(port)
            serverSocket = socket
            val serverScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            scope = serverScope
            acceptJob = launchAcceptLoop(serverScope, socket)
            return socket.localPort
        }
    }

    /**
     * Atomically rebinds a running server to [port].
     * Binds the new socket and runs [onBound] before closing the previous socket,
     * so any bind or persistence failure leaves the previous listener running untouched.
     */
    fun rebind(port: Int, onBound: ((Int) -> Unit)? = null): Int {
        val (previousSocket, previousScope, activePort) = synchronized(lifecycleLock) {
            check(serverSocket?.isClosed == false) { "MCP server is not running" }
            val newSocket = bindLoopbackSocket(port)
            try {
                onBound?.invoke(newSocket.localPort)
            } catch (error: Throwable) {
                runCatching { newSocket.close() }
                throw error
            }
            val oldSocket = serverSocket
            val oldScope = scope
            val newScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            serverSocket = newSocket
            scope = newScope
            acceptJob = launchAcceptLoop(newScope, newSocket)
            Triple(oldSocket, oldScope, newSocket.localPort)
        }
        runCatching { previousSocket?.close() }
        previousScope?.cancel()
        invalidateAllSessions()
        return activePort
    }

    private fun bindLoopbackSocket(port: Int): ServerSocket {
        val socket = ServerSocket()
        socket.reuseAddress = true
        try {
            socket.bind(InetSocketAddress(InetAddress.getByName(McpConfig.LOOPBACK_HOST), port), 16)
        } catch (error: Throwable) {
            runCatching { socket.close() }
            throw error
        }
        return socket
    }

    private fun launchAcceptLoop(serverScope: CoroutineScope, socket: ServerSocket): Job =
        serverScope.launch {
            while (isActive && !socket.isClosed) {
                val client = try {
                    socket.accept()
                } catch (_: IOException) {
                    break
                }
                serverScope.launch {
                    concurrency.withPermit {
                        handleClient(client)
                    }
                }
            }
        }

    override fun close() {
        val (socket, serverScope) = synchronized(lifecycleLock) {
            val s = serverSocket
            val sc = scope
            serverSocket = null
            scope = null
            acceptJob = null
            s to sc
        }
        runCatching { socket?.close() }
        serverScope?.cancel()
        invalidateAllSessions()
    }

    private suspend fun handleClient(client: Socket) {
        client.use { socket ->
            try {
                socket.soTimeout = SOCKET_TIMEOUT_MS
                val input = BufferedInputStream(socket.getInputStream())
                val output = socket.getOutputStream()

                val request = try {
                    readHttpRequest(input)
                } catch (error: HttpParseException) {
                    writeResponse(output, error.status, error.reason, error.body)
                    return
                } catch (_: SocketTimeoutException) {
                    writeResponse(output, 408, "Request Timeout", """{"error":"Request timed out"}""")
                    return
                }
                if (request == null) return

                // 1. Validate Host header (DNS rebinding protection)
                val hostHeader = request.headers["host"].orEmpty()
                if (!isAllowedLoopbackHost(hostHeader, boundPort)) {
                    auditLog.record("http", null, "denied", "Blocked Host header")
                    writeResponse(output, 403, "Forbidden", """{"error":"Invalid Host header"}""")
                    return
                }

                // 2. Reject browser cross-origin requests
                val originHeader = request.headers["origin"]
                if (originHeader != null && originHeader.isNotBlank()) {
                    auditLog.record("http", null, "denied", "Blocked browser Origin header")
                    writeResponse(output, 403, "Forbidden", """{"error":"Browser cross-origin requests are not allowed"}""")
                    return
                }

                // 3. Enforce rate limit before token check
                if (isAuthRateLimited()) {
                    writeResponse(
                        output,
                        429,
                        "Too Many Requests",
                        """{"error":"Too many authentication failures; retry later"}""",
                        extraHeaders = mapOf("Retry-After" to "60"),
                    )
                    return
                }

                // 4. Mandatory Bearer token authentication (constant-time)
                val config = configProvider()
                val authHeader = request.headers["authorization"].orEmpty()
                if (!verifyBearerToken(authHeader, config.token)) {
                    recordAuthFailure()
                    auditLog.record("auth", null, "auth_failed", "Invalid or missing bearer token")
                    writeResponse(
                        output,
                        401,
                        "Unauthorized",
                        """{"error":"Unauthorized"}""",
                        extraHeaders = mapOf("WWW-Authenticate" to """Bearer realm="b-box-mcp""""),
                    )
                    return
                }

                // 5. Route path & method
                val pathOnly = request.target.substringBefore('?')
                if (request.target.contains('?')) {
                    writeResponse(output, 400, "Bad Request", """{"error":"Query parameters are not accepted on MCP endpoint"}""")
                    return
                }
                if (pathOnly != McpConfig.MCP_PATH) {
                    writeResponse(output, 404, "Not Found", """{"error":"Not found"}""")
                    return
                }

                val sessionId = request.headers["mcp-session-id"]?.trim()?.takeIf { it.isNotEmpty() }
                if (sessionId != null && sessions.containsKey(sessionId)) {
                    sessions[sessionId] = now()
                }

                when (request.method) {
                    "DELETE" -> {
                        if (sessionId != null && sessions.remove(sessionId) != null) {
                            onSessionsChanged(sessions.size)
                        }
                        writeResponse(output, 200, "OK", """{"closed":true}""")
                    }
                    "GET" -> {
                        writeResponse(
                            output,
                            405,
                            "Method Not Allowed",
                            """{"error":"Use POST /mcp for JSON-RPC requests"}""",
                            extraHeaders = mapOf("Allow" to "POST, DELETE"),
                        )
                    }
                    "POST" -> {
                        val contentType = request.headers["content-type"].orEmpty().lowercase()
                        if (!contentType.startsWith("application/json")) {
                            writeResponse(output, 415, "Unsupported Media Type", """{"error":"Content-Type must be application/json"}""")
                            return
                        }
                        val reply = protocol.handleRaw(request.body.toString(Charsets.UTF_8), sessionId)
                        val extraHeaders = buildMap {
                            reply.sessionId?.let { put("Mcp-Session-Id", it) }
                            put("MCP-Protocol-Version", McpProtocol.PROTOCOL_VERSION)
                        }
                        if (reply.body == null) {
                            writeResponse(output, reply.statusCode, statusReason(reply.statusCode), "", extraHeaders)
                        } else {
                            val json = JSON.encodeToString(JsonElement.serializer(), reply.body)
                            writeResponse(output, reply.statusCode, statusReason(reply.statusCode), json, extraHeaders)
                        }
                    }
                    else -> {
                        writeResponse(
                            output,
                            405,
                            "Method Not Allowed",
                            """{"error":"Method not allowed"}""",
                            extraHeaders = mapOf("Allow" to "POST, DELETE"),
                        )
                    }
                }
            } catch (_: IOException) {
                // Client disconnected
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                runCatching {
                    writeResponse(
                        socket.getOutputStream(),
                        500,
                        "Internal Server Error",
                        """{"error":"Internal server error"}""",
                    )
                }
            } catch (_: StackOverflowError) {
                runCatching {
                    writeResponse(
                        socket.getOutputStream(),
                        500,
                        "Internal Server Error",
                        """{"error":"Internal server error"}""",
                    )
                }
            }
        }
    }

    private fun pruneExpiredSessions() {
        val cutoff = now() - SESSION_IDLE_TTL_MS
        var removed = false
        val iterator = sessions.entries.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().value < cutoff) {
                iterator.remove()
                removed = true
            }
        }
        if (removed) onSessionsChanged(sessions.size)
    }

    private fun isAuthRateLimited(): Boolean = synchronized(authLock) {
        val cutoff = now() - AUTH_WINDOW_MS
        while (authFailures.isNotEmpty() && authFailures.first() < cutoff) {
            authFailures.removeFirst()
        }
        authFailures.size >= MAX_AUTH_FAILURES_PER_WINDOW
    }

    private fun recordAuthFailure() = synchronized(authLock) {
        val timestamp = now()
        val cutoff = timestamp - AUTH_WINDOW_MS
        while (authFailures.isNotEmpty() && authFailures.first() < cutoff) {
            authFailures.removeFirst()
        }
        authFailures.addLast(timestamp)
    }

    internal fun verifyBearerToken(authHeader: String, expectedToken: String): Boolean {
        val trimmed = authHeader.trim()
        if (!trimmed.regionMatches(0, "Bearer ", 0, 7, ignoreCase = true)) return false
        val provided = trimmed.substring(7).trim()
        if (provided.isEmpty()) return false
        return MessageDigest.isEqual(
            provided.toByteArray(Charsets.UTF_8),
            expectedToken.toByteArray(Charsets.UTF_8),
        )
    }

    internal fun isAllowedLoopbackHost(hostHeader: String, port: Int): Boolean {
        val host = hostHeader.trim().lowercase()
        if (host.isEmpty()) return false
        val allowed = mutableSetOf("127.0.0.1", "localhost", "[::1]")
        if (port > 0) {
            allowed.add("127.0.0.1:$port")
            allowed.add("localhost:$port")
            allowed.add("[::1]:$port")
        }
        return host in allowed
    }

    private data class HttpRequest(
        val method: String,
        val target: String,
        val headers: Map<String, String>,
        val body: ByteArray,
    )

    private class HttpParseException(val status: Int, val reason: String, val body: String) : Exception(reason)

    private fun readHttpRequest(input: BufferedInputStream): HttpRequest? {
        val headerBuffer = ByteArrayOutputStream()
        var matched = 0
        var firstByte = true
        while (true) {
            val b = input.read()
            if (b < 0) {
                return if (firstByte) null else throw HttpParseException(400, "Bad Request", """{"error":"Incomplete HTTP request"}""")
            }
            firstByte = false
            headerBuffer.write(b)
            if (headerBuffer.size() > MAX_HEADER_BYTES) {
                throw HttpParseException(431, "Request Header Fields Too Large", """{"error":"Headers too large"}""")
            }
            matched = when {
                matched == 0 && b == '\r'.code -> 1
                matched == 1 && b == '\n'.code -> 2
                matched == 2 && b == '\r'.code -> 3
                matched == 3 && b == '\n'.code -> 4
                b == '\r'.code -> 1
                else -> 0
            }
            if (matched == 4) break
        }
        val headerText = headerBuffer.toString(Charsets.ISO_8859_1.name())
        val lines = headerText.split("\r\n").filter { it.isNotEmpty() }
        if (lines.isEmpty()) throw HttpParseException(400, "Bad Request", """{"error":"Empty request line"}""")
        val requestParts = lines[0].split(' ')
        if (requestParts.size != 3) throw HttpParseException(400, "Bad Request", """{"error":"Malformed request line"}""")
        val method = requestParts[0].uppercase()
        val target = requestParts[1]
        val version = requestParts[2]
        if (version != "HTTP/1.1" && version != "HTTP/1.0") {
            throw HttpParseException(505, "HTTP Version Not Supported", """{"error":"Unsupported HTTP version"}""")
        }
        val headers = LinkedHashMap<String, String>()
        for (i in 1 until lines.size) {
            val colon = lines[i].indexOf(':')
            if (colon <= 0) throw HttpParseException(400, "Bad Request", """{"error":"Malformed header"}""")
            val key = lines[i].substring(0, colon).trim().lowercase()
            val value = lines[i].substring(colon + 1).trim()
            headers[key] = value
        }
        val transferEncoding = headers["transfer-encoding"]?.lowercase()
        val body = if (transferEncoding != null) {
            if (!transferEncoding.contains("chunked")) {
                throw HttpParseException(501, "Not Implemented", """{"error":"Unsupported Transfer-Encoding"}""")
            }
            readChunkedBody(input)
        } else {
            val contentLength = headers["content-length"]?.let { raw ->
                raw.toIntOrNull()?.takeIf { it >= 0 }
                    ?: throw HttpParseException(400, "Bad Request", """{"error":"Invalid Content-Length"}""")
            } ?: 0
            if (contentLength > MAX_BODY_BYTES) {
                throw HttpParseException(413, "Payload Too Large", """{"error":"Request body exceeds 2 MiB limit"}""")
            }
            val bytes = ByteArray(contentLength)
            var offset = 0
            while (offset < contentLength) {
                val read = input.read(bytes, offset, contentLength - offset)
                if (read < 0) throw HttpParseException(400, "Bad Request", """{"error":"Truncated request body"}""")
                offset += read
            }
            bytes
        }
        return HttpRequest(method, target, headers, body)
    }

    private fun readLineCrlf(input: BufferedInputStream, maxLength: Int = 1024): String {
        val out = ByteArrayOutputStream()
        var prev = -1
        while (true) {
            val b = input.read()
            if (b < 0) throw HttpParseException(400, "Bad Request", """{"error":"Unexpected EOF in chunked body"}""")
            if (prev == '\r'.code && b == '\n'.code) {
                val bytes = out.toByteArray()
                return String(bytes, 0, bytes.size - 1, Charsets.ISO_8859_1)
            }
            out.write(b)
            if (out.size() > maxLength) {
                throw HttpParseException(400, "Bad Request", """{"error":"Chunk header too long"}""")
            }
            prev = b
        }
    }

    private fun readChunkedBody(input: BufferedInputStream): ByteArray {
        val output = ByteArrayOutputStream()
        while (true) {
            val sizeLine = readLineCrlf(input).substringBefore(';').trim()
            val chunkSize = sizeLine.toIntOrNull(16)?.takeIf { it >= 0 }
                ?: throw HttpParseException(400, "Bad Request", """{"error":"Invalid chunk size"}""")
            if (chunkSize == 0) {
                // Consume trailer headers until empty line
                while (readLineCrlf(input).isNotEmpty()) {
                    // ignore trailers
                }
                return output.toByteArray()
            }
            if (output.size() + chunkSize > MAX_BODY_BYTES) {
                throw HttpParseException(413, "Payload Too Large", """{"error":"Request body exceeds 2 MiB limit"}""")
            }
            val chunk = ByteArray(chunkSize)
            var offset = 0
            while (offset < chunkSize) {
                val read = input.read(chunk, offset, chunkSize - offset)
                if (read < 0) throw HttpParseException(400, "Bad Request", """{"error":"Truncated chunked body"}""")
                offset += read
            }
            output.write(chunk)
            val cr = input.read()
            val lf = input.read()
            if (cr != '\r'.code || lf != '\n'.code) {
                throw HttpParseException(400, "Bad Request", """{"error":"Malformed chunk terminator"}""")
            }
        }
    }

    private fun writeResponse(
        output: java.io.OutputStream,
        status: Int,
        reason: String,
        body: String,
        extraHeaders: Map<String, String> = emptyMap(),
    ) {
        val bodyBytes = body.toByteArray(Charsets.UTF_8)
        val header = buildString {
            append("HTTP/1.1 ").append(status).append(' ').append(reason).append("\r\n")
            if (bodyBytes.isNotEmpty()) {
                append("Content-Type: application/json; charset=utf-8\r\n")
            }
            append("Content-Length: ").append(bodyBytes.size).append("\r\n")
            append("Cache-Control: no-store\r\n")
            append("X-Content-Type-Options: nosniff\r\n")
            append("Connection: close\r\n")
            for ((k, v) in extraHeaders) {
                append(k).append(": ").append(v).append("\r\n")
            }
            append("\r\n")
        }
        output.write(header.toByteArray(Charsets.ISO_8859_1))
        if (bodyBytes.isNotEmpty()) {
            output.write(bodyBytes)
        }
        output.flush()
    }

    private fun statusReason(status: Int): String = when (status) {
        200 -> "OK"
        202 -> "Accepted"
        400 -> "Bad Request"
        401 -> "Unauthorized"
        403 -> "Forbidden"
        404 -> "Not Found"
        405 -> "Method Not Allowed"
        413 -> "Payload Too Large"
        415 -> "Unsupported Media Type"
        429 -> "Too Many Requests"
        500 -> "Internal Server Error"
        else -> "Error"
    }
}
