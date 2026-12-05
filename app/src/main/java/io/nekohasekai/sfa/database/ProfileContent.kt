package io.nekohasekai.sfa.database

import android.util.AtomicFile
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.flutter.MitmCertificate
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.io.OutputStream
import java.security.MessageDigest
import java.util.Date
import java.util.concurrent.atomic.AtomicLong

/** Serializes foreground edits with the background subscription updater. */
internal object ProfileContent {
    val mutex = Mutex()
    // Protect only persistence and startup reads. Never hold this while waiting for a restart.
    val snapshotMutex = Mutex()
    private val writeGeneration = AtomicLong()
    // File timestamps/length alone can miss equal-size writes and recovery within one clock tick.
    val generation: Long get() = writeGeneration.get()

    fun revision(content: String): String = MessageDigest.getInstance("SHA-256")
        .digest(content.toByteArray()).joinToString("") { "%02x".format(it.toInt() and 0xff) }

    /** A profile is checked as the complete configuration the core runs. */
    fun validate(content: String) {
        Libbox.checkConfig(ProfileFormat.stripBom(content))
    }

    fun validateRunningCertificate(content: String) {
        if (BoxService.currentStatus == Status.Started && Libbox.needsUIMITMCA(content)) {
            MitmCertificate(Application.application).material()
        }
    }

    fun requireStableService(status: Status = BoxService.currentStatus) {
        require(status in setOf(Status.Stopped, Status.Started) &&
            BoxService.currentStatus in setOf(Status.Stopped, Status.Started)) {
            "Wait for the service to finish starting or stopping"
        }
    }

    /** Caller holds [mutex] until the save, service application and any recovery finish. */
    suspend fun replaceLocked(
        profile: Profile,
        content: String,
        expectedRevision: String? = null,
        updatedAt: Date? = null,
        subscriptions: List<ProfileNodeSubscription>? = null,
        renamedNode: Pair<String, String>? = null,
        beforeCommit: () -> Unit = {},
        beforeSave: suspend () -> Unit = { requireStableService() },
        normalizeTemplateAuto: Boolean = false,
        preserveLocalNodes: Boolean = true,
        applySelected: suspend (recover: Boolean) -> Unit,
    ) {
        val file = File(profile.typed.path)
        val previous = if (file.exists()) file.readText() else null
        if (expectedRevision != null) {
            require(previous != null && revision(previous) == expectedRevision) { "Configuration changed; reload it before saving" }
        }
        val normalized = ProfileFormat.stripBom(content)
        val removed = Libbox.preserveUIConfigNodes(normalized, Libbox.removeUIRetiredCaptureOptions(normalized)).value
        val preserved = if (preserveLocalNodes) Libbox.preserveUIConfigNodes(previous.orEmpty(), removed).value else removed
        val cleaned = if (normalizeTemplateAuto) {
            ProfileDefaultTemplate.normalizeAutoGroup(preserved, profile.typed.type, profile.typed.isDefault)
        } else preserved
        validate(cleaned)
        val changed = previous != cleaned
        val previousSubscriptions = profile.typed.subscriptions
        val nextSubscriptions = if (subscriptions != null || previousSubscriptions.isNotEmpty()) {
            val tags = ProfileNodeSubscription.proxyTags(cleaned).toSet()
            (subscriptions ?: previousSubscriptions).map { source ->
                source.copy(tags = source.tags.map { tag ->
                    renamedNode?.takeIf { it.first == tag }?.second ?: tag
                }.filter { it in tags })
            }
        } else emptyList()
        ProfileNodeSubscription.read(nextSubscriptions.map { it.toWire() })
        val sourcesChanged = previousSubscriptions != nextSubscriptions
        if (!changed && updatedAt == null && !sourcesChanged) return
        val savedAt = updatedAt ?: if (changed && profile.typed.type == TypedProfile.Type.Local) Date() else null

        val apply = changed && profile.id == Settings.selectedProfile
        if (apply) {
            beforeSave()
            validateRunningCertificate(cleaned)
        }
        val previousUpdatedAt = Date(profile.typed.lastUpdated.time)
        val previousMode = Settings.serviceMode
        val restore = mutableListOf<suspend () -> Unit>()
        if (changed) restore.add {
            if (previous != null) write(file, previous)
            else check(!file.exists() || file.delete()) { "Unable to restore profile file" }
        }
        if (savedAt != null || sourcesChanged) restore.add {
            profile.typed.lastUpdated = previousUpdatedAt
            profile.typed.subscriptions = previousSubscriptions
            check(ProfileManager.update(profile) == 1) { "Profile no longer exists" }
        }
        if (apply) restore.add {
            if (Settings.serviceMode != previousMode) Settings.saveServiceMode(previousMode)
        }
        ProfileChange.apply(
            save = {
                snapshotMutex.withLock {
                    beforeCommit()
                    if (apply) {
                        beforeSave()
                        validateRunningCertificate(cleaned)
                    }
                    if (changed) write(file, cleaned)
                    if (savedAt != null || sourcesChanged) {
                        if (savedAt != null) profile.typed.lastUpdated = savedAt
                        profile.typed.subscriptions = nextSubscriptions
                        check(ProfileManager.update(profile) == 1) { "Profile no longer exists" }
                    }
                }
            },
            restore = restore,
            restoreBarrier = { work -> snapshotMutex.withLock { work() } },
            applyService = { recover -> if (apply) applySelected(recover) },
        )
        if (changed) cleanupResourcesLocked()
    }

    /** Run only after successful commit/application, with [mutex] still held. */
    suspend fun cleanupResourcesLocked() {
        val files = try {
            ProfileManager.list().map { File(it.typed.path) }
        } catch (_: Exception) {
            return
        }
        ProfileResourceFiles.clean(File(Application.application.filesDir, "configs"), files)
    }

    fun write(file: File, content: String) = write(file) { it.write(content.toByteArray()) }

    fun write(file: File, writeContent: (OutputStream) -> Unit) {
        val atomic = AtomicFile(file)
        try {
            val stream = atomic.startWrite()
            try {
                writeContent(stream)
                atomic.finishWrite(stream)
            } catch (e: Exception) {
                atomic.failWrite(stream)
                throw e
            }
        } finally {
            writeGeneration.incrementAndGet()
        }
    }
}
