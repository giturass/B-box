package io.nekohasekai.sfa.flutter

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import io.nekohasekai.sfa.flutter.ipc.BOX_CHANNEL
import io.nekohasekai.sfa.flutter.ipc.BackendBinaryMessenger
import io.nekohasekai.sfa.flutter.ipc.IpcPayload
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import java.util.concurrent.atomic.AtomicLong

/** Uses the production native messenger and MethodChannel handler, without a Flutter engine. */
internal class NativeBridgeFixture private constructor(private val host: BoxHost) {
    private val messenger = BackendBinaryMessenger { _, _, _ -> }
    private val bridge = BoxBridge(host, messenger)
    private val requests = AtomicLong()

    suspend fun invoke(method: String, args: Map<String, Any?> = emptyMap()): Any? {
        val result = CompletableDeferred<Any?>()
        withContext(Dispatchers.Main) {
            val codec = StandardMethodCodec.INSTANCE
            messenger.dispatch(BOX_CHANNEL, IpcPayload.writtenBytes(codec.encodeMethodCall(MethodCall(method, args))), requests.incrementAndGet()) { _, bytes ->
                runCatching { codec.decodeEnvelope(checkNotNull(IpcPayload.readableBuffer(bytes))) }
                    .fold(result::complete, result::completeExceptionally)
            }
        }
        return withTimeout(15_000) { result.await() }
    }

    suspend fun close() = withContext(Dispatchers.Main) {
        bridge.prepareForExit()
        bridge.close()
        messenger.close()
    }

    companion object {
        suspend fun create(host: BoxHost): NativeBridgeFixture = withContext(Dispatchers.Main) { NativeBridgeFixture(host) }
    }
}
