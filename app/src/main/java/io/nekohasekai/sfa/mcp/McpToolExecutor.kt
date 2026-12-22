package io.nekohasekai.sfa.mcp

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject

/**
 * Abstraction between the pure-Kotlin MCP protocol engine and B-box's Android/libbox backend.
 * Every method receives the active [McpConfig] so redaction and boundary policies are enforced consistently.
 */
internal interface McpToolExecutor {
    suspend fun getAppStatus(config: McpConfig): JsonObject
    suspend fun listProfiles(config: McpConfig): JsonObject
    suspend fun listProxyGroups(config: McpConfig): JsonObject
    suspend fun listConnections(config: McpConfig, state: String, query: String, limit: Int): JsonObject
    suspend fun getLogs(config: McpConfig, level: String?, query: String, limit: Int): JsonObject
    suspend fun routeMatchTest(config: McpConfig, args: JsonObject): JsonObject
    suspend fun listDnsTransports(config: McpConfig): JsonObject
    suspend fun dnsLookup(config: McpConfig, args: JsonObject): JsonObject
    suspend fun endpointProbe(config: McpConfig, args: JsonObject): JsonObject

    // Capture read tools (require allowCaptureRead)
    suspend fun captureStatus(config: McpConfig): JsonObject
    suspend fun captureQuery(config: McpConfig, query: String, filter: String, sort: String, limit: Int, offset: Int): JsonObject
    suspend fun captureDetail(config: McpConfig, id: String): JsonObject
    suspend fun captureBody(config: McpConfig, id: String, direction: String, offset: Long, raw: Boolean): JsonObject
    suspend fun captureDomains(config: McpConfig, query: String): JsonObject

    // App & service control tools (require allowAppControl)
    suspend fun serviceControl(config: McpConfig, action: String): JsonObject
    suspend fun selectProxyNode(config: McpConfig, group: String, tag: String): JsonObject
    suspend fun urlTestGroup(config: McpConfig, tag: String): JsonObject
    suspend fun setClashMode(config: McpConfig, mode: String): JsonObject
    suspend fun closeConnections(config: McpConfig, id: String?, closeAll: Boolean): JsonObject
    suspend fun captureControl(config: McpConfig, action: String): JsonObject
    suspend fun dnsClearCache(config: McpConfig): JsonObject

    // Config read / validation tools (require allowConfigRead)
    suspend fun readProfileConfig(config: McpConfig, profileId: Long?, section: String?): JsonObject
    suspend fun validateConfig(config: McpConfig, content: String, profileId: Long?): JsonObject
    suspend fun formatConfig(config: McpConfig, content: String): JsonObject

    // Config write tools (require allowConfigWrite)
    suspend fun patchProfileConfig(config: McpConfig, profileId: Long?, expectedRevision: String, patch: JsonObject): JsonObject
    suspend fun writeProfileConfig(config: McpConfig, profileId: Long?, expectedRevision: String, content: String): JsonObject
    suspend fun addRouteRule(config: McpConfig, profileId: Long?, expectedRevision: String, rule: JsonObject, position: String): JsonObject
    suspend fun manageMitmHosts(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        addHosts: List<String>,
        removeHosts: List<String>,
        enabled: Boolean?,
    ): JsonObject
}

/** RFC 7396 JSON Merge Patch implementation for safe partial configuration updates. */
internal fun applyJsonMergePatch(target: JsonElement, patch: JsonElement): JsonElement {
    if (patch !is JsonObject) return patch
    val base = if (target is JsonObject) target else JsonObject(emptyMap())
    val merged = LinkedHashMap<String, JsonElement>(base.size + patch.size)
    merged.putAll(base)
    for ((key, value) in patch) {
        if (value is JsonNull) {
            merged.remove(key)
        } else {
            val existing = merged[key] ?: JsonObject(emptyMap())
            merged[key] = applyJsonMergePatch(existing, value)
        }
    }
    return buildJsonObject {
        for ((key, value) in merged) {
            put(key, value)
        }
    }
}

internal fun extractStringList(element: JsonElement?): List<String> = when (element) {
    is JsonArray -> element.mapNotNull { item ->
        (item as? kotlinx.serialization.json.JsonPrimitive)?.takeIf { it.isString }?.content?.trim()?.takeIf { it.isNotEmpty() }
    }
    else -> emptyList()
}
