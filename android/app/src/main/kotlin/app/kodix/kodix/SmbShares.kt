package app.kodix.kodix

import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.mssmb2.SMBApiException
import com.hierynomus.security.AEADBlockCipher
import com.hierynomus.security.Cipher
import com.hierynomus.security.DerivationFunction
import com.hierynomus.security.Mac
import com.hierynomus.security.MessageDigest
import com.hierynomus.security.SecurityProvider
import com.hierynomus.security.bc.BCSecurityProvider
import com.hierynomus.security.jce.JceSecurityProvider
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.connection.Connection
import com.hierynomus.smbj.session.Session
import com.hierynomus.smbj.share.DiskShare
import com.hierynomus.smbj.share.File
import java.io.FileNotFoundException
import java.nio.ByteBuffer
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class Login(val user: String, val password: String)

class Entry(val name: String, val isFolder: Boolean)

/** smb://server[:port]/share/folder/file */
class SmbPath(val server: String, val port: Int, val share: String, val inner: String) {
    companion object {
        fun parse(path: String): SmbPath {
            require(path.startsWith("smb://")) { "Not a share: $path" }
            val parts = path.substring(6).split('/').filter { it.isNotEmpty() }
            require(parts.size >= 2) { "No shared folder in $path" }
            return SmbPath(
                parts[0].substringBefore(':').lowercase(),
                parts[0].substringAfter(':', "445").toInt(),
                parts[1],
                parts.drop(2).joinToString("\\"),
            )
        }
    }
}

/** Android's own ciphers use the processor's crypto hardware; Bouncy Castle fills the gaps (MD4, AES-CMAC). */
internal class FastSecurity : SecurityProvider {
    private val fast = JceSecurityProvider()
    private val full = BCSecurityProvider()
    private inline fun <T> pick(a: () -> T, b: () -> T): T = try { a() } catch (_: Exception) { b() }

    override fun getDigest(name: String): MessageDigest = pick({ fast.getDigest(name) }, { full.getDigest(name) })
    override fun getMac(name: String): Mac = pick({ fast.getMac(name) }, { full.getMac(name) })
    override fun getCipher(name: String): Cipher = full.getCipher(name)
    override fun getAEADBlockCipher(name: String): AEADBlockCipher =
        pick({ fast.getAEADBlockCipher(name) }, { full.getAEADBlockCipher(name) })
    override fun getDerivationFunction(name: String): DerivationFunction = full.getDerivationFunction(name)
}

/**
 * Access to SMB shares. Writing is limited to the .kodix folder.
 *
 * One connection per server is shared by every read; SMB carries many requests
 * on it at once. When it breaks, the next request opens a new one.
 */
class SmbShares(private val savedLogin: (server: String) -> Login?) {
    private class Link(val connection: Connection, val session: Session) {
        val shares = HashMap<String, DiskShare>()

        fun share(name: String): DiskShare = synchronized(shares) {
            shares[name.lowercase()]?.takeIf { it.isConnected } ?: (session.connectShare(name) as DiskShare).also {
                shares[name.lowercase()] = it
            }
        }

        fun drop() {
            try {
                connection.close(true)
            } catch (_: Exception) {
                // Already gone.
            }
        }
    }

    private class Handle(val file: File, val link: Link, val server: String)

    private val client = SMBClient(
        SmbConfig.builder()
            .withSecurityProvider(FastSecurity())
            .withReadBufferSize(1 shl 20)
            .withTransactBufferSize(1 shl 20)
            // Short, because a WiFi drop is only noticed this way; the caller retries.
            .withTimeout(8, TimeUnit.SECONDS)
            .withSocketFactory(QuickSockets())
            .build(),
    )
    private val links = ConcurrentHashMap<String, Link>()
    private val locks = ConcurrentHashMap<String, Any>()
    private val handles = ConcurrentHashMap<Int, Handle>()
    private val ids = AtomicInteger()

    private fun link(p: SmbPath, login: Login? = null): Link = synchronized(locks.getOrPut(p.server) { Any() }) {
        if (login == null) links[p.server]?.takeIf { it.connection.isConnected }?.let { return it }
        val use = login ?: savedLogin(p.server)
        val connection = try {
            client.connect(NameResolver.resolve(p.server).hostAddress, p.port)
        } catch (e: Exception) {
            // The router may have given the server another address.
            NameResolver.forget(p.server)
            throw e
        }
        try {
            val auth = when (use) {
                null -> AuthenticationContext.guest()
                else -> {
                    val domain = use.user.substringBefore('\\', "")
                    AuthenticationContext(use.user.substringAfter('\\'), use.password.toCharArray(), domain)
                }
            }
            val fresh = Link(connection, connection.authenticate(auth))
            links.put(p.server, fresh)?.drop()
            return fresh
        } catch (e: Exception) {
            try {
                connection.close(true)
            } catch (_: Exception) {
                // The first error is the useful one.
            }
            throw e
        }
    }

    /** Runs [work]; an error that is not the server's own answer means the link is dead. */
    private fun <T> on(p: SmbPath, work: (DiskShare) -> T): T {
        val l = link(p)
        try {
            return work(l.share(p.share))
        } catch (e: SMBApiException) {
            throw e
        } catch (e: Exception) {
            retire(p.server, l)
            throw e
        }
    }

    private fun retire(server: String, l: Link) {
        // Six reads fail together; only the first may close, and never a newer link.
        if (links.remove(server, l)) l.drop()
    }

    /** Signs in and opens the share. */
    fun connect(path: String, login: Login?) {
        val p = SmbPath.parse(path)
        val l = link(p, login)
        l.share(p.share)
    }

    fun list(path: String): List<Entry> {
        val p = SmbPath.parse(path)
        return on(p) { share ->
            share.list(p.inner).filter { it.fileName != "." && it.fileName != ".." }.map {
                Entry(it.fileName, it.fileAttributes and FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value != 0L)
            }
        }
    }

    /** Changed when (milliseconds since 1970), and size in bytes. */
    fun facts(path: String): Pair<Long, Long> {
        val p = SmbPath.parse(path)
        return on(p) {
            val f = it.getFileInformation(p.inner)
            f.basicInformation.lastWriteTime.toEpochMillis() to f.standardInformation.endOfFile
        }
    }

    private fun onlyInStore(p: SmbPath) =
        require(p.inner.split('\\').contains(".kodix")) { "Kodix does not write here: ${p.inner}" }

    fun makeFolder(path: String) {
        val p = SmbPath.parse(path)
        onlyInStore(p)
        on(p) { if (!it.folderExists(p.inner)) it.mkdir(p.inner) }
    }

    /** Written beside the target first and then renamed over it, so no reader sees half a file. */
    fun write(path: String, bytes: ByteArray) {
        val p = SmbPath.parse(path)
        onlyInStore(p)
        val part = "${p.inner}.${java.util.UUID.randomUUID().toString().take(8)}.tmp"
        on(p) { share ->
            try {
                share.openFile(
                    part,
                    EnumSet.of(AccessMask.GENERIC_WRITE, AccessMask.DELETE),
                    null,
                    EnumSet.of(SMB2ShareAccess.FILE_SHARE_READ, SMB2ShareAccess.FILE_SHARE_DELETE),
                    SMB2CreateDisposition.FILE_CREATE,
                    null,
                ).use {
                    it.write(bytes, 0)
                    it.rename(p.inner, true)
                }
            } catch (e: SMBApiException) {
                try {
                    share.rm(part)
                } catch (_: Exception) {
                    // It may never have been created.
                }
                throw e
            }
        }
    }

    fun open(path: String): Pair<Int, Long> {
        val p = SmbPath.parse(path)
        val l = link(p)
        try {
            val file = l.share(p.share).openFile(
                p.inner,
                EnumSet.of(AccessMask.GENERIC_READ),
                null,
                EnumSet.of(SMB2ShareAccess.FILE_SHARE_READ, SMB2ShareAccess.FILE_SHARE_WRITE, SMB2ShareAccess.FILE_SHARE_DELETE),
                SMB2CreateDisposition.FILE_OPEN,
                null,
            )
            val size = file.length
            val id = ids.incrementAndGet()
            handles[id] = Handle(file, l, p.server)
            return id to size
        } catch (e: SMBApiException) {
            throw e
        } catch (e: Exception) {
            retire(p.server, l)
            throw e
        }
    }

    /** Fills [into] from [offset]; stops early only at the end of the file. */
    fun read(id: Int, offset: Long, into: ByteBuffer) {
        val h = handles[id] ?: throw FileNotFoundException("Closed file")
        try {
            var at = offset
            while (into.hasRemaining()) {
                val n = h.file.read(into, at)
                if (n <= 0) return
                at += n
            }
        } catch (e: SMBApiException) {
            throw e
        } catch (e: Exception) {
            retire(h.server, h.link)
            throw e
        }
    }

    fun close(id: Int) {
        val h = handles.remove(id) ?: return
        if (!h.link.connection.isConnected) return
        try {
            h.file.close()
        } catch (_: Exception) {
            // The server closes it by itself when the link goes.
        }
    }

    fun forget(server: String) {
        for (l in listOfNotNull(links.remove(server.lowercase()))) l.drop()
    }
}

/** Gives up on a silent address after a few seconds instead of Android's two minutes. */
private class QuickSockets : javax.net.SocketFactory() {
    private fun open(address: java.net.InetSocketAddress) = java.net.Socket().apply {
        tcpNoDelay = true
        receiveBufferSize = 4 shl 20
        connect(address, 5000)
    }

    override fun createSocket() = java.net.Socket()
    override fun createSocket(host: String, port: Int) = open(java.net.InetSocketAddress(host, port))
    override fun createSocket(host: java.net.InetAddress, port: Int) = open(java.net.InetSocketAddress(host, port))
    override fun createSocket(host: String, port: Int, local: java.net.InetAddress, localPort: Int) = createSocket(host, port)
    override fun createSocket(host: java.net.InetAddress, port: Int, local: java.net.InetAddress, localPort: Int) =
        createSocket(host, port)
}
