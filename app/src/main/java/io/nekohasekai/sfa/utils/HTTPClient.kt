package io.nekohasekai.sfa.utils

import io.nekohasekai.libbox.version
import io.nekohasekai.libbox.newUIHTTPTask
import io.nekohasekai.libbox.UIHTTPTask
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

object HTTPClient {
    val userAgent by lazy {
        var userAgent = "SFA (sing-box "
        userAgent += version()
        userAgent += "; language "
        userAgent += Locale.getDefault().toLanguageTag().replace("-", "_")
        userAgent += ")"
        userAgent
    }

    suspend fun getString(url: String): String = withTask { it.profileGet(url, userAgent) }

    suspend fun <T> withTask(block: (UIHTTPTask) -> T): T = coroutineScope {
        val task = checkNotNull(newUIHTTPTask())
        val ownerContext = coroutineContext
        // Cancellation must reach Go while its blocking JNI call is still in
        // progress. This child closes the task as soon as the parent cancels.
        val cancellation = launch(Dispatchers.Unconfined, start = CoroutineStart.UNDISPATCHED) {
            try { awaitCancellation() } finally { task.goClose() }
        }
        try {
            withContext(Dispatchers.IO) {
                ownerContext.ensureActive()
                val result = try {
                    block(task)
                } catch (error: Exception) {
                    // The cancellation child can close Go before this IO child
                    // is notified. Check their common owner, whose cancellation
                    // is already visible, before propagating a bound Go error.
                    ownerContext.ensureActive()
                    throw error
                }
                ownerContext.ensureActive()
                result
            }
        } finally {
            withContext(NonCancellable) {
                cancellation.cancelAndJoin()
                task.use { it.goClose() }
            }
        }
    }
}
