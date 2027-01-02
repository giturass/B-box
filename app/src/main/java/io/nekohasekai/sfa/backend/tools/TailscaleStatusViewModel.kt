package io.nekohasekai.sfa.backend.tools

import androidx.lifecycle.viewModelScope
import io.nekohasekai.libbox.TailscaleStatusHandler
import io.nekohasekai.libbox.TailscaleStatusSubscription
import io.nekohasekai.libbox.TailscaleStatusUpdate
import io.nekohasekai.sfa.backend.base.BaseViewModel
import io.nekohasekai.sfa.utils.CommandTarget
import io.nekohasekai.sfa.utils.StreamSubscription
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class TailscalePeerData(
    val id: String,
    val stableID: String,
    val hostName: String,
    val dnsName: String,
    val os: String,
    val tailscaleIPs: List<String>,
    val sshHostKeys: List<String>,
    val online: Boolean,
    val exitNode: Boolean,
    val exitNodeOption: Boolean,
    val shareeNode: Boolean,
    val expired: Boolean,
    val active: Boolean,
    val rxBytes: Long,
    val txBytes: Long,
    val keyExpiry: Long,
    val lastSeen: Long,
    val canReceiveFiles: Boolean,
) {
    val displayName: String get() = dnsName.substringBefore(".").ifEmpty { hostName }
}

data class TailscaleUserGroupData(
    val id: Long,
    val loginName: String,
    val displayName: String,
    val profilePicURL: String,
    val peers: List<TailscalePeerData>,
)

data class TailscaleEndpointData(
    val endpointTag: String,
    val backendState: String,
    val stateText: String,
    val authURL: String,
    val networkName: String,
    val magicDNSSuffix: String,
    val selfPeer: TailscalePeerData?,
    val exitNode: TailscalePeerData?,
    val userGroups: List<TailscaleUserGroupData>,
    val keyAuth: Boolean,
    val canShareFiles: Boolean,
    val waitingFileCount: Int,
    val receivingFileCount: Int,
    val unreadFileCount: Int,
) {
    val taildropFileCount: Int get() = waitingFileCount + receivingFileCount
    val running: Boolean get() = backendState == "Running"

    fun peer(id: String): TailscalePeerData? {
        if (selfPeer?.id == id) return selfPeer
        return userGroups.firstNotNullOfOrNull { group -> group.peers.firstOrNull { it.id == id } }
    }

    fun canPing(peer: TailscalePeerData): Boolean =
        running && peer.online && peer.id != selfPeer?.id && peer.tailscaleIPs.isNotEmpty()

    fun canSSH(peer: TailscalePeerData): Boolean = canPing(peer) && peer.sshHostKeys.isNotEmpty()

    fun canSendFiles(peer: TailscalePeerData): Boolean =
        running && canShareFiles && peer.online && peer.canReceiveFiles && peer.id != selfPeer?.id

    val hasExitNodeCandidates: Boolean
        get() {
            if (exitNode != null) return true
            val selfStableID = selfPeer?.stableID
            return userGroups.any { group ->
                group.peers.any { it.exitNodeOption && it.stableID != selfStableID }
            }
        }
}

data class TailscaleStatusState(
    val endpoints: List<TailscaleEndpointData> = emptyList(),
    val isSubscribed: Boolean = false,
    val hasUpdate: Boolean = false,
    val supportsReauthenticate: Boolean = false,
    val remoteId: Long? = null,
)

class TailscaleStatusViewModel : BaseViewModel<TailscaleStatusState>() {
    companion object {
        private const val MIN_API_VERSION_REAUTHENTICATE = 5
    }

    private val statusSubscription = StreamSubscription<TailscaleStatusSubscription> { it.use { sub -> sub.goClose() } }

    override fun createInitialState() = TailscaleStatusState()

    fun subscribe() {
        if (currentState.isSubscribed) return
        val token = statusSubscription.open()
        val remoteId = CommandTarget.remoteServer?.id
        updateState { TailscaleStatusState(isSubscribed = true, remoteId = remoteId) }

        viewModelScope.launch(Dispatchers.IO) {
            try {
                val session = CommandTarget.useStandaloneClient { client ->
                    check(statusSubscription.isCurrent(token) && remoteId == CommandTarget.remoteServer?.id)
                    val supportsReauthenticate = client.getAPIVersion() >= MIN_API_VERSION_REAUTHENTICATE
                    viewModelScope.launch {
                        if (!statusSubscription.isCurrent(token)) return@launch
                        updateState { copy(supportsReauthenticate = supportsReauthenticate) }
                    }
                    checkNotNull(
                        client.subscribeTailscaleStatus(object : TailscaleStatusHandler {
                            override fun onStatusUpdate(status: TailscaleStatusUpdate) {
                                val endpoints = convertUpdate(status)
                                viewModelScope.launch {
                                    if (!statusSubscription.isCurrent(token) || remoteId != CommandTarget.remoteServer?.id) return@launch
                                    updateState { copy(endpoints = endpoints, hasUpdate = true) }
                                }
                            }

                            override fun onError(message: String) {
                                viewModelScope.launch {
                                    if (!statusSubscription.isCurrent(token)) return@launch
                                    statusSubscription.discard(token)
                                    updateState { TailscaleStatusState() }
                                    sendErrorMessage(message)
                                }
                            }
                        }),
                    )
                }
                statusSubscription.store(token, session)
            } catch (_: Exception) {
                viewModelScope.launch {
                    if (!statusSubscription.isCurrent(token)) return@launch
                    statusSubscription.discard(token)
                    updateState { TailscaleStatusState() }
                }
            }
        }
    }

    fun cancel() {
        statusSubscription.close()
        updateState { TailscaleStatusState() }
    }

    fun setExitNode(endpointTag: String, stableID: String) {
        viewModelScope.launch(Dispatchers.IO) {
            try {
                CommandTarget.useStandaloneClient { it.setTailscaleExitNode(endpointTag, stableID) }
            } catch (e: Exception) {
                sendErrorMessage(e.message ?: "set exit node failed")
            }
        }
    }

    fun logout(endpointTag: String) {
        viewModelScope.launch(Dispatchers.IO) {
            try {
                CommandTarget.useStandaloneClient { it.tailscaleLogout(endpointTag) }
            } catch (e: Exception) {
                sendErrorMessage(e.message ?: "logout failed")
            }
        }
    }

    suspend fun reauthenticate(endpointTag: String): Boolean = withContext(Dispatchers.IO) {
        try {
            CommandTarget.useStandaloneClient { it.tailscaleReauthenticate(endpointTag) }
            true
        } catch (e: Exception) {
            sendErrorMessage(e.message ?: "reauthenticate failed")
            false
        }
    }

    fun endpoint(tag: String): TailscaleEndpointData {
        val state = currentState
        check(state.remoteId == CommandTarget.remoteServer?.id) { "Tailscale target changed" }
        return state.endpoints.firstOrNull { it.endpointTag == tag } ?: error("Endpoint no longer exists")
    }

    override fun onCleared() {
        cancel()
        super.onCleared()
    }

    private fun convertUpdate(status: TailscaleStatusUpdate): List<TailscaleEndpointData> = status.endpoints.map(::convertEndpoint)

    private fun convertEndpoint(
        endpoint: io.nekohasekai.libbox.TailscaleEndpointStatus,
    ): TailscaleEndpointData = TailscaleEndpointData(
        endpointTag = endpoint.endpointTag,
        backendState = endpoint.backendState,
        stateText = endpoint.stateText,
        authURL = endpoint.authURL,
        networkName = endpoint.networkName,
        magicDNSSuffix = endpoint.magicDNSSuffix,
        selfPeer = if (endpoint.hasLocalPeer) convertPeer(endpoint.localPeer) else null,
        exitNode = if (endpoint.hasExitNode) convertPeer(endpoint.exitNode) else null,
        userGroups = endpoint.userGroups.map(::convertUserGroup),
        keyAuth = endpoint.keyAuth,
        canShareFiles = endpoint.canShareFiles,
        waitingFileCount = endpoint.waitingFileCount,
        receivingFileCount = endpoint.receivingFileCount,
        unreadFileCount = endpoint.unreadFileCount,
    )

    private fun convertUserGroup(
        group: io.nekohasekai.libbox.TailscaleUserGroup,
    ): TailscaleUserGroupData = TailscaleUserGroupData(
        id = group.userID,
        loginName = group.loginName,
        displayName = group.displayName,
        profilePicURL = group.profilePicURL,
        peers = group.peers.map(::convertPeer),
    )

    private fun convertPeer(peer: io.nekohasekai.libbox.TailscalePeer): TailscalePeerData = TailscalePeerData(
        id = if (peer.dnsName.isNotEmpty()) peer.dnsName else peer.hostName,
        stableID = peer.stableID,
        hostName = peer.hostName,
        dnsName = peer.dnsName,
        os = peer.os,
        tailscaleIPs = peer.tailscaleIPs,
        sshHostKeys = peer.sshHostKeys,
        online = peer.online,
        exitNode = peer.exitNode,
        exitNodeOption = peer.exitNodeOption,
        shareeNode = peer.shareeNode,
        expired = peer.expired,
        active = peer.active,
        rxBytes = peer.rxBytes,
        txBytes = peer.txBytes,
        keyExpiry = peer.keyExpiry,
        lastSeen = peer.lastSeen,
        canReceiveFiles = peer.canReceiveFiles,
    )
}
