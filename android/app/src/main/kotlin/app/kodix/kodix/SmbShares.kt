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

/** The server let the name in as a guest, which means it did not accept it. */
class Refused : Exception("The server does not know this user")

/** Errors that mean the sign-in itself is gone, though the server still answers. */
private val staleSession = setOf(0xC00000C9L, 0xC0000203L, 0xC000035CL)

/**
 * Access to SMB shares. Writing is limited to the .kodix folder.
 *
 * One connection per shared folder is used by every read in it; SMB carries many
 * requests on it at once. When it breaks, the next request opens a new one.
 * Two folders must not share a connection: a Windows server was seen to answer
 * requests for one with the other's contents, or with an error.
 */
class SmbShares(private val savedLogin: (server: String, share: String) -> Login?) {
    private class Link(val client: SMBClient, val connection: Connection, val session: Session, val password: String?) {
        val shares = HashMap<String, DiskShare>()

        fun share(name: String): DiskShare = synchronized(shares) {
            shares[name.lowercase()]?.takeIf { it.isConnected } ?: (session.connectShare(name) as DiskShare).also {
                shares[name.lowercase()] = it
            }
        }

        fun drop() {
            try {
                connection.close(true)
                client.close()
            } catch (_: Exception) {
                // Already gone.
            }
        }
    }

    private class Handle(val file: File, val link: Link)

    // A client of its own for every link: one client hands out the same
    // connection again, and closing an old link would then close the new one.
    private fun newClient() = SMBClient(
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
    private val logins = ConcurrentHashMap<String, java.util.Optional<Login>>()

    /** Called when a password was saved or forgotten. */
    fun loginsChanged() = logins.clear()

    private fun loginFor(p: SmbPath): Login? = logins.getOrPut("${p.server}/${p.share.lowercase()}") {
        java.util.Optional.ofNullable(savedLogin(p.server, p.share))
    }.orElse(null)

    private fun link(p: SmbPath, login: Login? = null): Link {
        val use = login ?: loginFor(p)
        val key = "${p.server}:${p.port}/${p.share.lowercase()}|${use?.user?.lowercase() ?: ""}"
        synchronized(locks.getOrPut(key) { Any() }) {
            links[key]?.takeIf { it.connection.isConnected && (login == null || it.password == login.password) }?.let { return it }
            val fresh = open(p, use)
            links.put(key, fresh)?.drop()
            return fresh
        }
    }

    private fun open(p: SmbPath, use: Login?): Link {
        val client = newClient()
        try {
            val connection = try {
                client.connect(NameResolver.resolve(p.server).hostAddress, p.port)
            } catch (e: Exception) {
                // The router may have given the server another address.
                NameResolver.forget(p.server)
                throw e
            }
            val auth = when (use) {
                null -> AuthenticationContext.guest()
                else -> {
                    val domain = use.user.substringBefore('\\', "")
                    AuthenticationContext(use.user.substringAfter('\\'), use.password.toCharArray(), domain)
                }
            }
            val session = connection.authenticate(auth)
            if (use != null && !use.user.equals("guest", ignoreCase = true) && session.isGuest) throw Refused()
            return Link(client, connection, session, use?.password)
        } catch (e: Exception) {
            client.close()
            throw e
        }
    }

    /**
     * Runs [work] on a link to [p]. A link that turns out to be dead is replaced
     * and the work tried once more, so one lost request does not fail a folder.
     */
    private fun <T> on(p: SmbPath, work: (Link) -> T): T {
        for (again in listOf(true, false)) {
            val l = link(p)
            try {
                return work(l)
            } catch (e: SMBApiException) {
                if (e.statusCode !in staleSession) throw e
                retire(l)
                if (!again) throw e
            } catch (e: Exception) {
                retire(l)
                if (!again) throw e
            }
        }
        throw IllegalStateException()
    }

    private fun retire(l: Link) {
        // Six reads fail together; only the first may close, and never a newer link.
        for (entry in links.entries) {
            if (entry.value === l && links.remove(entry.key, l)) l.drop()
        }
    }

    /** The shared folders of [server], signed in with [login]. */
    fun shareNames(server: String, login: Login?): List<String> {
        val l = open(SmbPath(server.lowercase(), 445, "IPC\$", ""), login)
        return try {
            ShareNames.of(l.session, server)
        } finally {
            l.drop()
        }
    }

    /** Signs in and opens the share. */
    fun connect(path: String, login: Login?) {
        val p = SmbPath.parse(path)
        link(p, login).share(p.share)
    }

    fun list(path: String): List<Entry> {
        val p = SmbPath.parse(path)
        return on(p) { l ->
            l.share(p.share).list(p.inner).filter { it.fileName != "." && it.fileName != ".." }.map {
                Entry(it.fileName, it.fileAttributes and FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value != 0L)
            }
        }
    }

    /** Changed when (milliseconds since 1970), and size in bytes. */
    fun facts(path: String): Pair<Long, Long> {
        val p = SmbPath.parse(path)
        return on(p) {
            val f = it.share(p.share).getFileInformation(p.inner)
            f.basicInformation.lastWriteTime.toEpochMillis() to f.standardInformation.endOfFile
        }
    }

    private fun onlyInStore(p: SmbPath) =
        require(p.inner.split('\\').contains(".kodix")) { "Kodix does not write here: ${p.inner}" }

    fun makeFolder(path: String) {
        val p = SmbPath.parse(path)
        onlyInStore(p)
        on(p) { l -> l.share(p.share).let { if (!it.folderExists(p.inner)) it.mkdir(p.inner) } }
    }

    /** Written beside the target first and then renamed over it, so no reader sees half a file. */
    fun write(path: String, bytes: ByteArray) {
        val p = SmbPath.parse(path)
        onlyInStore(p)
        val part = "${p.inner}.${java.util.UUID.randomUUID().toString().take(8)}.tmp"
        on(p) { l ->
            val share = l.share(p.share)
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
        return on(p) { l ->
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
            handles[id] = Handle(file, l)
            id to size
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
            if (e.statusCode in staleSession) retire(h.link)
            throw e
        } catch (e: Exception) {
            retire(h.link)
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
        loginsChanged()
        for (key in links.keys.filter { it.substringBefore(':') == server.lowercase() }) links.remove(key)?.drop()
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
