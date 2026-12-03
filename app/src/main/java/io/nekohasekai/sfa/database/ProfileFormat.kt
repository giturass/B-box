package io.nekohasekai.sfa.database

import io.nekohasekai.libbox.Libbox
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * Distinguishes complete sing-box JSON configurations from node-only lists and
 * non-sing-box subscription formats (Clash, SIP008, share links, Base64, WireGuard).
 */
internal object ProfileFormat {
    private const val LOCAL_NODES_PREFIX = "// b-box-local-nodes:"
    private val CONFIG_SECTION_KEYS = setOf(
        "inbounds", "route", "dns", "log", "experimental", "certificate", "ntp", "services",
    )
    private val NON_NODE_OUTBOUND_TYPES = setOf(
        "selector", "urltest", "direct", "block", "dns",
    )
    private val NON_SINGBOX_ROOT_KEYS = setOf(
        "proxies", "proxy-providers", "servers",
    )

    sealed class Result {
        data class Config(val content: String) : Result()
        data class InvalidConfig(val error: Exception) : Result()
        data object NotConfig : Result()
    }

    private const val UTF8_BOM = 0xFEFF.toChar()

    fun stripBom(raw: String): String {
        var text = raw
        while (text.isNotEmpty() && text[0] == UTF8_BOM) text = text.substring(1)
        return text
    }

    fun looksLikeJsonDocument(raw: String): Boolean {
        val trimmed = stripBom(raw).trimStart()
        return trimmed.startsWith("{") || trimmed.startsWith("//") || trimmed.startsWith("/*")
    }

    fun classify(raw: String): Result = classify(
        raw = raw,
        formatConfig = { Libbox.formatConfig(it).value },
        checkConfig = { Libbox.checkConfig(it) },
        parseNodes = { Libbox.parseUINodes(it).value },
    )

    internal fun classify(
        raw: String,
        formatConfig: (String) -> String,
        checkConfig: (String) -> Unit,
        parseNodes: (String) -> String,
    ): Result {
        val normalized = stripBom(raw)
        val trimmed = normalized.trimStart()
        if (!looksLikeJsonDocument(normalized)) return Result.NotConfig
        val hasLocalNodesMarker = trimmed.startsWith(LOCAL_NODES_PREFIX)

        val formatted = runCatching { formatConfig(normalized) }
        if (formatted.isSuccess) {
            val root = parseJsonObject(stripJsonComments(formatted.getOrThrow())) ?: return Result.NotConfig
            if (!hasLocalNodesMarker && !isFullConfigObject(root)) return Result.NotConfig
            return try {
                checkConfig(normalized)
                Result.Config(normalized)
            } catch (error: Exception) {
                Result.InvalidConfig(error)
            }
        }

        val failure = formatted.exceptionOrNull() as? Exception
            ?: IllegalArgumentException("Invalid sing-box configuration")
        if (hasLocalNodesMarker) return Result.InvalidConfig(failure)

        val stripped = stripJsonComments(normalized).trim()
        val rawObject = if (stripped.startsWith("{")) parseJsonObject(stripped) else null
        if (rawObject != null) {
            if (NON_SINGBOX_ROOT_KEYS.any { it in rawObject }) return Result.NotConfig
            if ("type" in rawObject && ("server" in rawObject || "peers" in rawObject)) return Result.NotConfig
            if (CONFIG_SECTION_KEYS.any { it in rawObject }) return Result.InvalidConfig(failure)
            return Result.NotConfig
        }

        // JSONC or syntax error: distinguish a broken sing-box configuration from links, Clash or other formats.
        val parsed = runCatching { parseJsonObject(parseNodes(normalized)) }.getOrNull()
        if (parsed != null) {
            if (parsed.string("format") == "sing-box" && parsed.string("hint") == "config") {
                return Result.InvalidConfig(failure)
            }
            return Result.NotConfig
        }
        if (stripped.startsWith("{")) return Result.InvalidConfig(failure)
        return Result.NotConfig
    }

    internal fun isFullConfigObject(root: JsonObject): Boolean {
        if (CONFIG_SECTION_KEYS.any { it in root }) return true
        val outbounds = root["outbounds"] as? JsonArray
        val outboundCount = outbounds?.size ?: 0
        if (outbounds != null) {
            for (item in outbounds) {
                val type = (item as? JsonObject)?.string("type").orEmpty()
                if (type in NON_NODE_OUTBOUND_TYPES) return true
            }
        }
        val endpointCount = (root["endpoints"] as? JsonArray)?.size ?: 0
        // Empty config ({} or {"outbounds": []}) has no nodes to extract and is a valid sing-box config.
        return outboundCount == 0 && endpointCount == 0
    }

    private fun parseJsonObject(text: String): JsonObject? =
        runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull()

    private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

    /** Strips // and /* */ JSONC comments outside string literals for structural probing. */
    internal fun stripJsonComments(input: String): String {
        val out = StringBuilder(input.length)
        var i = 0
        var inString = false
        var escaped = false
        while (i < input.length) {
            val ch = input[i]
            if (inString) {
                out.append(ch)
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inString = false
                }
                i++
                continue
            }
            if (ch == '"') {
                inString = true
                out.append(ch)
                i++
            } else if (ch == '/' && i + 1 < input.length && input[i + 1] == '/') {
                i += 2
                while (i < input.length && input[i] != '\n') i++
            } else if (ch == '/' && i + 1 < input.length && input[i + 1] == '*') {
                i += 2
                while (i + 1 < input.length && !(input[i] == '*' && input[i + 1] == '/')) i++
                i = if (i + 1 < input.length) i + 2 else input.length
            } else {
                out.append(ch)
                i++
            }
        }
        return out.toString()
    }
}
