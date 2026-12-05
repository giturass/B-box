package io.nekohasekai.sfa.flutter

import androidx.test.ext.junit.runners.AndroidJUnit4
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.sfa.Application
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

@RunWith(AndroidJUnit4::class)
class ModuleHTTPBindingTest {
    @Test fun moduleDownloaderRejectsInitialAndRedirectCredentialsThroughJNI() = runBlocking(Dispatchers.IO) {
        Application.application.setupLibbox()
        ModuleServer().use { server ->
            val task = Libbox.newUIHTTPTask()
            try {
                for (authority in listOf("user:secret@", "user%40name:secret@", "@")) {
                    assertTrue(runCatching { task.moduleGet(server.url.replace("http://", "http://$authority") + "/payload", "fixture") }.isFailure)
                }
                assertTrue(server.requests.isEmpty())
                assertTrue(runCatching { task.moduleGet(server.url + "/credentials", "fixture") }.isFailure)
                assertEquals(listOf("/credentials"), server.requests.toList())
                assertTrue(server.authorizations.isEmpty())
                assertEquals("""{"format":"b-box-module","version":1}""", task.moduleGet(server.url + "/redirect", "fixture").value)
                assertEquals(listOf("/credentials", "/redirect", "/payload"), server.requests.toList())
            } finally { task.close() }
        }
    }

    private class ModuleServer : Closeable {
        private val socket = ServerSocket(0, 4, InetAddress.getByName("127.0.0.1"))
        val url = "http://127.0.0.1:${socket.localPort}"
        val requests = CopyOnWriteArrayList<String>()
        val authorizations = CopyOnWriteArrayList<String>()
        private val failure = AtomicReference<Throwable?>()
        @Volatile private var closing = false
        private val worker = thread(name = "module-http-fixture", isDaemon = true) {
            try {
                while (!closing) socket.accept().use { client ->
                    client.soTimeout = 5_000
                    val input = client.getInputStream().bufferedReader()
                    val path = input.readLine().split(' ')[1]
                    while (true) {
                        val header = input.readLine() ?: break
                        if (header.isEmpty()) break
                        if (header.startsWith("Authorization:", ignoreCase = true)) authorizations += header
                    }
                    requests += path
                    val body = """{"format":"b-box-module","version":1}""".toByteArray()
                    val response = when (path) {
                        "/credentials" -> "HTTP/1.1 302 Found\r\nLocation: ${url.replace("http://", "http://user:secret@")}/blocked\r\nContent-Length: 0\r\n"
                        "/redirect" -> "HTTP/1.1 302 Found\r\nLocation: $url/payload\r\nContent-Length: 0\r\n"
                        else -> "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n"
                    }
                    client.getOutputStream().use { output ->
                        output.write((response + "Connection: close\r\n\r\n").toByteArray())
                        if (path != "/credentials" && path != "/redirect") output.write(body)
                        output.flush()
                    }
                }
            } catch (error: Throwable) { if (!closing) failure.set(error) }
        }
        override fun close() {
            closing = true
            socket.close()
            worker.join(3_000)
            check(!worker.isAlive) { "Module HTTP fixture did not stop" }
            failure.get()?.let { throw AssertionError("Module HTTP fixture failed", it) }
        }
    }
}
