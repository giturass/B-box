package io.nekohasekai.sfa.backend.tools

import androidx.lifecycle.viewModelScope
import io.nekohasekai.libbox.CommandClient
import io.nekohasekai.libbox.NetBirdEndpointStatus
import io.nekohasekai.libbox.NetBirdExitNodeDefault
import io.nekohasekai.libbox.NetBirdExitNodeDisabled
import io.nekohasekai.libbox.NetBirdExitNodeNetwork
import io.nekohasekai.libbox.NetBirdExitNodePeer
import io.nekohasekai.libbox.NetBirdExitNodeSelection
import io.nekohasekai.libbox.NetBirdPeer
import io.nekohasekai.libbox.NetBirdPingHandler
import io.nekohasekai.libbox.NetBirdPingResult
import io.nekohasekai.libbox.NetBirdPingSession
import io.nekohasekai.libbox.NetBirdStatusHandler
import io.nekohasekai.libbox.NetBirdStatusSubscription
import io.nekohasekai.sfa.backend.base.BaseViewModel
import io.nekohasekai.sfa.utils.CommandTarget
import io.nekohasekai.sfa.utils.StreamSubscription
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal data class NetBirdTarget(val tag: String, val remoteId: Long, val owner: Long) {
    fun isCurrent() = (CommandTarget.remoteServer?.id ?: 0L) == remoteId
}

internal data class NetBirdState(
    val target: NetBirdTarget? = null,
    val token: Long = 0,
    val endpoint: NetBirdEndpointStatus? = null,
    val pendingNetworks: Map<String, Boolean> = emptyMap(),
    val error: String = "",
)

internal data class NetBirdPingState(
    val token: Long = 0,
    val peer: String = "",
    val running: Boolean = false,
    val result: NetBirdPingResult? = null,
    val history: List<Double> = emptyList(),
    val sampleCount: Long = 0,
    val error: String = "",
)

internal val NetBirdPeer.displayName: String
    get() = hostName.ifEmpty { netBirdIPs.firstOrNull() ?: publicKey }

private val NetBirdPeer.sortOrder: Int
    get() = when (connection) {
        "connected" -> 0
        "connecting", "idle" -> 1
        else -> 2
    }

internal class NetBirdViewModel : BaseViewModel<NetBirdState>() {
    private val subscription = StreamSubscription<NetBirdStatusSubscription> { it.use { sub -> sub.goClose() } }
    private val ping = StreamSubscription<NetBirdPingSession> { it.use { session -> session.goClose() } }
    private val pingState = MutableStateFlow(NetBirdPingState())
    val pingUpdates = pingState.asStateFlow()

    override fun createInitialState() = NetBirdState()

    fun subscribe(target: NetBirdTarget) {
        val token = subscription.open()
        updateState { NetBirdState(target, token) }
        val handler = object : NetBirdStatusHandler {
            override fun onStatusUpdate(status: NetBirdEndpointStatus) {
                if (status.status.endpointTag != target.tag || status.status.endpointType != "netbird") return
                val peers = status.peers.sortedWith(compareBy({ it.sortOrder }, { it.displayName }))
                viewModelScope.launch {
                    if (!subscription.isCurrent(token) || !target.isCurrent()) return@launch
                    val activePeer = pingState.value.peer
                    if (activePeer.isNotEmpty() && peers.none { it.publicKey == activePeer && !it.expired }) stopPing()
                    updateState {
                        copy(
                            endpoint = status.copy(peers = peers),
                            pendingNetworks = pendingNetworks.filter { (id, enabled) ->
                                status.networks.any { it.id == id && it.enabled != enabled }
                            },
                        )
                    }
                }
            }

            override fun onError(message: String) {
                viewModelScope.launch {
                    if (!subscription.isCurrent(token)) return@launch
                    subscription.discard(token)
                    stopPing()
                    updateState { NetBirdState(target, token, error = message) }
                }
            }
        }
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val session = CommandTarget.useStandaloneClient {
                    check(subscription.isCurrent(token) && target.isCurrent()) { "NetBird endpoint changed" }
                    checkNotNull(it.subscribeNetBirdStatus(target.tag, handler))
                }
                subscription.store(token, session)
            } catch (e: Exception) {
                handler.onError(e.message ?: e.toString())
            }
        }
    }

    fun cancel() {
        subscription.close()
        stopPing()
        updateState { NetBirdState() }
    }

    private fun endpoint(target: NetBirdTarget, token: Long): NetBirdEndpointStatus {
        val state = currentState
        check(state.target == target && state.token == token && target.isCurrent() && subscription.isCurrent(token)) {
            "NetBird endpoint changed"
        }
        return checkNotNull(state.endpoint) { "NetBird endpoint unavailable" }
    }

    private suspend fun command(target: NetBirdTarget, token: Long, block: (CommandClient, NetBirdEndpointStatus) -> Unit) {
        withContext(Dispatchers.IO) {
            CommandTarget.useStandaloneClient { client -> block(client, endpoint(target, token)) }
        }
    }

    suspend fun login(target: NetBirdTarget, token: Long) = command(target, token) { client, status ->
        check(!status.registered && status.status.state == "error") { "NetBird login unavailable" }
        client.netBirdLogin(target.tag)
    }

    suspend fun logout(target: NetBirdTarget, token: Long) = command(target, token) { client, status ->
        check(status.hasLocalPeer) { "NetBird endpoint unavailable" }
        client.netBirdLogout(target.tag)
    }

    suspend fun setExitNode(target: NetBirdTarget, token: Long, mode: String, id: String) = command(target, token) { client, status ->
        check(status.hasLocalPeer) { "NetBird endpoint unavailable" }
        val selection = when (mode) {
            NetBirdExitNodeDefault, NetBirdExitNodeDisabled -> NetBirdExitNodeSelection(mode, "", "")
            NetBirdExitNodeNetwork -> {
                require(status.exitNodes.any { it.id == id }) { "NetBird exit network unavailable" }
                NetBirdExitNodeSelection(mode, id, "")
            }
            NetBirdExitNodePeer -> {
                require(status.peers.any { it.exitNodeOption && it.publicKey == id }) { "NetBird exit peer unavailable" }
                NetBirdExitNodeSelection(mode, "", id)
            }
            else -> error("Invalid NetBird exit mode")
        }
        client.setNetBirdExitNode(target.tag, selection)
    }

    suspend fun setNetwork(target: NetBirdTarget, token: Long, id: String, enabled: Boolean) {
        val status = endpoint(target, token)
        check(status.hasLocalPeer && status.networks.any { it.id == id }) { "NetBird network unavailable" }
        check(id !in currentState.pendingNetworks) { "NetBird network update in progress" }
        updateState { copy(pendingNetworks = pendingNetworks + (id to enabled)) }
        try {
            command(target, token) { client, _ -> client.setNetBirdNetworks(target.tag, listOf(id), enabled) }
        } catch (e: Exception) {
            if (subscription.isCurrent(token)) updateState { copy(pendingNetworks = pendingNetworks - id) }
            throw e
        }
    }

    fun startPing(target: NetBirdTarget, token: Long, key: String) {
        require(endpoint(target, token).peers.any { it.publicKey == key && !it.expired }) { "NetBird peer unavailable" }
        val pingToken = ping.open()
        pingState.value = NetBirdPingState(token, key, running = true)
        val handler = object : NetBirdPingHandler {
            override fun onPingResult(result: NetBirdPingResult) {
                viewModelScope.launch {
                    if (!ping.isCurrent(pingToken) || !target.isCurrent()) return@launch
                    val state = pingState.value
                    pingState.value = if (result.error.isEmpty()) {
                        state.copy(
                            result = result, history = (state.history + result.latencyMs).takeLast(30),
                            sampleCount = state.sampleCount + 1, error = "",
                        )
                    } else {
                        state.copy(error = result.error)
                    }
                }
            }

            override fun onError(message: String) {
                viewModelScope.launch {
                    if (!ping.isCurrent(pingToken)) return@launch
                    ping.discard(pingToken)
                    pingState.value = pingState.value.copy(running = false, error = message)
                }
            }
        }
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val session = CommandTarget.useStandaloneClient {
                    check(ping.isCurrent(pingToken) && target.isCurrent()) { "NetBird endpoint changed" }
                    checkNotNull(it.startNetBirdPing(target.tag, key, handler))
                }
                ping.store(pingToken, session)
            } catch (e: Exception) {
                handler.onError(e.message ?: e.toString())
            }
        }
    }

    fun stopPing(target: NetBirdTarget, token: Long, key: String) {
        if (currentState.target == target && currentState.token == token && pingState.value.peer == key) stopPing()
    }

    private fun stopPing() {
        ping.close()
        pingState.value = NetBirdPingState()
    }

    override fun onCleared() {
        cancel()
        super.onCleared()
    }
}
