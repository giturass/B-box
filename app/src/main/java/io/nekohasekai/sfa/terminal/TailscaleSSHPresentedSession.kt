package io.nekohasekai.sfa.terminal

import io.nekohasekai.sfa.backend.tools.TailscaleStatusState

const val DEFAULT_SSH_TERMINAL_TYPE = "xterm-256color"

data class TailscaleSSHPresentedSession(
    val endpointTag: String,
    val peerHostName: String,
    val peerAddress: String,
    val username: String,
    val terminalType: String,
    val hostKeys: List<String>,
    val remoteId: Long?,
) {
    fun isStopped(state: TailscaleStatusState): Boolean = state.hasUpdate && state.remoteId == remoteId &&
        state.endpoints.any { it.endpointTag == endpointTag && it.backendState == "Stopped" }
}
