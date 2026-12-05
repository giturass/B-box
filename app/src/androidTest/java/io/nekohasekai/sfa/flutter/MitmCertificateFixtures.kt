package io.nekohasekai.sfa.flutter

import android.content.Context
import org.json.JSONObject
import java.io.Closeable
import java.io.File
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.UUID

/** Public certificate fixtures; temporary Android signing keys are removed on close. */
internal class MitmCertificateFixtures(context: Context) : Closeable {
    private val directory = File(context.cacheDir, "mitm-invalid-${UUID.randomUUID()}").apply { mkdirs() }
    private val aliases = mutableSetOf<String>()
    val invalidRecords: Map<String, String?>

    init {
        try {
            val records = (0..1).map { index ->
                val child = File(directory, "$index").apply { mkdirs() }
                val authority = MitmCertificate(context, child)
                authority.generate(authority.snapshot()["revision"] as String)
                JSONObject(File(child, "mitm-authority.json").readText()).also { aliases += it.getString("alias") }
            }
            val first = records.first()
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val nonCA = store.getCertificate(first.getString("alias")) as X509Certificate
            fun record(certificate: String = first.getString("certificate"), alias: String = first.getString("alias")) =
                JSONObject().put("version", 1).put("alias", alias).put("certificate", certificate).toString()
            invalidRecords = linkedMapOf(
                "missing-record" to null,
                "damaged-record" to "invalid certificate record",
                "expired-CA" to record(EXPIRED_CA),
                "non-CA" to record(MitmCertificate.pem(nonCA)),
                "mismatched-signing-key" to record(records[1].getString("certificate")),
                "missing-signing-key" to record(alias = "b_box_mitm_v2_${UUID.randomUUID()}"),
            )
        } catch (error: Exception) {
            close()
            throw error
        }
    }

    override fun close() {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        aliases.forEach { store.deleteEntry(it) }
        directory.deleteRecursively()
    }

    companion object {
        // Validly signed public CA, expired in 2001. The one-off fixture key is discarded.
        private val EXPIRED_CA = """
            -----BEGIN CERTIFICATE-----
            MIIBiDCCAS+gAwIBAgIBATAKBggqhkjOPQQDAjAsMSowKAYDVQQDDCFCLWJveCBl
            eHBpcmVkIHB1YmxpYyB0ZXN0IGZpeHR1cmUwHhcNMDAwMTAxMDAwMDAwWhcNMDEw
            MTAxMDAwMDAwWjAsMSowKAYDVQQDDCFCLWJveCBleHBpcmVkIHB1YmxpYyB0ZXN0
            IGZpeHR1cmUwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASS37oxUr9OUHCkf+S+
            SVTH/FleBsYepHJ8pKv7lrQ/YAJ3gkj/GFGOTuEngo+FlOYW/gR3mvwrHpZgk0Il
            6nZJo0IwQDAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjAdBgNVHQ4E
            FgQUIhAk95nm+/S2psV4DWrN6Llx8oYwCgYIKoZIzj0EAwIDRwAwRAIgDwM86ulU
            GHzg8LIdnGDY1cFd4om90+uQ6TO2+bC3d3ICIFUPTt7GLmqBFVR55G17zJq5QWhk
            /OWsoH1+oFdL3650
            -----END CERTIFICATE-----
        """.trimIndent() + "\n"
    }
}
