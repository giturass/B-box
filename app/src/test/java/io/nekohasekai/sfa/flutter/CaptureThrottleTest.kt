package io.nekohasekai.sfa.flutter

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.atomic.AtomicLong

class CaptureThrottleTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeNative(
        private val onCall: () -> Unit = {},
        initialConfig: String = """{"enabled":false,"downloadKBps":0,"uploadKBps":0,"latencyMs":0,"hosts":[]}""",
    ) : CaptureThrottleNative {
        val calls = mutableListOf<String>()
        var currentConfig: String = initialConfig

        override fun read(): String {
            calls.add("read")
            onCall()
            return currentConfig
        }

        override fun set(configJSON: String): String {
            calls.add("set:$configJSON")
            onCall()
            currentConfig = configJSON
            return configJSON
        }
    }

    private fun testStore(dir: File): CaptureThrottleStore = CaptureThrottleStore(
        directory = dir,
        validate = { it },
        readFile = { target -> if (target.exists()) target.readText(Charsets.UTF_8) else null },
        writeFile = { target, content ->
            target.parentFile?.mkdirs()
            target.writeText(content, Charsets.UTF_8)
        },
    )

    private fun bridge(
        native: FakeNative,
        generation: AtomicLong = AtomicLong(1),
        store: CaptureThrottleStore? = null,
    ) = CaptureThrottleBridge(
        localSession = generation::get,
        checkSession = { check(it == generation.get()) { "Local command session changed" } },
        native = native,
        store = store,
    )

    @Test fun persistsConfigDisabledAndRestoresOnceAfterRestart() = runBlocking {
        val dir = tempFolder.newFolder("throttle-persist")
        val firstNative = FakeNative()
        val firstBridge = bridge(firstNative, store = testStore(dir))

        val active = """{"enabled":true,"preset":"slow_3g","downloadKBps":50,"uploadKBps":25,"latencyMs":400,"hosts":["*.example.com"]}"""
        assertEquals(active, firstBridge.set(active))

        val savedOnDisk = File(dir, "throttle.json").readText(Charsets.UTF_8)
        assertTrue(savedOnDisk.contains("\"enabled\":false"))
        assertTrue(savedOnDisk.contains("\"preset\":\"slow_3g\""))
        assertTrue(savedOnDisk.contains("\"downloadKBps\":50"))

        val restartedNative = FakeNative()
        val restartedBridge = bridge(restartedNative, store = testStore(dir))
        val restored = restartedBridge.read()
        assertTrue(restored.contains("\"enabled\":false"))
        assertTrue(restored.contains("\"downloadKBps\":50"))
        assertTrue(restored.contains("\"latencyMs\":400"))

        val setCountAfterFirstRead = restartedNative.calls.count { it.startsWith("set:") }
        assertEquals(1, setCountAfterFirstRead)
        restartedBridge.read()
        assertEquals(1, restartedNative.calls.count { it.startsWith("set:") })
    }

    @Test fun doesNotOverwriteActiveConfigOnRestart() = runBlocking {
        val dir = tempFolder.newFolder("throttle-active")
        testStore(dir).saveConfig("""{"enabled":true,"preset":"slow_3g","downloadKBps":50,"uploadKBps":25,"latencyMs":400,"hosts":[]}""")

        val native = FakeNative(initialConfig = """{"enabled":true,"preset":"4g","downloadKBps":1500,"uploadKBps":750,"latencyMs":40,"hosts":[]}""")
        val throttle = bridge(native, store = testStore(dir))
        val result = throttle.read()
        assertTrue(result.contains("\"preset\":\"4g\""))
        assertFalse(native.calls.any { it.startsWith("set:") })
    }

    @Test fun rejectsWhenLocalSessionChangesDuringNativeCall() = runBlocking {
        val generation = AtomicLong(1)
        val native = FakeNative(onCall = { generation.incrementAndGet() })
        val throttle = bridge(native, generation)

        val error = runCatching { throttle.read() }.exceptionOrNull()
        assertTrue(error is IllegalStateException)
        assertEquals("Local command session changed", error?.message)
    }
}
