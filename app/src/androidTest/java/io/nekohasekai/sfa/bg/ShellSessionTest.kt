package io.nekohasekai.sfa.bg

import android.os.ParcelFileDescriptor
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.nekohasekai.libbox.Notification
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.openNativePipeSession
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ShellSessionTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val command = "printf stdout; printf stderr >&2"

    @Test fun nativeAndRootBridgesKeepPipeOutputSeparate() {
        val platform = object : PlatformInterfaceWrapper {
            override fun sendNotification(notification: Notification) = Unit
            override fun cancelNotification(identifier: String, typeID: Int) = Unit
        }
        val user = PlatformUser(
            username = context.packageName,
            uid = Process.myUid(),
            gid = Process.myUid(),
            homeDir = context.filesDir.path,
            shell = "",
            groups = emptyList(),
        )
        assertPipeOutput(platform.openShellSession(user, command, emptyList(), "", 0, 0))

        // Exercise both production Binder adapters in the app process, without requiring Root.
        val pipe = checkNotNull(openNativePipeSession(
            "/system/bin/sh", context.filesDir.path, listOf("sh", "-c", command), emptyList(), -1, -1, emptyList(),
        ))
        assertPipeOutput(RootShellSessionWrapper(RootServer.RootShellSession(pipe)))
    }

    private fun assertPipeOutput(session: ShellSession) {
        fun readCopy(fd: Int): String =
            ParcelFileDescriptor.AutoCloseInputStream(ParcelFileDescriptor.fromFd(fd)).bufferedReader().use { it.readText() }
        try {
            assertEquals(0, session.waitExit())
            assertTrue(session.stderrFD() >= 0)
            assertNotEquals(session.masterFD(), session.stderrFD())
            assertEquals("stdout", readCopy(session.masterFD()))
            assertEquals("stderr", readCopy(session.stderrFD()))
        } finally {
            session.close()
        }
    }

    @Test fun rootPtyHasNoStderrAndFailedStderrTransferReleasesMasterAndSession() {
        for (fail in listOf(false, true)) {
            val (master, writer) = ParcelFileDescriptor.createPipe()
            writer.close()
            var closed = false
            val root = object : IRootShellSession.Stub() {
                override fun getMasterFD() = master
                override fun getStderrFD(): ParcelFileDescriptor? {
                    check(!fail) { "stderr transfer failed" }
                    return null
                }
                override fun resize(rows: Int, cols: Int) = Unit
                override fun signal(sig: Int) = Unit
                override fun waitFor() = 0
                override fun close() { closed = true }
            }
            if (fail) {
                val error = assertThrows(IllegalStateException::class.java) { RootShellSessionWrapper(root) }
                assertEquals("stderr transfer failed", error.message)
            } else {
                val session = RootShellSessionWrapper(root)
                try {
                    assertEquals(-1, session.stderrFD())
                    assertEquals(master.fd, session.masterFD())
                } finally {
                    session.close()
                }
            }
            assertTrue(closed)
            assertFalse(master.fileDescriptor.valid())
        }
    }
}
