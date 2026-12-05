package io.nekohasekai.sfa.flutter

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BoxPanelCacheTest {
    @get:Rule val directory = TemporaryFolder()
    private val list = """[{"moduleId":"first","name":"Rates"},{"moduleId":"second","name":"Rates"}]"""

    @Test fun onlySuccessfulFieldsSurviveReopening() {
        val write = BoxPanelCache(directory.root)
        val result = """{"title":"Rates","content":"8.00\n21.00","style":"info","icon":"legacy","icon-color":"#EF8F1C","debug":"private"}"""
        write.save(1, "a", "first", "Rates", result)
        for (invalid in listOf("{}", "null", "[]", "{\"title\":27}")) {
            assertTrue(runCatching { write.save(1, "a", "first", "Rates", invalid) }.isFailure)
        }
        val read = BoxPanelCache(directory.root)
        val matching = JSONArray(read.withCached(1, "a", list))
        val cached = matching.getJSONObject(0).getJSONObject("cached")
        assertEquals("8.00\n21.00", cached.getString("content"))
        assertEquals("info", cached.getString("style"))
        assertTrue(cached.getLong("updatedAt") > 0)
        assertFalse(cached.has("debug"))
        assertFalse(cached.has("icon"))
        assertFalse(cached.has("icon-color"))
        assertFalse(matching.getJSONObject(1).has("cached"))
        assertFalse(JSONArray(read.withCached(2, "a", list)).getJSONObject(0).has("cached"))
        assertFalse(JSONArray(read.withCached(1, "b", list)).getJSONObject(0).has("cached"))
        assertEquals("bbox-panels-1.json", directory.root.listFiles()!!.single().name)
    }

    @Test fun olderEntriesAreEvictedWithoutLosingLatestResult() {
        val cache = BoxPanelCache(directory.root)
        val result = JSONObject().put("title", "New").put("content", "字".repeat(200000)).toString()
        for (id in listOf("first", "second")) cache.save(1, "a", id, "Rates", result)
        val entries = JSONArray(cache.withCached(1, "a", list))
        assertFalse(entries.getJSONObject(0).has("cached"))
        assertTrue(entries.getJSONObject(1).has("cached"))
        assertTrue(directory.root.listFiles()!!.single().length() <= 1024 * 1024)
    }
    @Test fun failedReplacementPreservesOldCacheAndDeletionRemovesIt() {
        val cache = BoxPanelCache(directory.root)
        cache.save(1, "a", "first", "Rates", """{"title":"Previous"}""")
        val oversized = JSONObject().put("title", "New").put("content", "x".repeat(1024 * 1024)).toString()
        assertTrue(runCatching { cache.save(1, "a", "first", "Rates", oversized) }.isFailure)
        assertEquals("Previous", JSONArray(cache.withCached(1, "a", list)).getJSONObject(0).getJSONObject("cached").getString("title"))
        cache.remove(1)
        assertFalse(JSONArray(cache.withCached(1, "a", list)).getJSONObject(0).has("cached"))
        assertTrue(directory.root.listFiles()!!.isEmpty())
    }

    @Test fun invalidDynamicStylesPreserveTheLastSuccessfulPanel() {
        val cache = BoxPanelCache(directory.root)
        cache.save(1, "a", "first", "Rates", """{"title":"Previous","style":"good"}""")
        for (style in listOf("unknown", "INFO", " info", 42, JSONObject.NULL, JSONArray())) {
            val invalid = JSONObject().put("title", "Bad").put("style", style)
            assertTrue(runCatching { cache.save(1, "a", "first", "Rates", invalid.toString()) }.isFailure)
            val cached = JSONArray(cache.withCached(1, "a", list)).getJSONObject(0).getJSONObject("cached")
            assertEquals("Previous", cached.getString("title"))
            assertEquals("good", cached.getString("style"))
        }
        for (style in listOf("", "good", "info", "alert", "error")) {
            val valid = JSONObject().put("title", "Valid").put("style", style)
            assertEquals(style, cache.save(1, "a", "first", "Rates", valid.toString()).getString("style"))
        }
    }

    @Test fun missingCacheDirectoryIsRecreatedAndUnwritableTargetReportsFailure() {
        val nested = java.io.File(directory.root, "missing/nested")
        val cache = BoxPanelCache(nested)
        cache.save(1, "a", "first", "Rates", """{"title":"Saved"}""")
        assertEquals("Saved", JSONArray(cache.withCached(1, "a", list)).getJSONObject(0).getJSONObject("cached").getString("title"))
        assertTrue(nested.listFiles()!!.all { !it.name.endsWith(".tmp") })
        val blocked = java.io.File(directory.root, "blocked").apply { writeText("keep") }
        assertTrue(runCatching { BoxPanelCache(blocked).save(1, "a", "first", "Rates", """{"title":"Fail"}""") }.isFailure)
        assertEquals("keep", blocked.readText())
    }

}
