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

class CaptureBreakpointsTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeNative(
        private val onCall: () -> Unit = {},
        initialConfig: String = """{"enabled":true,"rules":[]}""",
    ) : CaptureBreakpointNative {
        val calls = mutableListOf<String>()
        var currentConfig: String = initialConfig

        override fun read(): String {
            calls.add("read")
            onCall()
            return """{"config":$currentConfig,"paused":[]}"""
        }

        override fun set(configJSON: String): String {
            calls.add("set:$configJSON")
            onCall()
            currentConfig = configJSON
            return """{"config":$configJSON,"paused":[]}"""
        }

        override fun release(): String {
            calls.add("release")
            onCall()
            return """{"config":{"enabled":true,"rules":[]},"paused":[]}"""
        }

        override fun detail(id: String): String {
            calls.add("detail:$id")
            onCall()
            return """{"id":"$id","phase":"request"}"""
        }

        override fun resolve(id: String, decisionJSON: String) {
            calls.add("resolve:$id:$decisionJSON")
            onCall()
        }
    }

    private fun bridge(
        native: FakeNative,
        generation: AtomicLong = AtomicLong(1),
        store: CaptureBreakpointStore? = null,
    ) = CaptureBreakpointBridge(
        localSession = generation::get,
        checkSession = { check(it == generation.get()) { "Local command session changed" } },
        native = native,
        store = store,
    )

    private fun testStore(dir: File): CaptureBreakpointStore = CaptureBreakpointStore(
        directory = dir,
        validate = { it },
        readFile = { target -> if (target.exists()) target.readText(Charsets.UTF_8) else null },
        writeFile = { target, content ->
            target.parentFile?.mkdirs()
            target.writeText(content, Charsets.UTF_8)
        },
    )

    @Test fun dispatchesReadSetReleaseDetailAndResolve() = runBlocking {
        val native = FakeNative()
        val breakpoints = bridge(native)

        assertTrue(breakpoints.read().contains("\"enabled\":true"))
        assertTrue(breakpoints.set("""{"enabled":true,"rules":[]}""").contains("\"rules\":[]"))
        assertTrue(breakpoints.release().contains("\"paused\":[]"))
        assertTrue(breakpoints.detail("p1").contains("\"id\":\"p1\""))
        assertTrue(breakpoints.resolve("p1", """{"action":"respond","status":201}"""))

        assertEquals(
            listOf(
                "read",
                """set:{"enabled":true,"rules":[]}""",
                "release",
                "detail:p1",
                """resolve:p1:{"action":"respond","status":201}""",
            ),
            native.calls,
        )
    }

    @Test fun rejectsBlankPausedMessageIdBeforeCallingNative() = runBlocking {
        val native = FakeNative()
        val breakpoints = bridge(native)

        val detailError = runCatching { breakpoints.detail("   ") }.exceptionOrNull()
        assertTrue(detailError is IllegalArgumentException)
        val resolveError = runCatching { breakpoints.resolve("", """{"action":"abort"}""") }.exceptionOrNull()
        assertTrue(resolveError is IllegalArgumentException)
        assertTrue(native.calls.isEmpty())
    }

    @Test fun rejectsWhenLocalSessionChangesDuringNativeCall() = runBlocking {
        val generation = AtomicLong(1)
        val native = FakeNative(onCall = { generation.incrementAndGet() })
        val breakpoints = bridge(native, generation)

        val error = runCatching { breakpoints.release() }.exceptionOrNull()
        assertTrue(error is IllegalStateException)
        assertEquals("Local command session changed", error?.message)
    }

    @Test fun persistsRulesDisabledAndRestoresOnceAfterRestart() = runBlocking {
        val dir = tempFolder.newFolder("bp-persist")
        val firstNative = FakeNative(initialConfig = """{"enabled":false,"rules":[]}""")
        val firstBridge = bridge(firstNative, store = testStore(dir))

        firstBridge.set("""{"enabled":true,"rules":[{"enabled":true,"url":"https://api.test/v1","method":"POST","request":true,"response":false}]}""")
        val saved = File(dir, "breakpoints.json").readText(Charsets.UTF_8)
        assertTrue(saved.contains(""""enabled":false"""))
        assertTrue(saved.contains("https://api.test/v1"))

        // Simulate a fresh process: empty in-memory rules, disabled.
        val restartedNative = FakeNative(initialConfig = """{"enabled":false,"rules":[]}""")
        val restartedBridge = bridge(restartedNative, store = testStore(dir))
        val restored = restartedBridge.read()
        assertTrue(restored.contains("https://api.test/v1"))
        assertTrue(restored.contains(""""enabled":false"""))
        assertFalse(restored.contains(""""enabled":true,"rules":"""))

        // Subsequent reads do not re-apply from disk.
        val callsAfterFirstRead = restartedNative.calls.size
        restartedBridge.read()
        assertEquals(callsAfterFirstRead + 1, restartedNative.calls.size)
        assertEquals("read", restartedNative.calls.last())

        // Clearing rules overwrites the persisted list so restart stays empty.
        restartedBridge.set("""{"enabled":false,"rules":[]}""")
        val thirdNative = FakeNative(initialConfig = """{"enabled":false,"rules":[]}""")
        val thirdBridge = bridge(thirdNative, store = testStore(dir))
        val afterClear = thirdBridge.read()
        assertTrue(afterClear.contains(""""rules":[]"""))
        assertTrue(thirdNative.calls.none { it.startsWith("set:") })
    }

    @Test fun skipsDiskRestoreWhenNativeAlreadyHasRulesOrFileIsCorrupt() = runBlocking {
        val dir = tempFolder.newFolder("bp-existing")
        val store = testStore(dir)
        store.saveRules("""{"enabled":true,"rules":[{"enabled":true,"url":"https://disk.test","request":true,"response":false}]}""")

        val busyNative = FakeNative(
            initialConfig = """{"enabled":true,"rules":[{"enabled":true,"url":"https://memory.test","request":true,"response":false}]}""",
        )
        val busyBridge = bridge(busyNative, store = store)
        val snapshot = busyBridge.read()
        assertTrue(snapshot.contains("https://memory.test"))
        assertTrue(busyNative.calls.none { it.startsWith("set:") })

        val corruptDir = tempFolder.newFolder("bp-corrupt")
        File(corruptDir, "breakpoints.json").writeText("{not valid json", Charsets.UTF_8)
        val cleanNative = FakeNative(initialConfig = """{"enabled":false,"rules":[]}""")
        val corruptBridge = bridge(cleanNative, store = testStore(corruptDir))
        assertTrue(corruptBridge.read().contains(""""rules":[]"""))
    }
}
