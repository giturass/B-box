package io.nekohasekai.sfa.mcp

import android.content.Context
import android.net.VpnService
import io.nekohasekai.libbox.CommandClashMode
import io.nekohasekai.libbox.CommandClientHandler
import io.nekohasekai.libbox.CommandClientOptions
import io.nekohasekai.libbox.CommandConnections
import io.nekohasekai.libbox.CommandGroup
import io.nekohasekai.libbox.CommandLog
import io.nekohasekai.libbox.CommandStatus
import io.nekohasekai.libbox.ConnectionEvents
import io.nekohasekai.libbox.ConnectionSortByDate
import io.nekohasekai.libbox.ConnectionStateActive
import io.nekohasekai.libbox.ConnectionStateAll
import io.nekohasekai.libbox.ConnectionStateClosed
import io.nekohasekai.libbox.LogEntry
import io.nekohasekai.libbox.OutboundGroup
import io.nekohasekai.libbox.OutboundGroupItem
import io.nekohasekai.libbox.StatusMessage
import io.nekohasekai.libbox.checkConfig
import io.nekohasekai.libbox.extractUICaptureHosts
import io.nekohasekai.libbox.formatConfig
import io.nekohasekai.libbox.getUIConfigGroups
import io.nekohasekai.libbox.newCommandClient
import io.nekohasekai.libbox.newConnections
import io.nekohasekai.libbox.newStandaloneCommandClient
import io.nekohasekai.libbox.openUICapture
import io.nekohasekai.libbox.queryUICapture
import io.nekohasekai.libbox.readUICapture
import io.nekohasekai.libbox.readUICaptureBody
import io.nekohasekai.libbox.readUICaptureStatus
import io.nekohasekai.libbox.readUIRuntimeMemory
import io.nekohasekai.libbox.selectUIConfigGroup
import io.nekohasekai.libbox.stopUICapture
import io.nekohasekai.libbox.version
import io.nekohasekai.sfa.Application
import io.nekohasekai.sfa.BuildConfig
import io.nekohasekai.sfa.backend.log.LogLevel
import io.nekohasekai.sfa.backend.model.Connection
import io.nekohasekai.sfa.backend.model.Group
import io.nekohasekai.sfa.bg.BackgroundProfileService
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.bg.ServiceConnection
import io.nekohasekai.sfa.bg.ServiceNotification
import io.nekohasekai.sfa.constant.Alert
import io.nekohasekai.sfa.constant.ServiceMode
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.database.Profile
import io.nekohasekai.sfa.database.ProfileContent
import io.nekohasekai.sfa.database.ProfileFormat
import io.nekohasekai.sfa.database.ProfileManager
import io.nekohasekai.sfa.database.Settings
import io.nekohasekai.sfa.database.TypedProfile
import io.nekohasekai.sfa.flutter.CaptureSettings
import io.nekohasekai.sfa.flutter.MitmCertificate
import io.nekohasekai.sfa.utils.CommandTarget
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.File
import java.net.URI

/**
 * Real Android/libbox backend implementation for MCP tools.
 * Runs in the default process so AI agents can operate even after the :ui process exits.
 */
internal class McpBackendExecutor(
    private val context: Context,
    private val onProfilesMutated: () -> Unit = {},
) : McpToolExecutor {
    companion object {
        private const val MAX_PLACEHOLDER_PROFILES = 16
    }

    private val captureDir = File(context.noBackupFilesDir, "http-debug")
    private val capturesStoreDir = File(captureDir, "captures")
    private val captureSettings = CaptureSettings(captureDir)
    private val placeholdersLock = Any()
    private val placeholdersByProfile = LinkedHashMap<Long, McpRedactor.PlaceholderSession>(16, 0.75f, true)
    private val jsonParser = Json { ignoreUnknownKeys = true }
    private val prettyJson = Json { prettyPrint = true }

    fun clearPlaceholders() {
        synchronized(placeholdersLock) {
            placeholdersByProfile.clear()
        }
    }

    private fun getOrCreatePlaceholderSession(profileId: Long): McpRedactor.PlaceholderSession =
        synchronized(placeholdersLock) {
            placeholdersByProfile[profileId]?.let { return it }
            while (placeholdersByProfile.size >= MAX_PLACEHOLDER_PROFILES && placeholdersByProfile.isNotEmpty()) {
                val oldestKey = placeholdersByProfile.entries.iterator().next().key
                placeholdersByProfile.remove(oldestKey)
            }
            McpRedactor.PlaceholderSession().also { placeholdersByProfile[profileId] = it }
        }

    private fun getPlaceholderSession(profileId: Long): McpRedactor.PlaceholderSession? =
        synchronized(placeholdersLock) { placeholdersByProfile[profileId] }

    private fun requireLocal() {
        require(!CommandTarget.isRemote) {
            "MCP operations are only available for the local service; disconnect remote control first"
        }
    }

    private fun requireRunningServer() =
        BoxService.dashboardServer?.takeIf { BoxService.currentStatus == Status.Started }
            ?: error("Start the local sing-box service first")

    private suspend fun ensureInitialized() {
        withContext(Dispatchers.IO) {
            Settings.dataStore.initialize()
            Application.application.setupLibbox()
        }
    }

    private suspend fun resolveProfile(profileId: Long?): Profile {
        val targetId = profileId ?: Settings.selectedProfile
        require(targetId > 0L) { "No profile selected" }
        return ProfileManager.get(targetId) ?: error("Profile $targetId does not exist")
    }

    override suspend fun getAppStatus(config: McpConfig): JsonObject {
        ensureInitialized()
        val status = BoxService.currentStatus
        val selectedId = Settings.selectedProfile
        val selectedProfile = if (selectedId > 0L) ProfileManager.get(selectedId) else null
        val runtimeMemory = withContext(Dispatchers.IO) { runCatching { readUIRuntimeMemory() }.getOrNull() }
        val captureStatus = withContext(Dispatchers.IO) {
            runCatching { jsonParser.parseToJsonElement(readUICaptureStatus()) as? JsonObject }.getOrNull()
        }
        val liveStatusResult = if (!CommandTarget.isRemote && status == Status.Started) {
            runCatching { queryLiveStatusSnapshot() }
        } else {
            null
        }
        val liveStatus = liveStatusResult?.getOrNull()
        val liveStatusError = liveStatusResult?.exceptionOrNull()
        return buildJsonObject {
            put("appVersion", BuildConfig.VERSION_NAME)
            put("coreVersion", version())
            put("isRemote", CommandTarget.isRemote)
            put("serviceStatus", status.name)
            put("serviceMode", Settings.serviceMode)
            put("selectedProfileId", selectedId)
            put("selectedProfileName", selectedProfile?.name.orEmpty())
            if (liveStatus != null) {
                put("connectionsCount", liveStatus.connectionsCount)
                put("uplinkTotal", liveStatus.uplinkTotal)
                put("downlinkTotal", liveStatus.downlinkTotal)
                put("clashModes", buildJsonArray { liveStatus.clashModes.forEach { add(JsonPrimitive(it)) } })
                put("selectedClashMode", liveStatus.selectedClashMode)
            } else if (liveStatusError != null) {
                put("liveStatusError", McpRedactor.redactText(liveStatusError.message ?: liveStatusError.toString()))
            }
            if (runtimeMemory != null) {
                put(
                    "memory",
                    buildJsonObject {
                        put("totalBytes", runtimeMemory.total)
                        put("heapInuseBytes", runtimeMemory.heapInuse)
                        put("goroutines", runtimeMemory.goroutines)
                    },
                )
            }
            if (captureStatus != null) {
                put("capture", captureStatus)
            }
            put(
                "mcpPolicy",
                buildJsonObject {
                    put("redactSensitiveData", config.redactSensitiveData)
                    put("allowCaptureRead", config.allowCaptureRead)
                    put("allowConfigRead", config.allowConfigRead)
                    put("allowAppControl", config.allowAppControl)
                    put("allowConfigWrite", config.allowConfigWrite)
                },
            )
        }
    }

    override suspend fun listProfiles(config: McpConfig): JsonObject {
        ensureInitialized()
        val selectedId = Settings.selectedProfile
        val profiles = withContext(Dispatchers.IO) { ProfileManager.list() }
        return buildJsonObject {
            put("selectedProfileId", selectedId)
            put(
                "profiles",
                buildJsonArray {
                    for (profile in profiles) {
                        add(
                            buildJsonObject {
                                put("id", profile.id)
                                put("name", profile.name)
                                put("selected", profile.id == selectedId)
                                put("default", profile.typed.isDefault)
                                put("type", if (profile.typed.type == TypedProfile.Type.Remote) "remote" else "local")
                                put("updatedAt", profile.typed.lastUpdated.time)
                                put("autoUpdate", profile.typed.autoUpdate)
                                put("intervalMinutes", profile.typed.autoUpdateInterval)
                                if (profile.typed.remoteURL.isNotEmpty()) {
                                    put(
                                        "url",
                                        if (config.redactSensitiveData) {
                                            McpRedactor.redactSubscriptionUrl(profile.typed.remoteURL)
                                        } else {
                                            profile.typed.remoteURL
                                        },
                                    )
                                }
                                put("subscriptionSourcesCount", profile.typed.subscriptions.size)
                            },
                        )
                    }
                },
            )
        }
    }

    override suspend fun listProxyGroups(config: McpConfig): JsonObject {
        ensureInitialized()
        requireLocal()
        val groups: List<Group> = if (BoxService.currentStatus == Status.Started) {
            queryLiveGroups()
        } else {
            withContext(Dispatchers.IO) {
                ProfileContent.mutex.withLock {
                    val profile = resolveProfile(null)
                    val content = File(profile.typed.path).readText()
                    ProfileContent.snapshotMutex.withLock {
                        if (BoxService.currentStatus == Status.Stopped) {
                            getUIConfigGroups(content).map { Group(it) }
                        } else {
                            emptyList()
                        }
                    }
                }
            }
        }
        return buildJsonObject {
            put("serviceStatus", BoxService.currentStatus.name)
            put(
                "groups",
                buildJsonArray {
                    for (group in groups) {
                        add(
                            buildJsonObject {
                                put("tag", group.tag)
                                put("type", group.displayType)
                                put("selectable", group.selectable)
                                put("selected", group.selected)
                                put(
                                    "items",
                                    buildJsonArray {
                                        for (item in group.items) {
                                            add(
                                                buildJsonObject {
                                                    put("tag", item.tag)
                                                    put("type", item.displayType)
                                                    put("delayMs", item.urlTestDelay)
                                                    put("testedAt", item.urlTestTime)
                                                },
                                            )
                                        }
                                    },
                                )
                            },
                        )
                    }
                },
            )
        }
    }

    override suspend fun listConnections(config: McpConfig, state: String, query: String, limit: Int): JsonObject {
        ensureInitialized()
        requireLocal()
        require(BoxService.currentStatus == Status.Started) { "Start the local sing-box service to inspect live connections" }
        val stateCode = when (state) {
            "active" -> ConnectionStateActive.toInt()
            "closed" -> ConnectionStateClosed.toInt()
            "all" -> ConnectionStateAll.toInt()
            else -> throw IllegalArgumentException("state must be 'active', 'closed', or 'all'")
        }
        val connections = queryLiveConnections(stateCode, query).take(limit)
        return buildJsonObject {
            put("state", state)
            put("count", connections.size)
            put(
                "connections",
                buildJsonArray {
                    for (conn in connections) {
                        add(
                            buildJsonObject {
                                put("id", conn.id)
                                put("network", conn.network)
                                put("inbound", conn.inbound)
                                put("inboundType", conn.inboundType)
                                put("source", conn.source)
                                put("destination", conn.displayDestination)
                                put("domain", conn.domain)
                                put("protocol", conn.protocolName)
                                put("rule", conn.rule)
                                put("outbound", conn.outbound)
                                put("outboundType", conn.outboundType)
                                put("chain", buildJsonArray { conn.chain.forEach { add(JsonPrimitive(it)) } })
                                put("createdAt", conn.createdAt)
                                if (conn.closedAt != null) put("closedAt", conn.closedAt)
                                put("uploadTotal", conn.uploadTotal)
                                put("downloadTotal", conn.downloadTotal)
                                conn.processInfo?.let { proc ->
                                    put(
                                        "packages",
                                        buildJsonArray { proc.packageNames.forEach { add(JsonPrimitive(it)) } },
                                    )
                                }
                            },
                        )
                    }
                },
            )
        }
    }

    override suspend fun getLogs(config: McpConfig, level: String?, query: String, limit: Int): JsonObject {
        ensureInitialized()
        requireLocal()
        require(BoxService.currentStatus == Status.Started) { "Start the local sing-box service to read live logs" }
        val maxPriority = level?.let { raw ->
            LogLevel.entries.firstOrNull { it.label.equals(raw, ignoreCase = true) || it.name.equals(raw, ignoreCase = true) }?.priority
                ?: throw IllegalArgumentException("Unknown log level: $raw")
        }
        val lowerQuery = query.trim().lowercase()
        val ansi = Regex("\u001B\\[[;\\d]*m")
        val rawLogs = queryLiveLogs()
        val filtered = rawLogs
            .asSequence()
            .filter { entry -> maxPriority == null || entry.level <= maxPriority }
            .map { entry ->
                val clean = entry.message.replace(ansi, "")
                val safe = if (config.redactSensitiveData) McpRedactor.redactText(clean) else clean
                LogLevel.from(entry.level).label to safe
            }
            .filter { (_, msg) -> lowerQuery.isEmpty() || msg.lowercase().contains(lowerQuery) }
            .toList()
            .takeLast(limit)
        return buildJsonObject {
            put("count", filtered.size)
            put("redacted", config.redactSensitiveData)
            put(
                "entries",
                buildJsonArray {
                    for ((lvl, msg) in filtered) {
                        add(
                            buildJsonObject {
                                put("level", lvl)
                                put("message", msg)
                            },
                        )
                    }
                },
            )
        }
    }

    override suspend fun routeMatchTest(config: McpConfig, args: JsonObject): JsonObject {
        ensureInitialized()
        requireLocal()
        val server = requireRunningServer()
        val target = args["target"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        require(target.isNotEmpty()) { "Missing required argument: target" }
        val payload = buildJsonObject {
            put("target", target)
            args["network"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("network", it) }
            args["port"]?.jsonPrimitive?.intOrNull?.takeIf { it in 1..65535 }?.let { put("port", it) }
            args["protocol"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("protocol", it) }
            args["inbound"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("inbound", it) }
            args["package"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("package", it) }
            put("resolveDns", args["resolveDns"]?.jsonPrimitive?.booleanOrNull ?: true)
        }
        val raw = withContext(Dispatchers.IO) { server.testUIRouteMatch(payload.toString()) }
        return jsonParser.parseToJsonElement(raw) as JsonObject
    }

    override suspend fun listDnsTransports(config: McpConfig): JsonObject {
        ensureInitialized()
        requireLocal()
        val server = requireRunningServer()
        val raw = withContext(Dispatchers.IO) { server.listUIDNSTransports() }
        val parsed = jsonParser.parseToJsonElement(raw) as JsonObject
        return if (config.redactSensitiveData) McpRedactor.redactConfig(parsed) as JsonObject else parsed
    }

    override suspend fun dnsLookup(config: McpConfig, args: JsonObject): JsonObject {
        ensureInitialized()
        requireLocal()
        val server = requireRunningServer()
        val domain = args["domain"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        require(domain.isNotEmpty()) { "Missing required argument: domain" }
        val payload = buildJsonObject {
            put("domain", domain)
            args["recordType"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("recordType", it) }
            args["server"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("server", it) }
            put("disableCache", args["disableCache"]?.jsonPrimitive?.booleanOrNull == true)
        }
        val raw = withContext(Dispatchers.IO) { server.queryUIDNS(payload.toString()) }
        return jsonParser.parseToJsonElement(raw) as JsonObject
    }

    override suspend fun endpointProbe(config: McpConfig, args: JsonObject): JsonObject {
        ensureInitialized()
        requireLocal()
        val server = requireRunningServer()
        val target = args["target"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        require(target.isNotEmpty()) { "Missing required argument: target" }
        rejectLoopbackProbeTarget(target)
        val timeoutMs = (args["timeoutMs"]?.jsonPrimitive?.intOrNull ?: 10_000).coerceIn(1_000, 30_000)
        val payload = buildJsonObject {
            put("target", target)
            args["mode"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("mode", it) }
            args["port"]?.jsonPrimitive?.intOrNull?.takeIf { it in 1..65535 }?.let { put("port", it) }
            args["sni"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("sni", it) }
            args["outbound"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }?.let { put("outbound", it) }
            put("insecure", args["insecure"]?.jsonPrimitive?.booleanOrNull == true)
            put("timeoutMs", timeoutMs)
        }
        val raw = withContext(Dispatchers.IO) { server.probeUIEndpoint(payload.toString()) }
        val parsed = jsonParser.parseToJsonElement(raw) as JsonObject
        return if (config.redactSensitiveData) McpRedactor.redactEndpointProbe(parsed) else parsed
    }

    private fun rejectLoopbackProbeTarget(target: String) {
        val host = if (target.contains("://")) {
            runCatching { URI(target).host }.getOrNull().orEmpty()
        } else {
            val trimmed = target.trim()
            if (trimmed.startsWith("[")) trimmed.substringAfter('[').substringBefore(']')
            else trimmed.substringBefore(':')
        }.lowercase()
        val blocked = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" || host.startsWith("127.")
        require(!blocked) { "Probing loopback addresses via MCP is not allowed" }
    }

    override suspend fun captureStatus(config: McpConfig): JsonObject {
        ensureInitialized()
        requireLocal()
        val raw = withContext(Dispatchers.IO) {
            openUICapture(capturesStoreDir.absolutePath)
            readUICaptureStatus()
        }
        return jsonParser.parseToJsonElement(raw) as JsonObject
    }

    override suspend fun captureQuery(
        config: McpConfig,
        query: String,
        filter: String,
        sort: String,
        limit: Int,
        offset: Int,
    ): JsonObject {
        ensureInitialized()
        requireLocal()
        val request = buildJsonObject {
            put("query", query)
            put("filter", normalizeCaptureFilter(filter))
            put("sort", sort)
            put("limit", limit)
            put("offset", offset)
        }
        val raw = withContext(Dispatchers.IO) {
            openUICapture(capturesStoreDir.absolutePath)
            queryUICapture(request.toString())
        }
        val parsed = jsonParser.parseToJsonElement(raw) as JsonObject
        return if (config.redactSensitiveData) McpRedactor.redactCaptureQueryPage(parsed) else parsed
    }

    override suspend fun captureDetail(config: McpConfig, id: String): JsonObject {
        ensureInitialized()
        requireLocal()
        val raw = withContext(Dispatchers.IO) {
            openUICapture(capturesStoreDir.absolutePath)
            readUICapture(id)
        }
        val parsed = jsonParser.parseToJsonElement(raw) as JsonObject
        return if (config.redactSensitiveData) McpRedactor.redactCaptureDetail(parsed) else parsed
    }

    override suspend fun captureBody(
        config: McpConfig,
        id: String,
        direction: String,
        offset: Long,
        raw: Boolean,
    ): JsonObject {
        ensureInitialized()
        requireLocal()
        val bodyJson = withContext(Dispatchers.IO) {
            openUICapture(capturesStoreDir.absolutePath)
            readUICaptureBody(id, direction == "response", offset, raw)
        }
        val parsed = jsonParser.parseToJsonElement(bodyJson) as JsonObject
        return if (config.redactSensitiveData) McpRedactor.redactCapturePreview(parsed) else parsed
    }

    override suspend fun captureDomains(config: McpConfig, query: String): JsonObject {
        ensureInitialized()
        requireLocal()
        val raw = withContext(Dispatchers.IO) {
            openUICapture(capturesStoreDir.absolutePath)
            extractUICaptureHosts(query)
        }
        val domains = jsonParser.parseToJsonElement(raw) as JsonArray
        return buildJsonObject {
            put("count", domains.size)
            put("domains", domains)
        }
    }

    override suspend fun serviceControl(config: McpConfig, action: String): JsonObject {
        ensureInitialized()
        requireLocal()
        when (action) {
            "start" -> {
                if (BoxService.currentStatus == Status.Started) {
                    return buildJsonObject {
                        put("action", "start")
                        put("status", Status.Started.name)
                        put("changed", false)
                    }
                }
                require(BoxService.currentStatus == Status.Stopped) { "Wait for the service to finish transitioning" }
                require(Settings.selectedProfile != -1L) { "No profile selected" }
                val mode = withContext(Dispatchers.IO) { Settings.detectServiceMode() }
                if (mode == ServiceMode.VPN) {
                    require(VpnService.prepare(context) == null) {
                        "VPN permission has not been granted; start the service once from the B-box UI"
                    }
                }
                if (Settings.dynamicNotification) {
                    require(ServiceNotification.checkPermission()) {
                        "Notification permission is required for dynamic notification"
                    }
                }
                awaitServiceTransition(target = Status.Started) {
                    BoxService.startNow()
                    Settings.startedByUser = true
                }
                return buildJsonObject {
                    put("action", "start")
                    put("status", BoxService.currentStatus.name)
                    put("changed", true)
                }
            }
            "stop" -> {
                if (BoxService.currentStatus == Status.Stopped) {
                    return buildJsonObject {
                        put("action", "stop")
                        put("status", Status.Stopped.name)
                        put("changed", false)
                    }
                }
                awaitServiceTransition(target = Status.Stopped) {
                    BoxService.stop()
                }
                return buildJsonObject {
                    put("action", "stop")
                    put("status", BoxService.currentStatus.name)
                    put("changed", true)
                }
            }
            "reload" -> {
                require(BoxService.currentStatus == Status.Started) { "Local service is not running" }
                val bg = BackgroundProfileService(context)
                try {
                    bg.prepare()
                    bg.apply(recover = false)
                } finally {
                    bg.close()
                }
                return buildJsonObject {
                    put("action", "reload")
                    put("status", BoxService.currentStatus.name)
                }
            }
            else -> throw IllegalArgumentException("action must be 'start', 'stop', or 'reload'")
        }
    }

    private suspend fun awaitServiceTransition(target: Status, trigger: suspend () -> Unit) {
        val statusFlow = MutableStateFlow(BoxService.currentStatus)
        val alertError = CompletableDeferred<String>()
        val connection = ServiceConnection(
            context,
            object : ServiceConnection.Callback {
                override fun onServiceStatusChanged(status: Status) {
                    statusFlow.value = status
                }

                override fun onServiceAlert(type: Alert, message: String?) {
                    alertError.complete(message ?: "Service reported $type")
                }
            },
        )
        withContext(Dispatchers.Main) { connection.connect() }
        try {
            trigger()
            withTimeout(15_000L) {
                statusFlow.first { current ->
                    if (alertError.isCompleted) error(alertError.getCompleted())
                    current == target
                }
            }
        } finally {
            withContext(Dispatchers.Main) { connection.disconnect() }
        }
    }

    override suspend fun selectProxyNode(config: McpConfig, group: String, tag: String): JsonObject {
        ensureInitialized()
        requireLocal()
        if (BoxService.currentStatus == Status.Started) {
            val groups = queryLiveGroups()
            val found = groups.firstOrNull { it.tag == group } ?: error("Group '$group' does not exist")
            require(found.selectable) { "Group '$group' is selected automatically by sing-box" }
            require(found.items.any { it.tag == tag }) { "Node '$tag' is not a member of group '$group'" }
            withContext(Dispatchers.IO) {
                checkNotNull(newStandaloneCommandClient()).use { it.selectOutbound(group, tag) }
            }
        } else {
            withContext(Dispatchers.IO) {
                ProfileContent.mutex.withLock {
                    ProfileContent.requireStableService()
                    val profile = resolveProfile(null)
                    val content = File(profile.typed.path).readText()
                    ProfileContent.snapshotMutex.withLock {
                        require(BoxService.currentStatus == Status.Stopped) { "Wait for the local service to finish transitioning" }
                        selectUIConfigGroup(content, group, tag)
                    }
                }
            }
        }
        onProfilesMutated()
        return buildJsonObject {
            put("group", group)
            put("selected", tag)
        }
    }

    override suspend fun urlTestGroup(config: McpConfig, tag: String): JsonObject {
        ensureInitialized()
        requireLocal()
        require(BoxService.currentStatus == Status.Started) { "Start the local service before running URL tests" }
        val groups = queryLiveGroups()
        val known = groups.any { it.tag == tag || it.items.any { item -> item.tag == tag } }
        require(known) { "Group or node '$tag' does not exist" }
        withContext(Dispatchers.IO) {
            checkNotNull(newStandaloneCommandClient()).use { it.urlTest(tag) }
        }
        return buildJsonObject {
            put("tag", tag)
            put("started", true)
            put("async", true)
        }
    }

    override suspend fun setClashMode(config: McpConfig, mode: String): JsonObject {
        ensureInitialized()
        requireLocal()
        require(BoxService.currentStatus == Status.Started) { "Start the local service before switching modes" }
        val status = queryLiveStatusSnapshot()
        require(mode in status.clashModes) {
            "Mode '$mode' is not provided by the active configuration (available: ${status.clashModes.joinToString(", ")})"
        }
        withContext(Dispatchers.IO) {
            checkNotNull(newStandaloneCommandClient()).use { it.setClashMode(mode) }
        }
        return buildJsonObject {
            put("mode", mode)
        }
    }

    override suspend fun closeConnections(config: McpConfig, id: String?, closeAll: Boolean): JsonObject {
        ensureInitialized()
        requireLocal()
        require(BoxService.currentStatus == Status.Started) { "Local service is not running" }
        withContext(Dispatchers.IO) {
            checkNotNull(newStandaloneCommandClient()).use { client ->
                if (closeAll) client.closeConnections()
                else client.closeConnection(requireNotNull(id))
            }
        }
        return buildJsonObject {
            put("closed", if (closeAll) "all" else requireNotNull(id))
        }
    }

    override suspend fun captureControl(config: McpConfig, action: String): JsonObject {
        ensureInitialized()
        requireLocal()
        return when (action) {
            "start" -> {
                val running = BoxService.dashboardConfig.value
                    ?: error("Start the local service before starting capture")
                require(BoxService.currentStatus == Status.Started) { "Start the local service before starting capture" }
                val rawStatus = withContext(Dispatchers.IO) {
                    openUICapture(capturesStoreDir.absolutePath)
                    val value = captureSettings.config()
                    ProfileContent.mutex.withLock {
                        requireLocal()
                        require(BoxService.currentStatus == Status.Started && running === BoxService.dashboardConfig.value) {
                            "Local service changed; retry starting capture"
                        }
                        synchronized(MitmCertificate.accessLock) {
                            running.server.startUICapture(capturesStoreDir.absolutePath, value)
                        }
                    }
                    readUICaptureStatus()
                }
                jsonParser.parseToJsonElement(rawStatus) as JsonObject
            }
            "stop" -> {
                val rawStatus = withContext(Dispatchers.IO) {
                    stopUICapture()
                    readUICaptureStatus()
                }
                jsonParser.parseToJsonElement(rawStatus) as JsonObject
            }
            else -> throw IllegalArgumentException("action must be 'start' or 'stop'")
        }
    }

    override suspend fun dnsClearCache(config: McpConfig): JsonObject {
        ensureInitialized()
        requireLocal()
        val server = requireRunningServer()
        withContext(Dispatchers.IO) { server.clearUIDNSCache() }
        return buildJsonObject { put("cleared", true) }
    }

    override suspend fun readProfileConfig(config: McpConfig, profileId: Long?, section: String?): JsonObject {
        ensureInitialized()
        requireLocal()
        return withContext(Dispatchers.IO) {
            ProfileContent.mutex.withLock {
                val profile = resolveProfile(profileId)
                val raw = File(profile.typed.path).readText()
                val revision = ProfileContent.revision(raw)
                val formatted = formatConfig(raw)
                val parsed = parseConfigJsonObject(formatted, jsonParser)
                val outputElement: JsonElement = if (config.redactSensitiveData) {
                    val session = getOrCreatePlaceholderSession(profile.id)
                    McpRedactor.redactConfig(parsed, session)
                } else {
                    parsed
                }
                val rootObj = outputElement as JsonObject
                val selectedValue = if (section != null) {
                    rootObj[section] ?: throw IllegalArgumentException("Section '$section' not found in profile")
                } else {
                    rootObj
                }
                buildJsonObject {
                    put("profileId", profile.id)
                    put("name", profile.name)
                    put("revision", revision)
                    put("redacted", config.redactSensitiveData)
                    if (section != null) put("section", section)
                    put("config", selectedValue)
                }
            }
        }
    }

    override suspend fun validateConfig(config: McpConfig, content: String, profileId: Long?): JsonObject {
        ensureInitialized()
        requireLocal()
        val resolvedContent = withContext(Dispatchers.IO) {
            val stripped = ProfileFormat.stripBom(content)
            val parsed = parseConfigJsonObject(stripped, jsonParser)
            if (stripped.contains("<<REDACTED:")) {
                ProfileContent.mutex.withLock {
                    val profile = resolveProfile(profileId)
                    val originalRaw = formatConfig(File(profile.typed.path).readText())
                    val originalObj = parseConfigJsonObject(originalRaw, jsonParser)
                    val session = getPlaceholderSession(profile.id)
                        ?: throw IllegalArgumentException("No redaction session for profile ${profile.id}; call read_profile_config first")
                    McpRedactor.restoreConfigPlaceholders(parsed, originalObj, session).toString()
                }
            } else {
                stripped
            }
        }
        return withContext(Dispatchers.IO) {
            try {
                checkConfig(resolvedContent)
                buildJsonObject {
                    put("valid", true)
                }
            } catch (error: Exception) {
                buildJsonObject {
                    put("valid", false)
                    put("error", McpRedactor.redactText(error.message ?: error.toString()))
                }
            }
        }
    }

    override suspend fun formatConfig(config: McpConfig, content: String): JsonObject {
        ensureInitialized()
        requireLocal()
        val stripped = ProfileFormat.stripBom(content)
        val output = withContext(Dispatchers.IO) {
            if (!config.redactSensitiveData) {
                formatConfig(stripped)
            } else {
                val directFormatted = runCatching { formatConfig(stripped) }
                if (directFormatted.isSuccess) {
                    val parsed = parseConfigJsonObject(directFormatted.getOrThrow(), jsonParser)
                    val redacted = McpRedactor.redactConfig(parsed)
                    prettyJson.encodeToString(JsonElement.serializer(), redacted)
                } else {
                    val originalError = directFormatted.exceptionOrNull()!!
                    val formattedWithSession = if (stripped.contains("<<REDACTED:")) {
                        formatRedactedWithActiveSession(stripped)
                    } else {
                        null
                    }
                    formattedWithSession ?: throw originalError
                }
            }
        }
        return buildJsonObject {
            put("formatted", output)
            put("redacted", config.redactSensitiveData)
        }
    }

    private suspend fun formatRedactedWithActiveSession(stripped: String): String? {
        val selectedId = Settings.selectedProfile
        if (selectedId <= 0L) return null
        val session = getPlaceholderSession(selectedId) ?: return null
        return runCatching {
            ProfileContent.mutex.withLock {
                val profile = ProfileManager.get(selectedId) ?: return@withLock null
                val parsed = parseConfigJsonObject(stripped, jsonParser)
                val originalRaw = formatConfig(File(profile.typed.path).readText())
                val originalObj = parseConfigJsonObject(originalRaw, jsonParser)
                val restored = McpRedactor.restoreConfigPlaceholders(parsed, originalObj, session)
                val formatted = formatConfig(restored.toString())
                val formattedObj = parseConfigJsonObject(formatted, jsonParser)
                val redacted = McpRedactor.redactConfig(formattedObj, session)
                prettyJson.encodeToString(JsonElement.serializer(), redacted)
            }
        }.getOrNull()
    }

    override suspend fun patchProfileConfig(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        patch: JsonObject,
    ): JsonObject = mutateProfileConfig(config, profileId, expectedRevision) { originalObj, _ ->
        applyJsonMergePatch(originalObj, patch) as JsonObject
    }

    override suspend fun writeProfileConfig(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        content: String,
    ): JsonObject = mutateProfileConfig(config, profileId, expectedRevision) { _, _ ->
        parseConfigJsonObject(content, jsonParser)
    }

    override suspend fun addRouteRule(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        rule: JsonObject,
        position: String,
    ): JsonObject = mutateProfileConfig(config, profileId, expectedRevision) { originalObj, _ ->
        val route = (originalObj["route"] as? JsonObject) ?: JsonObject(emptyMap())
        val existingRules = (route["rules"] as? JsonArray)?.toMutableList() ?: mutableListOf()
        val canonicalCandidate = runCatching {
            val wrapper = buildJsonObject {
                put("route", buildJsonObject { put("rules", buildJsonArray { add(rule) }) })
            }
            val formatted = formatConfig(wrapper.toString())
            val parsed = parseConfigJsonObject(formatted, jsonParser)
            ((parsed["route"] as? JsonObject)?.get("rules") as? JsonArray)?.firstOrNull() as? JsonObject
        }.getOrNull()?.let(::canonicalizeRouteRule) ?: canonicalizeRouteRule(rule)
        if (existingRules.any { existing ->
                (existing as? JsonObject)?.let(::canonicalizeRouteRule) == canonicalCandidate
            }
        ) {
            throw IllegalArgumentException("Routing rule already exists")
        }
        val insertIndex = when (position) {
            "top" -> 0
            "bottom" -> existingRules.size
            else -> {
                val preambleActions = setOf("sniff", "hijack-dns", "resolve")
                var idx = 0
                while (idx < existingRules.size) {
                    val action = ((existingRules[idx] as? JsonObject)?.get("action") as? JsonPrimitive)?.contentOrNull
                    if (action in preambleActions) idx++ else break
                }
                idx
            }
        }
        existingRules.add(insertIndex, rule)
        val updatedRoute = buildJsonObject {
            for ((k, v) in route) {
                if (k != "rules") put(k, v)
            }
            put("rules", JsonArray(existingRules))
        }
        buildJsonObject {
            for ((k, v) in originalObj) {
                if (k != "route") put(k, v)
            }
            put("route", updatedRoute)
        }
    }

    override suspend fun manageMitmHosts(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        addHosts: List<String>,
        removeHosts: List<String>,
        enabled: Boolean?,
    ): JsonObject {
        require(addHosts.isNotEmpty() || removeHosts.isNotEmpty() || enabled != null) {
            "Provide at least one of 'add', 'remove', or 'enabled'"
        }
        return mutateProfileConfig(config, profileId, expectedRevision) { originalObj, _ ->
            val experimental = (originalObj["experimental"] as? JsonObject) ?: JsonObject(emptyMap())
            val mitm = (experimental["mitm"] as? JsonObject) ?: JsonObject(emptyMap())
            val currentHosts = extractStringList(mitm["hosts"]).toMutableList()
            val removeSet = removeHosts.map { it.lowercase() }.toSet()
            currentHosts.removeAll { it.lowercase() in removeSet }
            for (host in addHosts) {
                if (currentHosts.none { it.equals(host, ignoreCase = true) }) {
                    currentHosts.add(host)
                }
            }
            val updatedMitm = buildJsonObject {
                for ((k, v) in mitm) {
                    if (k != "hosts" && (enabled == null || k != "enabled")) put(k, v)
                }
                if (enabled != null) put("enabled", enabled)
                put("hosts", buildJsonArray { currentHosts.forEach { add(JsonPrimitive(it)) } })
            }
            val updatedExperimental = buildJsonObject {
                for ((k, v) in experimental) {
                    if (k != "mitm") put(k, v)
                }
                put("mitm", updatedMitm)
            }
            buildJsonObject {
                for ((k, v) in originalObj) {
                    if (k != "experimental") put(k, v)
                }
                put("experimental", updatedExperimental)
            }
        }
    }

    private suspend fun mutateProfileConfig(
        config: McpConfig,
        profileId: Long?,
        expectedRevision: String,
        transform: (originalObj: JsonObject, profile: Profile) -> JsonObject,
    ): JsonObject {
        ensureInitialized()
        requireLocal()
        val bg = BackgroundProfileService(context)
        return try {
            val result = withContext(Dispatchers.IO) {
                ProfileContent.mutex.withLock {
                    requireLocal()
                    val profile = resolveProfile(profileId)
                    val file = File(profile.typed.path)
                    val previousRaw = file.readText()
                    require(ProfileContent.revision(previousRaw) == expectedRevision) {
                        "Configuration changed; call read_profile_config again before writing"
                    }
                    val originalFormatted = formatConfig(previousRaw)
                    val originalObj = parseConfigJsonObject(originalFormatted, jsonParser)
                    val candidateRawObj = transform(originalObj, profile)
                    val resolvedObj = if (candidateRawObj.toString().contains("<<REDACTED:")) {
                        val session = getPlaceholderSession(profile.id)
                            ?: throw IllegalArgumentException("No redaction session for profile ${profile.id}; call read_profile_config first")
                        McpRedactor.restoreConfigPlaceholders(candidateRawObj, originalObj, session) as JsonObject
                    } else {
                        candidateRawObj
                    }
                    McpRedactor.validateConfigWriteBoundaries(resolvedObj, originalObj)
                    val formattedNext = formatConfig(resolvedObj.toString())
                    ProfileContent.replaceLocked(
                        profile = profile,
                        content = formattedNext,
                        expectedRevision = expectedRevision,
                        beforeSave = { bg.prepare() },
                        normalizeTemplateAuto = true,
                        applySelected = { recover -> bg.apply(recover) },
                    )
                    val savedText = file.readText()
                    val newRevision = ProfileContent.revision(savedText)
                    buildJsonObject {
                        put("saved", true)
                        put("profileId", profile.id)
                        put("name", profile.name)
                        put("revision", newRevision)
                        put("appliedToService", profile.id == Settings.selectedProfile && BoxService.currentStatus == Status.Started)
                    }
                }
            }
            onProfilesMutated()
            result
        } finally {
            bg.close()
        }
    }

    private data class LiveStatusSnapshot(
        val connectionsCount: Int,
        val uplinkTotal: Long,
        val downlinkTotal: Long,
        val clashModes: List<String>,
        val selectedClashMode: String,
    )

    private suspend fun queryLiveStatusSnapshot(): LiveStatusSnapshot = withContext(Dispatchers.IO) {
        val statusDeferred = CompletableDeferred<StatusMessage>()
        val modeDeferred = CompletableDeferred<Pair<List<String>, String>>()
        val options = CommandClientOptions(
            commands = listOf(CommandStatus, CommandClashMode),
            statusInterval = 500_000_000L,
        )
        val client = checkNotNull(
            newCommandClient(
                object : CommandClientHandler {
                    override fun connected() {}
                    override fun disconnected(message: String) {
                        val err = IllegalStateException(message.ifBlank { "Disconnected from sing-box status stream" })
                        statusDeferred.completeExceptionally(err)
                        modeDeferred.completeExceptionally(err)
                    }
                    override fun writeStatus(message: StatusMessage) {
                        statusDeferred.complete(message)
                    }
                    override fun initializeClashMode(modeList: List<String>, currentMode: String) {
                        modeDeferred.complete(modeList to currentMode)
                    }
                    override fun updateClashMode(newMode: String) {}
                    override fun writeGroups(message: List<OutboundGroup>) {}
                    override fun writeOutbounds(message: List<OutboundGroupItem>) {}
                    override fun setDefaultLogLevel(level: Int) {}
                    override fun clearLogs() {}
                    override fun writeLogs(messageList: List<LogEntry>) {}
                    override fun writeConnectionEvents(events: ConnectionEvents?) {
                        events?.close()
                    }
                },
                options,
            ),
        )
        try {
            client.connect()
            val status = try {
                withTimeout(2500L) { statusDeferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("Timed out waiting for sing-box status snapshot")
            }
            val modes = try {
                withTimeout(1000L) { modeDeferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("Timed out waiting for sing-box clash mode snapshot")
            }
            LiveStatusSnapshot(
                connectionsCount = status.connectionsIn,
                uplinkTotal = status.uplinkTotal,
                downlinkTotal = status.downlinkTotal,
                clashModes = modes.first,
                selectedClashMode = modes.second,
            )
        } finally {
            client.use { runCatching { it.disconnect() } }
        }
    }

    private suspend fun queryLiveGroups(): List<Group> = withContext(Dispatchers.IO) {
        val deferred = CompletableDeferred<List<Group>>()
        val options = CommandClientOptions(commands = listOf(CommandGroup), statusInterval = 1_000_000_000L)
        val client = checkNotNull(
            newCommandClient(
                object : CommandClientHandler {
                    override fun connected() {}
                    override fun disconnected(message: String) {
                        deferred.completeExceptionally(
                            IllegalStateException(message.ifBlank { "Disconnected from sing-box group stream" }),
                        )
                    }
                    override fun writeGroups(message: List<OutboundGroup>) {
                        deferred.complete(message.map { Group(it) })
                    }
                    override fun writeOutbounds(message: List<OutboundGroupItem>) {}
                    override fun setDefaultLogLevel(level: Int) {}
                    override fun clearLogs() {}
                    override fun writeLogs(messageList: List<LogEntry>) {}
                    override fun writeStatus(message: StatusMessage) {}
                    override fun initializeClashMode(modeList: List<String>, currentMode: String) {}
                    override fun updateClashMode(newMode: String) {}
                    override fun writeConnectionEvents(events: ConnectionEvents?) {
                        events?.close()
                    }
                },
                options,
            ),
        )
        try {
            client.connect()
            try {
                withTimeout(3000L) { deferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("Timed out waiting for proxy groups from sing-box")
            }
        } finally {
            client.use { runCatching { it.disconnect() } }
        }
    }

    private suspend fun queryLiveConnections(stateCode: Int, query: String): List<Connection> = withContext(Dispatchers.IO) {
        val deferred = CompletableDeferred<List<Connection>>()
        val options = CommandClientOptions(commands = listOf(CommandConnections), statusInterval = 1_000_000_000L)
        val client = checkNotNull(
            newCommandClient(
                object : CommandClientHandler {
                    override fun connected() {}
                    override fun disconnected(message: String) {
                        deferred.completeExceptionally(
                            IllegalStateException(message.ifBlank { "Disconnected from sing-box connections stream" }),
                        )
                    }
                    override fun writeConnectionEvents(events: ConnectionEvents?) {
                        if (events == null) return
                        events.use { pending ->
                            val store = checkNotNull(newConnections())
                            try {
                                store.applyEvents(pending)
                                val list = store.query(stateCode, ConnectionSortByDate.toInt(), query, 0).items.map { Connection.from(it) }
                                deferred.complete(list)
                            } finally {
                                store.close()
                            }
                        }
                    }
                    override fun writeGroups(message: List<OutboundGroup>) {}
                    override fun writeOutbounds(message: List<OutboundGroupItem>) {}
                    override fun setDefaultLogLevel(level: Int) {}
                    override fun clearLogs() {}
                    override fun writeLogs(messageList: List<LogEntry>) {}
                    override fun writeStatus(message: StatusMessage) {}
                    override fun initializeClashMode(modeList: List<String>, currentMode: String) {}
                    override fun updateClashMode(newMode: String) {}
                },
                options,
            ),
        )
        try {
            client.connect()
            try {
                withTimeout(3000L) { deferred.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("Timed out waiting for connections snapshot from sing-box")
            }
        } finally {
            client.use { runCatching { it.disconnect() } }
        }
    }

    private suspend fun queryLiveLogs(): List<LogEntry> = withContext(Dispatchers.IO) {
        val collected = mutableListOf<LogEntry>()
        val firstBatch = CompletableDeferred<Unit>()
        val options = CommandClientOptions(commands = listOf(CommandLog), statusInterval = 1_000_000_000L)
        val client = checkNotNull(
            newCommandClient(
                object : CommandClientHandler {
                    override fun connected() {}
                    override fun disconnected(message: String) {
                        firstBatch.completeExceptionally(
                            IllegalStateException(message.ifBlank { "Disconnected from sing-box log stream" }),
                        )
                    }
                    override fun writeLogs(messageList: List<LogEntry>) {
                        synchronized(collected) {
                            collected.addAll(messageList)
                        }
                        firstBatch.complete(Unit)
                    }
                    override fun writeGroups(message: List<OutboundGroup>) {}
                    override fun writeOutbounds(message: List<OutboundGroupItem>) {}
                    override fun setDefaultLogLevel(level: Int) {}
                    override fun clearLogs() {}
                    override fun writeStatus(message: StatusMessage) {}
                    override fun initializeClashMode(modeList: List<String>, currentMode: String) {}
                    override fun updateClashMode(newMode: String) {}
                    override fun writeConnectionEvents(events: ConnectionEvents?) {
                        events?.close()
                    }
                },
                options,
            ),
        )
        try {
            client.connect()
            try {
                withTimeout(2500L) { firstBatch.await() }
            } catch (_: TimeoutCancellationException) {
                throw IllegalStateException("Timed out waiting for logs from sing-box")
            }
            synchronized(collected) { collected.toList() }
        } finally {
            client.use { runCatching { it.disconnect() } }
        }
    }
}

internal fun parseConfigJsonObject(
    raw: String,
    jsonParser: Json = Json { ignoreUnknownKeys = true },
): JsonObject {
    val clean = ProfileFormat.stripJsonComments(ProfileFormat.stripBom(raw)).trim()
    return jsonParser.parseToJsonElement(clean) as? JsonObject
        ?: throw IllegalArgumentException("Configuration must be a JSON object")
}

internal fun normalizeCaptureFilter(filter: String): String = when (filter.trim().lowercase()) {
    "", "all" -> "All"
    "active" -> "Active"
    "captured" -> "Captured"
    "finished", "closed" -> "Finished"
    else -> filter.trim()
}

internal fun canonicalizeRouteRule(rule: JsonObject): JsonObject = buildJsonObject {
    for ((key, value) in rule) {
        if (key == "action" && (value as? JsonPrimitive)?.takeIf { it.isString }?.content == "route") {
            continue
        }
        if (key == "type" && (value as? JsonPrimitive)?.takeIf { it.isString }?.content == "default") {
            continue
        }
        if (key == "rules" && value is JsonArray) {
            put(
                key,
                buildJsonArray {
                    for (child in value) {
                        add(if (child is JsonObject) canonicalizeRouteRule(child) else child)
                    }
                },
            )
        } else {
            put(key, value)
        }
    }
}
