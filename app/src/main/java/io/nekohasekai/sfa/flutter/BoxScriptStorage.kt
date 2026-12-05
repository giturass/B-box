package io.nekohasekai.sfa.flutter

import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.constant.Status

/** Shared by the bridge and its instrumented JNI regression. Core checks again
 * under its lifecycle lock before clearing, including a concurrent service start. */
internal object BoxScriptStorage {
    fun invoke(directory: String, uiStatus: Status, serviceStatus: Status, clear: String? = null): String {
        require(uiStatus == Status.Stopped && serviceStatus == Status.Stopped) {
            "Stop the local service before managing script storage"
        }
        if (clear != null) Libbox.clearUIScriptStorage(directory, clear)
        return Libbox.getUIScriptStorage(directory)
    }
}
