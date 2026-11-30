package io.nekohasekai.sfa.flutter

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class BoxRuleSetsTest {
    private fun request(tag: String = "remote") = RuleSetUpdateRequest(1, "a".repeat(64), tag)

    private class Task : RuleSetUpdateTask {
        val entered = CompletableDeferred<Unit>()
        val closing = CompletableDeferred<Unit>()
        val joining = CompletableDeferred<Unit>()
        val result = CountDownLatch(1)
        val exit = CountDownLatch(1)
        override fun run() {
            entered.complete(Unit)
            check(result.await(5, TimeUnit.SECONDS))
        }
        override fun close() { closing.complete(Unit); result.countDown() }
        override fun join() { joining.complete(Unit); check(exit.await(5, TimeUnit.SECONDS)) }
    }

    @Test fun duplicateUpdatesAreRejectedAndCancellationWaitsForNativeExit() = runBlocking {
        val task = Task()
        val validations = AtomicInteger()
        val updates = BoxRuleSets(
            prepare = { _: RuleSetUpdateRequest, created: (RuleSetUpdateTask) -> Unit -> created(task) },
            validate = { _: Unit -> validations.incrementAndGet(); Unit },
        )
        try {
            val running = async(Dispatchers.Default) { updates.update(request()) }
            withTimeout(5_000) { task.entered.await() }
            try { updates.update(request()); fail("A duplicate must not create another native download") }
            catch (expected: IllegalStateException) { assertTrue(expected.message!!.contains("already updating")) }
            updates.cancelAll()
            withTimeout(5_000) { task.closing.await(); task.joining.await() }
            assertFalse(running.isCompleted)
            task.exit.countDown()
            withTimeout(5_000) { running.join() }
            assertTrue(running.isCancelled)
            assertEquals(0, validations.get())
        } finally { task.exit.countDown(); updates.close() }
    }

    @Test fun closingDuringPreparationCancelsATaskAttachedAfterHostExit() = runBlocking {
        val preparing = CompletableDeferred<Unit>()
        val attach = CompletableDeferred<Unit>()
        val task = Task()
        task.exit.countDown()
        val updates = BoxRuleSets(
            prepare = { _: RuleSetUpdateRequest, created: (RuleSetUpdateTask) -> Unit ->
                // Simulate native task creation returning after host shutdown.
                withContext(NonCancellable) {
                    preparing.complete(Unit)
                    attach.await()
                    created(task)
                }
            },
            validate = { _: Unit -> fail("A closed host cannot accept a late result") },
        )
        try {
            val running = async(Dispatchers.Default) { updates.update(request()) }
            withTimeout(5_000) { preparing.await() }
            updates.close()
            attach.complete(Unit)
            withTimeout(5_000) { running.join(); task.closing.await(); task.joining.await() }
            assertTrue(running.isCancelled)
            assertFalse(task.entered.isCompleted)
        } finally { attach.complete(Unit); updates.close() }
    }

    @Test fun failedResultValidationReleasesTheUpdateForRetry() = runBlocking {
        var stale = true
        val tasks = AtomicInteger()
        val updates = BoxRuleSets(
            prepare = { _: RuleSetUpdateRequest, created: (RuleSetUpdateTask) -> Unit ->
                tasks.incrementAndGet()
                created(Task().also { it.result.countDown(); it.exit.countDown() })
            },
            validate = { _: Unit -> check(!stale) { "The selected profile changed" } },
        )
        try {
            try { updates.update(request()); fail("A stale result cannot report success") }
            catch (expected: IllegalStateException) { assertEquals("The selected profile changed", expected.message) }
            stale = false
            updates.update(request())
            assertEquals(2, tasks.get())
        } finally { updates.close() }
    }
}
