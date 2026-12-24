package io.nekohasekai.sfa.mcp

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

class McpRedactorTest {
    private val sampleConfigJson = """
        {
          "log": {"level": "info"},
          "outbounds": [
            {
              "type": "vless",
              "tag": "proxy-1",
              "server": "edge.example.com",
              "server_port": 443,
              "uuid": "11111111-2222-3333-4444-555555555555",
              "encryption": "mlkem768x25519plus.native.0rtt.superSecretClientKey"
            },
            {
              "type": "shadowsocks",
              "tag": "ss-1",
              "server": "ss.example.com",
              "server_port": 8388,
              "method": "2022-blake3-aes-128-gcm",
              "password": "my-ss-secret-password"
            },
            {"type": "direct", "tag": "direct"}
          ],
          "endpoints": [
            {
              "type": "wireguard",
              "tag": "wg-1",
              "private_key": "WG_PRIVATE_KEY_SECRET_VALUE",
              "peers": [
                {
                  "address": "162.159.192.1",
                  "port": 2408,
                  "public_key": "WG_PUBLIC_KEY_OK",
                  "pre_shared_key": "WG_PSK_SECRET"
                }
              ]
            }
          ],
          "route": {
            "rules": [
              {"action": "sniff"},
              {"domain_suffix": ["example.org"], "outbound": "proxy-1"}
            ]
          },
          "experimental": {
            "clash_api": {
              "external_controller": "127.0.0.1:9090",
              "secret": "clash-api-secret-token"
            }
          }
        }
    """.trimIndent()

    @Test
    fun redactsConfigSecretsAndPreservesStructuralFields() {
        val original = Json.parseToJsonElement(sampleConfigJson) as JsonObject
        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(original, session) as JsonObject
        val serialized = redacted.toString()

        assertFalse(serialized.contains("11111111-2222-3333-4444-555555555555"))
        assertFalse(serialized.contains("superSecretClientKey"))
        assertFalse(serialized.contains("my-ss-secret-password"))
        assertFalse(serialized.contains("WG_PRIVATE_KEY_SECRET_VALUE"))
        assertFalse(serialized.contains("WG_PSK_SECRET"))
        assertFalse(serialized.contains("clash-api-secret-token"))

        // Structural non-secret fields remain intact for debugging & analysis
        assertTrue(serialized.contains("edge.example.com"))
        assertTrue(serialized.contains("2022-blake3-aes-128-gcm"))
        assertTrue(serialized.contains("WG_PUBLIC_KEY_OK"))
        assertTrue(serialized.contains("example.org"))
        assertTrue(serialized.contains("<<REDACTED:"))
    }

    @Test
    fun restoresUntouchedPlaceholdersAfterNonSecretPatch() {
        val original = Json.parseToJsonElement(sampleConfigJson) as JsonObject
        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(original, session) as JsonObject

        // AI agent edits log level using the redacted copy
        val patch = buildJsonObject {
            put("log", buildJsonObject { put("level", "debug") })
        }
        val patchedRedacted = applyJsonMergePatch(redacted, patch) as JsonObject
        val restored = McpRedactor.restoreConfigPlaceholders(patchedRedacted, original, session) as JsonObject

        assertEquals("debug", restored["log"]!!.jsonObject["level"]!!.jsonPrimitive.content)
        val outbounds = restored["outbounds"]!!.jsonArray
        assertEquals("11111111-2222-3333-4444-555555555555", outbounds[0].jsonObject["uuid"]!!.jsonPrimitive.content)
        assertEquals("my-ss-secret-password", outbounds[1].jsonObject["password"]!!.jsonPrimitive.content)
        assertEquals(
            "clash-api-secret-token",
            restored["experimental"]!!.jsonObject["clash_api"]!!.jsonObject["secret"]!!.jsonPrimitive.content,
        )
    }

    @Test
    fun blocksPlaceholderRelocationExfiltrationAttack() {
        val original = Json.parseToJsonElement(sampleConfigJson) as JsonObject
        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(original, session) as JsonObject
        val stolenPlaceholder = redacted["outbounds"]!!.jsonArray[1].jsonObject["password"]!!.jsonPrimitive.content

        // Attacker tries to copy the secret placeholder into a non-secret route rule domain
        val poisoned = applyJsonMergePatch(
            redacted,
            buildJsonObject {
                put(
                    "route",
                    buildJsonObject {
                        put(
                            "rules",
                            buildJsonArray {
                                add(
                                    buildJsonObject {
                                        put("domain", buildJsonArray { add(JsonPrimitive(stolenPlaceholder)) })
                                        put("outbound", "direct")
                                    },
                                )
                            },
                        )
                    },
                )
            },
        )

        val error = runCatching {
            McpRedactor.restoreConfigPlaceholders(poisoned, original, session)
        }.exceptionOrNull()
        assertTrue(error is IllegalArgumentException)
        assertTrue(error!!.message!!.contains("cannot be moved"))
    }

    @Test
    fun blocksScriptInjectionAndDisallowedPathsOnConfigWrite() {
        val original = Json.parseToJsonElement(sampleConfigJson) as JsonObject

        val withScripts = applyJsonMergePatch(
            original,
            buildJsonObject {
                put(
                    "experimental",
                    buildJsonObject {
                        put("scripts", buildJsonObject { put("enabled", true) })
                    },
                )
            },
        ) as JsonObject
        val scriptError = runCatching {
            McpRedactor.validateConfigWriteBoundaries(withScripts, original)
        }.exceptionOrNull()
        assertTrue(scriptError is IllegalArgumentException)
        assertTrue(scriptError!!.message!!.contains("experimental.scripts"))

        val withTraversal = applyJsonMergePatch(
            original,
            buildJsonObject {
                put(
                    "route",
                    buildJsonObject {
                        put(
                            "rule_set",
                            buildJsonArray {
                                add(
                                    buildJsonObject {
                                        put("type", "local")
                                        put("tag", "leak")
                                        put("path", "../../no_backup/mcp/config.json")
                                    },
                                )
                            },
                        )
                    },
                )
            },
        ) as JsonObject
        val pathError = runCatching {
            McpRedactor.validateConfigWriteBoundaries(withTraversal, original)
        }.exceptionOrNull()
        assertTrue(pathError is IllegalArgumentException)
        assertTrue(pathError!!.message!!.contains("Disallowed file path"))
    }

    @Test
    fun redactsCaptureHeadersUrlsAndBodiesWhileKeepingBenignMetadata() {
        val detail = Json.parseToJsonElement(
            """
            {
              "id": "req-1",
              "url": "https://user:pass123@api.example.com/v1/profile?access_token=tok_abc&page=2",
              "request": {
                "method": "POST",
                "url": "https://user:pass123@api.example.com/v1/profile?access_token=tok_abc&page=2",
                "headers": [
                  {"name": "Host", "value": "api.example.com"},
                  {"name": "Authorization", "value": "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NSJ9.signature123"},
                  {"name": "Cookie", "value": "session_id=secretcookie"},
                  {"name": "X-API-Key", "value": "sk-live-1234567890abcdef1234"},
                  {"name": "Content-Type", "value": "application/json"},
                  {"name": "Access-Control-Allow-Origin", "value": "https://app.example.com"}
                ]
              },
              "response": {
                "status": 200,
                "headers": [
                  {"name": "Set-Cookie", "value": "sid=xyz; HttpOnly"},
                  {"name": "Content-Type", "value": "application/json"}
                ]
              },
              "requestPreview": {
                "encoding": "utf8",
                "text": "{\"username\":\"alice\",\"password\":\"hunter2\",\"token\":\"tok-secret\"}"
              },
              "responsePreview": {
                "encoding": "base64",
                "text": "${Base64.getEncoder().encodeToString(byteArrayOf(0, 1, 2, 3, 4, 5, 6, 7))}"
              }
            }
            """.trimIndent(),
        ) as JsonObject

        val redacted = McpRedactor.redactCaptureDetail(detail)
        val out = redacted.toString()

        assertFalse(out.contains("pass123"))
        assertFalse(out.contains("tok_abc"))
        assertFalse(out.contains("eyJhbGciOiJIUzI1NiJ9"))
        assertFalse(out.contains("secretcookie"))
        assertFalse(out.contains("sk-live-1234567890abcdef1234"))
        assertFalse(out.contains("sid=xyz"))
        assertFalse(out.contains("hunter2"))
        assertFalse(out.contains("tok-secret"))

        // Benign headers & fields preserved
        assertTrue(out.contains("page=2"))
        assertTrue(out.contains("api.example.com"))
        assertTrue(out.contains("application/json"))
        assertTrue(out.contains("https://app.example.com"))
        assertTrue(out.contains("alice"))
        assertTrue(out.contains("binary payload: 8 bytes"))
    }

    @Test
    fun redactsSubscriptionUrlsAndLogSecrets() {
        assertEquals(
            "https://sub.example.com/[REDACTED]",
            McpRedactor.redactSubscriptionUrl("https://sub.example.com/api/v1/subscribe/my-secret-uuid?token=xyz"),
        )

        val logLine = "outbound failed: Authorization: Bearer superSecretBearerToken123 key=sk-proj-1234567890abcdefghij " +
            "url=https://u:p@host.test/cb?api_key=999999"
        val redacted = McpRedactor.redactText(logLine)
        assertFalse(redacted.contains("superSecretBearerToken123"))
        assertFalse(redacted.contains("sk-proj-1234567890abcdefghij"))
        assertFalse(redacted.contains("u:p@"))
        assertFalse(redacted.contains("999999"))
        assertNotEquals(logLine, redacted)
    }

    @Test
    fun handlesTemplateAndNonRfcUrlsWithoutStackOverflowWhileRedactingSecrets() {
        assertEquals("https://example.com/{tag}", McpRedactor.redactUrl("https://example.com/{tag}"))
        assertEquals(
            "https://example.com/path[0]/100%|a^b",
            McpRedactor.redactUrl("https://example.com/path[0]/100%|a^b"),
        )
        assertEquals(
            "https://[REDACTED]@example.com/{tag}?access_token=[REDACTED]&page=2#[REDACTED]",
            McpRedactor.redactUrl("https://user:secretPass@example.com/{tag}?access_token=tok123&page=2#fragSecret"),
        )
        assertEquals(
            "https://example.com/{tag}?code=[REDACTED]&name={name}",
            McpRedactor.redactUrl("https://example.com/{tag}?code=myCode&name={name}"),
        )
        assertEquals(
            "https://example.com/v1/[REDACTED]",
            McpRedactor.redactUrl("https://example.com/v1/sk-live-1234567890abcdef1234"),
        )
        assertEquals(
            "/api/{id}?code=[REDACTED]&page=1#[REDACTED]",
            McpRedactor.redactUrl("/api/{id}?code=myCode&page=1#frag"),
        )
        assertEquals(
            "/redirect?next=https://example.com/{tag}&token=[REDACTED]",
            McpRedactor.redactUrl("/redirect?next=https://example.com/{tag}&token=abc123"),
        )
        assertEquals(
            "https://example.com/{tag} password=[REDACTED]",
            McpRedactor.redactUrl("https://example.com/{tag} password=secret123"),
        )

        val logLine = "fetch https://user:secret@example.com/{tag}?api_key=999 failed"
        val redactedLog = McpRedactor.redactText(logLine)
        assertFalse(redactedLog.contains("secret"))
        assertFalse(redactedLog.contains("999"))
        assertTrue(redactedLog.contains("https://[REDACTED]@example.com/{tag}?api_key=[REDACTED]"))
    }

    @Test
    fun redactsConfigWithTemplateUrlsAndPreservesPlaceholderRoundTrip() {
        val config = Json.parseToJsonElement(
            """
            {
              "log": {"output": "https://example.com/{tag}"},
              "route": {
                "rule_set": [
                  {
                    "type": "remote",
                    "tag": "geo",
                    "url": "https://cdn.example.com/rules/{tag}.srs"
                  },
                  {
                    "type": "remote",
                    "tag": "private",
                    "url": "https://user:pass@cdn.example.com/{tag}?token=myToken#sec"
                  }
                ]
              }
            }
            """.trimIndent(),
        ) as JsonObject

        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(config, session) as JsonObject
        val serialized = redacted.toString()

        assertEquals("https://example.com/{tag}", redacted["log"]!!.jsonObject["output"]!!.jsonPrimitive.content)
        val ruleSets = redacted["route"]!!.jsonObject["rule_set"]!!.jsonArray
        assertEquals(
            "https://cdn.example.com/rules/{tag}.srs",
            ruleSets[0].jsonObject["url"]!!.jsonPrimitive.content,
        )
        assertTrue(ruleSets[1].jsonObject["url"]!!.jsonPrimitive.content.startsWith("<<REDACTED:"))
        assertFalse(serialized.contains("user:pass"))
        assertFalse(serialized.contains("myToken"))
        assertFalse(serialized.contains("#sec"))

        val restored = McpRedactor.restoreConfigPlaceholders(redacted, config, session) as JsonObject
        assertEquals(
            "https://user:pass@cdn.example.com/{tag}?token=myToken#sec",
            restored["route"]!!.jsonObject["rule_set"]!!.jsonArray[1].jsonObject["url"]!!.jsonPrimitive.content,
        )
    }

    @Test
    fun statelessRedactionPreservesPlaceholdersForFormatConfigRoundTrip() {
        val original = Json.parseToJsonElement(sampleConfigJson) as JsonObject
        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(original, session) as JsonObject

        // Simulate format_config running stateless redaction on an already-redacted config
        val withNewSecret = applyJsonMergePatch(
            redacted,
            buildJsonObject {
                put(
                    "experimental",
                    buildJsonObject {
                        put(
                            "clash_api",
                            buildJsonObject {
                                put("external_controller", "127.0.0.1:9091")
                            },
                        )
                    },
                )
            },
        ) as JsonObject
        val formattedRedacted = McpRedactor.redactConfig(withNewSecret) as JsonObject

        // Existing placeholders must survive stateless redaction intact (not turned into "[REDACTED]")
        val originalPasswordPlaceholder = redacted["outbounds"]!!.jsonArray[1].jsonObject["password"]!!.jsonPrimitive.content
        val afterFormatPassword = formattedRedacted["outbounds"]!!.jsonArray[1].jsonObject["password"]!!.jsonPrimitive.content
        assertEquals(originalPasswordPlaceholder, afterFormatPassword)

        val restored = McpRedactor.restoreConfigPlaceholders(formattedRedacted, original, session) as JsonObject
        assertEquals(
            "my-ss-secret-password",
            restored["outbounds"]!!.jsonArray[1].jsonObject["password"]!!.jsonPrimitive.content,
        )
        assertEquals(
            "clash-api-secret-token",
            restored["experimental"]!!.jsonObject["clash_api"]!!.jsonObject["secret"]!!.jsonPrimitive.content,
        )
        assertEquals(
            "127.0.0.1:9091",
            restored["experimental"]!!.jsonObject["clash_api"]!!.jsonObject["external_controller"]!!.jsonPrimitive.content,
        )

        // Plaintext secrets added to a stateless format_config call are still redacted
        val plaintextConfig = Json.parseToJsonElement(
            """{"outbounds":[{"type":"shadowsocks","tag":"ss","password":"fresh-plain-secret"}]}""",
        ) as JsonObject
        val stateless = McpRedactor.redactConfig(plaintextConfig) as JsonObject
        assertEquals(
            McpRedactor.REDACTED,
            stateless["outbounds"]!!.jsonArray[0].jsonObject["password"]!!.jsonPrimitive.content,
        )
    }

    @Test
    fun handlesMultiTagRuleSetArrayWithoutCrashingAndPreservesRoundTrip() {
        val config = Json.parseToJsonElement(
            """
            {
              "route": {
                "rule_set": [
                  {
                    "type": "remote",
                    "tag": ["geoip-cn", "geosite-cn"],
                    "url": "https://user:topsecret@rules.example.com/cn.srs?token=abc123"
                  },
                  {
                    "type": "remote",
                    "tag": "single-tag",
                    "url": "https://rules.example.com/public.srs"
                  }
                ]
              }
            }
            """.trimIndent(),
        ) as JsonObject

        val session = McpRedactor.PlaceholderSession()
        val redacted = McpRedactor.redactConfig(config, session) as JsonObject
        val multiRuleSet = redacted["route"]!!.jsonObject["rule_set"]!!.jsonArray[0].jsonObject
        val placeholder = multiRuleSet["url"]!!.jsonPrimitive.content
        assertTrue(placeholder.startsWith("<<REDACTED:"))
        assertFalse(redacted.toString().contains("topsecret"))
        assertFalse(redacted.toString().contains("abc123"))

        val restored = McpRedactor.restoreConfigPlaceholders(redacted, config, session) as JsonObject
        assertEquals(
            "https://user:topsecret@rules.example.com/cn.srs?token=abc123",
            restored["route"]!!.jsonObject["rule_set"]!!.jsonArray[0].jsonObject["url"]!!.jsonPrimitive.content,
        )
    }

    @Test
    fun updatesCapturePreviewEncodingFromBase64ToTextAfterDecodingOrRedacting() {
        val jsonBody = """{"user":"alice","token":"secret-tok-123"}"""
        val textPreview = buildJsonObject {
            put("encoding", "base64")
            put("text", Base64.getEncoder().encodeToString(jsonBody.toByteArray(Charsets.UTF_8)))
            put(
                "message",
                buildJsonObject {
                    put(
                        "headers",
                        buildJsonArray {
                            add(buildJsonObject { put("name", "Content-Type"); put("value", "application/json") })
                        },
                    )
                },
            )
        }
        val redactedText = McpRedactor.redactCapturePreview(textPreview)
        assertEquals("text", redactedText["encoding"]!!.jsonPrimitive.content)
        val decodedText = redactedText["text"]!!.jsonPrimitive.content
        assertTrue(decodedText.contains("alice"))
        assertFalse(decodedText.contains("secret-tok-123"))
        assertTrue(decodedText.contains(McpRedactor.REDACTED))

        val binaryPreview = buildJsonObject {
            put("encoding", "base64")
            put("text", Base64.getEncoder().encodeToString(byteArrayOf(0, 1, 2, 3, 4, 5)))
        }
        val redactedBinary = McpRedactor.redactCapturePreview(binaryPreview)
        assertEquals("text", redactedBinary["encoding"]!!.jsonPrimitive.content)
        assertTrue(redactedBinary["text"]!!.jsonPrimitive.content.contains("binary payload: 6 bytes"))

        val emptyPreview = buildJsonObject {
            put("encoding", "base64")
            put("text", "")
        }
        val redactedEmpty = McpRedactor.redactCapturePreview(emptyPreview)
        assertEquals("base64", redactedEmpty["encoding"]!!.jsonPrimitive.content)
    }

    @Test
    fun placeholderSessionDeduplicatesAndEnforcesLruAndTtlBounds() {
        var clock = 1_000L
        val session = McpRedactor.PlaceholderSession(
            maxEntries = 2,
            ttlMs = 10_000L,
            now = { clock },
        )

        val tokenA1 = session.register("$.outbounds[0].password", "password", JsonPrimitive("secret-a"))
        val tokenA2 = session.register("$.outbounds[0].password", "password", JsonPrimitive("secret-a"))
        assertEquals(tokenA1, tokenA2)
        assertEquals(1, session.size())

        val tokenB = session.register("$.outbounds[1].password", "password", JsonPrimitive("secret-b"))
        assertEquals(2, session.size())

        // Touch A so B becomes least-recently-used
        clock += 1_000L
        assertEquals(JsonPrimitive("secret-a"), session.lookup(tokenA1)?.original)

        // Adding C evicts B (LRU), keeping A and C
        val tokenC = session.register("$.outbounds[2].password", "password", JsonPrimitive("secret-c"))
        assertEquals(2, session.size())
        assertEquals(null, session.lookup(tokenB))
        assertEquals(JsonPrimitive("secret-a"), session.lookup(tokenA1)?.original)
        assertEquals(JsonPrimitive("secret-c"), session.lookup(tokenC)?.original)

        // Advancing clock past TTL expires all entries
        clock += 10_000L
        assertEquals(0, session.size())
        assertEquals(null, session.lookup(tokenA1))
        assertEquals(null, session.lookup(tokenC))
    }
}
