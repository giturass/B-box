package io.nekohasekai.sfa.flutter

import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ModuleConfigBindingTest {
    private fun module(id: String, content: String, enabled: Boolean = true): JSONObject = JSONObject()
        .put("id", id).put("name", id).put("enabled", enabled).put("content", content)

    private fun profile(vararg modules: JSONObject, scripts: JSONObject? = null): String {
        val experimental = JSONObject().put("modules", JSONArray(modules.toList()))
        if (scripts != null) experimental.put("scripts", scripts)
        return JSONObject().put("experimental", experimental).toString()
    }

    private fun savedModule(formatted: String): JSONObject =
        JSONObject(formatted).getJSONObject("experimental").getJSONArray("modules").getJSONObject(0)

    private fun scriptModule(id: String, content: String, enabled: Boolean = true): JSONObject =
        module(id, content, enabled).put("attachments", JSONObject().put("helper.js", "JGRvbmUoKTs="))

    @Test fun surgeTextAndArgumentsRoundTripThroughAndroidBindings() {
        val text = """
            #!name=测试模块
            #!desc=Rules and tasks
            #!arguments=host:sample.test
            [Rule]
            DOMAIN,{{{host}}},REJECT
            [MITM]
            hostname = %APPEND% {{{host}}}
            [Script]
            scheduled = type=cron,cronexp="* * * * *",script-path=helper.js
            startup = type=event,event-name=engine-started,script-path=helper.js
            helper = type=generic,script-path=helper.js
            [Panel]
            Static = title=Status,content=Ready
            Dynamic = script-name=helper,update-interval=60
        """.trimIndent().replace("\n", "\r\n")
        val file = BoxProfiles.readModuleFile(text.byteInputStream(), "demo.sgmodule", attachment = false)
        val source = scriptModule("surge", file.getValue("content"))
        val initial = JSONObject(describeModule(source.toString()))
        assertFalse(initial.optString("error"), initial.has("error"))
        assertEquals("sample.test", initial.getJSONObject("arguments").getString("host"))
        source.put("arguments", JSONObject().put("host", "override.test"))
        val content = profile(source)
        for (description in listOf(describeModule(source.toString()), describeProfileModule(content, "surge"))) {
            val described = JSONObject(description)
            assertTrue(described.getBoolean("supported"))
            assertFalse(described.optString("error"), described.has("error"))
            assertTrue(described.getBoolean("hasScripts"))
            assertEquals("测试模块", described.getString("name"))
            assertEquals("Rules and tasks", described.getString("description"))
            assertEquals("sample.test", described.getJSONObject("defaults").getString("host"))
            assertEquals("override.test", described.getJSONObject("arguments").getString("host"))
            val lines = described.getJSONObject("lines")
            assertEquals("override.test", lines.getJSONArray("mitm").getJSONObject(0).getString("text"))
            assertEquals("DOMAIN,override.test,REJECT", lines.getJSONArray("rule").getJSONObject(0).getString("text"))
            val scripts = lines.getJSONArray("script")
            assertEquals(3, scripts.length())
            for (kind in listOf("cron", "event", "generic")) {
                val line = (0 until scripts.length()).map(scripts::getJSONObject).single { it.getString("kind") == kind }
                assertTrue("The first $kind task omitted its original index", line.has("index"))
                assertEquals(0, line.getInt("index"))
            }
        }
        checkConfig(content)
        assertFalse(needsUIMITMCA(content))
        val withMitm = JSONObject(content)
        withMitm.getJSONObject("experimental").put("mitm", JSONObject().put("enabled", true))
        assertTrue(needsUIMITMCA(withMitm.toString()))
        val formatted = formatConfig(content)
        checkConfig(formatted)
        val saved = savedModule(formatted)
        assertEquals(text, saved.getString("content"))
        assertEquals("override.test", saved.getJSONObject("arguments").getString("host"))
        assertEquals("surge", saved.getString("id"))
        assertTrue(saved.getBoolean("enabled"))
        val panels = JSONArray(describeProfileModulePanels(formatted))
        assertEquals(2, panels.length())
        assertEquals("surge", panels.getJSONObject(0).getString("moduleId"))
        assertEquals("Ready", panels.getJSONObject(0).getString("content"))
        assertEquals(-1, panels.getJSONObject(0).getInt("index"))
        assertEquals("helper", panels.getJSONObject(1).getString("script"))
        assertEquals(0, panels.getJSONObject(1).getInt("index"))
        assertEquals(60, panels.getJSONObject(1).getInt("updateInterval"))
    }

    @Test fun taskIndexesKeepBaseAndDisabledArrayPositionsWithoutCountingDisabledModules() {
        val first = scriptModule("first", "[Script]\nfirst = type=generic,script-path=helper.js")
        val disabled = scriptModule("off", "[Script]\noff = type=generic,script-path=helper.js", enabled = false)
        val target = scriptModule("target", """
            [Script]
            other = type=generic,script-path=helper.js
            helper = type=generic,script-path=helper.js
            [Panel]
            Dynamic = script-name=helper
        """.trimIndent())
        fun generic(name: String, disabled: Boolean) = JSONObject()
            .put("name", name).put("source", "\$done();").put("disabled", disabled)
        val base = JSONObject().put("enabled", true).put("generic", JSONArray().put(generic("base disabled", true)).put(generic("base", false)))
        val content = profile(first, disabled, target, scripts = base)
        checkConfig(content)
        val details = JSONObject(describeProfileModule(content, "target"))
        val scripts = details.getJSONObject("lines").getJSONArray("script")
        assertEquals(3, scripts.getJSONObject(0).getInt("index"))
        assertEquals(4, scripts.getJSONObject(1).getInt("index"))
        assertEquals(4, details.getJSONArray("panels").getJSONObject(0).getInt("index"))
        assertEquals(4, JSONArray(describeProfileModulePanels(content)).getJSONObject(0).getInt("index"))
        target.put("enabled", false)
        val disabledContent = profile(first, disabled, target, scripts = base)
        checkConfig(disabledContent)
        assertEquals(0, JSONArray(describeProfileModulePanels(disabledContent)).length())
        assertEquals(4, JSONObject(describeProfileModule(disabledContent, "target")).getJSONArray("panels").getJSONObject(0).getInt("index"))
        assertTrue(runCatching { describeProfileModule(content, "missing") }.isFailure)
    }

    @Test fun binaryAttachmentsRemainIntactAndScriptsRequireUtf8() {
        val text = """
            [Script]
            helper = type=generic,script-path=helper.js
            [Map Local]
            ^https://sample\.test/body data-type=file data=body.txt
        """.trimIndent()
        val binary = byteArrayOf(0xFF.toByte(), 0x00, 0x01)
        val attachment = BoxProfiles.readModuleFile(binary.inputStream(), "resources/body.txt", attachment = true)
        assertEquals("body.txt", attachment["name"])
        assertEquals("/wAB", attachment["base64"])
        val source = scriptModule("files", text)
        assertTrue(runCatching { checkConfig(profile(source)) }.isFailure)
        val attachments = source.getJSONObject("attachments").put("body.txt", attachment.getValue("base64"))
        val described = JSONObject(describeModule(source.toString()))
        assertTrue(described.getBoolean("supported"))
        assertFalse(described.optString("error"), described.has("error"))
        assertTrue(described.getBoolean("hasScripts"))
        assertEquals(1, described.getJSONObject("lines").getJSONArray("map local").length())
        val content = profile(source)
        checkConfig(content)
        val formatted = formatConfig(content)
        checkConfig(formatted)
        val saved = savedModule(formatted)
        assertEquals(text, saved.getString("content"))
        for (name in listOf("helper.js", "body.txt")) {
            assertEquals(attachments.getString(name), saved.getJSONObject("attachments").getString(name))
        }
        attachments.put("helper.js", attachment.getValue("base64"))
        assertTrue(runCatching { checkConfig(profile(source)) }.isFailure)
    }

    @Test fun installationPreflightChecksDisabledCandidatesAndResolvesArgumentsInTheFullProfile() {
        val candidate = scriptModule("candidate", """
            #!arguments=policy:REJECT
            [Rule]
            DOMAIN,sample.test,{{{policy}}}
            [Script]
            helper = type=generic,script-path=helper.js
        """.trimIndent(), enabled = false).put("arguments", JSONObject().put("policy", "module-direct"))
        val described = JSONObject(describeModule(candidate.toString()))
        assertTrue(described.getBoolean("supported"))
        assertFalse(described.optString("error"), described.has("error"))
        checkConfig(profile(candidate))
        val candidates = JSONArray().put(candidate).toString()
        assertTrue(runCatching { BoxProfiles.checkModulesContent("{}", candidates, listOf("candidate")) }.isFailure)
        val withOutbound = JSONObject().put("outbounds", JSONArray().put(
            JSONObject().put("type", "direct").put("tag", "module-direct"))).toString()
        BoxProfiles.checkModulesContent(withOutbound, candidates, listOf("candidate"))

        val direct = module("direct", "[Rule]\nDOMAIN,sample.test,DIRECT", enabled = false)
        val directCandidates = JSONArray().put(direct).toString()
        BoxProfiles.checkModulesContent(withOutbound, directCandidates, listOf("direct"))
        val conflict = JSONObject(withOutbound)
        conflict.getJSONArray("outbounds").put(JSONObject().put("type", "selector").put("tag", "DIRECT")
            .put("outbounds", JSONArray().put("module-direct")))
        checkConfig(conflict.toString())
        assertTrue(runCatching {
            BoxProfiles.checkModulesContent(conflict.toString(), directCandidates, listOf("direct"))
        }.isFailure)

        for (ids in listOf(emptyList(), listOf("missing"), listOf("candidate", "candidate"))) {
            assertTrue(runCatching { BoxProfiles.checkModulesContent(withOutbound, candidates, ids) }.isFailure)
        }
        assertTrue(runCatching {
            BoxProfiles.checkModulesContent(withOutbound, JSONArray().put(candidate).put(candidate).toString(), listOf("candidate"))
        }.isFailure)
    }

    @Test fun sharedRuleSetIsResolvedDuringBatchPreflight() {
        val use = module("use", "[Rule]\nRULE-SET,Ads.v2,REJECT", enabled = false)
        val first = module("first", "[Ruleset Ads.v2]\nDOMAIN,one.test", enabled = false)
        val second = module("second", "[Ruleset Ads.v2]\nDOMAIN,two.test", enabled = false)
        val candidates = JSONArray().put(use).put(first).put(second).toString()
        val preview = JSONObject(describeModule(use.toString()))
        assertFalse(preview.optString("error"), preview.has("error"))
        assertEquals(1, preview.getJSONObject("lines").getJSONArray("rule").length())
        BoxProfiles.checkModulesContent("{}", candidates, listOf("use", "first", "second"))
        BoxProfiles.checkModulesContent("{}", candidates, listOf("use", "second"))
        assertTrue(runCatching {
            BoxProfiles.checkModulesContent("{}", candidates, listOf("use"))
        }.isFailure)
    }

    @Test fun legacyJsonAndNonStringArgumentValuesAreRejected() {
        val source = module("legacy", """{"format":"b-box-module","version":1,"mitm":{"hosts":["sample.test"]}}""")
        val described = JSONObject(describeModule(source.toString()))
        assertFalse(described.getBoolean("supported"))
        assertFalse(described.getBoolean("hasScripts"))
        assertTrue(described.getString("error").isNotBlank())
        assertEquals(0, described.getJSONObject("lines").length())
        val content = profile(source)
        assertTrue(runCatching { checkConfig(content) }.isFailure)
        assertTrue(runCatching { needsUIMITMCA(content) }.isFailure)
        assertTrue(runCatching { describeProfileModulePanels(content) }.isFailure)
        assertFalse(JSONObject(describeProfileModule(content, "legacy")).getBoolean("supported"))
        val malformed = module("arguments", "#!arguments=host:sample.test\n[Rule]\nDOMAIN,{{{host}}},REJECT")
            .put("arguments", JSONObject().put("host", true))
        assertTrue(runCatching { describeModule(malformed.toString()) }.isFailure)
        assertTrue(runCatching { checkConfig(profile(malformed)) }.isFailure)
        assertTrue(runCatching { formatConfig(profile(malformed)) }.isFailure)
    }

    @Test fun invalidSurgeLinesHaveNoContributionsAndCannotBeEnabled() {
        val invalid = listOf(
            "[Rule]\nDOMAIN,sample.test",
            "[Script]\nhelper = type=unknown,script-path=helper.js",
            "[Panel]\nMissing = script-name=absent",
            "[Map Local]\n^https://sample.test/ data-type=file data=missing.txt",
        )
        for ((index, line) in invalid.withIndex()) {
            val text = "#!name=Invalid\n[MITM]\nhostname = %APPEND% sample.test\n$line"
            for (enabled in listOf(false, true)) {
                val source = scriptModule("invalid-$index", text, enabled)
                val content = profile(source)
                for (description in listOf(describeModule(source.toString()), describeProfileModule(content, "invalid-$index"))) {
                    val described = JSONObject(description)
                    assertTrue(described.getBoolean("supported"))
                    assertTrue("Missing preview error for case $index", described.getString("error").isNotBlank())
                    assertFalse(described.getBoolean("hasScripts"))
                    assertEquals(0, described.getJSONObject("lines").length())
                }
                val formatted = formatConfig(content)
                assertEquals(text, savedModule(formatted).getString("content"))
                if (enabled) {
                    assertTrue("Enabled case $index passed validation", runCatching { checkConfig(content) }.isFailure)
                    assertTrue("Formatted case $index passed validation", runCatching { checkConfig(formatted) }.isFailure)
                } else {
                    checkConfig(content)
                    checkConfig(formatted)
                    assertEquals(0, JSONArray(describeProfileModulePanels(formatted)).length())
                }
            }
        }
    }
}
