package io.nekohasekai.sfa.mcp

import java.util.concurrent.atomic.AtomicLong

internal data class McpAuditEntry(
    val id: Long,
    val timestamp: Long,
    val method: String,
    val tool: String?,
    val status: String,
    val summary: String,
    val durationMs: Long,
) {
    fun toWire(): Map<String, Any?> = mapOf(
        "id" to id,
        "timestamp" to timestamp,
        "method" to method,
        "tool" to tool,
        "status" to status,
        "summary" to summary,
        "durationMs" to durationMs,
    )
}

/** Bounded in-memory audit trail for MCP server tool invocations and security events. */
internal class McpAuditLog(
    private val limit: Int = 100,
    private val now: () -> Long = System::currentTimeMillis,
    private val onChange: () -> Unit = {},
) {
    private val access = Any()
    private val entries = ArrayDeque<McpAuditEntry>()
    private val nextId = AtomicLong()

    fun record(
        method: String,
        tool: String? = null,
        status: String,
        summary: String = "",
        durationMs: Long = 0L,
    ): McpAuditEntry {
        val safeSummary = McpRedactor.redactText(summary).replace(Regex("[\\r\\n]+"), " ").take(160)
        val entry = McpAuditEntry(
            id = nextId.incrementAndGet(),
            timestamp = now(),
            method = method.take(64),
            tool = tool?.take(64),
            status = status.take(32),
            summary = safeSummary,
            durationMs = durationMs.coerceAtLeast(0L),
        )
        synchronized(access) {
            if (entries.size >= limit) entries.removeLast()
            entries.addFirst(entry)
        }
        onChange()
        return entry
    }

    fun snapshot(maxEntries: Int = limit): List<McpAuditEntry> = synchronized(access) {
        entries.take(maxEntries.coerceIn(1, limit))
    }

    fun clear() {
        val changed = synchronized(access) {
            val nonEmpty = entries.isNotEmpty()
            entries.clear()
            nonEmpty
        }
        if (changed) onChange()
    }
}
