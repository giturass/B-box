package io.nekohasekai.sfa.bg

import io.nekohasekai.sfa.awaitExternalStorageDir
import io.nekohasekai.sfa.constant.Status
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test
import java.io.File

@OptIn(ExperimentalCoroutinesApi::class)
class BootStartHandlerTest {
    @Test fun ignoresUnsupportedActions() = runTest {
        var initialized = false
        var started = false
        val handler = BootStartHandler(
            initializeSettings = { initialized = true },
            isStartedByUser = { true },
            selectedProfile = { 1L },
            currentStatus = { Status.Stopped },
            startService = { started = true },
            logInfo = {},
            logError = { _, _ -> fail("Unexpected error log") },
        )

        assertFalse(handler.handle(null))
        assertFalse(handler.handle("android.intent.action.SCREEN_ON"))
        assertFalse(initialized)
        assertFalse(started)
    }

    @Test fun skipsWhenNotStartedByUserOrNoProfileSelected() = runTest {
        var startedByUser = false
        var selectedProfile = 1L
        var starts = 0
        val handler = BootStartHandler(
            initializeSettings = {},
            isStartedByUser = { startedByUser },
            selectedProfile = { selectedProfile },
            currentStatus = { Status.Stopped },
            startService = { starts++ },
            logInfo = {},
            logError = { _, _ -> fail("Unexpected error log") },
        )

        assertFalse(handler.handle(BOOT_COMPLETED))
        startedByUser = true
        selectedProfile = -1L
        assertFalse(handler.handle(BOOT_COMPLETED))
        assertEquals(0, starts)
    }

    @Test fun skipsWhenServiceIsAlreadyStartingOrStarted() = runTest {
        var status = Status.Starting
        var starts = 0
        val handler = BootStartHandler(
            initializeSettings = {},
            isStartedByUser = { true },
            selectedProfile = { 7L },
            currentStatus = { status },
            startService = { starts++ },
            logInfo = {},
            logError = { _, _ -> fail("Unexpected error log") },
        )

        assertFalse(handler.handle(BOOT_COMPLETED))
        status = Status.Started
        assertFalse(handler.handle(MY_PACKAGE_REPLACED))
        assertEquals(0, starts)
    }

    @Test fun quickbootFailureDoesNotCrashOrBlockSubsequentBootCompleted() = runTest {
        var attempts = 0
        val errors = mutableListOf<String>()
        val handler = BootStartHandler(
            initializeSettings = {},
            isStartedByUser = { true },
            selectedProfile = { 3L },
            currentStatus = { Status.Stopped },
            startService = {
                attempts++
                if (attempts == 1) {
                    throw IllegalStateException("ForegroundServiceStartNotAllowedException")
                }
            },
            logInfo = {},
            logError = { message, _ -> errors.add(message) },
        )

        assertFalse(handler.handle(QUICKBOOT_POWERON))
        assertEquals(1, errors.size)
        assertTrue(handler.handle(BOOT_COMPLETED))
        assertEquals(2, attempts)
    }

    @Test fun serializesConcurrentBootBroadcasts() = runTest {
        var status = Status.Stopped
        var starts = 0
        val entered = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val handler = BootStartHandler(
            initializeSettings = {},
            isStartedByUser = { true },
            selectedProfile = { 2L },
            currentStatus = { status },
            startService = {
                starts++
                entered.complete(Unit)
                release.await()
                status = Status.Starting
            },
            logInfo = {},
            logError = { _, _ -> fail("Unexpected error log") },
        )

        val first = async { handler.handle(QUICKBOOT_POWERON) }
        runCurrent()
        assertTrue(entered.isCompleted)
        val second = async { handler.handle(BOOT_COMPLETED) }
        runCurrent()
        assertEquals(1, starts)

        release.complete(Unit)
        assertTrue(first.await())
        assertFalse(second.await())
        assertEquals(1, starts)
    }

    @Test fun cancellationIsPropagated() = runTest {
        val handler = BootStartHandler(
            initializeSettings = {},
            isStartedByUser = { true },
            selectedProfile = { 1L },
            currentStatus = { Status.Stopped },
            startService = { throw CancellationException("cancelled") },
            logInfo = {},
            logError = { _, _ -> fail("Cancellation must not be logged as an error") },
        )

        var caught: Throwable? = null
        try {
            handler.handle(BOOT_COMPLETED)
        } catch (error: CancellationException) {
            caught = error
        }
        assertNotNull(caught)
    }

    @Test fun awaitExternalStorageDirRetriesUntilMountedAndStopsOnExhaustion() = runTest {
        val expected = File("/tmp/bbox-working-dir")
        var polls = 0
        val delayed = async {
            awaitExternalStorageDir(maxAttempts = 5, retryDelayMillis = 250L) {
                polls++
                if (polls >= 3) expected else null
            }
        }
        runCurrent()
        assertEquals(1, polls)
        assertFalse(delayed.isCompleted)

        advanceTimeBy(250L)
        runCurrent()
        assertEquals(2, polls)
        assertFalse(delayed.isCompleted)

        advanceTimeBy(250L)
        runCurrent()
        assertEquals(expected, delayed.await())
        assertEquals(3, polls)

        var exhaustedPolls = 0
        val exhausted = async {
            awaitExternalStorageDir(maxAttempts = 3, retryDelayMillis = 100L) {
                exhaustedPolls++
                null
            }
        }
        advanceTimeBy(200L)
        runCurrent()
        assertNull(exhausted.await())
        assertEquals(3, exhaustedPolls)

        var cancelledPolls = 0
        val waiting = launch {
            awaitExternalStorageDir(maxAttempts = 10, retryDelayMillis = 250L) {
                cancelledPolls++
                null
            }
        }
        runCurrent()
        assertEquals(1, cancelledPolls)
        waiting.cancel()
        advanceTimeBy(1_000L)
        runCurrent()
        assertEquals(1, cancelledPolls)
    }

    private companion object {
        const val BOOT_COMPLETED = "android.intent.action.BOOT_COMPLETED"
        const val MY_PACKAGE_REPLACED = "android.intent.action.MY_PACKAGE_REPLACED"
        const val QUICKBOOT_POWERON = "android.intent.action.QUICKBOOT_POWERON"
    }
}
