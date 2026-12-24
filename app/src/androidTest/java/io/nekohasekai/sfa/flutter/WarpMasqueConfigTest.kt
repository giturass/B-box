package io.nekohasekai.sfa.flutter

import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class WarpMasqueConfigTest {
    private fun account(): JSONObject = JSONObject(warpRegistrationTestAccount()).put("tag", "warp")

    private fun stringList(obj: JSONObject, key: String): List<String> = when (val value = obj.opt(key)) {
        is JSONArray -> (0 until value.length()).map { value.getString(it) }
        is String -> listOf(value)
        else -> emptyList()
    }

    private fun configuration(account: JSONObject): String = JSONObject()
        .put("endpoints", JSONArray().put(account))
        .put("outbounds", JSONArray().put(JSONObject().put("type", "selector").put("tag", "proxy").put("outbounds", JSONArray().put("warp"))))
        .put("route", JSONObject().put("final", "proxy")).toString()

    @Test fun http2AndHttp3UseUpstreamMasqueClientEndpoint() {
        for (version in listOf(0, 2, 3)) {
            val account = account()
                .put("version", version)
                .put("disable_version_fallback", version == 2)
            val content = configuration(account)
            checkConfig(content)
            val formatted = formatConfig(content)
            checkConfig(formatted)
            val endpoint = JSONObject(formatted).getJSONArray("endpoints").getJSONObject(0)
            assertEquals("masque-client", endpoint.getString("type"))
            assertEquals("cf-connect-ip", endpoint.getString("protocol"))
            assertEquals("plain", endpoint.getString("http2_connect_mode"))
            assertTrue(endpoint.getBoolean("disable_capsule_context_id"))
            assertFalse(endpoint.has("capsule_include_context_id"))
            assertEquals(version, endpoint.optInt("version"))
            assertEquals(version == 2, endpoint.optBoolean("disable_version_fallback"))
            assertEquals(stringList(account, "address"), stringList(endpoint, "address"))
            val tls = endpoint.getJSONObject("tls")
            assertEquals("consumer-masque.cloudflareclient.com", tls.getString("server_name"))
            assertEquals(
                stringList(account.getJSONObject("tls"), "certificate_public_key_sha256"),
                stringList(tls, "certificate_public_key_sha256"),
            )
            assertEquals(warpTestClientKey(account), warpTestClientKey(endpoint))
        }
    }

    @Test fun retiredCustomMasqueOutboundAndMalformedOptionsFailValidation() {
        val legacyOutbound = JSONObject()
            .put("outbounds", JSONArray().put(JSONObject().put("type", "masque").put("tag", "warp").put("server", "127.0.0.1").put("server_port", 443)))
            .put("route", JSONObject().put("final", "warp")).toString()
        assertTrue("Retired custom masque outbound was accepted by libbox", runCatching { checkConfig(legacyOutbound) }.isFailure)

        for ((field, value) in listOf(
            "http2_connect_mode" to "invalid",
            "version" to 4,
            "address" to JSONArray().put("not-a-prefix"),
            "tls" to JSONObject().put("enabled", true).put("client_key", JSONArray().put("invalid")),
        )) {
            val account = account().put("version", 2).put(field, value)
            assertTrue("Invalid $field was accepted by libbox", runCatching { checkConfig(configuration(account)) }.isFailure)
        }
    }
}
