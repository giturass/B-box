package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.setUILANProxyEnabled
import io.nekohasekai.libbox.setUIConfigNode
import io.nekohasekai.libbox.removeUIRetiredCaptureOptions
import io.nekohasekai.libbox.removeUIConfigNodes
import io.nekohasekai.libbox.preserveUIConfigNodes
import io.nekohasekai.libbox.getUIDefaultConfig
import io.nekohasekai.libbox.formatConfig
import io.nekohasekai.libbox.describeProfileModulePanels
import io.nekohasekai.libbox.describeProfileModule
import io.nekohasekai.libbox.decodeProfileContent
import io.nekohasekai.libbox.checkConfig
import io.nekohasekai.libbox.ProfileTypeRemote
import io.nekohasekai.libbox.ProfileTypeLocal
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.Profile
import io.nekohasekai.sfa.database.ProfileChange
import io.nekohasekai.sfa.database.ProfileContent
import io.nekohasekai.sfa.database.ProfileDefaultTemplate
import io.nekohasekai.sfa.database.ProfileFormat
import io.nekohasekai.sfa.database.ProfileManager
import io.nekohasekai.sfa.database.ProfileNodeSubscription
import io.nekohasekai.sfa.database.ProfileSubscription
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.database.TypedProfile
import io.nekohasekai.sfa.utils.CommandTarget
import io.nekohasekai.sfa.utils.HTTPClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.File
import java.io.InputStream
import java.net.URI
import java.net.URISyntaxException
import java.nio.charset.CharacterCodingException
import java.util.Date
import java.util.UUID

internal class BoxProfiles(
    private val beforeApply: suspend () -> Unit = { ProfileContent.requireStableService() },
    private val download: suspend (String) -> String = HTTPClient::getString,
    private val applySelected: suspend (recover: Boolean) -> Unit,
) {
    private val mutex = ProfileContent.mutex

    suspend fun get(id: Long): Profile = ProfileManager.get(id) ?: error("Profile no longer exists")

    /** A real local profile stays available even when subscriptions already exist. */
    suspend fun ensureDefault(): Long {
        mutex.withLock {
            ProfileManager.list().firstOrNull { it.typed.isDefault }?.also { profile ->
                if (profile.name == "Default profile") {
                    profile.name = "Profile file"
                    check(ProfileManager.update(profile) == 1) { "Profile no longer exists" }
                }
            }?.id
        }?.let { return it }
        return savePrepared(PreparedSave(
            id = 0L, name = "Profile file", url = "", interval = 60, autoUpdate = false,
            content = getUIDefaultConfig(), updatedAt = null, expectedRevision = null, isDefault = true,
        ))
    }

    suspend fun list(): List<Map<String, Any>> {
        ensureDefault()
        return ProfileManager.list().map { it.toWire() }
    }

    suspend fun read(id: Long): String = mutex.withLock { File(get(id).typed.path).readText() }

    suspend fun config(id: Long): Map<String, Any?> = mutex.withLock { configLocked(id) }

    private fun statsFromRoot(root: JSONObject): Map<String, Int> {
        val outbounds = root.optJSONArray("outbounds")
        var groupCount = 0
        for (index in 0 until (outbounds?.length() ?: 0)) {
            if (outbounds?.optJSONObject(index)?.optString("type") in setOf("selector", "urltest")) groupCount++
        }
        val route = root.optJSONObject("route")
        return mapOf(
            "groups" to groupCount, "outbounds" to (outbounds?.length() ?: 0),
            "rules" to (route?.optJSONArray("rules")?.length() ?: 0),
            "ruleSets" to (route?.optJSONArray("rule_set")?.length() ?: 0),
            "dnsServers" to (root.optJSONObject("dns")?.optJSONArray("servers")?.length() ?: 0),
            "endpoints" to (root.optJSONArray("endpoints")?.length() ?: 0),
            "modules" to (root.optJSONObject("experimental")?.optJSONArray("modules")?.length() ?: 0),
        )
    }

    private suspend fun configLocked(id: Long): Map<String, Any?> {
        val content = File(get(id).typed.path).readText()
        val formatted = formatConfig(content)
        val root = JSONObject(formatted)
        return mapOf("content" to content, "formatted" to formatted, "revision" to revision(content), "stats" to statsFromRoot(root))
    }

    suspend fun stats(id: Long): Any? = mutex.withLock {
        val file = File(get(id).typed.path)
        if (file.length() > 64L * 1024 * 1024) return@withLock null
        runCatching { statsFromRoot(JSONObject(file.readText())) }.getOrNull()
    }

    suspend fun <T> withRevision(id: Long, expectedRevision: String, use: (String) -> T): T = mutex.withLock {
        val content = File(get(id).typed.path).readText()
        require(revision(content) == expectedRevision) { "Configuration changed; reload it before saving" }
        use(content)
    }

    suspend fun moduleDetails(id: Long, expectedRevision: String, moduleId: String? = null): String {
        val content = withRevision(id, expectedRevision) { it }
        return if (moduleId == null) describeProfileModulePanels(content) else describeProfileModule(content, moduleId)
    }

    suspend fun moduleCheck(id: Long, expectedRevision: String, modules: String, checkIds: List<String>) {
        withRevision(id, expectedRevision) { content -> checkModulesContent(content, modules, checkIds) }
    }

    suspend fun writeContent(id: Long, content: String, expectedRevision: String): Map<String, Any?> = mutex.withLock {
        writeContentLocked(id, content, expectedRevision, normalizeTemplateAuto = true)
    }

    /** Network edits target the opened profile, including one that is not selected. */
    suspend fun setNode(id: Long, tag: String, content: String, expectedRevision: String): Map<String, Any?> = mutex.withLock {
        require(tag.isNotEmpty()) { "A node name is required" }
        val previous = File(get(id).typed.path).readText()
        require(revision(previous) == expectedRevision) { "Configuration changed; reload it before saving" }
        val edited = setUIConfigNode(previous, tag, content)
        writeContentLocked(id, edited, expectedRevision, normalizeTemplateAuto = true,
            renamedNode = tag to JSONObject(content).getString("tag"))
    }

    suspend fun removeNode(id: Long, tag: String, expectedRevision: String): Map<String, Any?> = mutex.withLock {
        require(tag.isNotEmpty()) { "A node name is required" }
        val profile = get(id)
        val previous = File(profile.typed.path).readText()
        require(revision(previous) == expectedRevision) { "Configuration changed; reload it before saving" }
        val edited = removeUIConfigNodes(previous, JSONArray(listOf(tag)).toString(),
            ProfileDefaultTemplate.usesAutoGroup(profile, previous))
        writeContentLocked(id, edited, expectedRevision)
    }

    internal data class PreparedResource(
        val id: Long, val profilePath: String, val revision: String, val section: String,
        val name: String, val pending: File, val destination: File,
    ) : Closeable {
        override fun close() { pending.delete() }
    }

    /** Copy a document incrementally, without holding the configuration or bridge operation lock. */
    suspend fun prepareResource(id: Long, section: String, expectedRevision: String, name: String, input: InputStream): PreparedResource {
        require(section in setOf("scripts", "http_rewrite")) { "Invalid resource section" }
        val profilePath = mutex.withLock {
            val path = get(id).typed.path
            require(revision(File(path).readText()) == expectedRevision) { "Configuration changed; reload it before saving" }
            path
        }
        val displayName = name.substringAfterLast('/').substringAfterLast('\\').ifBlank { "resource" }
        val extension = displayName.substringAfterLast('.', "").takeIf { it.matches(Regex("[A-Za-z0-9]+")) }
        val directory = File(profilePath).parentFile ?: error("Profile directory is unavailable")
        val destination = File(directory, "resource-${UUID.randomUUID()}${extension?.let { ".$it" }.orEmpty()}")
        val pending = File.createTempFile(".resource-", ".pending", directory)
        try {
            coroutineScope {
                val copying = async(Dispatchers.IO) {
                    val context = currentCoroutineContext()
                    try {
                        pending.outputStream().use { output ->
                            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                            while (true) {
                                context.ensureActive()
                                val count = input.read(buffer)
                                if (count < 0) break
                                output.write(buffer, 0, count)
                            }
                            context.ensureActive()
                            output.fd.sync()
                        }
                    } catch (failure: Exception) {
                        // A provider can report IOException when cancellation
                        // closes its stream. Preserve coroutine cancellation.
                        context.ensureActive()
                        throw failure
                    }
                }
                try {
                    copying.await()
                } catch (cancelled: CancellationException) {
                    // Closing also releases a provider pipe blocked in read().
                    runCatching { input.close() }.onFailure(cancelled::addSuppressed)
                    throw cancelled
                }
            }
            return PreparedResource(id, profilePath, expectedRevision, section, displayName, pending, destination)
        } catch (failure: Exception) {
            pending.delete()
            throw failure
        }
    }

    suspend fun commitResource(resource: PreparedResource, beforeCommit: () -> Unit = {}): Map<String, Any?> = mutex.withLock {
        beforeCommit()
        currentCoroutineContext().ensureActive()
        val profile = get(resource.id)
        require(profile.typed.path == resource.profilePath) { "Profile changed; reload it before saving" }
        val profileFile = File(resource.profilePath)
        val previous = profileFile.readText()
        require(revision(previous) == resource.revision) { "Configuration changed; reload it before saving" }
        val root = JSONObject(previous)
        val experimental = root.optJSONObject("experimental") ?: JSONObject().also { root.put("experimental", it) }
        val section = experimental.optJSONObject(resource.section) ?: JSONObject().also { experimental.put(resource.section, it) }
        val resources = section.optJSONObject("resources") ?: JSONObject().also { section.put("resources", it) }
        var name = resource.name
        var suffix = 2
        while (resources.has(name)) name = "${resource.name} (${suffix++})"
        resources.put(name, JSONObject().put("data_type", "file").put("data", resource.destination.name))
        val content = root.toString()
        validate(content)
        currentCoroutineContext().ensureActive()
        beforeCommit()
        require(!resource.destination.exists() && resource.pending.renameTo(resource.destination)) { "Unable to save resource file" }
        try {
            ProfileContent.replaceLocked(profile, content, expectedRevision = resource.revision,
                beforeSave = { beforeCommit(); beforeApply() }, applySelected = applySelected)
            configLocked(resource.id) + mapOf("importedResource" to mapOf("name" to name, "path" to resource.destination.name))
        } catch (failure: Exception) {
            // A failed recovery can leave the new config on disk. Keep its resource
            // until that state is repaired, instead of breaking it a second time.
            if (runCatching { !profileFile.readText().contains(resource.destination.name) }.getOrDefault(false)) {
                resource.destination.delete()
            }
            throw failure
        }
    }

    suspend fun setLanProxy(id: Long, expectedRevision: String, enabled: Boolean, initialPort: Int): Map<String, Any?> = mutex.withLock {
        require(!CommandTarget.isRemote) { "Disconnect remote session to edit local profiles" }
        require(id == Settings.selectedProfile) { "Selected profile changed; reload it before saving" }
        val previous = File(get(id).typed.path).readText()
        require(revision(previous) == expectedRevision) { "Configuration changed; reload it before saving" }
        val content = setUILANProxyEnabled(previous, enabled, initialPort)
        val saved = writeContentLocked(id, content, expectedRevision)
        if (previous == content && id == Settings.selectedProfile) applySelected(false)
        saved
    }

    private suspend fun writeContentLocked(id: Long, content: String, expectedRevision: String,
        normalizeTemplateAuto: Boolean = false, renamedNode: Pair<String, String>? = null): Map<String, Any?> {
        val profile = get(id)
        ProfileContent.replaceLocked(profile, content, expectedRevision = expectedRevision, beforeSave = beforeApply,
            normalizeTemplateAuto = normalizeTemplateAuto, renamedNode = renamedNode, applySelected = applySelected)
        cleanupOrphanResources(File(profile.typed.path).parentFile)
        return configLocked(id)
    }

    suspend fun select(id: Long, serviceStatus: () -> Status) = mutex.withLock {
        get(id)
        ProfileContent.requireStableService(serviceStatus())
        val previous = Settings.selectedProfile
        val previousMode = Settings.serviceMode
        ProfileChange.apply(
            save = {
                ProfileContent.snapshotMutex.withLock {
                    ProfileContent.requireStableService(serviceStatus())
                    Settings.saveProfileSelection(id)
                }
            },
            restore = listOf<suspend () -> Unit>({
                Settings.saveProfileSelection(previous, previousMode)
            }),
            restoreBarrier = { work -> ProfileContent.snapshotMutex.withLock { work() } },
            applyService = applySelected,
        )
    }

    internal data class PreparedSave(
        val id: Long, val name: String, val url: String, val interval: Int, val autoUpdate: Boolean,
        val content: String?, val updatedAt: Long?, val expectedRevision: String?,
        val isDefault: Boolean = false,
    )

    /** URL-only node imports use BoxNodeSubscriptions; this accepts complete profile files. */
    suspend fun prepareSave(args: Map<String, Any?>): PreparedSave {
        val id = (args["id"] as? Number)?.toLong() ?: 0L
        require(id >= 0L) { "Invalid profile ID" }
        val name = (args["name"] as? String)?.trim().orEmpty()
        require(name.isNotEmpty()) { "A profile name is required" }
        val url = (args["url"] as? String)?.trim().orEmpty()
        if (url.isNotEmpty()) validateUrl(url)
        val interval = (args["interval"] as? Number)?.toInt() ?: 60
        require(interval >= 15) { "Update interval must be at least 15 minutes" }
        val content = (args["content"] as? String)?.let(ProfileFormat::stripBom) ?: if (id == 0L) {
            require(url.isEmpty()) { "Import node subscriptions into the selected profile" }
            getUIDefaultConfig()
        } else null
        content?.let { validate(removeUIRetiredCaptureOptions(it)) }
        return PreparedSave(id, name, url, interval, url.isNotEmpty() && args["autoUpdate"] == true,
            content, (args["updatedAt"] as? Number)?.toLong()?.takeIf { it >= 0L && args["content"] is String },
            args["revision"] as? String)
    }

    suspend fun save(args: Map<String, Any?>): Long = savePrepared(prepareSave(args))

    suspend fun savePrepared(request: PreparedSave, beforeCommit: () -> Unit = {}): Long = mutex.withLock {
        beforeCommit()
        val id = request.id
        if (request.isDefault) ProfileManager.list().firstOrNull { it.typed.isDefault }?.let { return@withLock it.id }
        val previousProfile = if (id == 0L) null else get(id)
        require(previousProfile?.typed?.isDefault != true || request.url.isEmpty()) { "The default profile must remain local" }
        val file = if (id == 0L) File(Application.application.filesDir, "configs/${UUID.randomUUID()}.json")
            else File(previousProfile!!.typed.path)
        val oldContent = if (file.exists()) file.readText() else null
        val supplied = ProfileFormat.stripBom(request.content ?: oldContent ?: error("Profile file is missing"))
        val cleaned = preserveUIConfigNodes(supplied, removeUIRetiredCaptureOptions(supplied))
        val preserved = preserveUIConfigNodes(oldContent.orEmpty(), cleaned)
        val profileType = if (request.url.isEmpty()) TypedProfile.Type.Local else TypedProfile.Type.Remote
        val defaultProfile = previousProfile?.typed?.isDefault ?: request.isDefault
        val content = if (request.content != null) {
            ProfileDefaultTemplate.normalizeAutoGroup(preserved, profileType, defaultProfile)
        } else preserved
        validate(content)
        val changed = content != oldContent
        val previousSubscriptions = previousProfile?.typed?.subscriptions.orEmpty()
        val existingTags = if (previousSubscriptions.isNotEmpty()) ProfileNodeSubscription.proxyTags(content).toSet() else emptySet()
        if (id != 0L && request.content != null && changed) {
            require(oldContent != null && request.expectedRevision == revision(oldContent)) { "Configuration changed; reload it before saving" }
        }
        val oldSelection = Settings.selectedProfile
        val oldMode = Settings.serviceMode
        val select = id == 0L && oldSelection == -1L
        val apply = changed && (id == oldSelection || select)
        if (apply) beforeApply()
        val profile = Profile(id, previousProfile?.userOrder ?: ProfileManager.nextOrder(), request.name, previousProfile?.icon,
            TypedProfile().apply {
                path = file.path
                type = profileType
                remoteURL = request.url
                autoUpdate = request.autoUpdate
                autoUpdateInterval = request.interval
                isDefault = defaultProfile
                subscriptions = previousSubscriptions.map { source -> source.copy(tags = source.tags.filter { it in existingTags }) }
                lastUpdated = when {
                    id == 0L -> Date(if (request.url.isNotEmpty()) request.updatedAt ?: System.currentTimeMillis() else System.currentTimeMillis())
                    changed && type == TypedProfile.Type.Local -> Date()
                    else -> Date(previousProfile!!.typed.lastUpdated.time)
                }
            })
        val restore = listOf<suspend () -> Unit>(
            { if (oldContent != null) write(file, oldContent) else check(!file.exists() || file.delete()) { "Unable to remove profile file" } },
            { if (previousProfile != null) check(ProfileManager.update(previousProfile) == 1) else if (profile.id != 0L) ProfileManager.delete(profile) },
            { if (apply) Settings.saveProfileSelection(oldSelection, oldMode) },
        )
        ProfileChange.apply(
            save = {
                ProfileContent.snapshotMutex.withLock {
                    beforeCommit()
                    if (apply) beforeApply()
                    check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs()) { "Unable to create configuration directory" }
                    if (changed) write(file, content)
                    if (id == 0L) ProfileManager.create(profile) else check(ProfileManager.update(profile) == 1) { "Profile no longer exists" }
                    if (select) Settings.saveProfileSelection(profile.id)
                }
            },
            restore = restore,
            restoreBarrier = { work -> ProfileContent.snapshotMutex.withLock { work() } },
            applyService = { recover -> if (apply) applySelected(recover) },
        )
        profile.id
    }

    suspend fun prepareUpdate(id: Long): ProfileSubscription = mutex.withLock {
        ProfileSubscription.captureLocked(get(id)).also { validateUrl(it.url) }
    }

    suspend fun downloadUpdate(snapshot: ProfileSubscription): String = download(snapshot.url)

    suspend fun commitUpdate(snapshot: ProfileSubscription, content: String, beforeCommit: () -> Unit = {}) = mutex.withLock {
        beforeCommit()
        val profile = snapshot.currentLocked()
        val resolved = snapshot.resolvedContentLocked(profile, content)
        ProfileContent.replaceLocked(profile, resolved.content, updatedAt = Date(),
            preserveLocalNodes = !resolved.fullConfig,
            beforeSave = { beforeCommit(); beforeApply() }, applySelected = applySelected)
    }

    suspend fun update(id: Long) {
        val snapshot = prepareUpdate(id)
        val content = downloadUpdate(snapshot)
        commitUpdate(snapshot, content)
    }

    suspend fun delete(id: Long) = mutex.withLock {
        require(id != Settings.selectedProfile) { "Select another profile before deleting this one" }
        val profile = get(id)
        require(!profile.typed.isDefault) { "The default profile cannot be deleted" }
        val profileFile = File(profile.typed.path)
        ProfileManager.delete(profile)
        profileFile.delete()
        cleanupOrphanResources(profileFile.parentFile)
    }

    private suspend fun cleanupOrphanResources(directory: File?) {
        if (directory == null || !directory.isDirectory) return
        val candidates = directory.listFiles { file ->
            file.isFile && managedResourceFile.matches(file.name)
        }.orEmpty()
        if (candidates.isEmpty()) return
        val referenced = mutableSetOf<String>()
        for (profile in ProfileManager.list()) {
            val file = File(profile.typed.path)
            if (!file.isFile) continue
            val names = runCatching { collectReferencedResources(file.readText()) }.getOrNull() ?: return
            referenced.addAll(names)
        }
        for (file in candidates) {
            if (file.name !in referenced) file.delete()
        }
    }

    suspend fun reorder(ids: List<Long>) = mutex.withLock {
        val profiles = ProfileManager.list()
        require(ids.size == profiles.size && ids.toSet() == profiles.map { it.id }.toSet()) { "Profile list changed; refresh and retry" }
        val byId = profiles.associateBy { it.id }
        ProfileManager.update(ids.mapIndexed { index, id -> byId.getValue(id).apply { userOrder = index.toLong() } })
    }

    fun decode(data: ByteArray, name: String): Map<String, Any?> {
        val text = ProfileFormat.stripBom(data.toString(Charsets.UTF_8))
        if (ProfileFormat.looksLikeJsonDocument(text)) {
            when (val detected = ProfileFormat.classify(text)) {
                is ProfileFormat.Result.Config -> return mapOf("name" to name.substringBeforeLast('.'), "content" to detected.content)
                is ProfileFormat.Result.InvalidConfig -> throw detected.error
                ProfileFormat.Result.NotConfig -> throw IllegalArgumentException("Not a complete sing-box configuration")
            }
        }
        val profile = decodeProfileContent(data)
        validate(profile.config)
        require(profile.type == ProfileTypeLocal || profile.type == ProfileTypeRemote) { "Unsupported profile type" }
        val remote = profile.type == ProfileTypeRemote
        val url = if (remote) validateUrl(profile.remotePath) else ""
        return mapOf("name" to profile.name, "content" to profile.config,
            "remote" to remote, "url" to url, "autoUpdate" to (remote && profile.autoUpdate),
            "interval" to if (remote) profile.autoUpdateInterval.coerceAtLeast(15) else 60,
            "updatedAt" to if (remote) profile.lastUpdated.coerceAtLeast(0) else 0L)
    }

    companion object {
        fun revision(content: String): String = ProfileContent.revision(content)
        fun validate(content: String) = ProfileContent.validate(content)

        internal fun readModuleFile(input: InputStream, documentName: String, attachment: Boolean): Map<String, String> {
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                require(output.size() + count <= 4 * 1024 * 1024) { "Module files must not exceed 4 MiB" }
                output.write(buffer, 0, count)
            }
            val name = documentName.substringAfterLast('/').substringAfterLast('\\')
            val bytes = output.toByteArray()
            if (attachment) {
                return mapOf("name" to name, "base64" to android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP))
            }
            val content = try {
                bytes.decodeToString(throwOnInvalidSequence = true)
            } catch (error: CharacterCodingException) {
                throw IllegalArgumentException("Surge modules must be UTF-8 text", error)
            }
            require('\u0000' !in content) { "Surge modules must be UTF-8 text" }
            return mapOf("name" to name, "content" to content)
        }

        /** Validate candidate modules as enabled without changing the saved profile or service. */
        fun checkModulesContent(content: String, modules: String, checkIds: List<String>) {
            require(checkIds.isNotEmpty() && checkIds.all(String::isNotBlank) && checkIds.toSet().size == checkIds.size) {
                "Select unique module IDs to validate"
            }
            val candidates = JSONArray(modules)
            val checked = checkIds.toSet()
            val seen = mutableSetOf<String>()
            for (index in 0 until candidates.length()) {
                val candidate = candidates.getJSONObject(index)
                val id = candidate.opt("id") as? String
                require(!id.isNullOrBlank() && seen.add(id)) { "Each module must have a unique non-empty ID" }
                if (id in checked) candidate.put("enabled", true)
            }
            require(seen.containsAll(checked)) { "A module selected for validation no longer exists" }
            val temporary = JSONObject(formatConfig(content))
            val experimental = temporary.optJSONObject("experimental") ?: JSONObject().also { temporary.put("experimental", it) }
            experimental.put("modules", candidates)
            checkConfig(temporary.toString())
        }

        private val managedResourceFile = Regex("^resource-[0-9a-fA-F-]+(?:\\.[A-Za-z0-9]+)?$")

        internal fun collectReferencedResources(content: String): Set<String> {
            val result = mutableSetOf<String>()
            val experimental = JSONObject(content).optJSONObject("experimental") ?: return result
            for (sectionName in listOf("http_rewrite", "scripts")) {
                val resources = experimental.optJSONObject(sectionName)?.optJSONObject("resources") ?: continue
                for (key in resources.keys()) {
                    val entry = resources.optJSONObject(key) ?: continue
                    val data = entry.optString("data")
                    if (managedResourceFile.matches(data)) result.add(data)
                }
            }
            return result
        }

        fun validateUrl(value: String): String {
            val uri = URI(value)
            require(uri.scheme in listOf("https", "http") && !uri.host.isNullOrBlank()) { "Enter an HTTP or HTTPS URL" }
            return value
        }

        fun validateModuleUrl(value: String): String {
            val message = "Enter an HTTP or HTTPS URL without embedded credentials"
            val uri = try {
                URI(value)
            } catch (_: URISyntaxException) {
                // URI's exception message can include a private module URL.
                throw IllegalArgumentException(message)
            }
            require(uri.scheme in listOf("https", "http") && !uri.host.isNullOrBlank() &&
                uri.rawUserInfo == null && (uri.port == -1 || uri.port in 1..65535)) { message }
            return value
        }

        fun write(file: File, content: String) = ProfileContent.write(file, content)
    }
}

internal fun Profile.toWire(): Map<String, Any> = mapOf(
    "id" to id,
    "name" to name,
    "remote" to (typed.type == TypedProfile.Type.Remote),
    "default" to typed.isDefault,
    "url" to typed.remoteURL,
    "updatedAt" to typed.lastUpdated.time,
    "autoUpdate" to typed.autoUpdate,
    "interval" to typed.autoUpdateInterval,
    "subscriptions" to typed.subscriptions.map { it.toWire() },
)
