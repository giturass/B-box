package io.nekohasekai.sfa.bg

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.NetworkCapabilities
import android.os.Build
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.util.Locale

/** Read the host at invocation time; never retain a previous profile's network. */
internal object ScriptPlatformInfo {
    fun read(context: Context): String {
        val locale = context.resources.configuration.locales.let { if (it.isEmpty) Locale.getDefault() else it[0] }
        val environment = JSONObject().put("system", "Android").put("language", locale.toLanguageTag())
        val cellular = JSONObject().put("carrier", "").put("radio", "")
        if (DefaultNetworkMonitor.networkState?.capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true) {
            val telephony = context.getSystemService(TelephonyManager::class.java)
            cellular.put("carrier", runCatching { telephony?.networkOperatorName }.getOrNull().orEmpty())
            // Reading the radio can require a permission the user has not granted.
            // Preserve an unknown value instead of prompting or inventing a type.
            if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
                cellular.put("radio", radioName(runCatching { telephony?.dataNetworkType }.getOrNull()))
            }
        }
        return JSONObject().put("environment", environment).put("cellular-data", cellular).toString()
    }

    internal fun radioName(type: Int?): String = when (type) {
        TelephonyManager.NETWORK_TYPE_GPRS -> "GPRS"
        TelephonyManager.NETWORK_TYPE_EDGE -> "EDGE"
        TelephonyManager.NETWORK_TYPE_UMTS -> "UMTS"
        TelephonyManager.NETWORK_TYPE_CDMA -> "CDMA"
        TelephonyManager.NETWORK_TYPE_EVDO_0, TelephonyManager.NETWORK_TYPE_EVDO_A, TelephonyManager.NETWORK_TYPE_EVDO_B -> "EVDO"
        TelephonyManager.NETWORK_TYPE_1xRTT -> "1xRTT"
        TelephonyManager.NETWORK_TYPE_HSDPA -> "HSDPA"
        TelephonyManager.NETWORK_TYPE_HSUPA -> "HSUPA"
        TelephonyManager.NETWORK_TYPE_HSPA -> "HSPA"
        TelephonyManager.NETWORK_TYPE_IDEN -> "iDEN"
        TelephonyManager.NETWORK_TYPE_LTE -> "LTE"
        TelephonyManager.NETWORK_TYPE_EHRPD -> "eHRPD"
        TelephonyManager.NETWORK_TYPE_HSPAP -> "HSPA+"
        TelephonyManager.NETWORK_TYPE_GSM -> "GSM"
        TelephonyManager.NETWORK_TYPE_TD_SCDMA -> "TD-SCDMA"
        TelephonyManager.NETWORK_TYPE_IWLAN -> "IWLAN"
        TelephonyManager.NETWORK_TYPE_NR -> if (Build.VERSION.SDK_INT >= 29) "NR" else ""
        else -> ""
    }
}
