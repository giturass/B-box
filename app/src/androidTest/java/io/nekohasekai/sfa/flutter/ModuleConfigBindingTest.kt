package io.nekohasekai.sfa.flutter

import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.Libbox
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ModuleConfigBindingTest {
    private fun payload(): JSONObject = JSONObject()
        .put("format", "b-box-module")
        .put("version", 1)

    private fun generic(name: String, disabled: Boolean = false): JSONObject = JSONObject()
        .put("name", name).put("source", "${'$'}done();").put("disabled", disabled)

    private fun module(id: String, content: JSONObject, enabled: Boolean = true): JSONObject = JSONObject()
        .put("id", id).put("name", id).put("enabled", enabled).put("content", content.toString())

    private fun profile(vararg modules: JSONObject, scripts: JSONObject? = null): String {
        val experimental = JSONObject().put("modules", JSONArray(modules.toList()))
        if (scripts != null) experimental.put("scripts", scripts)
        return JSONObject().put("experimental", experimental).toString()
    }

    @Test fun nativeContributionsRoundTripThroughTheActualAndroidBindings() {
        val payload = payload().put("name", "Native tools").put("description", "B-box rules and tasks")
            .put("dns", JSONObject().put("rules", JSONArray().put(
                JSONObject().put("domain", JSONArray().put("dns.native.test")).put("action", "reject"))))
            .put("route", JSONObject().put("rules", JSONArray().put(
                JSONObject().put("domain", JSONArray().put("route.native.test")).put("action", "reject"))))
            .put("mitm", JSONObject().put("hosts", JSONArray().put("native.test")))
            .put("http_rewrite", JSONObject().put("map_local", JSONArray().put(
                JSONObject().put("pattern", "^http://native.test/body$").put("data", "native body"))))
            .put("scripts", JSONObject()
                .put("cron", JSONArray().put(JSONObject().put("name", "cron").put("cron", "* * * * *").put("source", "${'$'}done();")))
                .put("event", JSONArray().put(JSONObject().put("name", "event").put("event", "engine-started").put("source", "${'$'}done();")))
                .put("generic", JSONArray().put(generic("helper"))))
            .put("panels", JSONArray()
                .put(JSONObject().put("name", "Static").put("title", "Native panel").put("content", "One\nTwo").put("style", "info"))
                .put(JSONObject().put("name", "Dynamic").put("script", "helper").put("update_interval", 60)))
        val source = module("native", payload)
        val described = JSONObject(Libbox.describeModule(source.toString()))
        assertTrue(described.getBoolean("supported"))
        assertTrue(described.getBoolean("hasScripts"))
        assertEquals("Native tools", described.getString("name"))
        assertEquals("B-box rules and tasks", described.getString("description"))
        val lines = described.getJSONObject("lines")
        assertEquals("native.test", lines.getJSONArray("mitm").getJSONObject(0).getString("text"))
        for (kind in listOf("dns rules", "rule", "map local")) assertEquals(1, lines.getJSONArray(kind).length())

        val content = profile(source)
        for (description in listOf(described, JSONObject(Libbox.describeProfileModule(content, "native")))) {
            val scripts = description.getJSONObject("lines").getJSONArray("script")
            assertEquals(3, scripts.length())
            for (kind in listOf("cron", "event", "generic")) {
                val line = (0 until scripts.length()).map(scripts::getJSONObject).single { it.getString("kind") == kind }
                assertTrue("The first $kind task omitted its original index", line.has("index"))
                assertEquals(0, line.getInt("index"))
            }
        }
        Libbox.checkConfig(content)
        assertFalse(Libbox.needsUIMITMCA(content))
        val formatted = Libbox.formatConfig(content).value
        Libbox.checkConfig(formatted)
        val saved = JSONObject(formatted).getJSONObject("experimental").getJSONArray("modules").getJSONObject(0)
        assertEquals(payload.toString(), saved.getString("content"))
        assertEquals("native", saved.getString("id"))
        assertTrue(saved.getBoolean("enabled"))
        val panels = JSONArray(Libbox.describeProfileModulePanels(formatted))
        assertEquals(2, panels.length())
        assertEquals("native", panels.getJSONObject(0).getString("moduleId"))
        assertEquals("One\nTwo", panels.getJSONObject(0).getString("content"))
        assertEquals(-1, panels.getJSONObject(0).getInt("index"))
        assertEquals(0, panels.getJSONObject(1).getInt("index"))
        assertEquals(60, panels.getJSONObject(1).getInt("updateInterval"))
        for (index in 0 until panels.length()) {
            assertFalse(panels.getJSONObject(index).has("icon"))
            assertFalse(panels.getJSONObject(index).has("icon-color"))
        }
    }

    @Test fun taskIndexesKeepBaseAndDisabledArrayPositionsWithoutCountingDisabledModules() {
        val first = module("first", payload().put("scripts", JSONObject().put("generic", JSONArray().put(generic("first")))))
        val disabled = module("off", payload().put("scripts", JSONObject().put("generic", JSONArray().put(generic("off")))), false)
        val target = module("target", payload()
            .put("scripts", JSONObject().put("generic", JSONArray().put(generic("disabled", true)).put(generic("helper"))))
            .put("panels", JSONArray().put(JSONObject().put("name", "Dynamic").put("script", "helper"))))
        val base = JSONObject().put("enabled", true).put("generic", JSONArray().put(generic("base disabled", true)).put(generic("base")))
        val content = profile(first, disabled, target, scripts = base)
        Libbox.checkConfig(content)
        val details = JSONObject(Libbox.describeProfileModule(content, "target"))
        val scripts = details.getJSONObject("lines").getJSONArray("script")
        assertEquals(3, scripts.getJSONObject(0).getInt("index"))
        assertEquals(4, scripts.getJSONObject(1).getInt("index"))
        assertEquals(4, details.getJSONArray("panels").getJSONObject(0).getInt("index"))
        assertEquals(4, JSONArray(Libbox.describeProfileModulePanels(content)).getJSONObject(0).getInt("index"))
        target.put("enabled", false)
        val disabledContent = profile(first, disabled, target, scripts = base)
        Libbox.checkConfig(disabledContent)
        assertEquals(0, JSONArray(Libbox.describeProfileModulePanels(disabledContent)).length())
        assertEquals(4, JSONObject(Libbox.describeProfileModule(disabledContent, "target")).getJSONArray("panels").getJSONObject(0).getInt("index"))
        assertTrue(runCatching { Libbox.describeProfileModule(content, "missing") }.isFailure)
    }

    @Test fun localAttachmentsUseNativeResourceFieldsAndRemainInTheStoredModule() {
        val content = payload()
            .put("scripts", JSONObject().put("generic", JSONArray().put(JSONObject().put("name", "helper").put("script_path", "helper.js"))))
            .put("http_rewrite", JSONObject().put("map_local", JSONArray().put(
                JSONObject().put("pattern", "^http://native.test/body$").put("data_type", "file").put("data", "body.txt"))))
        val attachments = JSONObject().put("helper.js", "JGRvbmUoKTs=").put("body.txt", "aGVsbG8=")
        val source = module("files", content).put("attachments", attachments)
        val described = JSONObject(Libbox.describeModule(source.toString()))
        assertTrue(described.getBoolean("supported"))
        assertTrue(described.getBoolean("hasScripts"))
        val profile = profile(source)
        Libbox.checkConfig(profile)
        val formatted = Libbox.formatConfig(profile).value
        Libbox.checkConfig(formatted)
        val saved = JSONObject(formatted).getJSONObject("experimental").getJSONArray("modules").getJSONObject(0)
        assertEquals(content.toString(), saved.getString("content"))
        assertEquals(attachments.getString("helper.js"), saved.getJSONObject("attachments").getString("helper.js"))
        assertEquals(attachments.getString("body.txt"), saved.getJSONObject("attachments").getString("body.txt"))
    }

    @Test fun installationPreflightChecksReferencesAndRuleSetCollisionsInDisabledCandidates() {
        val missingOutbound = module("candidate", payload()
            .put("route", JSONObject().put("rules", JSONArray().put(
                JSONObject().put("domain", JSONArray().put("native.test")).put("outbound", "module-direct"))))
            .put("scripts", JSONObject().put("generic", JSONArray().put(generic("helper")))), false)
        val described = JSONObject(Libbox.describeModule(missingOutbound.toString()))
        assertTrue(described.getBoolean("supported"))
        assertFalse(described.has("error"))
        Libbox.checkConfig(profile(missingOutbound))
        val candidates = JSONArray().put(missingOutbound).toString()
        assertTrue(runCatching { BoxProfiles.checkModulesContent("{}", candidates, listOf("candidate")) }.isFailure)
        val withOutbound = JSONObject().put("outbounds", JSONArray().put(
            JSONObject().put("type", "direct").put("tag", "module-direct"))).toString()
        BoxProfiles.checkModulesContent(withOutbound, candidates, listOf("candidate"))

        val shared = JSONObject().put("tag", "shared").put("rules", JSONArray().put(JSONObject().put("domain", JSONArray().put("native.test"))))
        val withRuleSet = JSONObject().put("route", JSONObject().put("rule_set", JSONArray().put(shared))).toString()
        val duplicateRuleSet = module("duplicate", payload()
            .put("route", JSONObject().put("rule_set", JSONArray().put(shared)))
            .put("scripts", JSONObject().put("generic", JSONArray().put(generic("helper")))), false)
        Libbox.checkConfig(withRuleSet)
        assertTrue(JSONObject(Libbox.describeModule(duplicateRuleSet.toString())).getBoolean("supported"))
        assertTrue(runCatching {
            BoxProfiles.checkModulesContent(withRuleSet, JSONArray().put(duplicateRuleSet).toString(), listOf("duplicate"))
        }.isFailure)

        for (ids in listOf(emptyList(), listOf("missing"), listOf("candidate", "candidate"))) {
            assertTrue(runCatching { BoxProfiles.checkModulesContent(withOutbound, candidates, ids) }.isFailure)
        }
        assertTrue(runCatching {
            BoxProfiles.checkModulesContent(withOutbound, JSONArray().put(missingOutbound).put(missingOutbound).toString(), listOf("candidate"))
        }.isFailure)
    }

    @Test fun surgeModuleTextAndRemovedArgumentFieldsAreRejected() {
        val surge = "#!name=Old module\n[MITM]\nhostname = native.test\n[Script]\nhelper = type=generic,script-path=helper.js\n[Panel]\nOld = script-name=helper"
        val source = JSONObject().put("id", "legacy").put("enabled", true).put("content", surge)
        val described = JSONObject(Libbox.describeModule(source.toString()))
        assertFalse(described.getBoolean("supported"))
        assertFalse(described.getBoolean("hasScripts"))
        assertTrue(described.getString("error").isNotBlank())
        assertEquals(0, described.getJSONObject("lines").length())
        val content = profile(source)
        assertTrue(runCatching { Libbox.checkConfig(content) }.isFailure)
        assertTrue(runCatching { Libbox.needsUIMITMCA(content) }.isFailure)
        assertTrue(runCatching { Libbox.describeProfileModulePanels(content) }.isFailure)
        assertFalse(JSONObject(Libbox.describeProfileModule(content, "legacy")).getBoolean("supported"))
        val removedArguments = module("arguments", payload()).put("arguments", JSONObject().put("host", "native.test"))
        val removedContent = profile(removedArguments)
        assertTrue(runCatching { Libbox.describeModule(removedArguments.toString()) }.isFailure)
        assertTrue(runCatching { Libbox.checkConfig(removedContent) }.isFailure)
        assertTrue(runCatching { Libbox.formatConfig(removedContent) }.isFailure)
    }

    @Test fun invalidNativeModulesHaveNoContributionsAndCannotBeEnabled() {
        val invalid = listOf(
            payload().put("version", 2),
            payload().put("unknown", true),
            payload().put("arguments", JSONObject().put("host", "native.test")),
            payload().put("mitm", JSONObject().put("enabled", true).put("hosts", JSONArray().put("native.test"))),
            payload().put("scripts", JSONObject().put("enabled", false).put("generic", JSONArray().put(generic("helper")))),
            payload().put("scripts", JSONObject().put("generic", JSONArray().put(generic("helper", true).put("source", "const =")))),
            payload().put("scripts", JSONObject().put("generic", JSONArray().put(generic("helper", true).put("surge_type", "panel")))),
            payload().put("panels", JSONArray().put(JSONObject().put("name", "Legacy icon").put("title", "Native").put("icon-color", "#FFFFFF"))),
            payload().put("panels", JSONArray().put(JSONObject().put("name", "Missing").put("script", "absent"))),
        )
        for ((index, native) in invalid.withIndex()) {
            for (enabled in listOf(false, true)) {
                val source = module("invalid-$index", native, enabled)
                val content = profile(source)
                for (description in listOf(Libbox.describeModule(source.toString()), Libbox.describeProfileModule(content, "invalid-$index"))) {
                    val described = JSONObject(description)
                    assertTrue(described.getBoolean("supported"))
                    assertTrue("Invalid native module $index had no preview error", described.getString("error").isNotBlank())
                    assertFalse(described.getBoolean("hasScripts"))
                    assertEquals(0, described.getJSONObject("lines").length())
                }
                val formatted = Libbox.formatConfig(content).value
                val saved = JSONObject(formatted).getJSONObject("experimental").getJSONArray("modules").getJSONObject(0)
                assertEquals(native.toString(), saved.getString("content"))
                if (enabled) {
                    assertTrue("checkConfig accepted enabled invalid native module $index", runCatching { Libbox.checkConfig(content) }.isFailure)
                    assertTrue("checkConfig accepted formatted enabled invalid native module $index", runCatching { Libbox.checkConfig(formatted) }.isFailure)
                } else {
                    Libbox.checkConfig(content)
                    Libbox.checkConfig(formatted)
                    assertEquals(0, JSONArray(Libbox.describeProfileModulePanels(formatted)).length())
                }
            }
        }
    }
}
