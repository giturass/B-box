package io.nekohasekai.sfa.backend.tools

import androidx.lifecycle.viewModelScope
import io.nekohasekai.libbox.TailscalePingHandler
import io.nekohasekai.libbox.TailscalePingResult
import io.nekohasekai.libbox.TailscalePingSession
import io.nekohasekai.sfa.backend.base.BaseViewModel
import io.nekohasekai.sfa.utils.CommandTarget
import io.nekohasekai.sfa.utils.StreamSubscription
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

data class TailscalePingState(
    val isRunning: Boolean = false,
    val hasResult: Boolean = false,
    val latencyMs: Double = 0.0,
    val isDirect: Boolean = false,
    val derpRegionCode: String = "",
    val endpoint: String = "",
    val peerRelay: String = "",
    val error: String = "",
    val latencyHistory: List<Float> = emptyList(),
)

class TailscalePingViewModel : BaseViewModel<TailscalePingState>() {
    private val maxHistorySize = 30

    private val subscription = StreamSubscription<TailscalePingSession> { it.use { session -> session.goClose() } }

    override fun createInitialState() = TailscalePingState()

    fun startPing(endpointTag: String, peerIP: String) {
        val remoteId = CommandTarget.remoteServer?.id
        val token = subscription.open()
        updateState { TailscalePingState(isRunning = true) }
        val handler = object : TailscalePingHandler {
            override fun onPingResult(result: TailscalePingResult) {
                viewModelScope.launch {
                    if (!subscription.isCurrent(token) || remoteId != CommandTarget.remoteServer?.id) return@launch
                    if (result.error.isNotEmpty()) {
                        updateState { copy(error = result.error) }
                        return@launch
                    }
                    updateState {
                        copy(
                            hasResult = true,
                            latencyMs = result.latencyMs,
                            isDirect = result.isDirect,
                            derpRegionCode = result.derpRegionCode,
                            endpoint = result.endpoint,
                            peerRelay = result.peerRelay,
                            error = "",
                            latencyHistory = (latencyHistory + result.latencyMs.toFloat()).takeLast(maxHistorySize),
                        )
                    }
                }
            }

            override fun onError(message: String) {
                viewModelScope.launch {
                    if (!subscription.isCurrent(token)) return@launch
                    subscription.discard(token)
                    updateState { copy(isRunning = false, error = message) }
                }
            }
        }
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val session = CommandTarget.useStandaloneClient {
                    check(subscription.isCurrent(token) && remoteId == CommandTarget.remoteServer?.id)
                    checkNotNull(it.startTailscalePing(endpointTag, peerIP, handler))
                }
                subscription.store(token, session)
            } catch (e: Exception) {
                handler.onError(e.message ?: e.toString())
            }
        }
    }

    fun stopPing() {
        subscription.close()
        updateState { TailscalePingState() }
    }

    override fun onCleared() {
        stopPing()
        super.onCleared()
    }
}
