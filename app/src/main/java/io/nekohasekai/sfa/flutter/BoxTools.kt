package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.formatNATMapping
import io.nekohasekai.libbox.formatNATFiltering
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import io.nekohasekai.sfa.backend.tools.MaxRuntimeOption
import io.nekohasekai.sfa.backend.tools.NetBirdTarget
import io.nekohasekai.sfa.backend.tools.NetBirdViewModel
import io.nekohasekai.sfa.backend.tools.NetworkQualityViewModel
import io.nekohasekai.sfa.backend.tools.VPNStatusViewModel
import io.nekohasekai.sfa.backend.tools.STUNTestViewModel
import io.nekohasekai.sfa.backend.tools.TaildropFiles
import io.nekohasekai.sfa.backend.tools.TaildropSendFile
import io.nekohasekai.sfa.backend.tools.TaildropSendManager
import io.nekohasekai.sfa.backend.tools.TaildropViewModel
import io.nekohasekai.sfa.backend.tools.TailscalePeerData
import io.nekohasekai.sfa.backend.tools.TailscalePingViewModel
import io.nekohasekai.sfa.backend.tools.TailscaleStatusViewModel
import io.nekohasekai.sfa.backend.usbip.USBIPStatusViewModel
import io.nekohasekai.sfa.bg.BoxService
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.usbip.USBIPManager
import io.nekohasekai.sfa.utils.AppLifecycleObserver
import io.nekohasekai.sfa.utils.CommandTarget
import io.nekohasekai.sfa.utils.CommandClient
import io.nekohasekai.sfa.utils.RemoteControlManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.Closeable

internal class BoxTools(private val activity: BoxHost, private val emit: (String, Any?) -> Unit) : Closeable {
    private val scope = activity.lifecycleScope
    private val provider = ViewModelProvider(activity)
    val tailscale = provider[TailscaleStatusViewModel::class.java]
    val vpn = provider[VPNStatusViewModel::class.java]
    private val netBird = provider[NetBirdViewModel::class.java]
    private val netBirdTarget = MutableStateFlow<NetBirdTarget?>(null)
    private val usb = provider[USBIPStatusViewModel::class.java]
    private val stun = provider[STUNTestViewModel::class.java]
    private val quality = provider[NetworkQualityViewModel::class.java]
    private val ping = provider[TailscalePingViewModel::class.java]
    private val inbox = provider[TaildropViewModel::class.java]
    private val jobs = mutableListOf<Job>()
    private val usbController = BoxUsb(activity)
    private val ssh = BoxSSH(scope, tailscale, emit)
    private val terminalSettings = BoxTerminalSettings(activity)
    private var inboxTag: String? = null
    private var pingPeer: Pair<String, String>? = null
    private var sessionKey: Long? = null
    private val detailsVisible = MutableStateFlow(false)
    private val outboundsVisible = MutableStateFlow(false)
    private val availability = MutableStateFlow(false to 0L)
    private val outbounds = CommandClient(scope, CommandClient.ConnectionType.Outbounds, object : CommandClient.Handler {
        override fun updateOutbounds(outbounds: List<io.nekohasekai.libbox.OutboundGroupItem>) {
            emit("outbounds", outbounds.map { mapOf("tag" to it.tag, "type" to it.type) })
        }
    })

    val running: Boolean
        get() = if (CommandTarget.isRemote) RemoteControlManager.isConnected.value else activity.serviceStatus.value == Status.Started

    init {
        jobs += scope.launch {
            combine(
                activity.serviceStatus, AppLifecycleObserver.isForeground,
                RemoteControlManager.remoteServer, RemoteControlManager.isConnected,
            ) { status, foreground, remote, connected ->
                val available = if (remote != null) connected else status == Status.Started
                Triple(foreground && available, available, remote?.id ?: 0L)
            }.distinctUntilChanged().collect { (connected, available, target) ->
                tailscale.cancel()
                vpn.cancel()
                if (sessionKey != target || !available) {
                    stun.onVpnDisconnected()
                    quality.onVpnDisconnected()
                    pingPeer = null
                    ping.stopPing()
                    inbox.cancel()
                    inboxTag = null
                }
                sessionKey = target
                availability.value = connected to target
                if (connected) {
                    // Authentication and incoming Taildrop notices remain subscribed
                    // even when no tool detail page is visible.
                    tailscale.subscribe()
                    vpn.subscribe()
                } else {
                    inbox.cancel()
                }
            }
        }
        jobs += scope.launch {
            tailscale.uiState.collect { state ->
                if (!state.hasUpdate) return@collect
                inboxTag?.let { tag ->
                    if (state.endpoints.any { it.endpointTag == tag && it.running && it.canShareFiles }) {
                        inbox.subscribe(tag)
                    } else {
                        inboxTag = null
                        inbox.cancel()
                    }
                }
                pingPeer?.let { (tag, id) ->
                    val endpoint = state.endpoints.firstOrNull { it.endpointTag == tag }
                    if (endpoint == null || endpoint.peer(id)?.let(endpoint::canPing) != true) {
                        pingPeer = null
                        ping.stopPing()
                    }
                }
            }
        }
        jobs += scope.launch {
            combine(availability, detailsVisible) { (connected, target), visible -> (connected && visible) to target }
                .distinctUntilChanged().collect { (connected, _) ->
                    usb.cancel()
                    if (connected) usb.subscribe()
                }
        }
        jobs += scope.launch {
            combine(availability, outboundsVisible) { (connected, target), visible -> (connected && visible) to target }
                .distinctUntilChanged().collect { (connected, _) ->
                    outbounds.disconnect()
                    emit("outbounds", emptyList<Any>())
                    if (connected) outbounds.connect()
                }
        }
        jobs += scope.launch {
            combine(tailscale.uiState, vpn.uiState, usb.uiState, detailsVisible) { _, _, _, detailed ->
                snapshot(detailed)
            }.distinctUntilChanged().collect { emit("tools", it) }
        }
        jobs += scope.launch {
            // Only the open endpoint needs the detailed peer and network stream.
            combine(availability, netBirdTarget, vpn.uiState) { (connected, remoteId), requested, state ->
                requested?.takeIf { target ->
                    connected && target.remoteId == remoteId &&
                        state.endpoints.any { it.endpointType == "netbird" && it.endpointTag == target.tag }
                }
            }.distinctUntilChanged().collect { target ->
                netBird.cancel()
                if (target != null) netBird.subscribe(target)
            }
        }
        jobs += scope.launch { netBird.uiState.collect { emit("netbird", it.toWire()) } }
        jobs += scope.launch { netBird.pingUpdates.collect { emit("netbirdPing", it.toWire()) } }
        jobs += scope.launch { stun.uiState.collect { emit("stun", stunSnapshot()) } }
        jobs += scope.launch { quality.uiState.collect { emit("quality", it.toWire()) } }
        jobs += scope.launch { ping.uiState.collect { emit("ping", it.toWire()) } }
        jobs += scope.launch { inbox.uiState.collect { emit("inbox", it.toWire()) } }
        jobs += scope.launch { TaildropSendManager.sessions.collect { emit("transfers", transferSnapshot()) } }
        jobs += scope.launch { USBIPManager.state.collect { emit("usbDevices", usbSnapshot()) } }
    }

    fun setVisible(visible: Boolean) { detailsVisible.value = visible }
    fun setOutboundsVisible(visible: Boolean) { outboundsVisible.value = visible }

    private fun snapshot(detailed: Boolean): Map<String, Any?> = mapOf(
        "tailscaleUpdated" to tailscale.uiState.value.hasUpdate,
        "tailscale" to tailscale.uiState.value.endpoints.map {
            if (detailed) it.toWire() + mapOf("supportsReauthenticate" to tailscale.uiState.value.supportsReauthenticate) else mapOf(
                "endpointTag" to it.endpointTag, "stateText" to it.stateText, "backendState" to it.backendState,
                "authURL" to it.authURL, "canShareFiles" to it.canShareFiles,
                "waitingFileCount" to it.waitingFileCount, "receivingFileCount" to it.receivingFileCount,
                "unreadFileCount" to it.unreadFileCount,
            )
        },
        "vpn" to vpn.uiState.value.endpoints.map { it.toWire() },
        "usbip" to usb.uiState.value.servers.map { it.toWire() },
    )

    private fun stunSnapshot() = stun.uiState.value.let {
        it.toWire() + mapOf("mapping" to formatNATMapping(it.natMapping), "filtering" to formatNATFiltering(it.natFiltering))
    }

    private fun transferSnapshot() = TaildropSendManager.sessions.value.map { session ->
        mapOf("id" to session.id, "endpointTag" to session.endpointTag, "peerName" to session.peerName,
            "finished" to session.finished, "error" to session.errorMessage,
            "files" to session.files.map { mapOf("name" to it.name, "size" to it.size, "sentBytes" to it.sentBytes, "completed" to it.completed) })
    }

    private fun usbSnapshot() = USBIPManager.state.value.devices.map {
        mapOf("id" to it.deviceId, "server" to it.serverTag, "label" to it.label, "state" to it.state.name, "error" to it.error)
    }

    fun synchronizeEvents() {
        emit("tools", snapshot(detailsVisible.value))
        emit("netbird", netBird.uiState.value.toWire())
        emit("netbirdPing", netBird.pingUpdates.value.toWire())
        emit("stun", stunSnapshot())
        emit("quality", quality.uiState.value.toWire())
        emit("ping", ping.uiState.value.toWire())
        emit("inbox", inbox.uiState.value.toWire())
        emit("transfers", transferSnapshot())
        emit("usbDevices", usbSnapshot())
        emit("terminal", ssh.snapshot())
    }

    private fun fileRecipient(tag: String, id: String): TailscalePeerData {
        val endpoint = tailscale.endpoint(tag)
        val peer = endpoint.peer(id) ?: error("Peer no longer exists")
        require(endpoint.canSendFiles(peer)) { "Peer is not available for file transfer" }
        return peer
    }

    private fun requireInbox(tag: String) {
        val endpoint = tailscale.endpoint(tag)
        check(inboxTag == tag && endpoint.running && endpoint.canShareFiles) { "Taildrop inbox unavailable" }
    }

    suspend fun invoke(method: String, args: Map<String, Any?>): Any? {
        if (method.startsWith("netbird.")) return invokeNetBird(method, args)
        if (method.startsWith("terminal.")) return terminalSettings.invoke(method, args)
        if (method.startsWith("ssh.")) return ssh.invoke(method, args)
        fun string(key: String): String = args[key] as? String ?: error("Missing argument: " + key)
        when (method) {
            "tools.visible" -> setVisible(args["visible"] == true)
            "outbounds.visible" -> setOutboundsVisible(args["visible"] == true)
            "stun.start" -> {
                require(!stun.uiState.value.isRunning) { "A STUN test is already running" }
                stun.updateServer(string("server"))
                stun.selectOutbound(args["outbound"] as? String ?: "")
                stun.startTest(running)
            }
            "stun.stop" -> stun.cancelTest()
            "quality.start" -> {
                require(!quality.uiState.value.isRunning) { "A network quality test is already running" }
                quality.updateConfigURL(BoxProfiles.validateUrl(string("url")))
                quality.selectOutbound(args["outbound"] as? String ?: "")
                quality.setSerial(args["serial"] == true)
                quality.setHttp3(args["http3"] == true)
                quality.setMaxRuntime(if ((args["seconds"] as? Number)?.toInt() == 60) MaxRuntimeOption.SIXTY else MaxRuntimeOption.THIRTY)
                quality.requestStartTest(activity, running)
            }
            "quality.confirm" -> quality.confirmMeteredStart(running)
            "quality.dismiss" -> quality.dismissMeteredWarning()
            "quality.stop" -> quality.cancelTest()
            "diagnostics.routeMatch" -> {
                require(!CommandTarget.isRemote) { "Route match test is only available for the local service" }
                require(activity.serviceStatus.value == Status.Started) { "Start the local service before testing route matching" }
                val server = BoxService.dashboardServer ?: error("Local service is not running")
                val payload = JSONObject().apply {
                    put("target", (args["target"] as? String ?: "").trim())
                    (args["network"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("network", it) }
                    (args["port"] as? Number)?.toInt()?.takeIf { it in 1..65535 }?.let { put("port", it) }
                    (args["protocol"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("protocol", it) }
                    (args["inbound"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("inbound", it) }
                    (args["package"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("package", it) }
                    (args["process"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("process", it) }
                    put("resolveDns", args["resolveDns"] == true)
                }
                val raw = withContext(Dispatchers.IO) { server.testUIRouteMatch(payload.toString()) }
                return jsonObject(JSONObject(raw))
            }
            "diagnostics.dnsTransports" -> {
                require(!CommandTarget.isRemote) { "DNS lookup is only available for the local service" }
                require(activity.serviceStatus.value == Status.Started) { "Start the local service before running DNS queries" }
                val server = BoxService.dashboardServer ?: error("Local service is not running")
                val raw = withContext(Dispatchers.IO) { server.listUIDNSTransports() }
                return jsonObject(JSONObject(raw))
            }
            "diagnostics.dnsLookup" -> {
                require(!CommandTarget.isRemote) { "DNS lookup is only available for the local service" }
                require(activity.serviceStatus.value == Status.Started) { "Start the local service before running DNS queries" }
                val server = BoxService.dashboardServer ?: error("Local service is not running")
                val payload = JSONObject().apply {
                    put("domain", (args["domain"] as? String ?: "").trim())
                    (args["recordType"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("recordType", it) }
                    (args["server"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("server", it) }
                    put("disableCache", args["disableCache"] == true)
                }
                val raw = withContext(Dispatchers.IO) { server.queryUIDNS(payload.toString()) }
                return jsonObject(JSONObject(raw))
            }
            "diagnostics.dnsClearCache" -> {
                require(!CommandTarget.isRemote) { "DNS lookup is only available for the local service" }
                require(activity.serviceStatus.value == Status.Started) { "Start the local service before running DNS queries" }
                val server = BoxService.dashboardServer ?: error("Local service is not running")
                withContext(Dispatchers.IO) { server.clearUIDNSCache() }
                return true
            }
            "diagnostics.endpointProbe" -> {
                require(!CommandTarget.isRemote) { "Endpoint probe is only available for the local service" }
                require(activity.serviceStatus.value == Status.Started) { "Start the local service before probing endpoints" }
                val server = BoxService.dashboardServer ?: error("Local service is not running")
                val payload = JSONObject().apply {
                    put("target", (args["target"] as? String ?: "").trim())
                    (args["mode"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("mode", it) }
                    (args["port"] as? Number)?.toInt()?.takeIf { it in 1..65535 }?.let { put("port", it) }
                    (args["sni"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("sni", it) }
                    (args["outbound"] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.let { put("outbound", it) }
                    put("insecure", args["insecure"] == true)
                    (args["timeoutMs"] as? Number)?.toInt()?.takeIf { it > 0 }?.let { put("timeoutMs", it) }
                }
                val raw = withContext(Dispatchers.IO) { server.probeUIEndpoint(payload.toString()) }
                return jsonObject(JSONObject(raw))
            }
            "tailscale.exit" -> {
                val endpoint = tailscale.endpoint(string("endpoint"))
                check(endpoint.running) { "Tailscale endpoint is not running" }
                val stableID = string("peer")
                require(stableID.isEmpty() || endpoint.userGroups.any { group -> group.peers.any { it.stableID == stableID && it.exitNodeOption } }) { "Not an available exit node" }
                withContext(Dispatchers.IO) { CommandTarget.useStandaloneClient { it.setTailscaleExitNode(endpoint.endpointTag, stableID) } }
            }
            "tailscale.logout" -> withContext(Dispatchers.IO) { CommandTarget.useStandaloneClient { it.tailscaleLogout(string("endpoint")) } }
            "tailscale.reauthenticate" -> withContext(Dispatchers.IO) { CommandTarget.useStandaloneClient { it.tailscaleReauthenticate(string("endpoint")) } }
            "tailscale.ping" -> {
                val endpoint = tailscale.endpoint(string("endpoint"))
                val peer = endpoint.peer(string("peer")) ?: error("Peer no longer exists")
                require(endpoint.canPing(peer)) { "Peer is not available for ping" }
                pingPeer = endpoint.endpointTag to peer.id
                ping.startPing(endpoint.endpointTag, peer.tailscaleIPs.first())
            }
            "tailscale.stopPing" -> {
                pingPeer = null
                ping.stopPing()
            }
            "taildrop.subscribe" -> {
                val endpoint = tailscale.endpoint(string("endpoint"))
                check(endpoint.running && endpoint.canShareFiles) { "Taildrop inbox unavailable" }
                inboxTag = endpoint.endpointTag
                inbox.subscribe(endpoint.endpointTag)
                inbox.markInboxRead(endpoint.endpointTag)
            }
            "taildrop.unsubscribe" -> { inboxTag = null; inbox.cancel() }
            "taildrop.delete" -> {
                requireInbox(string("endpoint"))
                val name = string("name")
                require(inbox.uiState.value.files.any { it.name == name }) { "File no longer exists" }
                inbox.delete(string("endpoint"), name)
            }
            "taildrop.cancelReceive" -> {
                requireInbox(string("endpoint"))
                inbox.cancelReceiving(string("endpoint"), string("sender"), string("name"))
            }
            "taildrop.save" -> {
                requireInbox(string("endpoint"))
                val name = string("name")
                require(inbox.uiState.value.files.any { it.name == name }) { "File no longer exists" }
                val uri = activity.pickDocument(name) ?: return false
                requireInbox(string("endpoint"))
                val file = TaildropFiles.materialize(string("endpoint"), name)
                withContext(Dispatchers.IO) {
                    activity.contentResolver.openOutputStream(uri, "wt")?.use { output -> file.inputStream().use { it.copyTo(output) } }
                        ?: error("Unable to save received file")
                }
                return true
            }
            "share.discard" -> activity.discardShare(string("token"))
            "share.send" -> {
                val endpoint = string("endpoint")
                val peer = fileRecipient(endpoint, string("peer"))
                val token = string("token")
                var files = emptyList<TaildropSendFile>()
                var handedOff = false
                try {
                    // Capture inside IO: cancellation can discard withContext's return value.
                    withContext(Dispatchers.IO) { files = activity.openShare(token) }
                    currentCoroutineContext().ensureActive()
                    check(fileRecipient(endpoint, peer.id).stableID == peer.stableID) { "Taildrop recipient changed" }
                    val id = TaildropSendManager.send(endpoint, peer.stableID, peer.displayName, files)
                    handedOff = id >= 0L
                    if (handedOff) activity.discardShare(token)
                    return id
                } finally {
                    if (!handedOff) files.forEach(TaildropSendFile::close)
                }
            }
            "taildrop.send" -> {
                val endpoint = string("endpoint")
                val peer = fileRecipient(endpoint, string("peer"))
                val uri = activity.pickDocument() ?: return null
                var files = emptyList<TaildropSendFile>()
                var handedOff = false
                try {
                    withContext(Dispatchers.IO) { files = TaildropSendManager.openURIs(listOf(uri)) }
                    currentCoroutineContext().ensureActive()
                    check(fileRecipient(endpoint, peer.id).stableID == peer.stableID) { "Taildrop recipient changed" }
                    val id = TaildropSendManager.send(endpoint, peer.stableID, peer.displayName, files)
                    handedOff = id >= 0L
                    return id
                } finally {
                    if (!handedOff) files.forEach(TaildropSendFile::close)
                }
            }
            "taildrop.cancelSend" -> TaildropSendManager.cancel((args["id"] as Number).toLong())
            "taildrop.dismissSend" -> TaildropSendManager.dismiss((args["id"] as Number).toLong())
            "tools.vpn.submit" -> {
                val target = vpnAuthTarget(args["target"])
                require(vpn.challenge(target)?.hasForm == true) { "Authentication request expired" }
                val values = (args["values"] as? Map<*, *>).orEmpty().entries.associate {
                    (it.key as? String ?: error("Invalid authentication field")) to (it.value as? String ?: error("Invalid authentication value"))
                }
                check(vpn.submitFormResponse(target, values)) { "Authentication submission failed" }
            }
            "tools.vpn.browser" -> {
                val target = vpnAuthTarget(args["target"])
                require(vpn.challenge(target)?.hasBrowser == true) { "Authentication request expired" }
                check(vpn.submitBrowserResponse(target, vpnBrowserResult(args))) { "Browser authentication submission failed" }
            }
            "tools.vpn.requestDeviceCode" -> {
                val target = vpnAuthTarget(args["target"])
                val challenge = vpn.challenge(target)
                require(challenge != null && challenge.hasLinks && challenge.links.canRequestDeviceCode) { "Device code request expired" }
                check(vpn.requestDeviceCode(target)) { "Device code request failed" }
            }
            "usb.list" -> return usbController.devices()
            "usb.attach" -> {
                require(usb.uiState.value.servers.any { it.serverTag == string("server") && !it.readOnly }) { "USBIP server does not accept shared devices" }
                usbController.attach(string("server"), string("device"))
            }
            "usb.detach" -> USBIPManager.detach(string("id"))
            else -> throw UnsupportedOperationException("Unknown B-box tool: " + method)
        }
        return null
    }

    private suspend fun invokeNetBird(method: String, args: Map<String, Any?>) {
        fun string(key: String) = args[key] as? String ?: error("Missing argument: $key")
        fun number(key: String) = (args[key] as? Number)?.toLong() ?: error("Missing argument: $key")
        val target = NetBirdTarget(string("endpoint"), number("remoteId"), number("owner"))
        when (method) {
            "netbird.watch" -> {
                check(target.isCurrent()) { "NetBird endpoint changed" }
                netBirdTarget.value = target
            }
            "netbird.unwatch" -> netBirdTarget.compareAndSet(target, null)
            "netbird.stopPing" -> netBird.stopPing(target, number("token"), string("peer"))
            else -> {
                val token = number("token")
                check(netBirdTarget.value == target && target.isCurrent()) { "NetBird endpoint changed" }
                when (method) {
                    "netbird.login" -> netBird.login(target, token)
                    "netbird.logout" -> netBird.logout(target, token)
                    "netbird.exit" -> netBird.setExitNode(target, token, string("mode"), string("id"))
                    "netbird.network" -> netBird.setNetwork(target, token, string("id"), args["enabled"] as Boolean)
                    "netbird.ping" -> netBird.startPing(target, token, string("peer"))
                    else -> throw UnsupportedOperationException("Unknown NetBird command: $method")
                }
            }
        }
    }

    override fun close() {
        jobs.forEach { it.cancel() }
        tailscale.cancel()
        vpn.cancel()
        netBird.cancel()
        usb.cancel()
        outbounds.disconnect()
        inbox.cancel()
        ping.stopPing()
        stun.cancelTest()
        quality.cancelTest()
        usbController.close()
        ssh.close()
    }
}
