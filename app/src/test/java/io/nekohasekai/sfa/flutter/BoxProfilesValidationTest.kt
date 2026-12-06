package io.nekohasekai.sfa.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class BoxProfilesValidationTest {
    @Test fun validateModuleUrlRejectsCredentialsAndBadSchemes() {
        assertEquals("https://example.test/mod.bbmd", BoxProfiles.validateModuleUrl("https://example.test/mod.bbmd"))
        assertEquals("http://example.test:8080/a.bbmd", BoxProfiles.validateModuleUrl("http://example.test:8080/a.bbmd"))
        assertThrows(IllegalArgumentException::class.java) {
            BoxProfiles.validateModuleUrl("https://user:pass@example.test/mod.bbmd")
        }
        assertThrows(IllegalArgumentException::class.java) {
            BoxProfiles.validateModuleUrl("https://token@example.test/mod.bbmd")
        }
        assertThrows(IllegalArgumentException::class.java) {
            BoxProfiles.validateModuleUrl("file:///tmp/mod.bbmd")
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
