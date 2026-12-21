package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.UIRuleSetUpdateTask
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.ProfileContent
import io.nekohasekai.sfa.database.ProfileManager
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.utils.CommandTarget
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.File

internal data class RuleSetUpdateRequest(val profileId: Long, val revision: String, val tag: String) {
    fun validate() {
        require(profileId > 0 && revision.matches(Regex("[0-9a-f]{64}"))) { "Refresh the profile before updating its rule set" }
        require(tag.isNotBlank()) { "Select a remote rule set" }
    }
}

internal interface RuleSetUpdateTask : Closeable {
    fun run()
    fun join()
}

/** Owns JNI workers independently of the short configuration/bridge locks. */
internal class BoxRuleSets<T>(
    private val prepare: suspend (RuleSetUpdateRequest, (RuleSetUpdateTask) -> Unit) -> T,
    private val validate: suspend (T) -> Unit,
) : Closeable {
    private class Active(val job: Job) { var task: RuleSetUpdateTask? = null }
    private val access = Any()
    private val active = mutableMapOf<Pair<Long, String>, Active>()
    private var closed = false

    suspend fun update(request: RuleSetUpdateRequest) = coroutineScope {
        request.validate()
        val key = request.profileId to request.tag
        val owner = coroutineContext
        val operation = synchronized(access) {
            check(!closed) { "Rule set updating is no longer available" }
            check(key !in active) { "This rule set is already updating" }
            Active(owner.job).also { active[key] = it }
        }
        try {
            val target = prepare(request) { task ->
                val canceled = synchronized(access) {
                    check(operation.task == null) { "A rule set update already owns a task" }
                    operation.task = task
                    closed || !owner.job.isActive
                }
                if (canceled) cancel(operation)
            }
            owner.ensureActive()
            val task = synchronized(access) { checkNotNull(operation.task) }
            withScriptDebugTask(task::close, task::run)
            owner.ensureActive()
            validate(target)
        } finally {
            val task = synchronized(access) { operation.task }
            try { task?.close() } finally {
                try {
                    if (task != null) withContext(NonCancellable + Dispatchers.IO) { task.join() }
                } finally {
                    synchronized(access) { if (active[key] === operation) active.remove(key) }
                }
            }
        }
    }

    private fun cancel(operation: Active) {
        val task = synchronized(access) { operation.task }
        operation.job.cancel(CancellationException("Rule set update cancelled"))
        task?.close()
    }

    fun cancelAll() = synchronized(access) { active.values.toList() }.forEach(::cancel)

    override fun close() {
        synchronized(access) { closed = true }
        cancelAll()
    }
}

internal data class RuleSetUpdateProfile(val request: RuleSetUpdateRequest, val session: Long, val config: BoxService.DashboardConfig)

private class LibboxRuleSetUpdateTask(private val task: UIRuleSetUpdateTask) : RuleSetUpdateTask {
    private val lifecycle = LibboxTaskLifecycle(task, task::goClose, task::join)
    override fun run() = task.run()
    override fun close() = lifecycle.close()
    override fun join() = lifecycle.join()
}

internal suspend fun prepareProfileRuleSetUpdate(
    request: RuleSetUpdateRequest,
    session: Long,
    created: (RuleSetUpdateTask) -> Unit,
): RuleSetUpdateProfile {
    kotlinx.coroutines.currentCoroutineContext().ensureActive()
    CommandTarget.requireLocalSession(session)
    require(BoxService.currentStatus == Status.Started && !BoxService.isApplyingProfile) { "Start the local profile before updating its rule set" }
    return ProfileContent.mutex.withLock {
        ProfileContent.snapshotMutex.withLock {
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            CommandTarget.requireLocalSession(session)
            require(BoxService.currentStatus == Status.Started && !BoxService.isApplyingProfile) { "Start the local profile before updating its rule set" }
            val config = BoxService.dashboardConfig.value ?: error("The local service is not available")
            require(request.profileId == Settings.selectedProfile && request.profileId == config.profileId) { "Update rule sets from the current local profile" }
            require(request.revision == ProfileContent.revision(config.content)) { "The running profile changed; reload it before updating its rule set" }
            val profile = ProfileManager.get(request.profileId) ?: error("The profile no longer exists")
            require(request.revision == ProfileContent.revision(File(profile.typed.path).readText())) { "Configuration changed; reload it before saving" }
            require(BoxService.dashboardServer === config.server && BoxService.dashboardConfig.value === config && !BoxService.isApplyingProfile) {
                "The local service changed while preparing its rule set update"
            }
            CommandTarget.requireLocalSession(session)
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            val task = LibboxRuleSetUpdateTask(checkNotNull(config.server.newUIRuleSetUpdateTask(request.tag)))
            try {
                created(task)
                kotlinx.coroutines.currentCoroutineContext().ensureActive()
                RuleSetUpdateProfile(request, session, config)
            } catch (failure: Exception) {
                try { task.close() } finally {
                    withContext(NonCancellable + Dispatchers.IO) { task.join() }
                }
                throw failure
            }
        }
    }
}

internal suspend fun validateProfileRuleSetUpdate(target: RuleSetUpdateProfile) = ProfileContent.mutex.withLock {
    ProfileContent.snapshotMutex.withLock {
        CommandTarget.requireLocalSession(target.session)
        require(BoxService.currentStatus == Status.Started && !BoxService.isApplyingProfile &&
            BoxService.dashboardConfig.value === target.config && BoxService.dashboardServer === target.config.server &&
            Settings.selectedProfile == target.request.profileId) { "The local profile changed during its rule set update" }
        val profile = ProfileManager.get(target.request.profileId) ?: error("The profile no longer exists")
        require(ProfileContent.revision(File(profile.typed.path).readText()) == target.request.revision) { "Configuration changed; reload it before saving" }
    }
}
