package io.nekohasekai.sfa.flutter

import android.util.AtomicFile
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.database.ProfileContent
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore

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
                    writeCaptureFile(file, Libbox.validateUICaptureConfig(value.toString()))
                }
            }
            migrated = true
        }
        return read() ?: ""
    }

    fun snapshot(): Map<String, Any?> {
        val raw = raw()
        return mapOf("revision" to ProfileContent.revision(raw),
            "config" to jsonObject(JSONObject(Libbox.validateUICaptureConfig(raw.ifEmpty { "{}" }))))
    }

    fun config(): String = Libbox.validateUICaptureConfig(raw().ifEmpty { "{}" })

    fun save(expectedRevision: String, content: String): Map<String, Any?> {
        require(ProfileContent.revision(raw()) == expectedRevision) { "Capture settings changed; reload them before saving" }
        val validated = Libbox.validateUICaptureConfig(content)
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
    private val validate: (String) -> String = Libbox::validateUICaptureBreakpoints,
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
    private val validate: (String) -> String = Libbox::validateUICaptureThrottle,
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
