package io.nekohasekai.sfa.database

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.io.Reader
import java.nio.file.Files

class ProfileJsoncTest {
    @Test fun resourceInsertionRetainsCommentsTrailingCommasAndExistingText() {
        val original = """
            // b-box-local-nodes: ["my-node"]
            {
              // Keep DNS and application notes exactly as written.
              "dns": {"servers": [],},
              "experimental": {"scripts": {"resources": {
                "helper.js": {"data": "old"}, // existing resource
              },},},
            }
        """.trimIndent()
        val edited = ProfileJsonc.addResource(original, "scripts", "helper.js", "resource-new.js")
        assertEquals("helper.js (2)", edited.name)
        val inserted = "\n\"helper.js (2)\":{\"data_type\":\"file\",\"data\":\"resource-new.js\"},\n"
        assertTrue(edited.content.contains(inserted))
        assertEquals(original, edited.content.replace(inserted, ""))
        assertEquals(0, ProfileJsonc.stats(edited.content.reader()).getValue("modules"))
    }

    @Test fun resourceInsertionCreatesMissingObjectsAndReplacesNullWithoutErasingComments() {
        for (content in listOf("{/*keep*/}", "{\"experimental\":null/*keep*/}",
            "{\"experimental\":{\"scripts\":null/*keep*/}}", "{\"experimental\":{\"scripts\":{\"resources\":null/*keep*/}}}")) {
            val edited = ProfileJsonc.addResource(content, "scripts", "quote\".js", "resource-new.js")
            assertTrue(edited.content.contains("/*keep*/"))
            assertTrue(edited.content.contains("\"quote\\\".js\""))
            ProfileJsonc.stats(edited.content.reader())
        }
        assertTrue(runCatching { ProfileJsonc.addResource("{\"experimental\":[]}", "scripts", "a", "b") }.isFailure)
        assertTrue(runCatching { ProfileJsonc.addResource("{\"experimental\":{},\"Experimental\":{}}", "scripts", "a", "b") }.isFailure)
    }

    @Test fun largeAttachmentsKeepStatsAvailableWithBoundedReaderBuffers() {
        val prefix = """{/*notes*/"outbounds":[{"type":"selector"},{"type":"direct"},{"type":"urltest"}],"route":{"rules":[{},],"rule_set":[{},{}]},"dns":{"servers":[{}]},"endpoints":[{}],"experimental":{"modules":[{"attachments":{"large":""" + "\""
        val suffix = "\"" + """}},]},}"""
        val dataSize = 9 * 1024 * 1024
        val reader = object : Reader() {
            var at = 0
            override fun read(buffer: CharArray, offset: Int, length: Int): Int {
                if (length == 0) return 0
                if (at == prefix.length + dataSize + suffix.length) return -1
                val count = minOf(length, prefix.length + dataSize + suffix.length - at)
                repeat(count) { i ->
                    val position = at + i
                    buffer[offset + i] = when {
                        position < prefix.length -> prefix[position]
                        position < prefix.length + dataSize -> 'A'
                        else -> suffix[position - prefix.length - dataSize]
                    }
                }
                at += count
                return count
            }
            override fun close() = Unit
        }
        assertEquals(mapOf("groups" to 2, "outbounds" to 3, "rules" to 1, "ruleSets" to 2,
            "dnsServers" to 1, "endpoints" to 1, "modules" to 1), ProfileJsonc.stats(reader))
    }

    @Test fun cleanupChecksEveryProfileAndDecodedReferencesBeforeDeletingOwnedFiles() {
        val directory = Files.createTempDirectory("profile-resources").toFile()
        try {
            val retained = File(directory, "resource-11111111-1111-1111-1111-111111111111.js").apply { writeText("kept") }
            val orphan = File(directory, "resource-22222222-2222-2222-2222-222222222222.json").apply { writeText("orphan") }
            val unrelated = File(directory, "resource-user-data.json").apply { writeText("user") }
            val first = File(directory, "first.json").apply { writeText("{}") }
            val second = File(directory, "second.json").apply {
                writeText("""{/* shared reference */"experimental":{"scripts":{"resources":{"r":{"data_type":"file","data":"resour\u0063e-11111111-1111-1111-1111-111111111111.js"}}}},}""")
            }
            ProfileResourceFiles.clean(directory, listOf(first, second))
            assertTrue(retained.exists())
            assertFalse(orphan.exists())
            assertTrue(unrelated.exists())
            second.writeText("{broken")
            ProfileResourceFiles.clean(directory, listOf(first, second))
            assertTrue("An unreadable profile must retain recovery resources", retained.exists())
            ProfileResourceFiles.clean(directory, listOf(first, File(directory, "missing.json")))
            assertTrue(retained.exists())
            ProfileResourceFiles.clean(directory, listOf(first))
            assertFalse(retained.exists())
            assertTrue(unrelated.exists())
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test fun decodedStringChunksKeepReferencesAcrossBoundaries() {
        val filename = "resource-33333333-3333-3333-3333-333333333333.js"
        val chunks = mutableListOf<String>()
        ProfileJsonc.strings(("{\"source\":\"" + "x".repeat(4088) + filename + "\"}").reader()) { chunks.add(it) }
        assertTrue(chunks.any { it.contains(filename) })
        assertTrue(chunks.all { it.length <= 4096 })
    }
}
