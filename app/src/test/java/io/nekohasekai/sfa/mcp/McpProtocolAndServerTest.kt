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
import java.net.Socket

class McpProtocolAndServerTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeExecutor : McpToolExecutor {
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
}
