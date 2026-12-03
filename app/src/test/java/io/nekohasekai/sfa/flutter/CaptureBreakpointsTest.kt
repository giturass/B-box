package io.nekohasekai.sfa.flutter

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicLong

class CaptureBreakpointsTest {
    private class FakeNative(
        private val onCall: () -> Unit = {},
    ) : CaptureBreakpointNative {
        val calls = mutableListOf<String>()

        override fun read(): String {
            calls.add("read")
            onCall()
            return """{"config":{"enabled":true,"rules":[]},"paused":[]}"""
        }

        override fun set(configJSON: String): String {
            calls.add("set:$configJSON")
            onCall()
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

    private fun bridge(native: FakeNative, generation: AtomicLong = AtomicLong(1)) = CaptureBreakpointBridge(
        localSession = generation::get,
        checkSession = { check(it == generation.get()) { "Local command session changed" } },
        native = native,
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
}
