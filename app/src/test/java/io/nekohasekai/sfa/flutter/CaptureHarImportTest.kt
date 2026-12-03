package io.nekohasekai.sfa.flutter

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.util.concurrent.atomic.AtomicLong

class CaptureHarImportTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeHarImportNative : CaptureHarImportNative {
        var openedDir: String? = null
        var importedContent: String? = null
        var importedPath: String? = null
        var resultJson: String = """{"imported":2,"skipped":1}"""

        override fun openStore(capturesDir: String) {
            openedDir = capturesDir
        }

        override fun importHar(path: String): String {
            importedPath = path
            importedContent = File(path).readText(Charsets.UTF_8)
            return resultJson
        }
    }

    @Test
    fun `copies stream to temp file, invokes native importer, and deletes temp file`() = runBlocking {
        val tempDir = tempFolder.newFolder("http-debug")
        val capturesDir = File(tempDir, "captures")
        val native = FakeHarImportNative()
        val session = AtomicLong(1L)
        val bridge = CaptureHarImportBridge(
            localSession = { session.get() },
            checkSession = { expected -> require(session.get() == expected) { "session changed" } },
            native = native,
        )

        val payload = """{"log":{"version":"1.2","entries":[]}}"""
        val result = bridge.importStream(tempDir, capturesDir) {
            ByteArrayInputStream(payload.toByteArray(Charsets.UTF_8))
        }

        assertEquals("""{"imported":2,"skipped":1}""", result)
        assertEquals(capturesDir.absolutePath, native.openedDir)
        assertEquals(payload, native.importedContent)
        assertFalse(File(native.importedPath!!).exists())
    }

    @Test
    fun `rejects oversized HAR stream and cleans up temp file`() = runBlocking {
        val tempDir = tempFolder.newFolder("http-debug-cap")
        val capturesDir = File(tempDir, "captures")
        val native = FakeHarImportNative()
        val bridge = CaptureHarImportBridge(
            localSession = { 1L },
            checkSession = {},
            native = native,
            maxBytes = 16L,
        )

        var failure: Throwable? = null
        try {
            bridge.importStream(tempDir, capturesDir) {
                ByteArrayInputStream(ByteArray(32) { 'a'.code.toByte() })
            }
        } catch (err: Throwable) {
            failure = err
        }

        assertTrue(failure is IllegalArgumentException)
        assertTrue(failure!!.message!!.contains("64 MiB"))
        assertEquals(null, native.importedPath)
        assertEquals(0, tempDir.listFiles()?.size ?: 0)
    }
}
