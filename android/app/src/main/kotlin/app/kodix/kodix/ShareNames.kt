package app.kodix.kodix

import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2ImpersonationLevel
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.smbj.session.Session
import com.hierynomus.smbj.share.PipeShare
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.EnumSet

/**
 * The shared folders of a server, asked the way Windows asks: NetrShareEnum
 * (MS-SRVS) over the server's "srvsvc" pipe. smbj has no call for it.
 */
internal object ShareNames {
    fun of(session: Session, server: String): List<String> {
        val ipc = session.connectShare("IPC\$") as PipeShare
        ipc.use {
            ipc.open(
                "srvsvc",
                SMB2ImpersonationLevel.Impersonation,
                EnumSet.of(AccessMask.GENERIC_READ, AccessMask.GENERIC_WRITE),
                null,
                EnumSet.of(SMB2ShareAccess.FILE_SHARE_READ, SMB2ShareAccess.FILE_SHARE_WRITE),
                SMB2CreateDisposition.FILE_OPEN,
                null,
            ).use { pipe ->
                if (pipe.transact(bind()).getOrNull(2)?.toInt() != 12) throw IOException("The server does not list its folders")
                val stub = ByteArrayOutputStream()
                var part = pipe.transact(request(server))
                while (true) {
                    // A long list arrives in pieces, each with its own header of 24 bytes.
                    if (part.size < 24 || part[2].toInt() != 2) throw IOException("The server does not list its folders")
                    val length = ByteBuffer.wrap(part).order(ByteOrder.LITTLE_ENDIAN).getShort(8).toInt() and 0xFFFF
                    while (part.size < length) part += more(pipe)
                    stub.write(part, 24, length - 24)
                    if (part[3].toInt() and 2 != 0) break
                    part = if (part.size > length) part.copyOfRange(length, part.size) else more(pipe)
                }
                return parse(stub.toByteArray())
            }
        }
    }

    private fun more(pipe: com.hierynomus.smbj.share.NamedPipe): ByteArray {
        val buffer = ByteArray(4280)
        val n = pipe.read(buffer)
        if (n <= 0) throw IOException("The list of folders broke off")
        return buffer.copyOf(n)
    }

    private fun buffer() = ByteBuffer.allocate(1024).order(ByteOrder.LITTLE_ENDIAN)

    private fun header(type: Int, body: ByteBuffer): ByteArray {
        val h = ByteBuffer.allocate(16 + body.position()).order(ByteOrder.LITTLE_ENDIAN)
        h.put(5).put(0).put(type.toByte()).put(3).putInt(0x10).putShort((16 + body.position()).toShort()).putShort(0).putInt(1)
        h.put(body.array(), 0, body.position())
        return h.array()
    }

    private fun ByteBuffer.uuid(text: String, version: Int) {
        val x = text.replace("-", "")
        putInt(x.substring(0, 8).toLong(16).toInt())
        putShort(x.substring(8, 12).toInt(16).toShort())
        putShort(x.substring(12, 16).toInt(16).toShort())
        for (i in 16 until 32 step 2) put(x.substring(i, i + 2).toInt(16).toByte())
        putInt(version)
    }

    private fun bind(): ByteArray {
        val b = buffer()
        b.putShort(4280).putShort(4280).putInt(0).putInt(1).putShort(0).putShort(1)
        b.uuid("4b324fc8-1670-01d3-1278-5a47bf6ee188", 3)
        b.uuid("8a885d04-1ceb-11c9-9fe8-08002b104860", 2)
        return header(11, b)
    }

    private fun request(server: String): ByteArray {
        val name = "\\\\$server\u0000"
        val s = buffer()
        s.putInt(0x20000).putInt(name.length).putInt(0).putInt(name.length)
        for (c in name) s.putShort(c.code.toShort())
        while (s.position() % 4 != 0) s.put(0)
        // Level 1: names with their kind. No limit on the length of the answer.
        s.putInt(1).putInt(1).putInt(0x20004).putInt(0).putInt(0).putInt(-1).putInt(0x20008).putInt(0)
        val b = buffer()
        b.putInt(s.position()).putShort(0).putShort(15).put(s.array(), 0, s.position())
        return header(0, b)
    }

    /** Folders only; printers, pipes and the hidden administration shares are left out. */
    fun parse(stub: ByteArray): List<String> {
        val b = ByteBuffer.wrap(stub).order(ByteOrder.LITTLE_ENDIAN)
        b.position(12)
        val count = b.int
        if (b.int == 0 || count == 0) return emptyList()
        b.int
        val entries = List(count) { Triple(b.int, b.int, b.int) }
        fun text(): String {
            b.position((b.position() + 3) / 4 * 4)
            b.int
            b.int
            val length = b.int
            return buildString { repeat(length) { append(b.short.toInt().toChar()) } }.trimEnd('\u0000')
        }
        return entries.mapNotNull { (namePointer, type, remarkPointer) ->
            val name = if (namePointer != 0) text() else ""
            if (remarkPointer != 0) text()
            name.takeIf { type == 0 && it.isNotEmpty() && !it.endsWith('$') }
        }.sortedBy { it.lowercase() }
    }
}
