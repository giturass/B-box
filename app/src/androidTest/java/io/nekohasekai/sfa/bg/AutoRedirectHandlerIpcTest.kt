package io.nekohasekai.sfa.bg

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.nekohasekai.sfa.bg.fixture.AutoRedirectHandlerFixture
import io.nekohasekai.sfa.bg.fixture.IAutoRedirectHandlerFixture
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Uses real cross-process Binder transactions and socket descriptors; no Root service. */
@RunWith(AndroidJUnit4::class)
class AutoRedirectHandlerIpcTest {
    @Test fun retiredTransactionsStayUnusedAndJudgeAndPacketSocketsTransferDataAndCloseBothEnds() = runBlocking {
        withTimeout(30_000) {
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val connected = CompletableDeferred<IAutoRedirectHandlerFixture>()
            val connection = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                    connected.complete(IAutoRedirectHandlerFixture.Stub.asInterface(binder))
                }
                override fun onServiceDisconnected(name: ComponentName) = Unit
                override fun onNullBinding(name: ComponentName) {
                    connected.completeExceptionally(IllegalStateException("Null auto-redirect fixture binding"))
                }
            }
            withContext(Dispatchers.Main) {
                check(context.bindService(Intent(context, AutoRedirectHandlerFixture::class.java), connection,
                    Context.BIND_AUTO_CREATE))
            }
            var fixture: IAutoRedirectHandlerFixture? = null
            try {
                val remote = connected.await()
                fixture = remote
                assertNotEquals(Process.myPid(), remote.pid)
                val callback = remote.handler.asBinder()
                assertNull(callback.queryLocalInterface(DESCRIPTOR))

                parcelTransaction { data, reply ->
                    assertFalse("The retired per-flow transaction must stay unused", callback.transact(
                        IBinder.FIRST_CALL_TRANSACTION, data, reply, 0))
                }
                parcelTransaction { data, _ ->
                    data.writeInt(3)
                    data.writeString("原日志😀")
                    assertTrue(callback.transact(IBinder.FIRST_CALL_TRANSACTION + 1, data, null, IBinder.FLAG_ONEWAY))
                }
                withTimeout(5_000) { while (remote.lastLog != "3:原日志😀") delay(5) }

                val sockets = listOf(2 to "listener", 3 to "addresses", 4 to "judge", 5 to "packet")
                for ((transaction, marker) in sockets) {
                    readDescriptor(callback, transaction).use { socket ->
                        assertArrayEquals(marker.toByteArray(), readExactly(socket, marker.toByteArray().size))
                        if (transaction == 4 || transaction == 5) {
                            val payload = if (transaction == 4) "IPv4/IPv6 流判断😀".toByteArray() else byteArrayOf(0x60, 0, -1, 0)
                            assertEquals(payload.size, Os.write(socket.fileDescriptor, payload, 0, payload.size))
                            assertArrayEquals(payload, readExactly(socket, payload.size))
                        }
                        assertTrue("The sender retained a transferred descriptor", remote.transferredDescriptorsClosed())
                    }
                }
                withTimeout(5_000) {
                    while (remote.closedSockets() != sockets.size && remote.failure == null) delay(5)
                }
                assertNull(remote.failure)
                assertEquals("Closing received descriptors must deliver EOF to every remote socket", sockets.size, remote.closedSockets())
                remote.close()
                assertNull("Socket worker cleanup failed", remote.failure)
            } finally {
                try { fixture?.close() } finally {
                    withContext(Dispatchers.Main) { context.unbindService(connection) }
                }
            }
        }
    }

    private fun readDescriptor(callback: IBinder, transaction: Int): ParcelFileDescriptor =
        parcelTransaction { data, reply ->
            assertTrue(callback.transact(IBinder.FIRST_CALL_TRANSACTION + transaction, data, reply, 0))
            reply.readException()
            assertEquals("The callback returned no descriptor", 1, reply.readInt())
            ParcelFileDescriptor.CREATOR.createFromParcel(reply)
        }

    private fun <T> parcelTransaction(block: (Parcel, Parcel) -> T): T {
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        return try {
            data.writeInterfaceToken(DESCRIPTOR)
            block(data, reply)
        } finally { reply.recycle(); data.recycle() }
    }

    private fun readExactly(socket: ParcelFileDescriptor, count: Int): ByteArray {
        val bytes = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val poll = StructPollfd().apply {
                fd = socket.fileDescriptor
                events = OsConstants.POLLIN.toShort()
            }
            assertEquals("The remote socket did not return data", 1, Os.poll(arrayOf(poll), 5_000))
            val read = Os.read(socket.fileDescriptor, bytes, offset, count - offset)
            assertTrue("Unexpected EOF while reading the remote socket", read > 0)
            offset += read
        }
        return bytes
    }

    private companion object {
        const val DESCRIPTOR = "io.nekohasekai.sfa.bg.IAutoRedirectHandler"
    }
}
