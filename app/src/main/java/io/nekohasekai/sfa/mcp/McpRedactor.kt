package io.nekohasekai.sfa.mcp

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import java.net.URI
import java.security.SecureRandom
import kotlin.io.encoding.Base64

/**
 * Multi-layer sensitive data redactor and security boundary validator for MCP responses and writes.
 *
 * - Redacts credentials/secrets/tokens/keys in sing-box configs, HTTP headers, URLs, bodies, and logs.
 * - Uses path-bound opaque placeholders for sing-box configs so an AI agent can safely patch non-secret
 *   sections (e.g. routing, DNS, MITM hosts) without ever reading real secrets or overwriting them.
 * - Prevents placeholder relocation attacks (copying a secret placeholder into a non-secret field).
 * - Prevents path-traversal / app-private directory access and script/module execution injection via MCP.
 */
internal object McpRedactor {
    const val REDACTED = "[REDACTED]"
    private const val PLACEHOLDER_PREFIX = "<<REDACTED:"
    private const val PLACEHOLDER_SUFFIX = ">>"
    private val PLACEHOLDER_REGEX = Regex("^<<REDACTED:[0-9a-f]{12}>>$")

    /** Secret JSON keys in sing-box configurations and generic API payloads. */
    private val SENSITIVE_CONFIG_KEYS = setOf(
        "password",
        "passwords",
        "passwd",
        "pwd",
        "uuid",
        "private_key",
        "privatekey",
        "pre_shared_key",
        "preshared_key",
        "psk",
        "secret",
        "secrets",
        "token",
        "access_token",
        "refresh_token",
        "id_token",
        "auth_token",
        "api_key",
        "apikey",
        "api_secret",
        "auth",
        "auth_str",
        "auth_key",
        "ephemeral_key",
        "client_key",
        "client_secret",
        "client_certificate",
        "certificate_key",
        "key",
        "keys",
        "obfs_password",
        "encryption",
        "decryption",
        "short_id",
        "mac_key",
        "key_id",
        "credential",
        "credentials",
        "passphrase",
        "mnemonic",
        "seed",
        "bearer",
        "authorization",
        "cookie",
        "set_cookie",
        "session_id",
        "sessionid",
        "csrf_token",
        "xsrf_token",
        "credit_card",
        "card_number",
        "cvv",
        "ssn",
        "otp",
        "verification_code",
        "pin",
    )

    /** Keys that are structural in sing-box / HTTP payloads and must NOT be falsely redacted. */
    private val SAFE_STRUCTURAL_KEYS = setOf(
        "type",
        "tag",
        "method",
        "mode",
        "protocol",
        "network",
        "strategy",
        "action",
        "outbound",
        "outbounds",
        "inbound",
        "inbounds",
        "endpoints",
        "server",
        "server_port",
        "listen",
        "listen_port",
        "domain",
        "domain_suffix",
        "domain_keyword",
        "domain_regex",
        "ip_cidr",
        "port",
        "port_range",
        "package_name",
        "rule_set",
        "rules",
        "final",
        "default",
        "enabled",
        "server_name",
        "alpn",
        "format",
        "version",
        "status",
        "level",
        "timestamp",
        "encoding",
        "source",
        "charset",
        "key_usage",
        "tls",
        "transport",
        "multiplex",
        "utl",
        "utls",
        "reality",
        "ech",
        "acme",
        "headers",
        "trailers",
        "public_key",
        "certificate_public_key_sha256",
    )

    /** Exact lowercase HTTP header names whose values are always sensitive. */
    private val SENSITIVE_HTTP_HEADERS = setOf(
        "authorization",
        "proxy-authorization",
        "cookie",
        "set-cookie",
        "www-authenticate",
        "proxy-authenticate",
        "x-api-key",
        "api-key",
        "apikey",
        "x-auth-token",
        "x-access-token",
        "x-refresh-token",
        "x-id-token",
        "x-csrf-token",
        "x-xsrf-token",
        "x-session-token",
        "x-session-id",
        "x-secret",
        "x-client-secret",
        "x-amz-security-token",
        "x-amz-credential",
        "x-amz-signature",
        "x-goog-api-key",
        "x-firebase-appcheck",
        "sec-websocket-key",
        "sec-websocket-accept",
    )

    private val SAFE_HTTP_HEADER_PREFIXES = listOf(
        "access-control-",
        "sec-fetch-",
        "sec-ch-",
        "content-security-policy",
        "strict-transport-security",
        "cross-origin-",
        "accept",
        "content-type",
        "content-length",
        "content-encoding",
        "cache-control",
    )

    private val SENSITIVE_HEADER_PATTERN = Regex(
        "(^|[-_])(auth|authorization|token|secret|api[-_]?key|passwd|password|cookie|session|credential|private[-_]?key|signature)($|[-_])",
        RegexOption.IGNORE_CASE,
    )

    private val SENSITIVE_QUERY_KEYS = setOf(
        "token",
        "access_token",
        "refresh_token",
        "id_token",
        "auth_token",
        "oauth_token",
        "api_key",
        "apikey",
        "key",
        "secret",
        "client_secret",
        "password",
        "passwd",
        "pwd",
        "auth",
        "authorization",
        "bearer",
        "session",
        "session_id",
        "sessionid",
        "sid",
        "jwt",
        "sig",
        "signature",
        "code",
        "private_key",
        "credential",
        "x-amz-signature",
        "x-amz-credential",
        "x-amz-security-token",
        "cookie",
    )

    private val PEM_PRIVATE_KEY_REGEX = Regex(
        "-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----",
    )
    private val JWT_REGEX = Regex(
        "\\beyJ[A-Za-z0-9_-]{8,}\\.eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b",
    )
    private val AUTH_SCHEME_REGEX = Regex(
        "(?i)\\b(Bearer|Basic|Digest|Token)\\s+([A-Za-z0-9._~+/=-]{8,})",
    )
    private val KNOWN_API_KEY_REGEX = Regex(
        "\\b(?:sk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|xox[baprs]-[0-9A-Za-z-]{10,}|bbox_mcp_[A-Za-z0-9_-]{16,})\\b",
    )
    private val INLINE_SECRET_KV_REGEX = Regex(
        "(?i)(\\b(?:password|passwd|pwd|secret|token|access_token|refresh_token|api_key|apikey|private_key|auth_key|client_secret|authorization|cookie|set-cookie)\\b\\s*[:=]\\s*)([^\\s,;\"'&}{\\]]+)",
    )
    private val URL_IN_TEXT_REGEX = Regex(
        "https?://[^\\s\"'<>\\])]+",
        RegexOption.IGNORE_CASE,
    )

    private val DISALLOWED_PATH_SEGMENTS = listOf(
        "..",
        "/no_backup/mcp",
        "/shared_prefs",
        "/databases",
        "mitm-authority",
        "/proc/",
        "/sys/",
        "/etc/",
    )

    /** Holds per-profile path-bound secret placeholders for safe round-trip config modification. */
    class PlaceholderSession(
        private val maxEntries: Int = DEFAULT_MAX_ENTRIES,
        private val ttlMs: Long = DEFAULT_TTL_MS,
        private val now: () -> Long = System::currentTimeMillis,
    ) {
        companion object {
            const val DEFAULT_MAX_ENTRIES = 4096
            const val DEFAULT_TTL_MS = 60 * 60 * 1000L
        }

        private val lock = Any()
        private val entries = LinkedHashMap<String, Entry>(64, 0.75f, true)
        private val bySlot = HashMap<SecretSlot, String>(64)
        private val random = SecureRandom()

        private class Entry(
            val slot: SecretSlot,
            var lastAccessAt: Long,
        )

        data class SecretSlot(
            val logicalPath: String,
            val keyName: String,
            val original: JsonElement,
        )

        fun size(): Int = synchronized(lock) {
            pruneExpiredLocked(now())
            entries.size
        }

        fun register(logicalPath: String, keyName: String, original: JsonElement): String = synchronized(lock) {
            val currentTime = now()
            pruneExpiredLocked(currentTime)
            val slot = SecretSlot(logicalPath, keyName.lowercase(), original)
            val existingToken = bySlot[slot]
            if (existingToken != null) {
                val entry = entries[existingToken]
                if (entry != null) {
                    entry.lastAccessAt = currentTime
                    return existingToken
                }
                bySlot.remove(slot)
            }
            var token: String
            do {
                val bytes = ByteArray(6)
                random.nextBytes(bytes)
                val id = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
                token = "$PLACEHOLDER_PREFIX$id$PLACEHOLDER_SUFFIX"
            } while (token in entries)
            while (entries.size >= maxEntries && entries.isNotEmpty()) {
                val oldest = entries.entries.iterator().next()
                entries.remove(oldest.key)
                bySlot.remove(oldest.value.slot)
            }
            entries[token] = Entry(slot, currentTime)
            bySlot[slot] = token
            token
        }

        fun lookup(placeholder: String): SecretSlot? = synchronized(lock) {
            val currentTime = now()
            pruneExpiredLocked(currentTime)
            val entry = entries[placeholder] ?: return null
            entry.lastAccessAt = currentTime
            entry.slot
        }

        private fun pruneExpiredLocked(currentTime: Long) {
            if (ttlMs <= 0L || entries.isEmpty()) return
            val iterator = entries.entries.iterator()
            while (iterator.hasNext()) {
                val item = iterator.next()
                if (currentTime - item.value.lastAccessAt >= ttlMs) {
                    iterator.remove()
                    bySlot.remove(item.value.slot)
                } else {
                    break
                }
            }
        }
    }

    fun isSensitiveHeader(name: String): Boolean {
        val lower = name.trim().lowercase()
        if (lower.isEmpty()) return false
        if (lower in SENSITIVE_HTTP_HEADERS) return true
        if (SAFE_HTTP_HEADER_PREFIXES.any { lower.startsWith(it) }) return false
        return SENSITIVE_HEADER_PATTERN.containsMatchIn(lower)
    }

    fun isSensitiveKey(key: String, parentKey: String? = null): Boolean {
        val lower = key.trim().lowercase()
        if (lower.isEmpty() || lower in SAFE_STRUCTURAL_KEYS) return false
        if (lower in SENSITIVE_CONFIG_KEYS) {
            // In sing-box TLS/outbound configs, "key" is a private key; in generic UI metadata skip harmless map keys.
            return true
        }
        // Special-case sing-box nested secret fields
        if (parentKey.equals("users", ignoreCase = true) && lower in setOf("username", "name")) {
            return false
        }
        if (parentKey.equals("wireguard", ignoreCase = true) && lower == "private_key") return true
        if (lower.endsWith("_secret") || lower.endsWith("_token") || lower.endsWith("_password") ||
            lower.endsWith("_private_key") || lower.endsWith("_api_key") || lower.endsWith("_psk") ||
            lower.endsWith("_auth_key")
        ) {
            return true
        }
        return false
    }

    fun redactUrl(rawUrl: String): String {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return rawUrl
        if (trimmed.any(Char::isWhitespace)) return redactText(rawUrl)
        val redacted = redactSingleUrl(trimmed)
        return if (redacted == trimmed) rawUrl else redacted
    }

    private fun hasSchemePrefix(url: String): Boolean {
        val idx = url.indexOf("://")
        if (idx <= 0 || !url[0].isLetter()) return false
        for (i in 1 until idx) {
            val c = url[i]
            if (!c.isLetterOrDigit() && c != '+' && c != '-' && c != '.') return false
        }
        return true
    }

    /** Redacts a single whitespace-free URL without calling [redactText] (prevents mutual recursion). */
    private fun redactSingleUrl(url: String): String {
        val hasScheme = hasSchemePrefix(url)
        val uri = if (hasScheme) runCatching { URI(url) }.getOrNull() else null
        val scheme = uri?.scheme
        if (uri != null && scheme != null) {
            val authority = uri.rawAuthority
            val redactedAuthority = if (authority != null && '@' in authority) {
                "$REDACTED@${redactInlinePatterns(authority.substringAfterLast('@'))}"
            } else {
                authority?.let(::redactInlinePatterns)
            }
            val redactedPath = uri.rawPath?.let(::redactInlinePatterns)
            val redactedQuery = uri.rawQuery?.let(::redactFormOrQuery)
            return buildString {
                append(scheme).append("://")
                if (redactedAuthority != null) append(redactedAuthority)
                if (redactedPath != null) append(redactedPath)
                if (redactedQuery != null) append('?').append(redactedQuery)
                if (uri.rawFragment != null) append('#').append(REDACTED)
            }
        }
        val cleaned = PEM_PRIVATE_KEY_REGEX.replace(url, REDACTED)
        if (hasSchemePrefix(cleaned)) {
            val schemeEnd = cleaned.indexOf("://")
            val fallbackScheme = cleaned.substring(0, schemeEnd)
            val rest = cleaned.substring(schemeEnd + 3)
            val hashIdx = rest.indexOf('#')
            val beforeFragment = if (hashIdx >= 0) rest.substring(0, hashIdx) else rest
            val hasFragment = hashIdx >= 0
            val queryIdx = beforeFragment.indexOf('?')
            val beforeQuery = if (queryIdx >= 0) beforeFragment.substring(0, queryIdx) else beforeFragment
            val rawQuery = if (queryIdx >= 0) beforeFragment.substring(queryIdx + 1) else null
            val slashIdx = beforeQuery.indexOf('/')
            val authority = if (slashIdx >= 0) beforeQuery.substring(0, slashIdx) else beforeQuery
            val path = if (slashIdx >= 0) beforeQuery.substring(slashIdx) else ""
            val redactedAuthority = if ('@' in authority) {
                "$REDACTED@${redactInlinePatterns(authority.substringAfterLast('@'))}"
            } else {
                redactInlinePatterns(authority)
            }
            val redactedPath = redactInlinePatterns(path)
            val redactedQuery = rawQuery?.let(::redactFormOrQuery)
            return buildString {
                append(fallbackScheme).append("://")
                append(redactedAuthority)
                append(redactedPath)
                if (redactedQuery != null) append('?').append(redactedQuery)
                if (hasFragment) append('#').append(REDACTED)
            }
        }
        if (cleaned.startsWith("/") && ('?' in cleaned || '#' in cleaned)) {
            val hashIdx = cleaned.indexOf('#')
            val beforeFragment = if (hashIdx >= 0) cleaned.substring(0, hashIdx) else cleaned
            val hasFragment = hashIdx >= 0
            val queryIdx = beforeFragment.indexOf('?')
            val path = if (queryIdx >= 0) beforeFragment.substring(0, queryIdx) else beforeFragment
            val rawQuery = if (queryIdx >= 0) beforeFragment.substring(queryIdx + 1) else null
            val redactedPath = redactInlinePatterns(path)
            val redactedQuery = rawQuery?.let(::redactFormOrQuery)
            return buildString {
                append(redactedPath)
                if (redactedQuery != null) append('?').append(redactedQuery)
                if (hasFragment) append('#').append(REDACTED)
            }
        }
        return redactInlinePatterns(cleaned)
    }

    /** Subscription URLs often embed credentials in the path itself; keep only scheme + host. */
    fun redactSubscriptionUrl(rawUrl: String): String {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return ""
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return REDACTED
        val scheme = uri.scheme ?: return REDACTED
        val host = uri.host ?: return REDACTED
        val port = if (uri.port > 0) ":${uri.port}" else ""
        return "$scheme://$host$port/$REDACTED"
    }

    fun redactFormOrQuery(raw: String): String {
        if (raw.isEmpty()) return raw
        return raw.split('&').joinToString("&") { pair ->
            val idx = pair.indexOf('=')
            if (idx < 0) {
                pair
            } else {
                val key = pair.substring(0, idx)
                val value = pair.substring(idx + 1)
                val lowerKey = key.lowercase()
                if (lowerKey in SENSITIVE_QUERY_KEYS || isSensitiveKey(lowerKey)) {
                    "$key=$REDACTED"
                } else {
                    "$key=${redactInlinePatterns(value)}"
                }
            }
        }
    }

    fun redactText(text: String): String {
        if (text.isEmpty()) return text
        var result = PEM_PRIVATE_KEY_REGEX.replace(text, REDACTED)
        result = URL_IN_TEXT_REGEX.replace(result) { match -> redactSingleUrl(match.value) }
        result = redactInlinePatterns(result)
        return result
    }

    private fun redactInlinePatterns(text: String): String {
        var result = AUTH_SCHEME_REGEX.replace(text) { match ->
            "${match.groupValues[1]} $REDACTED"
        }
        result = JWT_REGEX.replace(result, REDACTED)
        result = KNOWN_API_KEY_REGEX.replace(result, REDACTED)
        result = INLINE_SECRET_KV_REGEX.replace(result) { match ->
            val value = match.groupValues[2]
            if (value == REDACTED || PLACEHOLDER_REGEX.matches(value)) match.value
            else "${match.groupValues[1]}$REDACTED"
        }
        return result
    }

    /** Redacts a sing-box configuration JSON element, optionally recording reversible path-bound placeholders. */
    fun redactConfig(
        element: JsonElement,
        placeholders: PlaceholderSession? = null,
    ): JsonElement = redactElement(element, logicalPath = "$", parentKey = null, placeholders = placeholders)

    private fun redactElement(
        element: JsonElement,
        logicalPath: String,
        parentKey: String?,
        placeholders: PlaceholderSession?,
    ): JsonElement = when (element) {
        is JsonObject -> buildJsonObject {
            for ((key, value) in element) {
                val childPath = "$logicalPath.$key"
                if (isSensitiveKey(key, parentKey)) {
                    val replacement = redactSecretValue(value, childPath, key, placeholders)
                    put(key, replacement)
                } else if (key.equals("headers", ignoreCase = true) && value is JsonObject) {
                    put(
                        key,
                        buildJsonObject {
                            for ((headerName, headerValue) in value) {
                                val headerPath = "$childPath.$headerName"
                                if (isSensitiveHeader(headerName)) {
                                    put(headerName, redactSecretValue(headerValue, headerPath, headerName, placeholders))
                                } else {
                                    put(headerName, redactElement(headerValue, headerPath, key, placeholders))
                                }
                            }
                        },
                    )
                } else {
                    put(key, redactElement(value, childPath, key, placeholders))
                }
            }
        }
        is JsonArray -> buildJsonArray {
            element.forEachIndexed { index, item ->
                val segment = arraySegment(item, index)
                add(redactElement(item, "$logicalPath[$segment]", parentKey, placeholders))
            }
        }
        is JsonPrimitive -> {
            if (!element.isString) {
                element
            } else {
                val str = element.content
                if (placeholders == null && PLACEHOLDER_REGEX.matches(str)) {
                    element
                } else if (str.startsWith("http://", ignoreCase = true) || str.startsWith("https://", ignoreCase = true)) {
                    val redacted = redactUrl(str)
                    if (redacted != str && placeholders != null) {
                        JsonPrimitive(placeholders.register(logicalPath, parentKey ?: "url", element))
                    } else {
                        JsonPrimitive(redacted)
                    }
                } else {
                    val redacted = redactText(str)
                    if (redacted != str && placeholders != null) {
                        JsonPrimitive(placeholders.register(logicalPath, parentKey ?: "value", element))
                    } else {
                        JsonPrimitive(redacted)
                    }
                }
            }
        }
    }

    private fun redactSecretValue(
        value: JsonElement,
        logicalPath: String,
        keyName: String,
        placeholders: PlaceholderSession?,
    ): JsonElement {
        if (value is JsonNull) return JsonNull
        if (value is JsonPrimitive && value.booleanOrNull != null) return value
        if (value is JsonPrimitive && value.isString && value.content.isEmpty()) return value
        if (placeholders == null && value is JsonPrimitive && value.isString && PLACEHOLDER_REGEX.matches(value.content)) {
            return value
        }
        if (placeholders != null) {
            return JsonPrimitive(placeholders.register(logicalPath, keyName, value))
        }
        return when (value) {
            is JsonArray -> JsonPrimitive("$REDACTED (${value.size} items)")
            is JsonObject -> JsonPrimitive("$REDACTED (${value.size} keys)")
            else -> JsonPrimitive(REDACTED)
        }
    }

    private fun extractTagKey(item: JsonElement): String? {
        val tagElement = (item as? JsonObject)?.get("tag") ?: return null
        return when (tagElement) {
            is JsonPrimitive -> tagElement.takeIf { it.isString }?.content?.takeIf { it.isNotBlank() }
            is JsonArray -> tagElement
                .mapNotNull { entry -> (entry as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeIf { it.isNotBlank() } }
                .takeIf { it.isNotEmpty() }
                ?.joinToString(",")
            else -> null
        }
    }

    private fun arraySegment(item: JsonElement, index: Int): String {
        val tag = extractTagKey(item)
        return if (tag != null) "tag=$tag" else index.toString()
    }

    /**
     * Restores untouched `<<REDACTED:...>>` placeholders in a modified config back to their
     * original secret values, strictly validating that each placeholder remains at its original
     * secret field (preventing exfiltration via moving a placeholder into a non-secret field).
     */
    fun restoreConfigPlaceholders(
        candidate: JsonElement,
        original: JsonElement,
        placeholders: PlaceholderSession,
    ): JsonElement = restoreElement(
        candidate = candidate,
        original = original,
        logicalPath = "$",
        keyName = null,
        placeholders = placeholders,
    )

    private fun restoreElement(
        candidate: JsonElement,
        original: JsonElement?,
        logicalPath: String,
        keyName: String?,
        placeholders: PlaceholderSession,
    ): JsonElement = when (candidate) {
        is JsonObject -> {
            val origObj = original as? JsonObject
            buildJsonObject {
                for ((k, v) in candidate) {
                    put(k, restoreElement(v, origObj?.get(k), "$logicalPath.$k", k, placeholders))
                }
            }
        }
        is JsonArray -> {
            val origArr = original as? JsonArray
            val origByTag = origArr?.mapNotNull { entry ->
                val tag = extractTagKey(entry)
                if (tag != null) tag to entry else null
            }?.toMap().orEmpty()
            buildJsonArray {
                candidate.forEachIndexed { index, item ->
                    val tag = extractTagKey(item)
                    val origItem = if (tag != null && tag in origByTag) origByTag[tag] else origArr?.getOrNull(index)
                    val segment = arraySegment(item, index)
                    add(restoreElement(item, origItem, "$logicalPath[$segment]", keyName, placeholders))
                }
            }
        }
        is JsonPrimitive -> {
            val text = if (candidate.isString) candidate.content else return candidate
            if (!text.contains(PLACEHOLDER_PREFIX)) return candidate
            require(PLACEHOLDER_REGEX.matches(text)) {
                "Invalid redacted placeholder format at $logicalPath"
            }
            val slot = placeholders.lookup(text)
                ?: throw IllegalArgumentException("Unknown or expired redacted placeholder at $logicalPath; re-read the profile first")
            val currentKey = (keyName ?: "").lowercase()
            require(slot.logicalPath == logicalPath || (slot.keyName == currentKey && original == slot.original)) {
                "Redacted placeholder cannot be moved to a different field ($logicalPath)"
            }
            require(original == slot.original) {
                "Original secret at $logicalPath changed; re-read the profile before writing"
            }
            slot.original
        }
    }

    /**
     * Enforces configuration write security boundaries for MCP mutations:
     * 1. Rejects adding or modifying `experimental.scripts` or `experimental.modules` (prevents arbitrary JS execution).
     * 2. Rejects newly introduced path traversal or app-private sensitive paths in file path fields.
     */
    fun validateConfigWriteBoundaries(candidate: JsonObject, original: JsonObject) {
        val origExp = original["experimental"] as? JsonObject
        val candExp = candidate["experimental"] as? JsonObject
        for (restricted in listOf("scripts", "modules")) {
            val origSection = origExp?.get(restricted)
            val candSection = candExp?.get(restricted)
            if (candSection != origSection) {
                throw IllegalArgumentException(
                    "Modifying experimental.$restricted via MCP is restricted for security",
                )
            }
        }
        checkSafePaths(candidate, original, "$")
    }

    private fun checkSafePaths(candidate: JsonElement, original: JsonElement?, path: String) {
        when (candidate) {
            is JsonObject -> {
                val origObj = original as? JsonObject
                for ((k, v) in candidate) {
                    val lower = k.lowercase()
                    val origVal = origObj?.get(k)
                    if (v != origVal && (lower == "path" || lower.endsWith("_path"))) {
                        val str = (v as? JsonPrimitive)?.contentOrNull.orEmpty()
                        if (str.isNotEmpty() && !(lower == "path" && str.startsWith("/"))) {
                            // Non-URL path field
                            validatePathString(str, "$path.$k")
                        } else if (str.isNotEmpty() && lower.endsWith("_path")) {
                            validatePathString(str, "$path.$k")
                        } else if (str.isNotEmpty() && lower == "path" && DISALLOWED_PATH_SEGMENTS.any { str.contains(it, ignoreCase = true) }) {
                            validatePathString(str, "$path.$k")
                        }
                    }
                    checkSafePaths(v, origVal, "$path.$k")
                }
            }
            is JsonArray -> {
                val origArr = original as? JsonArray
                candidate.forEachIndexed { idx, item ->
                    checkSafePaths(item, origArr?.getOrNull(idx), "$path[$idx]")
                }
            }
            else -> Unit
        }
    }

    private fun validatePathString(value: String, fieldPath: String) {
        val normalized = value.replace('\\', '/')
        if (DISALLOWED_PATH_SEGMENTS.any { normalized.contains(it, ignoreCase = true) }) {
            throw IllegalArgumentException("Disallowed file path at $fieldPath")
        }
    }

    /** Redacts a list of `{"name": "...", "value": "..."}` HTTP headers or trailers. */
    fun redactCaptureHeaders(headers: JsonArray): JsonArray = buildJsonArray {
        for (entry in headers) {
            val obj = entry as? JsonObject
            if (obj == null) {
                add(entry)
                continue
            }
            val name = (obj["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
            val value = (obj["value"] as? JsonPrimitive)?.contentOrNull.orEmpty()
            val redactedValue = if (isSensitiveHeader(name)) REDACTED else redactText(value)
            add(
                buildJsonObject {
                    put("name", JsonPrimitive(name))
                    put("value", JsonPrimitive(redactedValue))
                },
            )
        }
    }

    /** Redacts an `httpdebug.QueryPage` / `Page` JSON response. */
    fun redactCaptureQueryPage(page: JsonObject): JsonObject = buildJsonObject {
        for ((k, v) in page) {
            if (k == "items" && v is JsonArray) {
                put(
                    k,
                    buildJsonArray {
                        for (item in v) {
                            val obj = item as? JsonObject
                            if (obj == null) {
                                add(item)
                            } else {
                                add(redactCaptureSummary(obj))
                            }
                        }
                    },
                )
            } else {
                put(k, v)
            }
        }
    }

    fun redactCaptureSummary(summary: JsonObject): JsonObject = buildJsonObject {
        for ((k, v) in summary) {
            when {
                (k == "url" || k == "originalUrl") && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactUrl(v.content)))
                k == "error" && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactText(v.content)))
                else -> put(k, v)
            }
        }
    }

    /** Redacts an `httpdebug.Detail` JSON response (URLs, headers, trailers, body previews). */
    fun redactCaptureDetail(detail: JsonObject): JsonObject = buildJsonObject {
        for ((k, v) in detail) {
            when {
                (k == "originalUrl" || k == "url") && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactUrl(v.content)))
                (k == "request" || k == "response") && v is JsonObject ->
                    put(k, redactCaptureMessage(v))
                (k == "requestPreview" || k == "responsePreview") && v is JsonObject ->
                    put(k, redactCapturePreview(v))
                (k == "error" || k == "note") && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactText(v.content)))
                else -> put(k, v)
            }
        }
    }

    fun redactCaptureMessage(message: JsonObject): JsonObject = buildJsonObject {
        for ((k, v) in message) {
            when {
                k == "url" && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactUrl(v.content)))
                (k == "headers" || k == "trailers") && v is JsonArray ->
                    put(k, redactCaptureHeaders(v))
                else -> put(k, v)
            }
        }
    }

    /** Redacts an `httpdebug.Preview` body page (UTF-8 JSON/form/text or Base64 payload). */
    fun redactCapturePreview(preview: JsonObject, maxChars: Int = 32_768): JsonObject {
        val encoding = (preview["encoding"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        val message = preview["message"] as? JsonObject
        val contentType = extractContentType(message)
        val rawText = (preview["text"] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val convertedFromBase64 = encoding.equals("base64", ignoreCase = true) && !rawText.isNullOrEmpty()
        return buildJsonObject {
            for ((k, v) in preview) {
                when {
                    k == "encoding" && convertedFromBase64 -> put(k, JsonPrimitive("text"))
                    k == "message" && v is JsonObject -> put(k, redactCaptureMessage(v))
                    k == "text" && v is JsonPrimitive && v.isString -> {
                        val redacted = redactBodyPayload(v.content, encoding, contentType, maxChars)
                        put(k, JsonPrimitive(redacted))
                    }
                    k == "displayText" && v is JsonPrimitive && v.isString -> {
                        put(k, JsonPrimitive(redactBodyText(v.content, contentType, maxChars)))
                    }
                    k == "error" && v is JsonPrimitive && v.isString ->
                        put(k, JsonPrimitive(redactText(v.content)))
                    else -> put(k, v)
                }
            }
        }
    }

    private fun extractContentType(message: JsonObject?): String {
        val headers = message?.get("headers") as? JsonArray ?: return ""
        for (entry in headers) {
            val obj = entry as? JsonObject ?: continue
            if ((obj["name"] as? JsonPrimitive)?.contentOrNull.equals("content-type", ignoreCase = true)) {
                return (obj["value"] as? JsonPrimitive)?.contentOrNull.orEmpty()
            }
        }
        return ""
    }

    private fun redactBodyPayload(
        raw: String,
        encoding: String,
        contentType: String,
        maxChars: Int,
    ): String {
        if (raw.isEmpty()) return raw
        if (encoding.equals("base64", ignoreCase = true)) {
            val decoded = runCatching { Base64.Default.decode(raw.filterNot(Char::isWhitespace)) }.getOrNull()
                ?: return "$REDACTED (invalid base64)"
            val asText = decodeUtf8IfPrintable(decoded)
            return if (asText != null) {
                redactBodyText(asText, contentType, maxChars)
            } else {
                "$REDACTED (binary payload: ${decoded.size} bytes)"
            }
        }
        return redactBodyText(raw, contentType, maxChars)
    }

    private fun decodeUtf8IfPrintable(bytes: ByteArray): String? {
        if (bytes.isEmpty()) return ""
        val text = runCatching { bytes.decodeToString(throwOnInvalidSequence = true) }.getOrNull() ?: return null
        val controlCount = text.count { it.code < 0x20 && it != '\n' && it != '\r' && it != '\t' }
        return if (controlCount * 20 > text.length) null else text
    }

    fun redactBodyText(text: String, contentType: String = "", maxChars: Int = 32_768): String {
        val bounded = if (text.length > maxChars) text.take(maxChars) + "\n...[truncated]" else text
        val trimmed = bounded.trim()
        if (trimmed.isEmpty()) return bounded
        val lowerType = contentType.lowercase()
        if (lowerType.contains("json") || trimmed.startsWith("{") || trimmed.startsWith("[")) {
            val parsed = runCatching { Json.parseToJsonElement(trimmed) }.getOrNull()
            if (parsed != null) {
                return redactElement(parsed, logicalPath = "$", parentKey = null, placeholders = null).toString()
            }
        }
        if (lowerType.contains("x-www-form-urlencoded")) {
            return redactFormOrQuery(bounded)
        }
        return redactText(bounded)
    }

    /** Redacts endpoint probe results (URLs and HTTP response headers). */
    fun redactEndpointProbe(result: JsonObject): JsonObject = buildJsonObject {
        for ((k, v) in result) {
            when {
                k == "target" && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactUrl(v.content)))
                k == "httpHeaders" && v is JsonArray ->
                    put(k, redactCaptureHeaders(v))
                k == "httpHeaders" && v is JsonObject ->
                    put(
                        k,
                        buildJsonObject {
                            for ((hk, hv) in v) {
                                if (isSensitiveHeader(hk)) put(hk, JsonPrimitive(REDACTED))
                                else put(hk, hv)
                            }
                        },
                    )
                k == "error" && v is JsonPrimitive && v.isString ->
                    put(k, JsonPrimitive(redactText(v.content)))
                else -> put(k, v)
            }
        }
    }
}
