package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.NetBirdActiveExitNode
import io.nekohasekai.libbox.NetBirdPeer
import io.nekohasekai.sfa.backend.tools.NetBirdPingState
import io.nekohasekai.sfa.backend.tools.NetBirdState
import io.nekohasekai.sfa.backend.tools.displayName

private fun NetBirdPeer.toWire(): Map<String, Any?> = mapOf(
    "publicKey" to publicKey, "name" to displayName, "fqdn" to fqdn,
    "addresses" to netBirdIPs, "version" to agentVersion, "connection" to connection,
    "relayed" to relayed, "endpoint" to endpoint, "relayServer" to relayServer,
    "expired" to expired, "exitNode" to exitNode, "exitNodeOption" to exitNodeOption,
    "rxBytes" to rxBytes, "txBytes" to txBytes,
)

private fun NetBirdActiveExitNode.toWire() = mapOf("networkID" to networkID, "publicKey" to publicKey)

internal fun NetBirdState.toWire(): Map<String, Any?> {
    val target = target ?: return emptyMap()
    val state = mutableMapOf<String, Any?>(
        "endpoint" to target.tag, "remoteId" to target.remoteId, "owner" to target.owner, "token" to token,
        "error" to error,
    )
    val detail = endpoint ?: return state
    state["status"] = detail.status.toWire()
    state["registered"] = detail.registered
    if (detail.hasLocalPeer) state["localPeer"] = detail.localPeer.toWire()
    state["peers"] = detail.peers.map { it.toWire() }
    state["networks"] = detail.networks.map { network ->
        mapOf(
            "id" to network.id, "enabled" to (pendingNetworks[network.id] ?: network.enabled),
            "pending" to (network.id in pendingNetworks),
            "active" to network.routes.any { it.activePeer.isNotEmpty() },
            "routes" to network.routes.flatMap { if (it.prefix.isEmpty()) it.domains else listOf(it.prefix) },
        )
    }
    state["exitNodes"] = detail.exitNodes.map { it.id }
    state["exitNode"] = with(detail.exitNode) {
        mapOf(
            "mode" to selection.mode, "networkID" to selection.networkID, "publicKey" to selection.publicKey,
            "defaultExitNode" to defaultExitNode, "error" to error,
            "IPv4" to if (hasIPv4) iPv4.toWire() else null,
            "IPv6" to if (hasIPv6) iPv6.toWire() else null,
        )
    }
    return state
}

internal fun NetBirdPingState.toWire(): Map<String, Any?> = mapOf(
    "token" to token, "peer" to peer, "isRunning" to running, "error" to error,
    "isDirect" to result?.isDirect, "endpoint" to result?.endpoint, "relayServer" to result?.relayServer,
    "latencyHistory" to history, "sampleCount" to sampleCount,
)
