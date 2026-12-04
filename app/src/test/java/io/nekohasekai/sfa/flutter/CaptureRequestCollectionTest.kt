package io.nekohasekai.sfa.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class CaptureRequestCollectionTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun testStore(
        dir: File,
        clock: AtomicLong = AtomicLong(1000L),
        seq: AtomicInteger = AtomicInteger(0),
    ): CaptureRequestCollectionStore = CaptureRequestCollectionStore(
        directory = dir,
        readFile = { target -> if (target.exists()) target.readText(Charsets.UTF_8) else null },
        writeFile = { target, content ->
            target.parentFile?.mkdirs()
            target.writeText(content, Charsets.UTF_8)
        },
        now = { clock.addAndGet(100L) },
        idGenerator = { "req-${seq.incrementAndGet()}" },
    )

    @Suppress("UNCHECKED_CAST")
    private fun listItems(store: CaptureRequestCollectionStore): List<Map<String, Any?>> =
        store.list()["items"] as List<Map<String, Any?>>

    @Test fun savesUpdatesSortsAndDeletesTemplatesAcrossRestarts() {
        val dir = tempFolder.newFolder("collection")
        val clock = AtomicLong(1000L)
        val store = testStore(dir, clock = clock)

        assertTrue(listItems(store).isEmpty())

        val first = store.save(mapOf(
            "method" to "post",
            "url" to "https://api.example.com/v1/auth/login",
            "folder" to "Auth",
            "headers" to listOf(
                mapOf("name" to "Content-Type", "value" to "application/json"),
                mapOf("name" to "   ", "value" to "ignored"),
            ),
            "bodyFormat" to "Text",
            "body" to """{"user":"demo"}""",
        ))
        assertEquals("req-1", first["id"])
        assertEquals("POST api.example.com/v1/auth/login", first["name"])
        assertEquals("POST", first["method"])
        assertEquals("Auth", first["folder"])
        assertEquals("Text", first["bodyFormat"])
        assertEquals("""{"user":"demo"}""", first["body"])
        assertEquals(1, (first["headers"] as List<*>).size)

        val second = store.save(mapOf(
            "name" to "Health Check",
            "method" to "GET",
            "url" to "https://api.example.com/health",
        ))
        assertEquals("req-2", second["id"])
        assertEquals("None", second["bodyFormat"])
        assertEquals("", second["body"])

        // Legacy UTF-8 alias normalizes to Text.
        val alias = store.save(mapOf(
            "id" to "req-alias",
            "method" to "PUT",
            "url" to "https://api.example.com/alias",
            "bodyFormat" to "UTF-8",
            "body" to "hello",
        ))
        assertEquals("Text", alias["bodyFormat"])
        assertTrue(store.delete("req-alias"))

        // Newest item comes first.
        val reopened = testStore(dir, clock = clock)
        assertEquals(listOf("req-2", "req-1"), listItems(reopened).map { it["id"] })

        // Updating first item bumps updatedAt and moves it to top.
        val updated = reopened.save(mapOf(
            "id" to "req-1",
            "name" to "Auth Login",
            "folder" to "Auth",
            "method" to "POST",
            "url" to "https://api.example.com/v2/auth/login",
            "bodyFormat" to "None",
            "body" to "should be cleared",
        ))
        assertEquals("req-1", updated["id"])
        assertEquals("Auth Login", updated["name"])
        assertEquals("", updated["body"])
        assertEquals(listOf("req-1", "req-2"), listItems(reopened).map { it["id"] })

        assertTrue(reopened.delete("req-2"))
        assertFalse(reopened.delete("req-missing"))
        assertEquals(listOf("req-1"), listItems(reopened).map { it["id"] })
    }

    @Test fun exportsAndImportsJsonCollections() {
        val sourceDir = tempFolder.newFolder("source")
        val source = testStore(sourceDir)
        source.save(mapOf(
            "id" to "t-1",
            "name" to "Get Profile",
            "folder" to "User",
            "method" to "GET",
            "url" to "https://api.example.com/me",
            "headers" to listOf(mapOf("name" to "Accept", "value" to "application/json")),
        ))
        val exported = source.exportJson()
        assertTrue(exported.contains("\"Get Profile\""))

        val targetDir = tempFolder.newFolder("target")
        val target = testStore(targetDir)
        val result = target.importJson(exported)
        assertEquals(1, result["imported"])
        assertEquals(1, result["total"])
        assertEquals("Get Profile", listItems(target).single()["name"])

        // Also accepts raw JSON array format.
        val arrayImport = target.importJson(
            """[{"name":"Ping","method":"HEAD","url":"https://example.org/ping"}]""",
        )
        assertEquals(1, arrayImport["imported"])
        assertEquals(2, arrayImport["total"])
    }

    @Test fun rejectsInvalidInputsAndRecoversFromCorruptFile() {
        val dir = tempFolder.newFolder("invalid")
        val store = testStore(dir)

        try {
            store.save(mapOf("method" to "BAD METHOD", "url" to "https://example.com"))
            fail("expected invalid method failure")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("HTTP method"))
        }

        try {
            store.save(mapOf("method" to "GET", "url" to "ftp://example.com/file"))
            fail("expected invalid url failure")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("http:// or https://"))
        }

        try {
            store.save(mapOf("method" to "POST", "url" to "https://example.com", "bodyFormat" to "XML"))
            fail("expected invalid body format failure")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message!!.contains("Unsupported body format"))
        }

        File(dir, "request-collection.json").writeText("{not valid json", Charsets.UTF_8)
        assertTrue(listItems(store).isEmpty())
    }
}
