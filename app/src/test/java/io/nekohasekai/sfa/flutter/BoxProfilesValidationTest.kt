package io.nekohasekai.sfa.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class BoxProfilesValidationTest {
    @Test fun moduleFilesPreserveUtf8AndRejectMalformedOrOversizedInput() {
        val text = "\uFEFF#!name=测试\r\n[Rule]\r\nDOMAIN,example.test,REJECT\r\n"
        val file = BoxProfiles.readModuleFile(text.byteInputStream(), "folder/demo.sgmodule", attachment = false)
        assertEquals(mapOf("name" to "demo.sgmodule", "content" to text), file)
        for (invalid in listOf(byteArrayOf(0xC3.toByte(), 0x28), byteArrayOf(0))) {
            assertThrows(IllegalArgumentException::class.java) {
                BoxProfiles.readModuleFile(invalid.inputStream(), "bad.sgmodule", attachment = false)
            }
        }
        val limit = 4 * 1024 * 1024
        val data = ByteArray(limit + 1) { 0x20 }
        assertEquals(limit, BoxProfiles.readModuleFile(data.inputStream(0, limit), "ok.sgmodule", false).getValue("content").length)
        for (attachment in listOf(false, true)) {
            assertThrows(IllegalArgumentException::class.java) {
                BoxProfiles.readModuleFile(data.inputStream(), "large", attachment)
            }
        }
    }

    @Test fun validateModuleUrlRejectsCredentialsAndBadSchemes() {
        assertEquals("https://example.test/mod.sgmodule", BoxProfiles.validateModuleUrl("https://example.test/mod.sgmodule"))
        assertEquals("http://example.test:8080/a.sgmodule", BoxProfiles.validateModuleUrl("http://example.test:8080/a.sgmodule"))
        for (url in listOf(
            "https://user:pass@example.test/mod.sgmodule",
            "https://token@example.test/mod.sgmodule",
            "https://@example.test/mod.sgmodule",
            "https://example.test:70000/mod.sgmodule",
            "https://example.test/mod.sgmodule?token=%ZZ",
            "file:///tmp/mod.sgmodule",
        )) {
            val error = assertThrows(IllegalArgumentException::class.java) { BoxProfiles.validateModuleUrl(url) }
            assertEquals("Enter an HTTP or HTTPS URL without embedded credentials", error.message)
        }
        // Subscription URLs continue to permit credentials.
        assertEquals("https://user:pass@example.test/sub", BoxProfiles.validateUrl("https://user:pass@example.test/sub"))
    }

    @Test fun panelStyleAllowlistNormalizesAndDropsUnknownValues() {
        assertEquals("good", BoxPanelCache.normalizeStyle("good"))
        assertEquals("info", BoxPanelCache.normalizeStyle("  INFO "))
        assertEquals("alert", BoxPanelCache.normalizeStyle("Alert"))
        assertEquals("error", BoxPanelCache.normalizeStyle("error"))
        assertNull(BoxPanelCache.normalizeStyle("warning"))
        assertNull(BoxPanelCache.normalizeStyle(""))
        assertNull(BoxPanelCache.normalizeStyle(null))
    }
}
