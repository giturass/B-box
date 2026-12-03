package io.nekohasekai.sfa.database

import org.junit.Assert.*
import org.junit.Test

class ProfileFormatTest {
    private val validCheck: (String) -> Unit = {}
    private val noNodes: (String) -> String = { error("not nodes") }

    @Test fun detectsCompleteSingBoxJsonConfigurations() {
        val configs = listOf(
            """{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":2080}],"outbounds":[{"type":"socks","tag":"s1","server":"127.0.0.1","server_port":1080}]}""",
            """{"log":{"level":"info"},"outbounds":[{"type":"socks","tag":"s1","server":"127.0.0.1","server_port":1080}]}""",
            """{"dns":{"servers":[]},"outbounds":[]}""",
            """{"route":{"final":"direct"},"outbounds":[{"type":"direct","tag":"direct"}]}""",
            """{"experimental":{"clash_api":{"external_controller":"127.0.0.1:9090"}}}""",
            """{"outbounds":[{"type":"selector","tag":"proxy","outbounds":["s1"]},{"type":"socks","tag":"s1","server":"127.0.0.1","server_port":1080}]}""",
            """{"outbounds":[{"type":"direct","tag":"direct"}]}""",
        )
        for (config in configs) {
            val result = ProfileFormat.classify(config, formatConfig = { it }, checkConfig = validCheck, parseNodes = noNodes)
            assertEquals("Expected Config for $config", ProfileFormat.Result.Config(config), result)
        }
    }

    @Test fun stripsUtf8BomAndAcceptsJsoncAndLocalNodesMarker() {
        val bomConfig = 0xFEFF.toChar().toString() + """{"inbounds":[{"type":"mixed"}]}"""
        assertEquals(
            ProfileFormat.Result.Config("""{"inbounds":[{"type":"mixed"}]}"""),
            ProfileFormat.classify(bomConfig, formatConfig = { it }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val jsonc = "// comment with https://example.com\n/* block */\n{\"log\":{\"level\":\"warn\"}}"
        assertEquals(
            ProfileFormat.Result.Config(jsonc),
            ProfileFormat.classify(jsonc, formatConfig = { """{"log":{"level":"warn"}}""" }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val exportedLocal = "// b-box-local-nodes: [\"local-node\"]\n{\"outbounds\":[{\"type\":\"socks\",\"tag\":\"local-node\"}]}"
        assertEquals(
            ProfileFormat.Result.Config(exportedLocal),
            ProfileFormat.classify(exportedLocal, formatConfig = { exportedLocal }, checkConfig = validCheck, parseNodes = noNodes),
        )
    }

    @Test fun classifiesNodeOnlyListsAndOtherFormatsAsNotConfig() {
        for (empty in listOf("{}", """{"outbounds":[]}""")) {
            assertEquals(
                "Expected NotConfig for $empty",
                ProfileFormat.Result.NotConfig,
                ProfileFormat.classify(empty, formatConfig = { it }, checkConfig = validCheck, parseNodes = noNodes),
            )
        }

        val nodeOnly = """{"outbounds":[{"type":"socks","tag":"s1","server":"127.0.0.1","server_port":1080}]}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(nodeOnly, formatConfig = { it }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val endpointsOnly = """{"endpoints":[{"type":"wireguard","tag":"wg1"}]}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(endpointsOnly, formatConfig = { it }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val clashJson = """{"proxies":[{"name":"a","type":"ss"}],"dns":{"enable":true}}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(clashJson, formatConfig = { error("unknown field proxies") }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val hybridClash = """{"proxy-providers":{"p":{}},"dns":{"servers":[{"type":"invalid"}]},"outbounds":[{"type":"socks"}]}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(hybridClash, formatConfig = { error("unknown field proxy-providers") }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val sip008 = """{"version":1,"servers":[{"server":"1.2.3.4","server_port":443,"method":"aes-128-gcm","password":"x"}]}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(sip008, formatConfig = { error("unknown field servers") }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val singleNode = """{"type":"vless","tag":"n1","server":"1.2.3.4","server_port":443}"""
        assertEquals(
            ProfileFormat.Result.NotConfig,
            ProfileFormat.classify(singleNode, formatConfig = { error("unknown field type") }, checkConfig = validCheck, parseNodes = noNodes),
        )

        val nonJsonInputs = listOf(
            "proxies:\n  - name: a\n    type: ss",
            "vless://uuid@1.2.3.4:443#node",
            "dmxlc3M6Ly91dWlkQDEuMi4zLjQ6NDQzI25vZGU=",
            "[Interface]\nPrivateKey = abc\n[Peer]\nEndpoint = 1.2.3.4:51820",
            "// comment line\nvless://uuid@1.2.3.4:443#node",
        )
        for (input in nonJsonInputs) {
            assertEquals(
                "Expected NotConfig for $input",
                ProfileFormat.Result.NotConfig,
                ProfileFormat.classify(input, formatConfig = { error("not json") }, checkConfig = validCheck,
                    parseNodes = { """{"format":"links","nodes":[{"tag":"node"}],"hint":""}""" }),
            )
        }
    }

    @Test fun reportsInvalidSingBoxJsonConfigsInsteadOfDowngrading() {
        val checkFailure = IllegalArgumentException("missing outbound subscription-group")
        val badRoute = """{"route":{"final":"subscription-group"},"outbounds":[{"type":"socks","tag":"s1"}]}"""
        val result = ProfileFormat.classify(badRoute, formatConfig = { it }, checkConfig = { throw checkFailure }, parseNodes = noNodes)
        assertTrue(result is ProfileFormat.Result.InvalidConfig)
        assertSame(checkFailure, (result as ProfileFormat.Result.InvalidConfig).error)

        val formatFailure = IllegalArgumentException("unknown field bad_dns")
        val badDns = """{"dns":{"bad_dns":true},"outbounds":[{"type":"socks","tag":"s1"}]}"""
        val badDnsResult = ProfileFormat.classify(badDns, formatConfig = { throw formatFailure }, checkConfig = validCheck, parseNodes = noNodes)
        assertTrue(badDnsResult is ProfileFormat.Result.InvalidConfig)
        assertSame(formatFailure, (badDnsResult as ProfileFormat.Result.InvalidConfig).error)

        val brokenJson = """{"inbounds":["""
        val brokenResult = ProfileFormat.classify(brokenJson, formatConfig = { throw formatFailure }, checkConfig = validCheck, parseNodes = noNodes)
        assertTrue(brokenResult is ProfileFormat.Result.InvalidConfig)
        assertSame(formatFailure, (brokenResult as ProfileFormat.Result.InvalidConfig).error)
    }

    @Test fun stripJsonCommentsPreservesUrlStrings() {
        val input = """
            // top comment
            {
              "url": "https://example.com/a/*b*/c",
              /* inline comment */
              "note": "escaped \" // not comment"
            }
        """.trimIndent()
        val stripped = ProfileFormat.stripJsonComments(input)
        assertTrue(stripped.contains("https://example.com/a/*b*/c"))
        assertTrue(stripped.contains("escaped \\\" // not comment"))
        assertFalse(stripped.contains("top comment"))
        assertFalse(stripped.contains("inline comment"))
    }
}
