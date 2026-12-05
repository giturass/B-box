package io.nekohasekai.sfa.database

import kotlinx.serialization.json.JsonPrimitive
import java.io.Reader

/** Structural JSONC reads never materialize module attachments or script bodies. */
internal object ProfileJsonc {
    data class ResourceEdit(val content: String, val name: String)
    private data class ObjectSpan(val start: Int, val keys: Set<String>)
    private data class NullSpan(val start: Int, val end: Int)

    fun stats(reader: Reader): Map<String, Int> = Parser(reader).apply { read() }.statistics

    /** Insert one field into the original text; every pre-existing character is retained. */
    fun addResource(content: String, section: String, name: String, file: String): ResourceEdit {
        require(section in setOf("http_rewrite", "scripts")) { "Invalid resource section" }
        val target = listOf("experimental", section, "resources")
        val paths = (0..target.size).map { target.take(it) }.toSet()
        val parser = Parser(content.reader(), paths).apply { read() }
        val resources = parser.objects[target]
        var unique = name
        var suffix = 2
        while (resources?.keys?.contains(unique) == true) unique = "$name (${suffix++})"
        var value = "{\"data_type\":\"file\",\"data\":${JsonPrimitive(file)}}"
        var field = unique
        for (depth in target.size downTo 0) {
            val path = target.take(depth)
            val objectSpan = parser.objects[path]
            if (objectSpan != null) {
                // Newlines keep both preceding and following // comments intact.
                val insertion = "\n${JsonPrimitive(field)}:$value${if (objectSpan.keys.isEmpty()) "" else ","}\n"
                val at = objectSpan.start + 1
                return ResourceEdit(content.substring(0, at) + insertion + content.substring(at), unique)
            }
            value = "{${JsonPrimitive(field)}:$value}"
            parser.nulls[path]?.let { span ->
                return ResourceEdit(content.substring(0, span.start) + value + content.substring(span.end), unique)
            }
            require(depth > 0) { "Configuration must be an object" }
            val parent = parser.objects[target.take(depth - 1)]
            require(parent?.keys?.none { it.equals(target[depth - 1], ignoreCase = true) } != false) {
                "${target.take(depth).joinToString(".")} must be an object"
            }
            field = target[depth - 1]
        }
        error("Configuration must be an object")
    }

    /** Callers may inspect small decoded chunks, including JSON escape sequences. */
    fun strings(reader: Reader, accept: (String) -> Unit) {
        Parser(reader, onStringChunk = accept).read()
    }

    private class Parser(
        input: Reader,
        private val captureObjects: Set<List<String>> = emptySet(),
        private val onStringChunk: ((String) -> Unit)? = null,
    ) {
        private val input = input.buffered()
        private var next = this.input.read()
        private var offset = 0
        val objects = mutableMapOf<List<String>, ObjectSpan>()
        val nulls = mutableMapOf<List<String>, NullSpan>()
        val statistics = linkedMapOf("groups" to 0, "outbounds" to 0, "rules" to 0,
            "ruleSets" to 0, "dnsServers" to 0, "endpoints" to 0, "modules" to 0)

        fun read() {
            trivia()
            require(next == '{'.code) { "Configuration must be an object" }
            value(emptyList())
            trivia()
            require(next == -1) { "Unexpected content after configuration" }
        }

        private fun take(): Char {
            require(next >= 0) { "Unexpected end of JSONC" }
            val char = next.toChar()
            next = input.read()
            offset++
            return char
        }

        private fun expect(char: Char) {
            require(next == char.code) { "Expected $char at $offset" }
            take()
        }

        private fun trivia() {
            while (true) {
                while (next == ' '.code || next == '\t'.code || next == '\r'.code || next == '\n'.code || offset == 0 && next == 0xfeff) take()
                if (next != '/'.code) return
                take()
                when (take()) {
                    '/' -> while (next >= 0 && next != '\n'.code && next != '\r'.code) take()
                    '*' -> {
                        var star = false
                        while (true) {
                            val char = take()
                            if (star && char == '/') break
                            star = char == '*'
                        }
                    }
                    else -> error("Invalid JSONC comment")
                }
            }
        }

        private fun string(capture: Boolean): String {
            expect('"')
            val result = if (capture) StringBuilder() else null
            val chunk = if (onStringChunk != null) StringBuilder() else null
            while (next != '"'.code) {
                var char = take()
                require(char >= ' ') { "Control character in JSON string" }
                if (char == '\\') {
                    char = when (val escaped = take()) {
                        '"', '\\', '/' -> escaped
                        'b' -> '\b'
                        'f' -> '\u000c'
                        'n' -> '\n'
                        'r' -> '\r'
                        't' -> '\t'
                        'u' -> {
                            var code = 0
                            repeat(4) { code = code * 16 + (take().digitToIntOrNull(16) ?: error("Invalid JSON escape")) }
                            code.toChar()
                        }
                        else -> error("Invalid JSON escape")
                    }
                }
                result?.append(char)
                chunk?.append(char)
                if (chunk != null && chunk.length == 4096) {
                    onStringChunk?.invoke(chunk.toString())
                    // Retain enough overlap to detect an imported UUID split across chunks.
                    chunk.delete(0, chunk.length - 64)
                }
            }
            expect('"')
            if (chunk != null && chunk.isNotEmpty()) onStringChunk?.invoke(chunk.toString())
            return result?.toString().orEmpty()
        }

        private fun value(path: List<String>) {
            trivia()
            when (next) {
                '{'.code -> objectValue(path)
                '['.code -> array(path)
                '"'.code -> {
                    val type = path == listOf("outbounds", "[]", "type")
                    val text = string(type)
                    if (type && text in setOf("selector", "urltest")) statistics["groups"] = statistics.getValue("groups") + 1
                }
                else -> {
                    val start = offset
                    val token = StringBuilder()
                    while (next >= 0 && next.toChar() !in " \t\r\n,}]/") token.append(take())
                    val text = token.toString()
                    require(text in setOf("true", "false", "null") || NUMBER.matches(text)) { "Invalid JSON primitive at $start" }
                    if (text == "null" && path in captureObjects) nulls[path] = NullSpan(start, offset)
                }
            }
        }

        private fun objectValue(path: List<String>) {
            val start = offset
            expect('{')
            trivia()
            val keys = if (path in captureObjects) linkedSetOf<String>() else null
            while (next != '}'.code) {
                val key = string(true)
                if (keys != null) {
                    require(keys.none { if (path.lastOrNull() == "resources") it == key else it.equals(key, ignoreCase = true) }) {
                        "Duplicate configuration field: $key"
                    }
                    keys.add(key)
                }
                trivia()
                expect(':')
                value(path + key.lowercase())
                trivia()
                if (next == '}'.code) break
                expect(',')
                trivia()
            }
            expect('}')
            if (keys != null) objects[path] = ObjectSpan(start, keys)
        }

        private fun array(path: List<String>) {
            expect('[')
            trivia()
            var count = 0
            while (next != ']'.code) {
                value(path + "[]")
                count++
                trivia()
                if (next == ']'.code) break
                expect(',')
                trivia()
            }
            expect(']')
            val key = when (path) {
                listOf("outbounds") -> "outbounds"
                listOf("endpoints") -> "endpoints"
                listOf("route", "rules") -> "rules"
                listOf("route", "rule_set") -> "ruleSets"
                listOf("dns", "servers") -> "dnsServers"
                listOf("experimental", "modules") -> "modules"
                else -> null
            }
            if (key != null) statistics[key] = count
        }

        companion object {
            private val NUMBER = Regex("-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?")
        }
    }
}
