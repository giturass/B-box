package io.nekohasekai.sfa.flutter

import io.nekohasekai.sfa.backend.model.Connection
import org.junit.Assert.*
import org.junit.Test

class ConnectionStreamTest {
    private fun connection(id: String) = Connection(
        id, "mixed", "mixed", 4, "tcp", "127.0.0.1:1234", "example.test:443", "example.test",
        "example.test:443", "tls", "", "", 1000L, null, 0, 0, 10, 20,
        "final", "direct", "direct", listOf("direct"), null,
    )
    private fun snapshot(rows: List<Connection>) = rows.associateBy(Connection::id)
    @Suppress("UNCHECKED_CAST")
    private fun entries(update: Map<String, Any?>) = update["entries"] as List<Map<String, Any?>>

    @Test fun changesPreservePreviouslyDeliveredSnapshotsAndOmitUnchangedRows() {
        val stream = ConnectionStream()
        val first = listOf(connection("a"), connection("b"))
        val delivered = stream.update(snapshot(first))!!
        val latest = listOf(first[0].copy(upload = 3, download = 5, uploadTotal = 13, downloadTotal = 25), first[1])
        val delta = stream.update(snapshot(latest))!!
        assertEquals(false, delta["reset"])
        assertEquals(listOf("a"), entries(delta).map { it["id"] })
        assertEquals(10L, entries(delivered).first { it["id"] == "a" }["uploadTotal"])
        assertEquals(13L, entries(delta).single()["uploadTotal"])
        assertEquals(25L, entries(delta).single()["downloadTotal"])
        assertNull(stream.update(snapshot(latest)))
    }

    @Test fun closedRowsDeliverTheFinalCountersAndRemovedIds() {
        val stream = ConnectionStream()
        val initial = listOf(connection("a"), connection("b"))
        stream.update(snapshot(initial))
        val closed = initial[0].copy(uploadTotal = 99, downloadTotal = 150, closedAt = 2000, upload = 0, download = 0)
        val delta = stream.update(snapshot(listOf(closed)))!!
        assertEquals(listOf("b"), delta["removed"])
        assertEquals(99L, entries(delta).single()["uploadTotal"])
        assertEquals(150L, entries(delta).single()["downloadTotal"])
        assertEquals(0L, entries(delta).single()["upload"])
        assertEquals(2000L, entries(delta).single()["closedAt"])
    }

    @Test fun newSubscriptionsSendAResetWithoutRemovingIdsFromThePreviousSession() {
        val stream = ConnectionStream()
        stream.update(snapshot(listOf(connection("old"))))
        stream.reset()
        val next = stream.update(snapshot(listOf(connection("new"))))!!
        assertEquals(true, next["reset"])
        assertEquals(listOf("new"), entries(next).map { it["id"] })
        assertEquals(emptyList<String>(), next["removed"])
    }

    @Test fun aLargeSnapshotSendsOnlyChangesAndSurvivesConflationAndVisibilityResets() {
        val stream = ConnectionStream()
        val first = (1..3000).map { connection("$it") }
        assertEquals(3000, entries(stream.update(snapshot(first))!!).size)
        // The stream never receives the intermediate update of connection 1.
        val intermediate = first.map { if (it.id == "1") it.copy(upload = 1, uploadTotal = 11) else it }
        val latest = intermediate.map { if (it.id == "2") it.copy(download = 2, downloadTotal = 22) else it }
        val delta = stream.update(snapshot(latest))!!
        assertEquals(false, delta["reset"])
        assertEquals(setOf("1", "2"), entries(delta).map { it["id"] }.toSet())
        assertEquals(11L, entries(delta).first { it["id"] == "1" }["uploadTotal"])
        assertNull(stream.update(snapshot(latest)))
        stream.reset()
        val resumed = stream.update(snapshot(latest))!!
        assertEquals(true, resumed["reset"])
        assertEquals(3000, entries(resumed).size)
        val removed = stream.update(snapshot(emptyList()))!!
        assertEquals(3000, (removed["removed"] as List<*>).size)
        assertTrue(entries(removed).isEmpty())
    }
}
