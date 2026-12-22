package io.nekohasekai.sfa.mcp

import android.util.AtomicFile
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.File
import java.io.FileNotFoundException
import java.security.SecureRandom
import kotlin.io.encoding.Base64

internal data class McpConfig(
    val port: Int = DEFAULT_PORT,
    val token: String = generateToken(),
    val redactSensitiveData: Boolean = true,
    val allowCaptureRead: Boolean = true,
    val allowConfigRead: Boolean = true,
    val allowAppControl: Boolean = false,
    val allowConfigWrite: Boolean = false,
) {
    init {
        require(port in MIN_PORT..MAX_PORT) { "MCP port must be between $MIN_PORT and $MAX_PORT" }
        require(token.length in MIN_TOKEN_LENGTH..MAX_TOKEN_LENGTH && token.none { it.isWhitespace() || it.isISOControl() }) {
            "Invalid MCP bearer token"
        }
    }

    val endpointUrl: String
        get() = "http://$LOOPBACK_HOST:$port$MCP_PATH"

    fun maskedToken(): String {
        if (token.length <= 12) return "••••••••"
        return token.take(9) + "••••••••" + token.takeLast(4)
    }

    fun clientConfigJson(): String {
        val obj = buildJsonObject {
            put(
                "mcpServers",
                buildJsonObject {
                    put(
                        "b-box",
                        buildJsonObject {
                            put("url", endpointUrl)
                            put(
                                "headers",
                                buildJsonObject {
                                    put("Authorization", "Bearer $token")
                                },
                            )
                        },
                    )
                },
            )
        }
        return PRETTY_JSON.encodeToString(JsonObject.serializer(), obj)
    }

    fun toJsonObject(): JsonObject = buildJsonObject {
        put("version", VERSION)
        put("port", port)
        put("token", token)
        put("redactSensitiveData", redactSensitiveData)
        put("allowCaptureRead", allowCaptureRead)
        put("allowConfigRead", allowConfigRead)
        put("allowAppControl", allowAppControl)
        put("allowConfigWrite", allowConfigWrite)
    }

    fun toWire(includeToken: Boolean = false): Map<String, Any?> = buildMap {
        put("host", LOOPBACK_HOST)
        put("port", port)
        put("path", MCP_PATH)
        put("endpoint", endpointUrl)
        put("maskedToken", maskedToken())
        if (includeToken) put("token", token)
        put("redactSensitiveData", redactSensitiveData)
        put("allowCaptureRead", allowCaptureRead)
        put("allowConfigRead", allowConfigRead)
        put("allowAppControl", allowAppControl)
        put("allowConfigWrite", allowConfigWrite)
    }

    companion object {
        const val VERSION = 1
        const val LOOPBACK_HOST = "127.0.0.1"
        const val MCP_PATH = "/mcp"
        const val DEFAULT_PORT = 19080
        const val MIN_PORT = 1024
        const val MAX_PORT = 65535
        const val MIN_TOKEN_LENGTH = 24
        const val MAX_TOKEN_LENGTH = 256
        private const val TOKEN_PREFIX = "bbox_mcp_"
        private val SECURE_RANDOM = SecureRandom()
        private val PRETTY_JSON = Json { prettyPrint = true }

        fun generateToken(): String {
            val bytes = ByteArray(32)
            SECURE_RANDOM.nextBytes(bytes)
            val encoded = Base64.UrlSafe.encode(bytes).trimEnd('=')
            return TOKEN_PREFIX + encoded
        }

        fun fromJsonObject(obj: JsonObject): McpConfig {
            val port = obj["port"]?.jsonPrimitive?.intOrNull?.takeIf { it in MIN_PORT..MAX_PORT } ?: DEFAULT_PORT
            val token = obj["token"]?.jsonPrimitive?.contentOrNull?.takeIf {
                it.length in MIN_TOKEN_LENGTH..MAX_TOKEN_LENGTH && it.none { c -> c.isWhitespace() || c.isISOControl() }
            } ?: generateToken()
            val redactSensitiveData = obj["redactSensitiveData"]?.jsonPrimitive?.booleanOrNull ?: true
            val allowCaptureRead = obj["allowCaptureRead"]?.jsonPrimitive?.booleanOrNull ?: true
            val allowConfigRead = obj["allowConfigRead"]?.jsonPrimitive?.booleanOrNull ?: true
            val allowAppControl = obj["allowAppControl"]?.jsonPrimitive?.booleanOrNull ?: false
            val allowConfigWrite = obj["allowConfigWrite"]?.jsonPrimitive?.booleanOrNull ?: false
            return McpConfig(
                port = port,
                token = token,
                redactSensitiveData = redactSensitiveData,
                allowCaptureRead = allowCaptureRead,
                allowConfigRead = allowConfigRead,
                allowAppControl = allowAppControl,
                allowConfigWrite = allowConfigWrite,
            )
        }
    }
}

/**
 * Persists MCP server settings privately in noBackupFilesDir with owner-only file permissions.
 * Running state is intentionally never persisted: the server must be explicitly started by the user.
 */
internal class McpConfigStore(
    private val directory: File,
    private val readFile: (File) -> String? = ::readAtomicMcpFile,
    private val writeFile: (File, String) -> Unit = ::writeAtomicMcpFile,
    private val tokenGenerator: () -> String = McpConfig::generateToken,
) {
    private val target = File(directory, "config.json")
    private val access = Any()
    private var cached: McpConfig? = null

    fun load(): McpConfig = synchronized(access) {
        cached?.let { return it }
        val raw = runCatching { readFile(target) }.getOrNull()?.takeIf { it.isNotBlank() }
        val parsed = raw?.let {
            runCatching { Json.parseToJsonElement(it) as? JsonObject }.getOrNull()
        }
        val config = if (parsed != null) {
            McpConfig.fromJsonObject(parsed)
        } else {
            McpConfig(token = tokenGenerator()).also { persistLocked(it) }
        }
        if (parsed != null && parsed["token"]?.jsonPrimitive?.contentOrNull != config.token) {
            persistLocked(config)
        }
        cached = config
        config
    }

    fun update(transform: (McpConfig) -> McpConfig): McpConfig = synchronized(access) {
        val current = load()
        val updated = transform(current)
        persistLocked(updated)
        cached = updated
        updated
    }

    fun rotateToken(): McpConfig = update { it.copy(token = tokenGenerator()) }

    private fun persistLocked(config: McpConfig) {
        writeFile(target, config.toJsonObject().toString())
    }
}

private fun readAtomicMcpFile(target: File): String? {
    val file = AtomicFile(target)
    val input = try {
        file.openRead()
    } catch (error: FileNotFoundException) {
        if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) throw error
        return null
    }
    return input.use { it.readBytes().toString(Charsets.UTF_8) }
}

private fun writeAtomicMcpFile(target: File, content: String) {
    val parent = target.parentFile ?: error("Missing MCP directory")
    check(parent.isDirectory || parent.mkdirs()) { "Unable to create MCP directory" }
    runCatching {
        parent.setReadable(false, false)
        parent.setReadable(true, true)
        parent.setWritable(false, false)
        parent.setWritable(true, true)
        parent.setExecutable(false, false)
        parent.setExecutable(true, true)
    }
    val file = AtomicFile(target)
    val stream = file.startWrite()
    try {
        stream.write(content.toByteArray(Charsets.UTF_8))
        file.finishWrite(stream)
    } catch (error: Exception) {
        file.failWrite(stream)
        throw error
    }
    runCatching {
        target.setReadable(false, false)
        target.setReadable(true, true)
        target.setWritable(false, false)
        target.setWritable(true, true)
    }
}
