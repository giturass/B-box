package io.nekohasekai.sfa.mcp

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket

class McpProtocolAndServerTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private open class FakeExecutor : McpToolExecutor {
        val calls = mutableListOf<String>()

        override suspend fun getAppStatus(config: McpConfig): JsonObject {
            calls.add("get_app_status")
            return buildJsonObject {
                put("serviceStatus", "Started")
                put("redactSensitiveData", config.redactSensitiveData)
            }
        }

        override suspend fun listProfiles(config: McpConfig) = buildJsonObject { put("profiles", "[]") }
        override suspend fun listProxyGroups(config: McpConfig) = buildJsonObject { put("groups", "[]") }
        override suspend fun listConnections(config: McpConfig, state: String, query: String, limit: Int) =
            buildJsonObject { put("state", state); put("limit", limit) }
        override suspend fun getLogs(config: McpConfig, level: String?, query: String, limit: Int) =
            buildJsonObject { put("limit", limit) }
        override suspend fun routeMatchTest(config: McpConfig, args: JsonObject) =
            buildJsonObject { put("outbound", "direct") }
        override suspend fun listDnsTransports(config: McpConfig) = buildJsonObject { put("servers", "[]") }
        override suspend fun dnsLookup(config: McpConfig, args: JsonObject) = buildJsonObject { put("ips", "[]") }
        override suspend fun endpointProbe(config: McpConfig, args: JsonObject) = buildJsonObject { put("ok", true) }
        override suspend fun captureStatus(config: McpConfig) = buildJsonObject { put("active", false) }
        override suspend fun captureQuery(config: McpConfig, query: String, filter: String, sort: String, limit: Int, offset: Int) =
            buildJsonObject { put("total", 0) }
        override suspend fun captureDetail(config: McpConfig, id: String) = buildJsonObject { put("id", id) }
        override suspend fun captureBody(config: McpConfig, id: String, direction: String, offset: Long, raw: Boolean) =
            buildJsonObject { put("id", id); put("direction", direction) }
        override suspend fun captureDomains(config: McpConfig, query: String) = buildJsonObject { put("count", 0) }
        override suspend fun serviceControl(config: McpConfig, action: String): JsonObject {
            calls.add("service_control:$action")
            return buildJsonObject { put("action", action) }
        }
        override suspend fun selectProxyNode(config: McpConfig, group: String, tag: String) =
            buildJsonObject { put("group", group); put("selected", tag) }
        override suspend fun urlTestGroup(config: McpConfig, tag: String) = buildJsonObject { put("tag", tag) }
        override suspend fun setClashMode(config: McpConfig, mode: String) = buildJsonObject { put("mode", mode) }
        override suspend fun closeConnections(config: McpConfig, id: String?, closeAll: Boolean) =
            buildJsonObject { put("closed", if (closeAll) "all" else id.orEmpty()) }
        override suspend fun captureControl(config: McpConfig, action: String) = buildJsonObject { put("action", action) }
        override suspend fun dnsClearCache(config: McpConfig) = buildJsonObject { put("cleared", true) }
        override suspend fun readProfileConfig(config: McpConfig, profileId: Long?, section: String?) =
            buildJsonObject { put("revision", "rev-1") }
        override suspend fun validateConfig(config: McpConfig, content: String, profileId: Long?) =
            buildJsonObject { put("valid", true) }
        override suspend fun formatConfig(config: McpConfig, content: String) =
            buildJsonObject { put("formatted", content) }
        override suspend fun patchProfileConfig(config: McpConfig, profileId: Long?, expectedRevision: String, patch: JsonObject): JsonObject {
            calls.add("patch_profile_config:$expectedRevision")
            return buildJsonObject { put("saved", true) }
        }
        override suspend fun writeProfileConfig(config: McpConfig, profileId: Long?, expectedRevision: String, content: String) =
            buildJsonObject { put("saved", true) }
        override suspend fun addRouteRule(config: McpConfig, profileId: Long?, expectedRevision: String, rule: JsonObject, position: String) =
            buildJsonObject { put("saved", true) }
        override suspend fun manageMitmHosts(
            config: McpConfig,
            profileId: Long?,
            expectedRevision: String,
            addHosts: List<String>,
            removeHosts: List<String>,
            enabled: Boolean?,
        ) = buildJsonObject { put("saved", true) }
    }

    private data class RawHttpResponse(
        val statusCode: Int,
        val headers: Map<String, String>,
        val body: String,
    )

    private fun sendRawHttp(port: Int, rawRequest: String): RawHttpResponse {
        Socket("127.0.0.1", port).use { socket ->
            socket.soTimeout = 5000
            socket.getOutputStream().write(rawRequest.toByteArray(Charsets.UTF_8))
            socket.getOutputStream().flush()
            val reader = BufferedReader(InputStreamReader(socket.getInputStream(), Charsets.UTF_8))
            val statusLine = reader.readLine() ?: error("No HTTP status line")
            val code = statusLine.split(' ')[1].toInt()
            val headers = LinkedHashMap<String, String>()
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                val idx = line.indexOf(':')
                if (idx > 0) headers[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
            }
            val body = reader.readText()
            return RawHttpResponse(code, headers, body)
        }
    }

    private fun postMcp(
        port: Int,
        jsonBody: String,
        token: String? = null,
        host: String = "127.0.0.1:$port",
        origin: String? = null,
        path: String = "/mcp",
        chunked: Boolean = false,
    ): RawHttpResponse {
        val bytes = jsonBody.toByteArray(Charsets.UTF_8)
        val req = buildString {
            append("POST ").append(path).append(" HTTP/1.1\r\n")
            append("Host: ").append(host).append("\r\n")
            if (origin != null) append("Origin: ").append(origin).append("\r\n")
            if (token != null) append("Authorization: Bearer ").append(token).append("\r\n")
            append("Content-Type: application/json\r\n")
            if (chunked) {
                append("Transfer-Encoding: chunked\r\n\r\n")
                append(bytes.size.toString(16)).append("\r\n")
                append(jsonBody).append("\r\n")
                append("0\r\n\r\n")
            } else {
                append("Content-Length: ").append(bytes.size).append("\r\n\r\n")
                append(jsonBody)
            }
        }
        return sendRawHttp(port, req)
    }

    @Test
    fun configStorePersistsSafeDefaultsAndRotatesToken() {
        val dir = tempFolder.newFolder("mcp-store")
        val store = McpConfigStore(
            directory = dir,
            readFile = { f -> if (f.exists()) f.readText() else null },
            writeFile = { f, content -> f.parentFile?.mkdirs(); f.writeText(content) },
        )
        val initial = store.load()
        assertEquals(McpConfig.DEFAULT_PORT, initial.port)
        assertTrue(initial.redactSensitiveData)
        assertTrue(initial.allowCaptureRead)
        assertTrue(initial.allowConfigRead)
        assertFalse(initial.allowAppControl)
        assertFalse(initial.allowConfigWrite)
        assertTrue(initial.token.startsWith("bbox_mcp_"))
        assertTrue(initial.maskedToken().contains("••••••••"))

        val rotated = store.rotateToken()
        assertNotEquals(initial.token, rotated.token)
        assertTrue(File(dir, "config.json").exists())
    }

    @Test
    fun protocolFiltersToolsByPermissionScopeAndAuditsCalls() = runBlocking {
        var config = McpConfig(allowAppControl = false, allowConfigWrite = false)
        val audit = McpAuditLog()
        val executor = FakeExecutor()
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { "sess-1" })

        val listDefault = protocol.handleRaw("""{"jsonrpc":"2.0","id":1,"method":"tools/list"}""", null)
        val defaultNames = listDefault.body!!.jsonObject["result"]!!.jsonObject["tools"]!!.jsonArray
            .map { it.jsonObject["name"]!!.jsonPrimitive.content }
            .toSet()
        assertTrue("get_app_status" in defaultNames)
        assertTrue("capture_query" in defaultNames)
        assertTrue("read_profile_config" in defaultNames)
        assertFalse("service_control" in defaultNames)
        assertFalse("patch_profile_config" in defaultNames)

        // Calling a disabled tool returns JSON-RPC permission error and records denied audit
        val denied = protocol.handleRaw(
            """{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"service_control","arguments":{"action":"stop"}}}""",
            null,
        )
        assertNotNull(denied.body!!.jsonObject["error"])
        assertEquals("denied", audit.snapshot().first().status)
        assertTrue(executor.calls.isEmpty())

        // Enabling allowAppControl exposes and allows the tool
        config = config.copy(allowAppControl = true)
        val allowed = protocol.handleRaw(
            """{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"service_control","arguments":{"action":"reload"}}}""",
            null,
        )
        assertEquals(false, allowed.body!!.jsonObject["result"]!!.jsonObject["isError"]!!.jsonPrimitive.content.toBoolean())
        assertEquals(listOf("service_control:reload"), executor.calls)
        assertEquals("ok", audit.snapshot().first().status)
    }

    @Test
    fun httpServerEnforcesLoopbackHostOriginAuthRateLimitAndChunkedMcp() {
        var config = McpConfig(port = 19080, allowAppControl = false, allowConfigWrite = false)
        val audit = McpAuditLog()
        val executor = FakeExecutor()
        lateinit var server: McpHttpServer
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { server.createSession() })
        server = McpHttpServer({ config }, protocol, audit)

        val port = server.start(0)
        try {
            // 1. DNS rebinding Host rejected
            val badHost = postMcp(port, """{"jsonrpc":"2.0","id":1,"method":"ping"}""", token = config.token, host = "evil.example.com")
            assertEquals(403, badHost.statusCode)

            // 2. Browser cross-origin Origin rejected
            val badOrigin = postMcp(port, """{"jsonrpc":"2.0","id":1,"method":"ping"}""", token = config.token, origin = "https://evil.example.com")
            assertEquals(403, badOrigin.statusCode)

            // 3. Query string token rejected
            val queryAttempt = postMcp(port, """{"jsonrpc":"2.0","id":1,"method":"ping"}""", token = config.token, path = "/mcp?token=abc")
            assertEquals(400, queryAttempt.statusCode)

            // 4. Valid initialize + chunked tool call
            val initResp = postMcp(
                port,
                """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"test-agent"}}}""",
                token = config.token,
            )
            assertEquals(200, initResp.statusCode)
            val sessionId = initResp.headers["mcp-session-id"]
            assertNotNull(sessionId)
            assertEquals(1, server.activeSessionCount())

            val chunkedCall = postMcp(
                port,
                """{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_app_status","arguments":{}}}""",
                token = config.token,
                chunked = true,
            )
            assertEquals(200, chunkedCall.statusCode)
            val parsedCall = Json.parseToJsonElement(chunkedCall.body).jsonObject
            assertTrue(parsedCall["result"]!!.jsonObject["content"]!!.jsonArray[0].jsonObject["text"]!!.jsonPrimitive.content.contains("Started"))

            // 5. Token rotation invalidates previous token and sessions
            val oldToken = config.token
            config = config.copy(token = McpConfig.generateToken())
            server.invalidateAllSessions()
            assertEquals(0, server.activeSessionCount())
            val staleAuth = postMcp(port, """{"jsonrpc":"2.0","id":3,"method":"ping"}""", token = oldToken)
            assertEquals(401, staleAuth.statusCode)

            // 6. Auth failure rate limiting triggers 429 after 10 failures
            repeat(9) {
                val resp = postMcp(port, """{"jsonrpc":"2.0","id":4,"method":"ping"}""", token = "wrong-token")
                assertEquals(401, resp.statusCode)
            }
            val limited = postMcp(port, """{"jsonrpc":"2.0","id":5,"method":"ping"}""", token = "wrong-token")
            assertEquals(429, limited.statusCode)
        } finally {
            server.close()
        }
    }

    @Test
    fun parseConfigJsonObjectStripsLocalNodesMarkerAndComments() {
        val emptyMarker = "// b-box-local-nodes: []\n{\"log\":{\"level\":\"info\"}}"
        val parsedEmpty = parseConfigJsonObject(emptyMarker)
        assertEquals("info", parsedEmpty["log"]!!.jsonObject["level"]!!.jsonPrimitive.content)

        val populatedMarker = "${0xFEFF.toChar()}// b-box-local-nodes: [\"WARP\", \"Local\"]\n/* header */\n{\"url\":\"https://example.com//keep\",\"route\":{\"final\":\"proxy\"}}"
        val parsedPopulated = parseConfigJsonObject(populatedMarker)
        assertEquals("https://example.com//keep", parsedPopulated["url"]!!.jsonPrimitive.content)
        assertEquals("proxy", parsedPopulated["route"]!!.jsonObject["final"]!!.jsonPrimitive.content)

        val nonObject = runCatching { parseConfigJsonObject("// b-box-local-nodes: []\n[1, 2]") }
        assertTrue(nonObject.exceptionOrNull() is IllegalArgumentException)
    }

    @Test
    fun httpServerHandlesTemplateUrlsInConfigReadFormatAndResourceRead() {
        val config = McpConfig(port = 19080, redactSensitiveData = true, allowConfigRead = true)
        val audit = McpAuditLog()
        val session = McpRedactor.PlaceholderSession()
        val profileJson = Json.parseToJsonElement(
            """
            {
              "log": {"output": "https://example.com/{tag}"},
              "route": {
                "rule_set": [
                  {"type": "remote", "tag": "private", "url": "https://user:secretPass@example.com/{tag}?access_token=tok123"}
                ]
              }
            }
            """.trimIndent(),
        ) as JsonObject
        val executor = object : FakeExecutor() {
            override suspend fun readProfileConfig(config: McpConfig, profileId: Long?, section: String?): JsonObject {
                val redacted = if (config.redactSensitiveData) {
                    McpRedactor.redactConfig(profileJson, session) as JsonObject
                } else {
                    profileJson
                }
                return buildJsonObject {
                    put("profileId", profileId ?: 1L)
                    put("revision", "rev-template")
                    put("redacted", config.redactSensitiveData)
                    put("config", redacted)
                }
            }

            override suspend fun formatConfig(config: McpConfig, content: String): JsonObject {
                val parsed = parseConfigJsonObject(content)
                val formatted = if (config.redactSensitiveData) {
                    McpRedactor.redactConfig(parsed).toString()
                } else {
                    parsed.toString()
                }
                return buildJsonObject {
                    put("formatted", formatted)
                    put("redacted", config.redactSensitiveData)
                }
            }
        }
        lateinit var server: McpHttpServer
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { server.createSession() })
        server = McpHttpServer({ config }, protocol, audit)

        val port = server.start(0)
        try {
            val formatResp = postMcp(
                port,
                """{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"format_config","arguments":{"content":"{\"log\":{\"output\":\"https://example.com/{tag}\"}}"}}}""",
                token = config.token,
            )
            assertEquals(200, formatResp.statusCode)
            val formatResult = Json.parseToJsonElement(formatResp.body).jsonObject["result"]!!.jsonObject
            assertEquals(false, formatResult["isError"]!!.jsonPrimitive.content.toBoolean())
            assertTrue(formatResult["content"]!!.jsonArray[0].jsonObject["text"]!!.jsonPrimitive.content.contains("https://example.com/{tag}"))

            val readResp = postMcp(
                port,
                """{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_profile_config","arguments":{"profileId":1}}}""",
                token = config.token,
            )
            assertEquals(200, readResp.statusCode)
            val readResult = Json.parseToJsonElement(readResp.body).jsonObject["result"]!!.jsonObject
            assertEquals(false, readResult["isError"]!!.jsonPrimitive.content.toBoolean())
            val readText = readResult["content"]!!.jsonArray[0].jsonObject["text"]!!.jsonPrimitive.content
            assertTrue(readText.contains("https://example.com/{tag}"))
            assertTrue(readText.contains("<<REDACTED:"))
            assertFalse(readText.contains("secretPass"))
            assertFalse(readText.contains("tok123"))

            val resourceResp = postMcp(
                port,
                """{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"bbox://profile/selected/config"}}""",
                token = config.token,
            )
            assertEquals(200, resourceResp.statusCode)
            val resourceText = Json.parseToJsonElement(resourceResp.body)
                .jsonObject["result"]!!
                .jsonObject["contents"]!!
                .jsonArray[0]
                .jsonObject["text"]!!
                .jsonPrimitive
                .content
            assertTrue(resourceText.contains("https://example.com/{tag}"))
            assertFalse(resourceText.contains("secretPass"))
            assertFalse(resourceText.contains("tok123"))
        } finally {
            server.close()
        }
    }

    @Test
    fun httpServerReturnsStructuredErrorsInsteadOfDroppingConnection() {
        val config = McpConfig(port = 19080)
        val audit = McpAuditLog()
        val executor = object : FakeExecutor() {
            override suspend fun getAppStatus(config: McpConfig): JsonObject {
                throw StackOverflowError("simulated recursion")
            }
        }
        lateinit var server: McpHttpServer
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { server.createSession() })
        server = McpHttpServer({ config }, protocol, audit)

        val port = server.start(0)
        try {
            val badJsonrpc = postMcp(
                port,
                """{"jsonrpc":{},"id":1,"method":"ping"}""",
                token = config.token,
            )
            assertEquals(200, badJsonrpc.statusCode)
            assertEquals(-32600, Json.parseToJsonElement(badJsonrpc.body).jsonObject["error"]!!.jsonObject["code"]!!.jsonPrimitive.content.toInt())

            val badToolName = postMcp(
                port,
                """{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":{}}}""",
                token = config.token,
            )
            assertEquals(200, badToolName.statusCode)
            assertEquals(-32602, Json.parseToJsonElement(badToolName.body).jsonObject["error"]!!.jsonObject["code"]!!.jsonPrimitive.content.toInt())

            val overflowResp = postMcp(
                port,
                """{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_app_status","arguments":{}}}""",
                token = config.token,
            )
            assertEquals(500, overflowResp.statusCode)
            assertTrue(overflowResp.body.contains("Internal server error"))

            val followUpPing = postMcp(
                port,
                """{"jsonrpc":"2.0","id":4,"method":"ping"}""",
                token = config.token,
            )
            assertEquals(200, followUpPing.statusCode)
        } finally {
            server.close()
        }
    }

    @Test
    fun captureQuerySchemaAndFilterNormalizationUseFinishedInsteadOfClosed() = runBlocking {
        val config = McpConfig(allowCaptureRead = true)
        val protocol = McpProtocol("1.0.5", { config }, FakeExecutor(), McpAuditLog(), { "sess-1" })
        val reply = protocol.handleRaw("""{"jsonrpc":"2.0","id":1,"method":"tools/list"}""", null)
        val tools = reply.body!!.jsonObject["result"]!!.jsonObject["tools"]!!.jsonArray
        val captureQueryTool = tools.first { it.jsonObject["name"]!!.jsonPrimitive.content == "capture_query" }.jsonObject
        val filterEnum = captureQueryTool["inputSchema"]!!
            .jsonObject["properties"]!!
            .jsonObject["filter"]!!
            .jsonObject["enum"]!!
            .jsonArray
            .map { it.jsonPrimitive.content }

        assertEquals(listOf("All", "Active", "Captured", "Finished"), filterEnum)
        assertEquals("Finished", normalizeCaptureFilter("Finished"))
        assertEquals("Finished", normalizeCaptureFilter("finished"))
        assertEquals("Finished", normalizeCaptureFilter("Closed"))
        assertEquals("Finished", normalizeCaptureFilter("closed"))
        assertEquals("All", normalizeCaptureFilter(""))
    }

    @Test
    fun canonicalizeRouteRuleStripsImplicitSingBoxDefaultsForDeduplication() {
        val minimal = Json.parseToJsonElement(
            """{"domain_suffix":["example.org"],"outbound":"proxy"}""",
        ) as JsonObject
        val explicitDefaults = Json.parseToJsonElement(
            """{"type":"default","action":"route","domain_suffix":["example.org"],"outbound":"proxy"}""",
        ) as JsonObject
        assertEquals(canonicalizeRouteRule(minimal), canonicalizeRouteRule(explicitDefaults))

        val logicalMinimal = Json.parseToJsonElement(
            """{"type":"logical","mode":"and","rules":[{"domain":["a.example"]}],"outbound":"direct"}""",
        ) as JsonObject
        val logicalExplicit = Json.parseToJsonElement(
            """{"type":"logical","action":"route","mode":"and","rules":[{"type":"default","action":"route","domain":["a.example"]}],"outbound":"direct"}""",
        ) as JsonObject
        assertEquals(canonicalizeRouteRule(logicalMinimal), canonicalizeRouteRule(logicalExplicit))

        val rejectRule = Json.parseToJsonElement(
            """{"domain_suffix":["ads.example"],"action":"reject"}""",
        ) as JsonObject
        assertEquals("reject", canonicalizeRouteRule(rejectRule)["action"]!!.jsonPrimitive.content)
    }

    @Test
    fun protocolAndHttpServerSupportJsonRpcBatchRequests() = runBlocking {
        val config = McpConfig(port = 19080)
        val audit = McpAuditLog()
        val executor = FakeExecutor()
        lateinit var server: McpHttpServer
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { server.createSession() })
        server = McpHttpServer({ config }, protocol, audit)

        // Empty batch returns -32600 Invalid Request
        val emptyBatch = protocol.handleRaw("[]", null)
        assertEquals(200, emptyBatch.statusCode)
        assertEquals(-32600, emptyBatch.body!!.jsonObject["error"]!!.jsonObject["code"]!!.jsonPrimitive.content.toInt())

        // Notification-only batch returns 202 with no body
        val notificationsOnly = protocol.handleRaw(
            """[{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","method":"notifications/cancelled"}]""",
            null,
        )
        assertEquals(202, notificationsOnly.statusCode)
        assertEquals(null, notificationsOnly.body)

        // Oversized batch returns -32600 Invalid Request
        val oversized = (1..65).joinToString(",", prefix = "[", postfix = "]") {
            """{"jsonrpc":"2.0","id":$it,"method":"ping"}"""
        }
        val oversizedReply = protocol.handleRaw(oversized, null)
        assertEquals(200, oversizedReply.statusCode)
        assertEquals(-32600, oversizedReply.body!!.jsonObject["error"]!!.jsonObject["code"]!!.jsonPrimitive.content.toInt())

        val port = server.start(0)
        try {
            val mixedBatch = postMcp(
                port,
                """[
                    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"batch-agent"}}},
                    {"jsonrpc":"2.0","method":"notifications/initialized"},
                    {"jsonrpc":"2.0","id":2,"method":"ping"},
                    123
                ]""",
                token = config.token,
            )
            assertEquals(200, mixedBatch.statusCode)
            assertNotNull(mixedBatch.headers["mcp-session-id"])
            val responses = Json.parseToJsonElement(mixedBatch.body).jsonArray
            assertEquals(3, responses.size)
            assertEquals(1, responses[0].jsonObject["id"]!!.jsonPrimitive.content.toInt())
            assertEquals("2025-03-26", responses[0].jsonObject["result"]!!.jsonObject["protocolVersion"]!!.jsonPrimitive.content)
            assertEquals(2, responses[1].jsonObject["id"]!!.jsonPrimitive.content.toInt())
            assertEquals(-32600, responses[2].jsonObject["error"]!!.jsonObject["code"]!!.jsonPrimitive.content.toInt())

            val httpNotifBatch = postMcp(
                port,
                """[{"jsonrpc":"2.0","method":"notifications/initialized"}]""",
                token = config.token,
            )
            assertEquals(202, httpNotifBatch.statusCode)
            assertEquals("", httpNotifBatch.body)
        } finally {
            server.close()
        }
    }

    @Test
    fun httpServerRebindPreservesPreviousListenerOnBindOrPersistenceFailure() {
        val config = McpConfig(port = 19080)
        val audit = McpAuditLog()
        val executor = FakeExecutor()
        lateinit var server: McpHttpServer
        val protocol = McpProtocol("1.0.5", { config }, executor, audit, { server.createSession() })
        server = McpHttpServer({ config }, protocol, audit)

        val initialPort = server.start(0)
        val blocker = ServerSocket(0, 1, InetAddress.getByName(McpConfig.LOOPBACK_HOST))
        try {
            // 1. Attempting to rebind to an occupied port fails without stopping the existing listener
            var persisted = false
            val bindError = runCatching {
                server.rebind(blocker.localPort) { persisted = true }
            }.exceptionOrNull()
            assertNotNull(bindError)
            assertFalse(persisted)
            assertTrue(server.isRunning)
            assertEquals(initialPort, server.boundPort)
            assertEquals(200, postMcp(initialPort, """{"jsonrpc":"2.0","id":1,"method":"ping"}""", token = config.token).statusCode)

            // 2. If onBound persistence throws, the new socket is closed and the previous listener keeps serving
            val persistError = runCatching {
                server.rebind(0) { throw IllegalStateException("disk full") }
            }.exceptionOrNull()
            assertTrue(persistError is IllegalStateException)
            assertTrue(server.isRunning)
            assertEquals(initialPort, server.boundPort)
            assertEquals(200, postMcp(initialPort, """{"jsonrpc":"2.0","id":2,"method":"ping"}""", token = config.token).statusCode)

            // 3. Rebinding to a free port succeeds and serves on the new port
            var committedPort = 0
            val newPort = server.rebind(0) { committedPort = it }
            assertNotEquals(initialPort, newPort)
            assertEquals(newPort, committedPort)
            assertEquals(newPort, server.boundPort)
            assertEquals(200, postMcp(newPort, """{"jsonrpc":"2.0","id":3,"method":"ping"}""", token = config.token).statusCode)
        } finally {
            runCatching { blocker.close() }
            server.close()
        }
    }
}
