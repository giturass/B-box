package io.nekohasekai.sfa.bg.fixture

import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.Os
import android.system.OsConstants
import io.nekohasekai.sfa.bg.IAutoRedirectHandler
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

/** Exercises the production callback's Binder/FD protocol in :ui, without Root. */
class AutoRedirectHandlerFixture : Service() {
    private val sockets = CopyOnWriteArrayList<Array<ParcelFileDescriptor>>()
    private val workers = CopyOnWriteArrayList<Thread>()
    private val closing = AtomicBoolean()
    private val ended = AtomicInteger()
    private val failure = AtomicReference<String?>()
    @Volatile private var lastLog = ""

    private val handler = object : IAutoRedirectHandler.Stub() {
        override fun writeLog(level: Int, message: String?) { lastLog = "$level:$message" }
        override fun getRedirectListener(): ParcelFileDescriptor = openSocket("listener")
        override fun getRouteAddressSet(): ParcelFileDescriptor = openSocket("addresses")
        override fun getJudgeFlowSocket(): ParcelFileDescriptor = openSocket("judge")
        override fun getRedirectPacket(): ParcelFileDescriptor = openSocket("packet")
    }

    private val binder = object : IAutoRedirectHandlerFixture.Stub() {
        override fun getPid(): Int = Process.myPid()
        override fun getHandler(): IAutoRedirectHandler = this@AutoRedirectHandlerFixture.handler
        override fun getLastLog(): String = this@AutoRedirectHandlerFixture.lastLog
        override fun transferredDescriptorsClosed(): Boolean = sockets.all { !it[1].fileDescriptor.valid() }
        override fun closedSockets(): Int = ended.get()
        override fun getFailure(): String? = this@AutoRedirectHandlerFixture.failure.get()
        override fun close() = closeSockets()
    }

    private fun openSocket(marker: String): ParcelFileDescriptor {
        check(!closing.get())
        val pair = ParcelFileDescriptor.createSocketPair()
        sockets.add(pair)
        workers.add(thread(name = "auto-redirect-fixture-$marker") {
            val server = pair[0]
            try {
                writeAll(server, marker.toByteArray())
                val buffer = ByteArray(4096)
                while (true) {
                    val count = Os.read(server.fileDescriptor, buffer, 0, buffer.size)
                    if (count == 0) {
                        ended.incrementAndGet()
                        break
                    }
                    writeAll(server, buffer, count)
                }
            } catch (error: Exception) {
                if (!closing.get()) failure.compareAndSet(null, error.toString())
            } finally { server.close() }
        })
        // AIDL's return-value parcel owns this endpoint and closes the sender's FD.
        return pair[1]
    }

    private fun writeAll(descriptor: ParcelFileDescriptor, bytes: ByteArray, count: Int = bytes.size) {
        var offset = 0
        while (offset < count) {
            val written = Os.write(descriptor.fileDescriptor, bytes, offset, count - offset)
            check(written > 0)
            offset += written
        }
    }

    private fun closeSockets() {
        if (!closing.compareAndSet(false, true)) return
        sockets.forEach { pair ->
            runCatching { Os.shutdown(pair[0].fileDescriptor, OsConstants.SHUT_RDWR) }
            pair.forEach { runCatching { it.close() } }
        }
        workers.forEach { worker ->
            worker.join(5_000)
            if (worker.isAlive) failure.compareAndSet(null, "Socket worker did not close")
        }
    }

    override fun onBind(intent: Intent): IBinder = binder
    override fun onDestroy() { closeSockets(); super.onDestroy() }
}
