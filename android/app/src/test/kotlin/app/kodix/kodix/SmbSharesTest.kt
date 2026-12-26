package app.kodix.kodix

import com.hierynomus.mssmb2.SMBApiException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.nio.ByteBuffer
import java.util.concurrent.Callable
import java.util.concurrent.Executors

class SmbSharesTest {
    /** A test share (account tester / test-only) and the same folder on this PC. Without them only the offline tests run. */
    private val root = System.getenv("KODIX_SMB_TEST")
    private val local = System.getenv("KODIX_SMB_TEST_DIR")

    @Test
    fun paths() {
        val p = SmbPath.parse("smb://Mediabox/all Films 2/Up (2009)/Up.mkv")
        assertEquals("mediabox", p.server)
        assertEquals(445, p.port)
        assertEquals("all Films 2", p.share)
        assertEquals("Up (2009)\\Up.mkv", p.inner)
        assertEquals("", SmbPath.parse("smb://a:4450/b").inner)
        assertEquals(4450, SmbPath.parse("smb://a:4450/b").port)
    }

    @Test
    fun netbios() {
        val q = NameResolver.netbiosQuery("mediabox")
        assertEquals(50, q.size)
        // M=0x4D becomes "EN", the file server suffix 0x20 becomes "CA".
        assertEquals("EN", String(q, 13, 2))
        assertEquals("CA", String(q, 43, 2))
        val a = ByteArray(62)
        q.copyInto(a, 0, 0, 2)
        a[2] = 0x85.toByte()
        a[7] = 1
        byteArrayOf(192.toByte(), 168.toByte(), 1, 20).copyInto(a, 58)
        assertEquals(InetAddress.getByName("192.168.1.20"), NameResolver.netbiosAnswer(a, 62))
        a[3] = 3
        assertNull(NameResolver.netbiosAnswer(a, 62))
    }

    /** KODIX_HOST=<server name> looks it up on the real network; nothing is signed in to. */
    @Test
    fun findsServer() {
        val host = System.getenv("KODIX_HOST")
        assumeTrue(host != null)
        val start = System.currentTimeMillis()
        println("NetBIOS: ${NameResolver.netbios(host!!.lowercase())} after ${System.currentTimeMillis() - start} ms")
        println("Any way: ${NameResolver.resolve(host)}")
    }

    @Test
    fun writesOnlyToItsOwnFolder() {
        assumeTrue(root != null)
        val s = SmbShares { _, _ -> Login("tester", "test-only") }
        try {
            s.write("$root/Film (2020)/x.txt", ByteArray(3))
            fail("Wrote beside the films")
        } catch (_: IllegalArgumentException) {
            // Right.
        }
        repeat(2) { s.makeFolder("$root/.kodix") }
        for (size in listOf(3 shl 20, 1000)) {
            val bytes = ByteArray(size) { (it * 31).toByte() }
            s.write("$root/.kodix/a.art", bytes)
            assertArrayEquals(bytes, File(local!!, ".kodix/a.art").readBytes())
        }
        assertEquals(listOf("a.art"), File(local!!, ".kodix").list()!!.toList())
    }

    /** The server has two shared folders; adding the second must not disturb the first. */
    @Test
    fun secondFolderOnOneServerLeavesTheFirstAlone() {
        assumeTrue(root != null)
        val other = root!!.substringBeforeLast('/') + "/other"
        val s = SmbShares { _, _ -> Login("tester", "test-only") }
        val (id, size) = s.open("$root/Film (2020)/Film.mkv")
        // What adding a folder with a user name and password does.
        s.connect(other, Login("tester", "test-only"))
        val first = ByteBuffer.allocate(1000)
        s.read(id, 0, first)
        assertEquals(1000, first.position())
        assertTrue(s.list(root).isNotEmpty())
        assertTrue(s.list(other).isNotEmpty())
        assertTrue(size > 0)
        s.close(id)
    }

    /** Each folder must show its own contents, whatever was asked for before. */
    @Test
    fun twoFoldersKeepTheirOwnContents() {
        assumeTrue(root != null)
        val other = root!!.substringBeforeLast('/') + "/other"
        val s = SmbShares { _, _ -> Login("tester", "test-only") }
        fun names(path: String) = s.list(path).map { it.name }
        val mine = names(root)
        val theirs = names(other)
        assertEquals(listOf("Only in other"), theirs)
        assertTrue("Only in other" !in mine)
        val pool = java.util.concurrent.Executors.newFixedThreadPool(16)
        val asked = List(200) { i -> pool.submit<Boolean> { if (i % 2 == 0) names(root) == mine else names(other) == theirs } }
        assertEquals(0, asked.count { !it.get() })
        pool.shutdown()
    }

    @Test
    fun listsTheSharedFolders() {
        assumeTrue(root != null)
        val port = SmbPath.parse(root!!).port
        // The test server answers on its own port, so the usual call is made by hand.
        val client = com.hierynomus.smbj.SMBClient()
        client.connect("127.0.0.1", port).use {
            val session = it.authenticate(com.hierynomus.smbj.auth.AuthenticationContext("tester", "test-only".toCharArray(), ""))
            assertEquals(listOf("media", "other"), ShareNames.of(session, "127.0.0.1"))
        }
    }

    @Test
    fun wrongPassword() {
        assumeTrue(root != null)
        try {
            SmbShares { _, _ -> Login("tester", "wrong") }.list(root!!)
            fail("Signed in with a wrong password")
        } catch (e: SMBApiException) {
            assertEquals(1326, errorCode(e))
        }
    }

    @Test
    fun listsAndReads() {
        assumeTrue(root != null)
        val s = SmbShares { _, _ -> Login("tester", "test-only") }
        assertEquals(File(local!!).list()!!.sorted(), s.list(root!!).map { it.name }.sorted())
        assertTrue(s.list(root).single { it.name == "Film (2020)" }.isFolder)

        val want = File(local, "Film (2020)/Film.mkv").readBytes()
        val (id, size) = s.open("$root/Film (2020)/Film.mkv")
        assertEquals(want.size.toLong(), size)
        val pool = Executors.newFixedThreadPool(6)
        val step = 512 * 1024
        val jobs = (0 until want.size step step).map { at ->
            at to pool.submit(Callable {
                ByteBuffer.allocate(minOf(step, want.size - at)).also { s.read(id, at.toLong(), it) }
            })
        }
        for ((at, job) in jobs) assertArrayEquals(want.copyOfRange(at, minOf(want.size, at + step)), job.get().array())
        s.close(id)
        assertEquals(File(local, "Film (2020)/Film.mkv").lastModified() / 1000, s.facts("$root/Film (2020)/Film.mkv").first / 1000)
        assertEquals(want.size.toLong(), s.facts("$root/Film (2020)/Film.mkv").second)

        // The link is cut; the next request must come back by itself.
        s.forget(SmbPath.parse(root).server)
        assertTrue(s.list(root).isNotEmpty())
        try {
            s.open("$root/missing.mkv")
            fail("Opened a missing file")
        } catch (e: SMBApiException) {
            assertEquals(2, errorCode(e))
        }
    }
}
