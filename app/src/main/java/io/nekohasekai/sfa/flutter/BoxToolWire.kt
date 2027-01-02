package io.nekohasekai.sfa.flutter

import io.nekohasekai.sfa.backend.tools.TailscalePeerData
import io.nekohasekai.sfa.backend.tools.TailscaleUserGroupData
import io.nekohasekai.sfa.backend.tools.TailscaleEndpointData
import io.nekohasekai.sfa.backend.tools.TailscaleStatusState
import io.nekohasekai.sfa.backend.tools.TaildropFileData
import io.nekohasekai.sfa.backend.tools.TaildropReceivingFileData
import io.nekohasekai.sfa.backend.tools.TaildropInboxState
import io.nekohasekai.sfa.backend.tools.TailscalePingState
import io.nekohasekai.sfa.backend.tools.STUNTestState
import io.nekohasekai.sfa.backend.tools.NetworkQualityState
import io.nekohasekai.sfa.backend.usbip.UsbSharedInterfaceData
import io.nekohasekai.sfa.backend.usbip.UsbSharedDeviceData
import io.nekohasekai.sfa.backend.usbip.UsbipServerData
import io.nekohasekai.sfa.backend.usbip.USBIPStatusState

internal fun TailscalePeerData.toWire(): Map<String, Any?> = mapOf(
    "id" to id,
    "stableID" to stableID,
    "hostName" to hostName,
    "dnsName" to dnsName,
    "os" to os,
    "tailscaleIPs" to tailscaleIPs,
    "sshHostKeys" to sshHostKeys,
    "online" to online,
    "exitNode" to exitNode,
    "exitNodeOption" to exitNodeOption,
    "shareeNode" to shareeNode,
    "expired" to expired,
    "active" to active,
    "rxBytes" to rxBytes,
    "txBytes" to txBytes,
    "keyExpiry" to keyExpiry,
    "lastSeen" to lastSeen,
    "canReceiveFiles" to canReceiveFiles,
)

internal fun TailscaleUserGroupData.toWire(): Map<String, Any?> = mapOf(
    "id" to id,
    "loginName" to loginName,
    "displayName" to displayName,
    "profilePicURL" to profilePicURL,
    "peers" to peers.map { it.toWire() },
)

internal fun TailscaleEndpointData.toWire(): Map<String, Any?> = mapOf(
    "endpointTag" to endpointTag,
    "backendState" to backendState,
    "stateText" to stateText,
    "authURL" to authURL,
    "networkName" to networkName,
    "magicDNSSuffix" to magicDNSSuffix,
    "selfPeer" to selfPeer?.toWire(),
    "exitNode" to exitNode?.toWire(),
    "userGroups" to userGroups.map { it.toWire() },
    "keyAuth" to keyAuth,
    "canShareFiles" to canShareFiles,
    "waitingFileCount" to waitingFileCount,
    "receivingFileCount" to receivingFileCount,
    "unreadFileCount" to unreadFileCount,
)

internal fun TailscaleStatusState.toWire(): Map<String, Any?> = mapOf(
    "endpoints" to endpoints.map { it.toWire() },
    "isSubscribed" to isSubscribed,
    "hasUpdate" to hasUpdate,
    "supportsReauthenticate" to supportsReauthenticate,
)

internal fun io.nekohasekai.libbox.VPNAuthTarget.toWire(): Map<String, Any?> = mapOf(
    "endpointType" to endpointType, "endpointTag" to endpointTag, "challengeId" to challengeID,
)

internal fun io.nekohasekai.libbox.VPNBrowserRequest.toWire(): Map<String, Any?> = mapOf(
    "url" to url, "storageId" to storageID,
    "callback" to if (hasCallback) mapOf("prefixes" to callback.prefixes) else null,
    "cookies" to if (hasCookies) mapOf("finalURL" to cookies.finalURL, "names" to cookies.names, "earlyNames" to cookies.earlyNames) else null,
    "headers" to if (hasHeaders) mapOf("required" to headers.required, "alternatives" to headers.alternatives) else null,
)

internal fun io.nekohasekai.libbox.VPNAuthChallenge.toWire(): Map<String, Any?> = mapOf(
    "target" to target.toWire(), "username" to username, "banner" to banner, "message" to message, "error" to error,
    "deadline" to deadline,
    "links" to if (hasLinks) mapOf(
        "urls" to links.urls.map { link ->
            mapOf("url" to link.url, "local" to link.local, "code" to link.code, "deadline" to link.deadline)
        },
        "canRequestDeviceCode" to links.canRequestDeviceCode,
    ) else null,
    "form" to if (hasForm) mapOf("fields" to form.fields.map { field -> mapOf(
        "submissionKey" to field.submissionKey, "name" to field.name, "label" to field.label, "kind" to field.kind,
        "value" to field.value, "options" to field.options.map { mapOf("value" to it.value, "label" to it.label) },
    ) }) else null,
    "browser" to if (hasBrowser) browser.toWire() else null,
)

internal fun io.nekohasekai.libbox.VPNEndpointStatus.toWire(): Map<String, Any?> = mapOf(
    "endpointTag" to endpointTag, "endpointType" to endpointType, "protocolName" to protocolName,
    "state" to state, "stateText" to stateText, "error" to error, "lastError" to lastError,
    "authChallenge" to if (hasAuthChallenge) authChallenge.toWire() else null,
    "tunnelInfo" to if (hasTunnelInfo) tunnelInfo.let { mapOf(
        "server" to it.server, "flavor" to it.flavor, "transport" to it.transport, "network" to it.network,
        "cipher" to it.cipher, "authMethod" to it.authMethod, "localAddress" to it.localAddress, "remoteAddress" to it.remoteAddress,
        "ipv4" to it.iPv4, "ipv6" to it.iPv6, "dns" to it.dns, "mtu" to it.mtu, "connectedSince" to it.connectedSince,
    ) } else null,
)

internal fun io.nekohasekai.libbox.VPNBrowserCookie.toWire(): Map<String, Any?> = mapOf("name" to name, "value" to value)
internal fun io.nekohasekai.libbox.VPNBrowserHeader.toWire(): Map<String, Any?> = mapOf("name" to name, "values" to values)

internal fun vpnAuthTarget(value: Any?): io.nekohasekai.libbox.VPNAuthTarget {
    val fields = value as? Map<*, *> ?: error("Missing VPN authentication target")
    fun string(key: String) = fields[key] as? String ?: error("Missing VPN authentication field: $key")
    return io.nekohasekai.libbox.VPNAuthTarget(string("endpointType"), string("endpointTag"), string("challengeId"))
}

internal fun TaildropFileData.toWire(): Map<String, Any?> = mapOf(
    "name" to name,
    "size" to size,
    "senderName" to senderName,
    "modifiedAt" to modifiedAt,
)

internal fun TaildropReceivingFileData.toWire(): Map<String, Any?> = mapOf(
    "name" to name,
    "size" to size,
    "receivedBytes" to receivedBytes,
    "senderID" to senderID,
    "senderName" to senderName,
)

internal fun TaildropInboxState.toWire(): Map<String, Any?> = mapOf(
    "files" to files.map { it.toWire() },
    "receiving" to receiving.map { it.toWire() },
    "isSubscribed" to isSubscribed,
    "hasUpdate" to hasUpdate,
)

internal fun TailscalePingState.toWire(): Map<String, Any?> = mapOf(
    "isRunning" to isRunning,
    "hasResult" to hasResult,
    "latencyMs" to latencyMs,
    "isDirect" to isDirect,
    "derpRegionCode" to derpRegionCode,
    "endpoint" to endpoint,
    "peerRelay" to peerRelay,
    "error" to error,
    "latencyHistory" to latencyHistory.map { it.toDouble() },
)

internal fun STUNTestState.toWire(): Map<String, Any?> = mapOf(
    "phase" to phase,
    "externalAddr" to externalAddr,
    "latencyMs" to latencyMs,
    "natMapping" to natMapping,
    "natFiltering" to natFiltering,
    "natTypeSupported" to natTypeSupported,
    "isRunning" to isRunning,
    "server" to server,
    "selectedOutbound" to selectedOutbound,
)

internal fun NetworkQualityState.toWire(): Map<String, Any?> = mapOf(
    "phase" to phase,
    "idleLatencyMs" to idleLatencyMs,
    "downloadCapacity" to downloadCapacity,
    "uploadCapacity" to uploadCapacity,
    "downloadRPM" to downloadRPM,
    "uploadRPM" to uploadRPM,
    "downloadCapacityAccuracy" to downloadCapacityAccuracy,
    "uploadCapacityAccuracy" to uploadCapacityAccuracy,
    "downloadRPMAccuracy" to downloadRPMAccuracy,
    "uploadRPMAccuracy" to uploadRPMAccuracy,
    "isRunning" to isRunning,
    "configURL" to configURL,
    "serial" to serial,
    "http3" to http3,
    "maxRuntime" to maxRuntime.seconds,
    "selectedOutbound" to selectedOutbound,
    "showMeteredWarning" to showMeteredWarning,
)

internal fun UsbSharedInterfaceData.toWire(): Map<String, Any?> = mapOf(
    "interfaceClass" to interfaceClass,
    "interfaceSubClass" to interfaceSubClass,
    "interfaceProtocol" to interfaceProtocol,
)

internal fun UsbSharedDeviceData.toWire(): Map<String, Any?> = mapOf(
    "busId" to busId,
    "stableId" to stableId,
    "backend" to backend,
    "state" to state,
    "deviceId" to deviceId,
    "busNum" to busNum,
    "devNum" to devNum,
    "speed" to speed,
    "vendorId" to vendorId,
    "productId" to productId,
    "bcdDevice" to bcdDevice,
    "deviceClass" to deviceClass,
    "deviceSubClass" to deviceSubClass,
    "deviceProtocol" to deviceProtocol,
    "configurationValue" to configurationValue,
    "numConfigurations" to numConfigurations,
    "serial" to serial,
    "product" to product,
    "interfaces" to interfaces.map { it.toWire() },
)

internal fun UsbipServerData.toWire(): Map<String, Any?> = mapOf(
    "canShareDevices" to !readOnly,
    "readOnly" to readOnly,
    "serverTag" to serverTag,
    "devices" to devices.map { it.toWire() },
)

internal fun USBIPStatusState.toWire(): Map<String, Any?> = mapOf(
    "servers" to servers.map { it.toWire() },
    "isSubscribed" to isSubscribed,
)

internal fun vpnBrowserResult(value: Map<*, *>): io.nekohasekai.libbox.VPNBrowserResult {
    val cookies = (value["cookies"] as? List<*>).orEmpty().map { entry ->
        val fields = entry as? Map<*, *> ?: error("Invalid browser cookie")
        io.nekohasekai.libbox.VPNBrowserCookie(fields["name"] as? String ?: error("Missing cookie name"), fields["value"] as? String ?: error("Missing cookie value"))
    }
    val headers = (value["headers"] as? List<*>).orEmpty().map { entry ->
        val fields = entry as? Map<*, *> ?: error("Invalid browser header")
        io.nekohasekai.libbox.VPNBrowserHeader(fields["name"] as? String ?: error("Missing header name"),
            (fields["values"] as? List<*>)?.map { it as? String ?: error("Invalid header value") } ?: error("Missing header values"))
    }
    return io.nekohasekai.libbox.VPNBrowserResult(value["finalURL"] as? String ?: error("Missing browser URL"), cookies, headers)
}

internal fun vpnBrowserRequest(value: Map<*, *>): io.nekohasekai.libbox.VPNBrowserRequest {
    fun strings(fields: Map<*, *>, key: String) = (fields[key] as? List<*>)?.map { it as? String ?: error("Invalid browser field: $key") }.orEmpty()
    val callback = value["callback"] as? Map<*, *>
    val cookies = value["cookies"] as? Map<*, *>
    val headers = value["headers"] as? Map<*, *>
    return io.nekohasekai.libbox.VPNBrowserRequest(
        url = value["url"] as? String ?: error("Missing browser URL"), storageID = value["storageId"] as? String ?: error("Missing browser storage"),
        hasCallback = callback != null, callback = io.nekohasekai.libbox.VPNBrowserCallback(strings(callback.orEmpty(), "prefixes")),
        hasCookies = cookies != null, cookies = io.nekohasekai.libbox.VPNBrowserCookies(cookies?.get("finalURL") as? String ?: "", strings(cookies.orEmpty(), "names"), strings(cookies.orEmpty(), "earlyNames")),
        hasHeaders = headers != null, headers = io.nekohasekai.libbox.VPNBrowserHeaders(strings(headers.orEmpty(), "required"), strings(headers.orEmpty(), "alternatives")),
    )
}
