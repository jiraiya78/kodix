package app.kodix.kodix

import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Finds a server by the name Windows shows for it.
 *
 * Android only asks the router, and most routers do not know such names, so
 * this also asks the network itself the way Windows does (NetBIOS broadcast).
 */
object NameResolver {
    private val known = ConcurrentHashMap<String, InetAddress>()

    fun forget(host: String) {
        known.remove(host.lowercase())
    }

    fun resolve(host: String): InetAddress {
        val name = host.lowercase()
        known[name]?.let { return it }
        if (name.all { it.isDigit() || it == '.' } || ':' in name) return InetAddress.getByName(name)
        val pool = Executors.newFixedThreadPool(3)
        try {
            val race = ExecutorCompletionService<InetAddress?>(pool)
            race.submit { dns(name) }
            race.submit { if ('.' in name) null else dns("$name.local") }
            race.submit { netbios(name) }
            repeat(3) {
                val hit = race.poll(5, TimeUnit.SECONDS)?.get()
                if (hit != null) {
                    known[name] = hit
                    return hit
                }
            }
        } finally {
            pool.shutdownNow()
        }
        throw UnknownHostException(host)
    }

    /** Some internet providers answer unknown names with an advert server, so a bare name must be local. */
    private fun dns(name: String): InetAddress? = try {
        InetAddress.getAllByName(name).firstOrNull {
            it.isSiteLocalAddress || it.isLinkLocalAddress || it.isLoopbackAddress || ('.' in name && !name.endsWith(".local"))
        }
    } catch (_: UnknownHostException) {
        null
    }

    internal fun netbios(name: String): InetAddress? {
        if (name.length > 15 || '.' in name) return null
        val targets = NetworkInterface.getNetworkInterfaces().asSequence()
            .filter { it.isUp && !it.isLoopback }
            .flatMap { it.interfaceAddresses.asSequence() }
            .filter { it.address is Inet4Address }
            .mapNotNull { it.broadcast }
            .toList()
        if (targets.isEmpty()) return null
        val query = netbiosQuery(name)
        return try {
            DatagramSocket().use { socket ->
                socket.broadcast = true
                socket.soTimeout = 700
                val buffer = ByteArray(576)
                // Broadcasts get lost on WiFi, so ask three times.
                repeat(3) {
                    for (t in targets) socket.send(DatagramPacket(query, query.size, t, 137))
                    try {
                        while (true) {
                            val packet = DatagramPacket(buffer, buffer.size)
                            socket.receive(packet)
                            netbiosAnswer(buffer, packet.length)?.let { return it }
                        }
                    } catch (_: SocketTimeoutException) {
                        // Next try.
                    }
                }
                null
            }
        } catch (_: java.io.IOException) {
            null
        }
    }

    /** RFC 1002 name query for the file server service (suffix 0x20). */
    internal fun netbiosQuery(name: String): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x4B, 0x58, 0x01, 0x10, 0, 1, 0, 0, 0, 0, 0, 0, 0x20))
        val padded = name.uppercase().padEnd(15, ' ').toByteArray(Charsets.ISO_8859_1) + 0x20.toByte()
        for (b in padded) {
            out.write('A'.code + ((b.toInt() shr 4) and 15))
            out.write('A'.code + (b.toInt() and 15))
        }
        out.write(byteArrayOf(0, 0, 0x20, 0, 1))
        return out.toByteArray()
    }

    internal fun netbiosAnswer(data: ByteArray, length: Int): InetAddress? {
        // Header 12, name 34, type 2, class 2, ttl 4, size 2, flags 2, address 4.
        if (length < 62 || data[0] != 0x4B.toByte() || data[1] != 0x58.toByte()) return null
        val answers = (data[6].toInt() and 255 shl 8) or (data[7].toInt() and 255)
        val ok = data[2].toInt() and 0x80 != 0 && data[3].toInt() and 15 == 0
        return if (ok && answers > 0) InetAddress.getByAddress(data.copyOfRange(58, 62)) else null
    }
}
