package io.nekohasekai.sfa.mcp

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

internal enum class McpScope {
    STATUS_READ,
    CAPTURE_READ,
    APP_CONTROL,
    CONFIG_READ,
    CONFIG_WRITE,
}

internal data class McpToolSpec(
    val name: String,
    val description: String,
    val scope: McpScope,
    val readOnly: Boolean,
    val destructive: Boolean = false,
    val inputSchema: JsonObject,
) {
    fun toJsonObject(): JsonObject = buildJsonObject {
        put("name", name)
        put("description", description)
        put("inputSchema", inputSchema)
        put(
            "annotations",
            buildJsonObject {
                put("readOnlyHint", readOnly)
                put("destructiveHint", destructive)
                put("openWorldHint", false)
            },
        )
    }
}

internal data class McpProtocolReply(
    val statusCode: Int,
    val body: JsonElement? = null,
    val sessionId: String? = null,
)

/**
 * Standard Model Context Protocol (MCP) JSON-RPC 2.0 dispatcher (protocol 2025-03-26 / 2024-11-05).
 * Dynamically filters tool visibility and enforces permission boundaries on every call.
 */
internal class McpProtocol(
    private val serverVersion: String,
    private val configProvider: () -> McpConfig,
    private val executor: McpToolExecutor,
    private val auditLog: McpAuditLog,
    private val createSession: () -> String,
    private val now: () -> Long = System::currentTimeMillis,
) {
    companion object {
        const val PROTOCOL_VERSION = "2025-03-26"
        private val SUPPORTED_VERSIONS = setOf("2025-03-26", "2024-11-05")
        private const val ERR_PARSE = -32700
        private const val ERR_INVALID_REQUEST = -32600
        private const val ERR_METHOD_NOT_FOUND = -32601
        private const val ERR_INVALID_PARAMS = -32602
        private const val ERR_INTERNAL = -32603
        private const val ERR_FORBIDDEN = -32001
        private const val MAX_BATCH_SIZE = 64

        private val PRETTY = Json { prettyPrint = false }
    }

    private val tools: List<McpToolSpec> = buildToolSpecs()
    private val toolsByName: Map<String, McpToolSpec> = tools.associateBy { it.name }

    private fun isScopeAllowed(scope: McpScope, config: McpConfig): Boolean = when (scope) {
        McpScope.STATUS_READ -> true
        McpScope.CAPTURE_READ -> config.allowCaptureRead
        McpScope.APP_CONTROL -> config.allowAppControl
        McpScope.CONFIG_READ -> config.allowConfigRead
        McpScope.CONFIG_WRITE -> config.allowConfigWrite
    }

    suspend fun handleRaw(rawBody: String, incomingSessionId: String?): McpProtocolReply {
        val element = try {
            Json.parseToJsonElement(rawBody)
        } catch (_: Exception) {
            return McpProtocolReply(200, errorResponse(JsonNull, ERR_PARSE, "Invalid JSON"))
        }
        return when (element) {
            is JsonObject -> handleRequest(element, incomingSessionId)
            is JsonArray -> handleBatch(element, incomingSessionId)
            else -> McpProtocolReply(200, errorResponse(JsonNull, ERR_INVALID_REQUEST, "Request must be a JSON object or array"))
        }
    }

    private suspend fun handleBatch(batch: JsonArray, incomingSessionId: String?): McpProtocolReply {
        if (batch.isEmpty()) {
            return McpProtocolReply(200, errorResponse(JsonNull, ERR_INVALID_REQUEST, "Batch request array must not be empty"))
        }
        if (batch.size > MAX_BATCH_SIZE) {
            return McpProtocolReply(
                200,
                errorResponse(JsonNull, ERR_INVALID_REQUEST, "Batch size exceeds maximum limit of $MAX_BATCH_SIZE"),
            )
        }
        var currentSessionId = incomingSessionId
        val responses = ArrayList<JsonElement>(batch.size)
        for (item in batch) {
            val request = item as? JsonObject
            if (request == null) {
                responses.add(errorResponse(JsonNull, ERR_INVALID_REQUEST, "Request must be a JSON object"))
                continue
            }
            val reply = handleRequest(request, currentSessionId)
            if (reply.sessionId != null) {
                currentSessionId = reply.sessionId
            }
            if (reply.body != null) {
                responses.add(reply.body)
            }
        }
        return if (responses.isEmpty()) {
            McpProtocolReply(202, null, currentSessionId)
        } else {
            McpProtocolReply(200, JsonArray(responses), currentSessionId)
        }
    }

    suspend fun handleRequest(request: JsonObject, incomingSessionId: String?): McpProtocolReply {
        val jsonrpc = (request["jsonrpc"] as? JsonPrimitive)?.contentOrNull
        if (jsonrpc != "2.0") {
            return McpProtocolReply(200, errorResponse(request["id"] ?: JsonNull, ERR_INVALID_REQUEST, "jsonrpc must be '2.0'"))
        }
        val method = (request["method"] as? JsonPrimitive)?.contentOrNull
            ?: return McpProtocolReply(200, errorResponse(request["id"] ?: JsonNull, ERR_INVALID_REQUEST, "Missing method"))
        val id = request["id"]
        val isNotification = id == null
        val params = request["params"] as? JsonObject ?: JsonObject(emptyMap())

        if (isNotification) {
            return when (method) {
                "notifications/initialized", "notifications/cancelled" -> McpProtocolReply(202, null, incomingSessionId)
                else -> McpProtocolReply(202, null, incomingSessionId)
            }
        }

        val config = configProvider()
        return when (method) {
            "initialize" -> handleInitialize(id, params, config)
            "ping" -> McpProtocolReply(200, resultResponse(id, JsonObject(emptyMap())), incomingSessionId)
            "tools/list" -> handleToolsList(id, config, incomingSessionId)
            "tools/call" -> handleToolsCall(id, params, config, incomingSessionId)
            "resources/list" -> handleResourcesList(id, config, incomingSessionId)
            "resources/read" -> handleResourcesRead(id, params, config, incomingSessionId)
            else -> McpProtocolReply(200, errorResponse(id, ERR_METHOD_NOT_FOUND, "Unknown method: $method"), incomingSessionId)
        }
    }

    private fun handleInitialize(id: JsonElement, params: JsonObject, config: McpConfig): McpProtocolReply {
        val requested = (params["protocolVersion"] as? JsonPrimitive)?.contentOrNull
        val negotiated = if (requested in SUPPORTED_VERSIONS) requested!! else PROTOCOL_VERSION
        val sessionId = createSession()
        val clientName = ((params["clientInfo"] as? JsonObject)?.get("name") as? JsonPrimitive)?.contentOrNull.orEmpty()
        auditLog.record(
            method = "initialize",
            status = "ok",
            summary = if (clientName.isNotEmpty()) "client=$clientName" else "session created",
        )
        val result = buildJsonObject {
            put("protocolVersion", negotiated)
            put(
                "capabilities",
                buildJsonObject {
                    put("tools", buildJsonObject { put("listChanged", false) })
                    put(
                        "resources",
                        buildJsonObject {
                            put("subscribe", false)
                            put("listChanged", false)
                        },
                    )
                },
            )
            put(
                "serverInfo",
                buildJsonObject {
                    put("name", "b-box")
                    put("version", serverVersion)
                },
            )
            put(
                "instructions",
                "B-box local MCP server. Sensitive credentials, headers, tokens, and keys are " +
                    (if (config.redactSensitiveData) "redacted" else "unredacted by user setting") +
                    ". Use read_profile_config to obtain a revision before calling config write tools.",
            )
        }
        return McpProtocolReply(200, resultResponse(id, result), sessionId)
    }

    private fun handleToolsList(id: JsonElement, config: McpConfig, sessionId: String?): McpProtocolReply {
        val allowed = tools.filter { isScopeAllowed(it.scope, config) }
        val result = buildJsonObject {
            put(
                "tools",
                buildJsonArray {
                    allowed.forEach { add(it.toJsonObject()) }
                },
            )
        }
        return McpProtocolReply(200, resultResponse(id, result), sessionId)
    }

    private suspend fun handleToolsCall(
        id: JsonElement,
        params: JsonObject,
        config: McpConfig,
        sessionId: String?,
    ): McpProtocolReply {
        val name = (params["name"] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
        if (name.isEmpty()) {
            return McpProtocolReply(200, errorResponse(id, ERR_INVALID_PARAMS, "Missing tool name"), sessionId)
        }
        val spec = toolsByName[name]
            ?: return McpProtocolReply(200, errorResponse(id, ERR_METHOD_NOT_FOUND, "Unknown tool: $name"), sessionId)
        val args = params["arguments"] as? JsonObject ?: JsonObject(emptyMap())
        val started = now()

        if (!isScopeAllowed(spec.scope, config)) {
            auditLog.record(
                method = "tools/call",
                tool = name,
                status = "denied",
                summary = "Permission disabled (${spec.scope.name.lowercase()})",
                durationMs = now() - started,
            )
            return McpProtocolReply(
                200,
                errorResponse(id, ERR_FORBIDDEN, "Tool '$name' is disabled by B-box MCP security settings"),
                sessionId,
            )
        }

        return try {
            val payload = dispatchTool(name, args, config)
            val duration = now() - started
            auditLog.record(
                method = "tools/call",
                tool = name,
                status = "ok",
                summary = summarizeArgs(args),
                durationMs = duration,
            )
            McpProtocolReply(200, resultResponse(id, toolSuccess(payload)), sessionId)
        } catch (error: IllegalArgumentException) {
            val msg = McpRedactor.redactText(error.message ?: "Invalid argument")
            auditLog.record(
                method = "tools/call",
                tool = name,
                status = "error",
                summary = msg,
                durationMs = now() - started,
            )
            McpProtocolReply(200, resultResponse(id, toolError(msg)), sessionId)
        } catch (error: Exception) {
            val msg = McpRedactor.redactText(error.message ?: error.javaClass.simpleName)
            auditLog.record(
                method = "tools/call",
                tool = name,
                status = "error",
                summary = msg,
                durationMs = now() - started,
            )
            McpProtocolReply(200, resultResponse(id, toolError(msg)), sessionId)
        }
    }

    private suspend fun dispatchTool(name: String, args: JsonObject, config: McpConfig): JsonObject = when (name) {
        "get_app_status" -> executor.getAppStatus(config)
        "list_profiles" -> executor.listProfiles(config)
        "list_proxy_groups" -> executor.listProxyGroups(config)
        "list_connections" -> executor.listConnections(
            config = config,
            state = args["state"]?.jsonPrimitive?.contentOrNull?.trim()?.lowercase() ?: "active",
            query = args["query"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            limit = (args["limit"]?.jsonPrimitive?.intOrNull ?: 50).coerceIn(1, 100),
        )
        "get_logs" -> executor.getLogs(
            config = config,
            level = args["level"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() },
            query = args["query"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            limit = (args["limit"]?.jsonPrimitive?.intOrNull ?: 100).coerceIn(1, 200),
        )
        "route_match_test" -> executor.routeMatchTest(config, args)
        "list_dns_transports" -> executor.listDnsTransports(config)
        "dns_lookup" -> executor.dnsLookup(config, args)
        "endpoint_probe" -> executor.endpointProbe(config, args)

        "capture_status" -> executor.captureStatus(config)
        "capture_query" -> executor.captureQuery(
            config = config,
            query = args["query"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            filter = args["filter"]?.jsonPrimitive?.contentOrNull?.trim() ?: "All",
            sort = args["sort"]?.jsonPrimitive?.contentOrNull?.trim() ?: "Created",
            limit = (args["limit"]?.jsonPrimitive?.intOrNull ?: 30).coerceIn(1, 50),
            offset = (args["offset"]?.jsonPrimitive?.intOrNull ?: 0).coerceAtLeast(0),
        )
        "capture_detail" -> executor.captureDetail(config, requireString(args, "id"))
        "capture_body" -> {
            val direction = args["direction"]?.jsonPrimitive?.contentOrNull?.trim()?.lowercase() ?: "response"
            require(direction == "request" || direction == "response") { "direction must be 'request' or 'response'" }
            val offset = (args["offset"]?.jsonPrimitive?.longOrNull ?: 0L).coerceAtLeast(0L)
            val raw = args["raw"]?.jsonPrimitive?.booleanOrNull == true
            executor.captureBody(config, requireString(args, "id"), direction, offset, raw)
        }
        "capture_domains" -> executor.captureDomains(config, args["query"]?.jsonPrimitive?.contentOrNull.orEmpty())

        "service_control" -> executor.serviceControl(config, requireString(args, "action").lowercase())
        "select_proxy_node" -> executor.selectProxyNode(config, requireString(args, "group"), requireString(args, "tag"))
        "url_test_group" -> executor.urlTestGroup(config, requireString(args, "tag"))
        "set_clash_mode" -> executor.setClashMode(config, requireString(args, "mode"))
        "close_connections" -> {
            val id = args["id"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }
            val all = args["all"]?.jsonPrimitive?.booleanOrNull == true
            require(all || id != null) { "Provide either 'id' or 'all: true'" }
            executor.closeConnections(config, id, all)
        }
        "capture_control" -> executor.captureControl(config, requireString(args, "action").lowercase())
        "dns_clear_cache" -> executor.dnsClearCache(config)

        "read_profile_config" -> executor.readProfileConfig(
            config = config,
            profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
            section = args["section"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() },
        )
        "validate_config" -> executor.validateConfig(
            config = config,
            content = requireString(args, "content"),
            profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
        )
        "format_config" -> executor.formatConfig(config, requireString(args, "content"))

        "patch_profile_config" -> {
            val patch = args["patch"] as? JsonObject ?: throw IllegalArgumentException("patch must be a JSON object")
            executor.patchProfileConfig(
                config = config,
                profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
                expectedRevision = requireString(args, "expectedRevision"),
                patch = patch,
            )
        }
        "write_profile_config" -> executor.writeProfileConfig(
            config = config,
            profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
            expectedRevision = requireString(args, "expectedRevision"),
            content = requireString(args, "content"),
        )
        "add_route_rule" -> {
            val rule = args["rule"] as? JsonObject ?: throw IllegalArgumentException("rule must be a JSON object")
            val position = args["position"]?.jsonPrimitive?.contentOrNull?.trim()?.lowercase() ?: "after_preamble"
            require(position in setOf("after_preamble", "top", "bottom")) {
                "position must be 'after_preamble', 'top', or 'bottom'"
            }
            executor.addRouteRule(
                config = config,
                profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
                expectedRevision = requireString(args, "expectedRevision"),
                rule = rule,
                position = position,
            )
        }
        "manage_mitm_hosts" -> executor.manageMitmHosts(
            config = config,
            profileId = args["profileId"]?.jsonPrimitive?.longOrNull,
            expectedRevision = requireString(args, "expectedRevision"),
            addHosts = extractStringList(args["add"]),
            removeHosts = extractStringList(args["remove"]),
            enabled = args["enabled"]?.jsonPrimitive?.booleanOrNull,
        )
        else -> throw IllegalArgumentException("Unknown tool: $name")
    }

    private fun handleResourcesList(id: JsonElement, config: McpConfig, sessionId: String?): McpProtocolReply {
        val resources = buildJsonArray {
            add(resourceDef("bbox://status", "App status", "Current B-box service, profile, and runtime status"))
            add(resourceDef("bbox://profiles", "Profiles", "Configured sing-box profiles metadata (URLs redacted)"))
            add(resourceDef("bbox://connections/active", "Active connections", "Active routed connections snapshot"))
            add(resourceDef("bbox://logs/recent", "Recent logs", "Recent sing-box log entries (redacted)"))
            if (config.allowConfigRead) {
                add(resourceDef("bbox://profile/selected/config", "Selected profile config", "Selected sing-box JSON (redacted)"))
            }
            add(resourceDef("bbox://audit/recent", "MCP audit log", "Recent MCP activity entries"))
        }
        return McpProtocolReply(200, resultResponse(id, buildJsonObject { put("resources", resources) }), sessionId)
    }

    private suspend fun handleResourcesRead(
        id: JsonElement,
        params: JsonObject,
        config: McpConfig,
        sessionId: String?,
    ): McpProtocolReply {
        val uri = (params["uri"] as? JsonPrimitive)?.contentOrNull?.trim().orEmpty()
        if (uri.isEmpty()) {
            return McpProtocolReply(200, errorResponse(id, ERR_INVALID_PARAMS, "Missing resource uri"), sessionId)
        }
        val started = now()
        return try {
            val payload: JsonElement = when (uri) {
                "bbox://status" -> executor.getAppStatus(config)
                "bbox://profiles" -> executor.listProfiles(config)
                "bbox://connections/active" -> executor.listConnections(config, "active", "", 50)
                "bbox://logs/recent" -> executor.getLogs(config, null, "", 100)
                "bbox://profile/selected/config" -> {
                    if (!config.allowConfigRead) {
                        auditLog.record("resources/read", uri, "denied", "Config read disabled", now() - started)
                        return McpProtocolReply(200, errorResponse(id, ERR_FORBIDDEN, "Config reading is disabled"), sessionId)
                    }
                    executor.readProfileConfig(config, null, null)
                }
                "bbox://audit/recent" -> buildJsonObject {
                    put(
                        "entries",
                        buildJsonArray {
                            auditLog.snapshot(50).forEach { entry ->
                                add(
                                    buildJsonObject {
                                        put("id", entry.id)
                                        put("timestamp", entry.timestamp)
                                        put("method", entry.method)
                                        if (entry.tool != null) put("tool", entry.tool)
                                        put("status", entry.status)
                                        put("summary", entry.summary)
                                        put("durationMs", entry.durationMs)
                                    },
                                )
                            }
                        },
                    )
                }
                else -> return McpProtocolReply(200, errorResponse(id, ERR_INVALID_PARAMS, "Unknown resource: $uri"), sessionId)
            }
            auditLog.record("resources/read", uri, "ok", "", now() - started)
            val result = buildJsonObject {
                put(
                    "contents",
                    buildJsonArray {
                        add(
                            buildJsonObject {
                                put("uri", uri)
                                put("mimeType", "application/json")
                                put("text", PRETTY.encodeToString(JsonElement.serializer(), payload))
                            },
                        )
                    },
                )
            }
            McpProtocolReply(200, resultResponse(id, result), sessionId)
        } catch (error: Exception) {
            val msg = McpRedactor.redactText(error.message ?: error.javaClass.simpleName)
            auditLog.record("resources/read", uri, "error", msg, now() - started)
            McpProtocolReply(200, errorResponse(id, ERR_INTERNAL, msg), sessionId)
        }
    }

    private fun resourceDef(uri: String, name: String, description: String): JsonObject = buildJsonObject {
        put("uri", uri)
        put("name", name)
        put("description", description)
        put("mimeType", "application/json")
    }

    private fun requireString(args: JsonObject, key: String): String =
        args[key]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing required argument: $key")

    private fun summarizeArgs(args: JsonObject): String {
        if (args.isEmpty()) return ""
        val parts = args.entries.take(4).map { (k, v) ->
            val shown = when {
                McpRedactor.isSensitiveKey(k) -> McpRedactor.REDACTED
                k in setOf("content", "patch") -> "<json>"
                v is JsonPrimitive && v.isString -> v.content.take(40)
                else -> v.toString().take(40)
            }
            "$k=$shown"
        }
        return parts.joinToString(", ")
    }

    private fun toolSuccess(payload: JsonObject): JsonObject = buildJsonObject {
        put(
            "content",
            buildJsonArray {
                add(
                    buildJsonObject {
                        put("type", "text")
                        put("text", PRETTY.encodeToString(JsonObject.serializer(), payload))
                    },
                )
            },
        )
        put("isError", false)
    }

    private fun toolError(message: String): JsonObject = buildJsonObject {
        put(
            "content",
            buildJsonArray {
                add(
                    buildJsonObject {
                        put("type", "text")
                        put("text", message)
                    },
                )
            },
        )
        put("isError", true)
    }

    private fun resultResponse(id: JsonElement, result: JsonElement): JsonObject = buildJsonObject {
        put("jsonrpc", "2.0")
        put("id", id)
        put("result", result)
    }

    private fun errorResponse(id: JsonElement, code: Int, message: String): JsonObject = buildJsonObject {
        put("jsonrpc", "2.0")
        put("id", id)
        put(
            "error",
            buildJsonObject {
                put("code", code)
                put("message", message)
            },
        )
    }

    private fun schema(
        properties: Map<String, JsonObject> = emptyMap(),
        required: List<String> = emptyList(),
    ): JsonObject = buildJsonObject {
        put("type", "object")
        put(
            "properties",
            buildJsonObject {
                for ((k, v) in properties) put(k, v)
            },
        )
        if (required.isNotEmpty()) {
            put("required", buildJsonArray { required.forEach { add(JsonPrimitive(it)) } })
        }
        put("additionalProperties", false)
    }

    private fun prop(type: String, description: String, enumValues: List<String>? = null): JsonObject = buildJsonObject {
        put("type", type)
        put("description", description)
        if (enumValues != null) {
            put("enum", buildJsonArray { enumValues.forEach { add(JsonPrimitive(it)) } })
        }
    }

    private fun arrayProp(itemType: String, description: String): JsonObject = buildJsonObject {
        put("type", "array")
        put("description", description)
        put("items", buildJsonObject { put("type", itemType) })
    }

    private fun buildToolSpecs(): List<McpToolSpec> = listOf(
        // Status & diagnostics (read-only)
        McpToolSpec(
            name = "get_app_status",
            description = "Get B-box service status, mode, selected profile, runtime memory, capture status, and MCP security settings.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(),
        ),
        McpToolSpec(
            name = "list_profiles",
            description = "List sing-box profiles with metadata (subscription URLs are redacted).",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(),
        ),
        McpToolSpec(
            name = "list_proxy_groups",
            description = "List proxy groups, selected outbounds, and member latency without exposing credentials.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(),
        ),
        McpToolSpec(
            name = "list_connections",
            description = "List active or closed sing-box connections with optional filter query.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(
                mapOf(
                    "state" to prop("string", "Connection state filter", listOf("active", "closed", "all")),
                    "query" to prop("string", "Substring filter on destination, outbound, rule, or package"),
                    "limit" to prop("integer", "Maximum connections to return (1-100, default 50)"),
                ),
            ),
        ),
        McpToolSpec(
            name = "get_logs",
            description = "Read recent sing-box log entries (sensitive tokens/credentials redacted).",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(
                mapOf(
                    "level" to prop("string", "Minimum or exact log level", listOf("panic", "fatal", "error", "warn", "info", "debug", "trace")),
                    "query" to prop("string", "Case-insensitive substring filter"),
                    "limit" to prop("integer", "Maximum entries (1-200, default 100)"),
                ),
            ),
        ),
        McpToolSpec(
            name = "route_match_test",
            description = "Evaluate sing-box routing rules for a target domain, IP, or URL without side effects.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf(
                    "target" to prop("string", "Domain, IP address, host:port, or URL"),
                    "network" to prop("string", "Transport network", listOf("tcp", "udp")),
                    "port" to prop("integer", "Destination port (1-65535)"),
                    "protocol" to prop("string", "Sniffed protocol (e.g. tls, http, quic, dns)"),
                    "inbound" to prop("string", "Inbound tag"),
                    "package" to prop("string", "Android package name"),
                    "resolveDns" to prop("boolean", "Whether to resolve DNS before matching IP rules"),
                ),
                required = listOf("target"),
            ),
        ),
        McpToolSpec(
            name = "list_dns_transports",
            description = "List configured DNS servers/transports in the running sing-box instance.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(),
        ),
        McpToolSpec(
            name = "dns_lookup",
            description = "Run a DNS lookup through the running sing-box DNS router or a specific DNS server.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf(
                    "domain" to prop("string", "Domain name or IP (for PTR)"),
                    "recordType" to prop("string", "DNS record type (A, AAAA, CNAME, TXT, MX, HTTPS, PTR)"),
                    "server" to prop("string", "Optional DNS server tag"),
                    "disableCache" to prop("boolean", "Bypass DNS cache"),
                ),
                required = listOf("domain"),
            ),
        ),
        McpToolSpec(
            name = "endpoint_probe",
            description = "Probe TCP, TLS, or HTTP(S) connectivity and TLS certificate details through the running sing-box route.",
            scope = McpScope.STATUS_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf(
                    "target" to prop("string", "Host, host:port, or http(s):// URL"),
                    "mode" to prop("string", "Probe mode", listOf("tcp", "tls", "http", "https")),
                    "port" to prop("integer", "Port override (1-65535)"),
                    "sni" to prop("string", "TLS SNI override"),
                    "outbound" to prop("string", "Optional outbound tag"),
                    "insecure" to prop("boolean", "Skip TLS certificate verification"),
                    "timeoutMs" to prop("integer", "Timeout in milliseconds (1000-30000)"),
                ),
                required = listOf("target"),
            ),
        ),

        // Capture read tools
        McpToolSpec(
            name = "capture_status",
            description = "Get local HTTP/TCP capture and MITM status.",
            scope = McpScope.CAPTURE_READ,
            readOnly = true,
            inputSchema = schema(),
        ),
        McpToolSpec(
            name = "capture_query",
            description = "Search and filter captured HTTP/TCP/WebSocket records (URLs redacted).",
            scope = McpScope.CAPTURE_READ,
            readOnly = true,
            inputSchema = schema(
                mapOf(
                    "query" to prop("string", "Search query (supports method:, status:, host:, type:, min-ms:)"),
                    "filter" to prop("string", "Record state filter", listOf("All", "Active", "Captured", "Finished")),
                    "sort" to prop("string", "Sort order", listOf("Created", "Duration", "Status", "Upload", "Download")),
                    "limit" to prop("integer", "Page size (1-50, default 30)"),
                    "offset" to prop("integer", "Pagination offset (>= 0)"),
                ),
            ),
        ),
        McpToolSpec(
            name = "capture_detail",
            description = "Read detailed headers, timings, metadata, and preview for a captured request/stream ID (sensitive headers/bodies redacted).",
            scope = McpScope.CAPTURE_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf("id" to prop("string", "Captured record ID")),
                required = listOf("id"),
            ),
        ),
        McpToolSpec(
            name = "capture_body",
            description = "Read a paginated slice of a captured request or response body (redacted and size-bounded).",
            scope = McpScope.CAPTURE_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf(
                    "id" to prop("string", "Captured record ID"),
                    "direction" to prop("string", "Body direction", listOf("request", "response")),
                    "offset" to prop("integer", "Byte offset (>= 0)"),
                    "raw" to prop("boolean", "Read raw stored bytes instead of HTTP-decoded bytes"),
                ),
                required = listOf("id"),
            ),
        ),
        McpToolSpec(
            name = "capture_domains",
            description = "List unique observed hostnames from captured records.",
            scope = McpScope.CAPTURE_READ,
            readOnly = true,
            inputSchema = schema(
                mapOf("query" to prop("string", "Optional substring filter")),
            ),
        ),

        // App & service control tools
        McpToolSpec(
            name = "service_control",
            description = "Start, stop, or reload the local sing-box service.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            destructive = true,
            inputSchema = schema(
                properties = mapOf("action" to prop("string", "Service action", listOf("start", "stop", "reload"))),
                required = listOf("action"),
            ),
        ),
        McpToolSpec(
            name = "select_proxy_node",
            description = "Select an outbound node in a manual selector proxy group.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf(
                    "group" to prop("string", "Selector group tag"),
                    "tag" to prop("string", "Outbound node tag"),
                ),
                required = listOf("group", "tag"),
            ),
        ),
        McpToolSpec(
            name = "url_test_group",
            description = "Start an asynchronous URL latency test for a proxy group or outbound tag. Updated delays appear in subsequent list_proxy_groups calls.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf("tag" to prop("string", "Proxy group or outbound tag")),
                required = listOf("tag"),
            ),
        ),
        McpToolSpec(
            name = "set_clash_mode",
            description = "Switch the active sing-box routing mode (e.g. rule, global, direct).",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf("mode" to prop("string", "Mode name provided by the active configuration")),
                required = listOf("mode"),
            ),
        ),
        McpToolSpec(
            name = "close_connections",
            description = "Close a specific active connection by ID or close all active connections.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            destructive = true,
            inputSchema = schema(
                mapOf(
                    "id" to prop("string", "Connection ID to close"),
                    "all" to prop("boolean", "Set true to close all active connections"),
                ),
            ),
        ),
        McpToolSpec(
            name = "capture_control",
            description = "Start or stop local HTTP/TCP traffic capture.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf("action" to prop("string", "Capture action", listOf("start", "stop"))),
                required = listOf("action"),
            ),
        ),
        McpToolSpec(
            name = "dns_clear_cache",
            description = "Clear the DNS cache of the running local sing-box instance.",
            scope = McpScope.APP_CONTROL,
            readOnly = false,
            inputSchema = schema(),
        ),

        // Config reading & validation tools
        McpToolSpec(
            name = "read_profile_config",
            description = "Read a profile's sing-box JSON and revision hash. Secrets are replaced with path-bound <<REDACTED:...>> placeholders.",
            scope = McpScope.CONFIG_READ,
            readOnly = true,
            inputSchema = schema(
                mapOf(
                    "profileId" to prop("integer", "Profile ID (defaults to currently selected profile)"),
                    "section" to prop("string", "Optional top-level section to inspect (e.g. route, dns, inbounds, outbounds, endpoints, experimental, log)"),
                ),
            ),
        ),
        McpToolSpec(
            name = "validate_config",
            description = "Validate candidate sing-box JSON using libbox checkConfig without saving to disk.",
            scope = McpScope.CONFIG_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf(
                    "content" to prop("string", "Complete sing-box JSON configuration string"),
                    "profileId" to prop("integer", "Optional profile ID for resolving <<REDACTED:...>> placeholders during validation"),
                ),
                required = listOf("content"),
            ),
        ),
        McpToolSpec(
            name = "format_config",
            description = "Format sing-box JSON using libbox formatConfig without saving to disk.",
            scope = McpScope.CONFIG_READ,
            readOnly = true,
            inputSchema = schema(
                properties = mapOf("content" to prop("string", "Complete sing-box JSON configuration string")),
                required = listOf("content"),
            ),
        ),

        // Config write tools
        McpToolSpec(
            name = "patch_profile_config",
            description = "Apply an RFC 7396 JSON Merge Patch to a sing-box profile with revision check, checkConfig validation, atomic save, and reload. Preserves untouched <<REDACTED:...>> placeholders.",
            scope = McpScope.CONFIG_WRITE,
            readOnly = false,
            destructive = true,
            inputSchema = schema(
                properties = mapOf(
                    "profileId" to prop("integer", "Profile ID (defaults to selected profile)"),
                    "expectedRevision" to prop("string", "SHA-256 revision from read_profile_config"),
                    "patch" to prop("object", "RFC 7396 JSON Merge Patch object"),
                ),
                required = listOf("expectedRevision", "patch"),
            ),
        ),
        McpToolSpec(
            name = "write_profile_config",
            description = "Replace a sing-box profile's JSON with revision check, secret placeholder preservation, checkConfig validation, atomic save, and reload.",
            scope = McpScope.CONFIG_WRITE,
            readOnly = false,
            destructive = true,
            inputSchema = schema(
                properties = mapOf(
                    "profileId" to prop("integer", "Profile ID (defaults to selected profile)"),
                    "expectedRevision" to prop("string", "SHA-256 revision from read_profile_config"),
                    "content" to prop("string", "Complete sing-box JSON string"),
                ),
                required = listOf("expectedRevision", "content"),
            ),
        ),
        McpToolSpec(
            name = "add_route_rule",
            description = "Insert a validated sing-box routing rule into route.rules with deduplication and atomic save.",
            scope = McpScope.CONFIG_WRITE,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf(
                    "profileId" to prop("integer", "Profile ID (defaults to selected profile)"),
                    "expectedRevision" to prop("string", "SHA-256 revision from read_profile_config"),
                    "rule" to prop("object", "sing-box route rule JSON object"),
                    "position" to prop("string", "Insertion position", listOf("after_preamble", "top", "bottom")),
                ),
                required = listOf("expectedRevision", "rule"),
            ),
        ),
        McpToolSpec(
            name = "manage_mitm_hosts",
            description = "Add or remove domains in experimental.mitm.hosts and optionally toggle MITM enabled state.",
            scope = McpScope.CONFIG_WRITE,
            readOnly = false,
            inputSchema = schema(
                properties = mapOf(
                    "profileId" to prop("integer", "Profile ID (defaults to selected profile)"),
                    "expectedRevision" to prop("string", "SHA-256 revision from read_profile_config"),
                    "add" to arrayProp("string", "Domains or wildcards to add to experimental.mitm.hosts"),
                    "remove" to arrayProp("string", "Domains or wildcards to remove from experimental.mitm.hosts"),
                    "enabled" to prop("boolean", "Optional experimental.mitm.enabled toggle"),
                ),
                required = listOf("expectedRevision"),
            ),
        ),
    )
}
