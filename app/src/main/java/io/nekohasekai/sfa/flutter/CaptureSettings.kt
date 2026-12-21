package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.validateUICaptureThrottle
import io.nekohasekai.libbox.validateUICaptureBreakpoints
import io.nekohasekai.libbox.validateUICaptureConfig
import android.util.AtomicFile
import io.nekohasekai.sfa.database.ProfileContent
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.net.URI
import java.security.KeyStore
import java.util.UUID

/** Private application settings, independent of profiles and their service revisions. */
internal class CaptureSettings(private val directory: File, private val retiredKeyAlias: String? = "b_box_http_debug_ca_v1") {
    private val file = AtomicFile(File(directory, "settings.json"))
    private var migrated = false

    private fun read(): String? {
        // openRead restores an interrupted write, including a legacy .bak with
        // no base file. Read the recovered descriptor instead of the old path.
        val input = try {
            file.openRead()
        } catch (error: FileNotFoundException) {
            if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) throw error
            return null
        }
        return input.use {
            it.readBytes().toString(Charsets.UTF_8)
        }
    }

    // Caller holds BoxCapture's process-wide operation mutex.
    private fun raw(): String {
        if (!migrated) {
            AtomicFile(File(directory, "ca.json")).delete()
            if (retiredKeyAlias != null) KeyStore.getInstance("AndroidKeyStore").apply {
                load(null)
                if (containsAlias(retiredKeyAlias)) deleteEntry(retiredKeyAlias)
            }
            val previous = read()
            if (previous != null) {
                val value = JSONObject(previous)
                val retired = listOf("blockQUIC", "rewriteEnabled", "headerRewrite", "urlRewrite", "bodyRewrite", "mapLocal", "scripts",
                    "captureNetwork", "captureTlsKeys", "includeHosts", "excludeHosts", "tlsLibraries", "tlsOffsets", "https", "decryptHosts", "decryptBypassHosts")
                if (value.optInt("version") in 0..2) {
                    retired.forEach(value::remove)
                    // Decryption now belongs to the selected profile. Never promote old
                    // unrestricted/exclusion settings into a new active allowlist.
                    value.put("version", 3)
                    writeCaptureFile(file, validateUICaptureConfig(value.toString()))
                }
            }
            migrated = true
        }
        return read() ?: ""
    }

    fun snapshot(): Map<String, Any?> {
        val raw = raw()
        return mapOf("revision" to ProfileContent.revision(raw),
            "config" to jsonObject(JSONObject(validateUICaptureConfig(raw.ifEmpty { "{}" }))))
    }

    fun config(): String = validateUICaptureConfig(raw().ifEmpty { "{}" })

    fun save(expectedRevision: String, content: String): Map<String, Any?> {
        require(ProfileContent.revision(raw()) == expectedRevision) { "Capture settings changed; reload them before saving" }
        val validated = validateUICaptureConfig(content)
        writeCaptureFile(file, validated)
        return snapshot()
    }
}

/**
 * Persists breakpoint rules on disk while forcing `enabled` to false so a
 * process restart never pauses live traffic until the user explicitly turns
 * breakpoints back on.
 */
internal class CaptureBreakpointStore(
    private val directory: File,
    private val validate: (String) -> String = ::validateUICaptureBreakpoints,
    private val readFile: (File) -> String? = ::readAtomicCaptureFile,
    private val writeFile: (File, String) -> Unit = { target, content -> writeCaptureFile(AtomicFile(target), content) },
) {
    private val target = File(directory, "breakpoints.json")
    private val access = Any()

    private fun withDisabledEnabled(configJSON: String): JsonObject {
        val parsed = Json.parseToJsonElement(configJSON) as? JsonObject
            ?: throw IllegalArgumentException("Breakpoint config must be a JSON object")
        val updated = parsed.toMutableMap()
        updated["enabled"] = JsonPrimitive(false)
        return JsonObject(updated)
    }

    fun loadDisabledRules(): String? = synchronized(access) {
        val content = runCatching { readFile(target) }.getOrNull()?.takeIf { it.isNotBlank() } ?: return null
        val normalized = runCatching {
            val disabled = withDisabledEnabled(content)
            withDisabledEnabled(validate(disabled.toString()))
        }.getOrNull() ?: return null
        val rules = normalized["rules"] as? JsonArray
        if (rules == null || rules.isEmpty()) return null
        normalized.toString()
    }

    fun saveRules(configJSON: String) = synchronized(access) {
        val disabled = withDisabledEnabled(configJSON)
        val validated = withDisabledEnabled(validate(disabled.toString()))
        writeFile(target, validated.toString())
    }
}

/**
 * Persists network throttling parameters on disk while forcing `enabled` to
 * false so a process restart never silently slows down live traffic until the
 * user explicitly turns throttling back on.
 */
internal class CaptureThrottleStore(
    private val directory: File,
    private val validate: (String) -> String = ::validateUICaptureThrottle,
    private val readFile: (File) -> String? = ::readAtomicCaptureFile,
    private val writeFile: (File, String) -> Unit = { target, content -> writeCaptureFile(AtomicFile(target), content) },
) {
    private val target = File(directory, "throttle.json")
    private val access = Any()

    private fun withDisabledEnabled(configJSON: String): JsonObject {
        val parsed = Json.parseToJsonElement(configJSON) as? JsonObject
            ?: throw IllegalArgumentException("Throttle config must be a JSON object")
        val updated = parsed.toMutableMap()
        updated["enabled"] = JsonPrimitive(false)
        return JsonObject(updated)
    }

    fun loadDisabledConfig(): String? = synchronized(access) {
        val content = runCatching { readFile(target) }.getOrNull()?.takeIf { it.isNotBlank() } ?: return null
        val normalized = runCatching {
            val disabled = withDisabledEnabled(content)
            withDisabledEnabled(validate(disabled.toString()))
        }.getOrNull() ?: return null
        normalized.toString()
    }

    fun saveConfig(configJSON: String) = synchronized(access) {
        val disabled = withDisabledEnabled(configJSON)
        val validated = withDisabledEnabled(validate(disabled.toString()))
        writeFile(target, validated.toString())
    }
}

/**
 * Persists reusable HTTP request templates/collections on disk independently of
 * captured traffic so saved API requests survive capture clears and restarts.
 */
internal class CaptureRequestCollectionStore(
    private val directory: File,
    private val readFile: (File) -> String? = ::readAtomicCaptureFile,
    private val writeFile: (File, String) -> Unit = { target, content -> writeCaptureFile(AtomicFile(target), content) },
    private val now: () -> Long = System::currentTimeMillis,
    private val idGenerator: () -> String = { UUID.randomUUID().toString() },
) {
    private val target = File(directory, "request-collection.json")
    private val access = Any()
    private val prettyJson = Json { prettyPrint = true }

    private companion object {
        const val VERSION = 1
        const val MAX_ITEMS = 500
        const val MAX_HEADERS = 200
        const val MAX_BODY_CHARS = 1024 * 1024
        val METHOD_PATTERN = Regex("^[!#\$%&'*+\\-.^_`|~0-9A-Za-z]{1,32}$")
        val VALID_BODY_FORMATS = setOf("None", "Text", "Base64", "Hex")
    }

    private data class SavedHeader(val name: String, val value: String)

    private data class SavedRequest(
        val id: String,
        val name: String,
        val folder: String,
        val method: String,
        val url: String,
        val headers: List<SavedHeader>,
        val bodyFormat: String,
        val body: String,
        val updatedAt: Long,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "id" to id,
            "name" to name,
            "folder" to folder,
            "method" to method,
            "url" to url,
            "headers" to headers.map { mapOf("name" to it.name, "value" to it.value) },
            "bodyFormat" to bodyFormat,
            "body" to body,
            "updatedAt" to updatedAt,
        )

        fun toJsonObject(): JsonObject = buildJsonObject {
            put("id", id)
            put("name", name)
            put("folder", folder)
            put("method", method)
            put("url", url)
            put("headers", buildJsonArray {
                headers.forEach { header ->
                    add(buildJsonObject {
                        put("name", header.name)
                        put("value", header.value)
                    })
                }
            })
            put("bodyFormat", bodyFormat)
            put("body", body)
            put("updatedAt", updatedAt)
        }
    }

    private fun defaultName(method: String, url: String): String {
        val uri = runCatching { URI(url) }.getOrNull()
        val host = uri?.host?.takeIf { it.isNotBlank() } ?: url
        val path = uri?.rawPath?.takeIf { it.isNotBlank() && it != "/" }.orEmpty()
        return "$method $host$path".take(120)
    }

    private fun validateItem(
        idRaw: String?,
        nameRaw: String?,
        folderRaw: String?,
        methodRaw: String?,
        urlRaw: String?,
        headersRaw: List<Pair<String, String>>,
        bodyFormatRaw: String?,
        bodyRaw: String?,
        updatedAt: Long,
    ): SavedRequest {
        val method = methodRaw?.trim()?.uppercase().orEmpty()
        require(METHOD_PATTERN.matches(method)) { "Enter a valid HTTP method" }
        val url = urlRaw?.trim().orEmpty()
        val uri = runCatching { URI(url) }.getOrNull()
        val scheme = uri?.scheme?.lowercase()
        require(uri != null && (scheme == "http" || scheme == "https") && !uri.host.isNullOrBlank()) {
            "Enter an http:// or https:// URL"
        }
        val headers = headersRaw
            .map { (name, value) -> SavedHeader(name.trim(), value.trim()) }
            .filter { it.name.isNotEmpty() }
            .take(MAX_HEADERS)
        val body = bodyRaw.orEmpty()
        require(body.length <= MAX_BODY_CHARS) { "Request body is too large to save" }
        val requestedFormat = bodyFormatRaw?.trim().orEmpty()
        val bodyFormat = when {
            requestedFormat.isEmpty() -> if (body.isEmpty()) "None" else "Text"
            requestedFormat.equals("UTF-8", ignoreCase = true) -> "Text"
            requestedFormat in VALID_BODY_FORMATS -> requestedFormat
            else -> throw IllegalArgumentException("Unsupported body format: $requestedFormat")
        }
        val effectiveBody = if (bodyFormat == "None") "" else body
        val name = nameRaw?.trim()?.take(120)?.takeIf { it.isNotEmpty() } ?: defaultName(method, url)
        val folder = folderRaw?.trim()?.take(64).orEmpty()
        val id = idRaw?.trim()?.take(128)?.takeIf { it.isNotEmpty() } ?: idGenerator()
        return SavedRequest(
            id = id,
            name = name,
            folder = folder,
            method = method,
            url = url,
            headers = headers,
            bodyFormat = bodyFormat,
            body = effectiveBody,
            updatedAt = updatedAt,
        )
    }

    private fun parseJsonItem(element: JsonElement, fallbackTimestamp: Long): SavedRequest? {
        val obj = element as? JsonObject ?: return null
        val headersList = (obj["headers"] as? JsonArray).orEmpty().mapNotNull { entry ->
            val headerObj = entry as? JsonObject ?: return@mapNotNull null
            val name = headerObj["name"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
            val value = headerObj["value"]?.jsonPrimitive?.contentOrNull.orEmpty()
            name to value
        }
        val updatedAt = obj["updatedAt"]?.jsonPrimitive?.longOrNull ?: fallbackTimestamp
        return runCatching {
            validateItem(
                idRaw = obj["id"]?.jsonPrimitive?.contentOrNull,
                nameRaw = obj["name"]?.jsonPrimitive?.contentOrNull,
                folderRaw = obj["folder"]?.jsonPrimitive?.contentOrNull,
                methodRaw = obj["method"]?.jsonPrimitive?.contentOrNull,
                urlRaw = obj["url"]?.jsonPrimitive?.contentOrNull,
                headersRaw = headersList,
                bodyFormatRaw = obj["bodyFormat"]?.jsonPrimitive?.contentOrNull,
                bodyRaw = obj["body"]?.jsonPrimitive?.contentOrNull,
                updatedAt = updatedAt,
            )
        }.getOrNull()
    }

    private fun loadLocked(): MutableList<SavedRequest> {
        val raw = runCatching { readFile(target) }.getOrNull()?.takeIf { it.isNotBlank() } ?: return mutableListOf()
        val parsed = runCatching { Json.parseToJsonElement(raw) }.getOrNull() ?: return mutableListOf()
        val array = when (parsed) {
            is JsonObject -> parsed["items"] as? JsonArray
            is JsonArray -> parsed
            else -> null
        } ?: return mutableListOf()
        val seen = HashSet<String>()
        val result = mutableListOf<SavedRequest>()
        for (entry in array) {
            val item = parseJsonItem(entry, 0L) ?: continue
            if (seen.add(item.id)) {
                result.add(item)
                if (result.size >= MAX_ITEMS) break
            }
        }
        result.sortByDescending { it.updatedAt }
        return result
    }

    private fun encodeJson(items: List<SavedRequest>, pretty: Boolean = false): String {
        val payload = buildJsonObject {
            put("version", VERSION)
            put("items", buildJsonArray {
                items.forEach { add(it.toJsonObject()) }
            })
        }
        return if (pretty) prettyJson.encodeToString(JsonObject.serializer(), payload) else payload.toString()
    }

    private fun persistLocked(items: List<SavedRequest>) {
        writeFile(target, encodeJson(items, pretty = false))
    }

    fun list(): Map<String, Any?> = synchronized(access) {
        val items = loadLocked()
        mapOf("version" to VERSION, "items" to items.map { it.toMap() })
    }

    fun save(rawItem: Map<String, Any?>): Map<String, Any?> = synchronized(access) {
        val rawHeaders = (rawItem["headers"] as? List<*>).orEmpty().mapNotNull { entry ->
            val map = entry as? Map<*, *> ?: return@mapNotNull null
            val name = map["name"]?.toString() ?: return@mapNotNull null
            val value = map["value"]?.toString().orEmpty()
            name to value
        }
        val saved = validateItem(
            idRaw = rawItem["id"]?.toString(),
            nameRaw = rawItem["name"]?.toString(),
            folderRaw = rawItem["folder"]?.toString(),
            methodRaw = rawItem["method"]?.toString(),
            urlRaw = rawItem["url"]?.toString(),
            headersRaw = rawHeaders,
            bodyFormatRaw = rawItem["bodyFormat"]?.toString(),
            bodyRaw = rawItem["body"]?.toString(),
            updatedAt = now(),
        )
        val items = loadLocked()
        val existingIndex = items.indexOfFirst { it.id == saved.id }
        if (existingIndex >= 0) {
            items[existingIndex] = saved
        } else {
            require(items.size < MAX_ITEMS) { "Saved request collection limit reached ($MAX_ITEMS)" }
            items.add(0, saved)
        }
        items.sortByDescending { it.updatedAt }
        persistLocked(items)
        saved.toMap()
    }

    fun delete(id: String): Boolean = synchronized(access) {
        val trimmed = id.trim()
        if (trimmed.isEmpty()) return false
        val items = loadLocked()
        val removed = items.removeAll { it.id == trimmed }
        if (removed) persistLocked(items)
        removed
    }

    fun exportJson(): String = synchronized(access) {
        encodeJson(loadLocked(), pretty = true)
    }

    fun importJson(rawJson: String): Map<String, Any?> = synchronized(access) {
        val trimmed = rawJson.trim()
        require(trimmed.isNotEmpty()) { "Paste or select a request collection JSON file" }
        val parsed = try {
            Json.parseToJsonElement(trimmed)
        } catch (_: Exception) {
            throw IllegalArgumentException("Invalid collection JSON")
        }
        val array = when (parsed) {
            is JsonObject -> parsed["items"]?.let { it as? JsonArray }
                ?: throw IllegalArgumentException("Collection JSON must contain an items array")
            is JsonArray -> parsed
            else -> throw IllegalArgumentException("Collection JSON must be an object or array")
        }
        val items = loadLocked()
        val indexById = items.withIndex().associate { it.value.id to it.index }.toMutableMap()
        var imported = 0
        val timestamp = now()
        for (entry in array) {
            val candidate = parseJsonItem(entry, timestamp) ?: continue
            val existing = indexById[candidate.id]
            if (existing != null) {
                items[existing] = candidate.copy(updatedAt = timestamp)
                imported++
            } else {
                if (items.size >= MAX_ITEMS) break
                indexById[candidate.id] = items.size
                items.add(candidate.copy(updatedAt = timestamp))
                imported++
            }
        }
        require(imported > 0) { "No valid saved requests found in JSON" }
        items.sortByDescending { it.updatedAt }
        persistLocked(items)
        mapOf("imported" to imported, "total" to items.size)
    }
}

private fun readAtomicCaptureFile(target: File): String? {
    val file = AtomicFile(target)
    val input = try {
        file.openRead()
    } catch (error: FileNotFoundException) {
        if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) throw error
        return null
    }
    return input.use { it.readBytes().toString(Charsets.UTF_8) }
}

internal fun writeCaptureFile(file: AtomicFile, content: String) {
    val parent = file.baseFile.parentFile ?: error("Missing capture directory")
    check(parent.isDirectory || parent.mkdirs()) { "Unable to create capture directory" }
    val stream = file.startWrite()
    try {
        stream.write(content.toByteArray(Charsets.UTF_8))
        file.finishWrite(stream)
    } catch (error: Exception) {
        file.failWrite(stream)
        throw error
    }
}
