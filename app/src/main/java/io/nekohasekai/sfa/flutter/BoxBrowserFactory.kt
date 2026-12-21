package io.nekohasekai.sfa.flutter

import android.content.Context
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.nekohasekai.sfa.R
import io.nekohasekai.sfa.backend.tools.VPNWebViewBrowser
import io.nekohasekai.sfa.flutter.ipc.UiBridgeClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

internal class BoxBrowserFactory(private val bridge: UiBridgeClient) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<String, Any?>()
        val target = vpnAuthTarget(params["target"])
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        val container = FrameLayout(context)
        var browser: VPNWebViewBrowser? = null
        scope.launch {
            try {
                val values = bridge.callControl("browser.request", mapOf("target" to target.toWire())) as? Map<*, *>
                    ?: error("Browser request no longer exists")
                val request = vpnBrowserRequest(values)
                browser = VPNWebViewBrowser(
                    request,
                    context.getString(R.string.endpoint_browser_cookie_missing),
                    onResult = { result ->
                        bridge.sendControl("browser.submit", mapOf("target" to target.toWire(),
                            "finalURL" to result.finalURL, "cookies" to result.cookies.map { it.toWire() }, "headers" to result.headers.map { it.toWire() }))
                    },
                    onError = { bridge.sendControl("ui.error", it) },
                    onDismiss = { bridge.sendControl("browser.dismiss", mapOf("target" to target.toWire())) },
                ).also { it.start(container) }
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                container.addView(TextView(context).apply { text = context.getString(R.string.error_start_service) })
                bridge.sendControl("ui.error", error.message.orEmpty())
            }
        }
        return object : PlatformView {
            override fun getView(): View = container
            override fun dispose() {
                scope.cancel()
                browser?.dispose()
                browser = null
            }
        }
    }
}
