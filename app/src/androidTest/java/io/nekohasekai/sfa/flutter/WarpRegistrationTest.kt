package io.nekohasekai.sfa.flutter

import android.util.Base64
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.ProfileContent
import io.nekohasekai.sfa.database.ProfileManager
import io.nekohasekai.sfa.database.RemoteServer
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.utils.CommandTarget
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.ECGenParameterSpec

@RunWith(AndroidJUnit4::class)
class WarpRegistrationTest {
    private fun outbounds(content: String): List<JSONObject> {
        val rows = JSONObject(Libbox.formatConfig(content).value).getJSONArray("outbounds")
        return (0 until rows.length()).map { rows.getJSONObject(it) }
    }

    private fun endpoints(content: String): List<JSONObject> {
        val rows = JSONObject(Libbox.formatConfig(content).value).optJSONArray("endpoints") ?: JSONArray()
        return (0 until rows.length()).map { rows.getJSONObject(it) }
    }

    private fun strings(rows: JSONArray): List<String> = (0 until rows.length()).map { rows.getString(it) }

    private fun localTags(content: String): List<String> {
        val prefix = "// b-box-local-nodes: "
        val header = content.trimStart().substringBefore('\n')
        assertTrue("Registered account is missing its local node marker", header.startsWith(prefix))
        return strings(JSONArray(header.removePrefix(prefix)))
    }

    @Test fun registrationWritesTheSelectedFileAndSubscriptionUpdatesPreserveItsCredentials() = withProfiles { profiles, id, other ->
        val original = """{"dns":{"servers":[{"type":"local","tag":"local"}]},"outbounds":[{"type":"direct","tag":"WARP"}],"route":{"final":"WARP"}}"""
        profiles.writeContent(id, original, ProfileContent.revision(profiles.read(id)))
        val persistence = BoxWarpProfiles { assertEquals(Status.Stopped, BoxService.currentStatus) }
        val node = warpRegistrationTestAccount()
        var registrations = 0
        val warp = BoxWarp(persistence::prepare, persistence::commit,
            registerNode = { _, _, _, registered -> registrations++; registered(node) })
        try {
            val result = warp.register("selected-file", id, ProfileContent.revision(profiles.read(id)), "WARP", "http3")
            assertEquals("WARP 2", result["tag"])
            assertEquals(id, result["profileId"])
            assertEquals(1, (result["added"] as Number).toInt())
            assertEquals(1, registrations)
            assertEquals("{}", profiles.read(other))
            val saved = profiles.read(id)
            Libbox.checkConfig(saved)
            val current = JSONObject(Libbox.formatConfig(saved).value)
            val previous = JSONObject(Libbox.formatConfig(original).value)
            assertEquals(previous.getJSONObject("dns").toString(), current.getJSONObject("dns").toString())
            assertEquals(previous.getJSONObject("route").toString(), current.getJSONObject("route").toString())
            val credentials = warpTestClientKey(JSONObject(node))
            assertEquals(credentials, warpTestClientKey(endpoints(saved).single { it.getString("type") == "masque-client" }))
            var subscription = """[{"type":"socks","tag":"upstream","server":"127.0.0.1","server_port":1080}]"""
            val sources = BoxNodeSubscriptions(download = { subscription }) { assertEquals(Status.Stopped, BoxService.currentStatus) }
            val imported = sources.importSubscription(mapOf("profileId" to id, "profileRevision" to ProfileContent.revision(saved),
                "name" to "WARP preservation fixture", "url" to "https://fixture.invalid/nodes", "autoUpdate" to false, "interval" to 60))
            val sourceId = (imported["source"] as Map<*, *>)["id"] as String
            subscription = """[{"type":"socks","tag":"upstream","server":"127.0.0.1","server_port":1081}]"""
            sources.update(id, sourceId)
            val updated = profiles.read(id)
            Libbox.checkConfig(updated)
            val retained = endpoints(updated).single { it.getString("type") == "masque-client" }
            assertEquals("WARP 2", retained.getString("tag"))
            assertEquals(credentials, warpTestClientKey(retained))
            assertEquals("{}", profiles.read(other))
            assertEquals(Status.Stopped, BoxService.currentStatus)
        } finally { warp.close() }
    }

    @Test fun wireGuardRegistrationWritesTheSelectedEndpointAndSubscriptionRefreshPreservesIt() = withProfiles { profiles, id, other ->
        val existing = JSONObject(warpWireGuardRegistrationTestAccount()).put("tag", "WARP 2")
        val original = """{"dns":{"servers":[{"type":"local","tag":"local"}]},
            "inbounds":[{"type":"mixed","tag":"mixed","listen":"127.0.0.1","listen_port":2080}],
            "outbounds":[{"type":"direct","tag":"WARP"},
                {"type":"selector","tag":"proxy","outbounds":["WARP"],"default":"WARP"},
                {"type":"urltest","tag":"auto","outbounds":["WARP"]}],
            "endpoints":[$existing],"route":{"final":"proxy"}}"""
        profiles.writeContent(id, original, ProfileContent.revision(profiles.read(id)))
        var subscription = """[{"type":"socks","tag":"upstream","server":"127.0.0.1","server_port":1080}]"""
        val sources = BoxNodeSubscriptions(download = { subscription }) { assertEquals(Status.Stopped, BoxService.currentStatus) }
        sources.importSubscription(mapOf("profileId" to id, "profileRevision" to ProfileContent.revision(profiles.read(id)),
            "name" to "WireGuard preservation fixture", "url" to "https://fixture.invalid/wireguard-nodes", "autoUpdate" to false, "interval" to 60))
        val previousSources = ProfileManager.get(id)!!.typed.subscriptions
        val beforeRegistration = profiles.read(id)
        val previous = JSONObject(Libbox.formatConfig(beforeRegistration).value)
        val persistence = BoxWarpProfiles { assertEquals(Status.Stopped, BoxService.currentStatus) }
        val node = warpWireGuardRegistrationTestAccount()
        var registrations = 0
        val warp = BoxWarp(persistence::prepare, persistence::commit,
            registerNode = { _, _, transport, registered ->
                assertEquals("wireguard", transport)
                registrations++
                registered(node)
            })
        try {
            val result = warp.register("selected-wireguard-file", id, ProfileContent.revision(beforeRegistration), "WARP", "wireguard")
            assertEquals("WARP 3", result["tag"])
            assertEquals(id, result["profileId"])
            assertEquals(1, (result["added"] as Number).toInt())
            assertEquals(0, (result["skipped"] as Number).toInt())
            assertEquals(1, registrations)
            val saved = profiles.read(id)
            Libbox.checkConfig(saved)
            val current = JSONObject(Libbox.formatConfig(saved).value)
            for (key in listOf("dns", "route")) {
                assertEquals(previous.getJSONObject(key).toString(), current.getJSONObject(key).toString())
            }
            assertEquals(previous.getJSONArray("inbounds").toString(), current.getJSONArray("inbounds").toString())
            assertEquals(previousSources, ProfileManager.get(id)!!.typed.subscriptions)
            assertEquals(listOf("WARP 3"), localTags(saved))
            assertEquals(2, endpoints(saved).size)
            assertFalse(outbounds(saved).any { it.optString("type") == "wireguard" })
            assertEquals(endpoints(beforeRegistration).single().toString(), endpoints(saved).single { it.getString("tag") == "WARP 2" }.toString())
            val registered = endpoints(saved).single { it.getString("tag") == "WARP 3" }
            assertEquals(JSONObject(node).getString("private_key"), registered.getString("private_key"))
            val expected = endpoints(JSONObject().put("endpoints", JSONArray().put(JSONObject(node))).toString()).single()
            assertEquals(expected.getJSONArray("peers").toString(), registered.getJSONArray("peers").toString())
            for (tag in listOf("proxy", "auto")) {
                val before = outbounds(beforeRegistration).single { it.getString("tag") == tag }
                val after = outbounds(saved).single { it.getString("tag") == tag }
                assertEquals(strings(before.getJSONArray("outbounds")) + "WARP 3", strings(after.getJSONArray("outbounds")))
            }
            assertEquals("WARP", outbounds(saved).single { it.getString("tag") == "proxy" }.getString("default"))
            assertEquals("{}", profiles.read(other))

            subscription = """[{"type":"socks","tag":"upstream","server":"127.0.0.1","server_port":1081}]"""
            sources.update(id, previousSources.single().id)
            val updated = profiles.read(id)
            Libbox.checkConfig(updated)
            assertEquals(registered.toString(), endpoints(updated).single { it.getString("tag") == "WARP 3" }.toString())
            assertEquals(listOf("WARP 3"), localTags(updated))
            assertEquals(listOf("upstream"), ProfileManager.get(id)!!.typed.subscriptions.single().tags)
            assertEquals(1081, outbounds(updated).single { it.getString("tag") == "upstream" }.getInt("server_port"))
            assertFalse(outbounds(updated).any { it.optString("type") == "wireguard" })
            for (tag in listOf("proxy", "auto")) {
                assertTrue(strings(outbounds(updated).single { it.getString("tag") == tag }.getJSONArray("outbounds")).contains("WARP 3"))
            }
            assertEquals("{}", profiles.read(other))
            assertEquals(Status.Stopped, BoxService.currentStatus)
        } finally { warp.close() }
    }

    @Test fun wireGuardConflictsKeepTheAccountPendingForTheOriginalProfileAndRetryWithoutRegistering() = withProfiles { profiles, id, other -> coroutineScope {
        for (conflict in listOf("revision", "selection")) {
            Settings.saveProfileSelection(id)
            profiles.writeContent(id, "{}", ProfileContent.revision(profiles.read(id)))
            val originalRevision = ProfileContent.revision(profiles.read(id))
            val persistence = BoxWarpProfiles { assertEquals(Status.Stopped, BoxService.currentStatus) }
            val entered = CompletableDeferred<Unit>()
            val response = CompletableDeferred<String>()
            val node = warpWireGuardRegistrationTestAccount()
            var registrations = 0
            val warp = BoxWarp(persistence::prepare, persistence::commit,
                registerNode = { _, _, transport, registered ->
                    assertEquals("wireguard", transport)
                    registrations++
                    entered.complete(Unit)
                    registered(response.await())
                })
            try {
                val operation = async { runCatching { warp.register("wireguard-$conflict", id, originalRevision, "WARP", "wireguard") } }
                entered.await()
                if (conflict == "revision") {
                    profiles.writeContent(id, """{"log":{"level":"warn"}}""", originalRevision)
                } else {
                    Settings.saveProfileSelection(other)
                }
                response.complete(node)
                val error = operation.await().exceptionOrNull() as BoxWarpException
                assertEquals("warp_pending", error.code)
                val pending = error.details!!
                assertEquals(id, pending["profileId"])
                assertEquals("wireguard", pending["transport"])
                val pendingId = pending["pendingId"] as String
                val unchanged = profiles.read(id)
                assertTrue(endpoints(unchanged).isEmpty())
                assertFalse(outboundsOrEmpty(unchanged).any { it.optString("type") == "wireguard" })
                assertEquals("{}", profiles.read(other))
                assertEquals("warp_pending", (runCatching { warp.retry(pendingId, other, ProfileContent.revision(profiles.read(other))) }.exceptionOrNull() as BoxWarpException).code)
                assertEquals("warp_pending", (runCatching { warp.retry(pendingId, id, originalRevision) }.exceptionOrNull() as BoxWarpException).code)
                assertEquals(unchanged, profiles.read(id))
                assertEquals("{}", profiles.read(other))

                Settings.saveProfileSelection(id)
                val result = warp.retry(pendingId, id, ProfileContent.revision(unchanged))
                assertEquals("WARP", result["tag"])
                val saved = profiles.read(id)
                Libbox.checkConfig(saved)
                assertEquals(JSONObject(node).getString("private_key"), endpoints(saved).single().getString("private_key"))
                assertEquals(listOf("WARP"), localTags(saved))
                assertFalse(outboundsOrEmpty(saved).any { it.optString("type") == "wireguard" })
                if (conflict == "revision") {
                    assertEquals("warn", JSONObject(Libbox.formatConfig(saved).value).getJSONObject("log").getString("level"))
                }
                assertEquals(1, registrations)
                assertNull(warp.snapshot()["pending"])
                assertEquals("{}", profiles.read(other))
                assertEquals(Status.Stopped, BoxService.currentStatus)
            } finally { warp.close() }
        }
    } }

    @Test fun changedRevisionSelectionSessionAndServiceTransitionPreventCredentialWrites() = withProfiles { profiles, id, other -> coroutineScope {
        var hostStatus = Status.Stopped
        val persistence = BoxWarpProfiles(beforeApply = { ProfileContent.requireStableService(hostStatus) }) {}
        val entered = CompletableDeferred<Unit>()
        val response = CompletableDeferred<String>()
        var registrations = 0
        val warp = BoxWarp(persistence::prepare, persistence::commit, registerNode = { _, _, _, registered ->
            registrations++; entered.complete(Unit); registered(response.await())
        })
        try {
            hostStatus = Status.Starting
            assertTrue(runCatching { warp.register("transition", id, ProfileContent.revision(profiles.read(id)), "WARP", "http3") }.isFailure)
            assertEquals(0, registrations)
            hostStatus = Status.Stopped
            CommandTarget.setRemoteServer(RemoteServer())
            assertTrue(runCatching { warp.register("remote", id, ProfileContent.revision(profiles.read(id)), "WARP", "http3") }.isFailure)
            assertEquals(0, registrations)
            CommandTarget.setRemoteServer(null)
            val operation = async { runCatching { warp.register("late", id, ProfileContent.revision(profiles.read(id)), "WARP", "http3") } }
            entered.await()
            profiles.writeContent(id, """{"log":{"level":"warn"}}""", ProfileContent.revision(profiles.read(id)))
            Settings.saveProfileSelection(other)
            CommandTarget.setRemoteServer(RemoteServer())
            CommandTarget.setRemoteServer(null)
            response.complete(warpRegistrationTestAccount())
            val error = operation.await().exceptionOrNull() as BoxWarpException
            assertEquals("warp_pending", error.code)
            assertFalse(endpoints(profiles.read(id)).any { it.optString("type") == "masque-client" })
            assertEquals("{}", profiles.read(other))
            val pendingId = error.details!!["pendingId"] as String
            assertEquals("warp_pending", (runCatching { warp.retry(pendingId, id, ProfileContent.revision(profiles.read(id))) }.exceptionOrNull() as BoxWarpException).code)
            Settings.saveProfileSelection(id)
            warp.retry(pendingId, id, ProfileContent.revision(profiles.read(id)))
            assertEquals(1, registrations)
            assertEquals(1, endpoints(profiles.read(id)).count { it.optString("type") == "masque-client" })
            assertEquals("warn", JSONObject(Libbox.formatConfig(profiles.read(id)).value).getJSONObject("log").getString("level"))
            assertEquals("{}", profiles.read(other))
        } finally { warp.close(); CommandTarget.setRemoteServer(null) }
    } }

    private fun outboundsOrEmpty(content: String): List<JSONObject> = if (JSONObject(Libbox.formatConfig(content).value).has("outbounds")) outbounds(content) else emptyList()

    private fun withProfiles(block: suspend (BoxProfiles, Long, Long) -> Unit) = runBlocking(Dispatchers.IO) {
        Application.application.setupLibbox()
        Settings.dataStore.initialize()
        assertEquals(Status.Stopped, BoxService.currentStatus)
        val oldSelection = Settings.selectedProfile
        val oldRemote = CommandTarget.remoteServer
        CommandTarget.setRemoteServer(null)
        val profiles = BoxProfiles {}
        val id = profiles.save(mapOf("name" to "WARP registration fixture", "content" to "{}"))
        val other = profiles.save(mapOf("name" to "WARP separate fixture", "content" to "{}"))
        try {
            Settings.saveProfileSelection(id)
            block(profiles, id, other)
        } finally {
            Settings.saveProfileSelection(oldSelection)
            for (profileId in listOf(id, other)) ProfileManager.get(profileId)?.let { ProfileManager.delete(it); File(it.typed.path).delete() }
            CommandTarget.setRemoteServer(oldRemote)
        }
    }
}

internal fun warpTestClientKey(node: JSONObject): String {
    val tls = node.optJSONObject("tls") ?: return ""
    return when (val key = tls.opt("client_key")) {
        is JSONArray -> (0 until key.length()).joinToString("\n") { key.optString(it) }
        is String -> key
        else -> ""
    }
}

private fun derTlv(tag: Int, value: ByteArray): ByteArray = ByteArrayOutputStream().apply {
    write(tag)
    val len = value.size
    when {
        len < 0x80 -> write(len)
        len < 0x100 -> { write(0x81); write(len) }
        else -> { write(0x82); write((len ushr 8) and 0xFF); write(len and 0xFF) }
    }
    write(value)
}.toByteArray()

private fun derSelfSignedEcCertificate(pair: KeyPair): ByteArray {
    val algId = byteArrayOf(
        0x30, 0x0A, 0x06, 0x08, 0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x04, 0x03, 0x02,
    )
    val name = byteArrayOf(
        0x30, 0x0F, 0x31, 0x0D, 0x30, 0x0B, 0x06, 0x03, 0x55, 0x04, 0x03, 0x0C, 0x04, 0x57, 0x41, 0x52, 0x50,
    )
    val validity = derTlv(
        0x30,
        derTlv(0x17, "260101000000Z".toByteArray(Charsets.US_ASCII)) +
            derTlv(0x17, "460101000000Z".toByteArray(Charsets.US_ASCII)),
    )
    val tbsContent = ByteArrayOutputStream().apply {
        write(byteArrayOf(0xA0.toByte(), 0x03, 0x02, 0x01, 0x02))
        write(byteArrayOf(0x02, 0x01, 0x01))
        write(algId)
        write(name)
        write(validity)
        write(name)
        write(pair.public.encoded)
    }.toByteArray()
    val tbs = derTlv(0x30, tbsContent)
    val sig = Signature.getInstance("SHA256withECDSA").run {
        initSign(pair.private)
        update(tbs)
        sign()
    }
    val certContent = ByteArrayOutputStream().apply {
        write(tbs)
        write(algId)
        write(derTlv(0x03, byteArrayOf(0x00) + sig))
    }.toByteArray()
    return derTlv(0x30, certContent)
}

private fun pemLines(label: String, der: ByteArray): JSONArray {
    val encoded = Base64.encodeToString(der, Base64.NO_WRAP)
    val array = JSONArray().put("-----BEGIN $label-----")
    var index = 0
    while (index < encoded.length) {
        array.put(encoded.substring(index, minOf(index + 64, encoded.length)))
        index += 64
    }
    return array.put("-----END $label-----")
}

internal fun warpRegistrationTestAccount(): String {
    val generator = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }
    val client = generator.generateKeyPair()
    val peer = generator.generateKeyPair()
    val peerHash = Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(peer.public.encoded), Base64.NO_WRAP)
    return JSONObject().put("type", "masque-client").put("tag", "WARP")
        .put("server", "127.0.0.1").put("server_port", 443)
        .put("protocol", "cf-connect-ip").put("path", "/")
        .put("headers", JSONObject()
            .put("Host", "cloudflareaccess.com")
            .put("Cf-Connect-Proto", "cf-connect-ip")
            .put("Pq-Enabled", "false"))
        .put("version", 3).put("http2_connect_mode", "plain").put("capsule_include_context_id", false)
        .put("address", JSONArray().put("172.16.0.2/32").put("2001:db8::2/128"))
        .put("mtu", 1280).put("on_demand", true)
        .put("tls", JSONObject()
            .put("enabled", true)
            .put("server_name", "consumer-masque.cloudflareclient.com")
            .put("certificate_public_key_sha256", JSONArray().put(peerHash))
            .put("client_certificate", pemLines("CERTIFICATE", derSelfSignedEcCertificate(client)))
            .put("client_key", pemLines("PRIVATE KEY", client.private.encoded))).toString()
}

internal fun warpWireGuardRegistrationTestAccount(): String {
    val random = SecureRandom()
    val privateKey = ByteArray(32).also(random::nextBytes).apply {
        this[0] = (this[0].toInt() and 248).toByte()
        this[31] = ((this[31].toInt() and 127) or 64).toByte()
    }
    val peerKey = ByteArray(32).also(random::nextBytes)
    return JSONObject().put("type", "wireguard").put("tag", "WARP").put("mtu", 1280)
        .put("private_key", Base64.encodeToString(privateKey, Base64.NO_WRAP))
        .put("address", JSONArray().put("172.16.0.2/32").put("2001:db8::2/128"))
        .put("peers", JSONArray().put(JSONObject().put("address", "engage.cloudflareclient.com").put("port", 2408)
            .put("public_key", Base64.encodeToString(peerKey, Base64.NO_WRAP))
            .put("allowed_ips", JSONArray().put("0.0.0.0/0").put("::/0"))
            .put("reserved", JSONArray().put(1).put(2).put(3)))).toString()
}
