package app.screeaner

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.nio.ByteBuffer

/**
 * Cable networks between the tablet and the Mac, with no internet involved:
 * a USB‑C Ethernet adapter (direct cable or through a switch / offline router),
 * or USB tethering (the tablet makes a network over the USB cable).
 *
 * The Mac answers a small UDP "SCRD" probe on these networks (broadcast and IPv6
 * all-nodes), so it is found even where Bonjour does not run and on a direct cable
 * with only link-local addresses. Thread-safe; [discover] blocks for a moment.
 */
class WiredLinks(context: Context) {
    data class Wired(val name: String, val kind: String)

    private val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    /** Cable interfaces that are up right now. */
    fun present(): List<Wired> = try {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
            .filter { it.isUp && !it.isLoopback }
            .mapNotNull { iface -> kindOf(iface.name)?.let { Wired(iface.name, it) } }
    } catch (_: Exception) {
        emptyList()
    }

    /** Macs answering on the cable networks, best first (Ethernet, then tethering). */
    fun discover(timeoutMs: Int = 350): List<Discovery.Endpoint> {
        val wired = present()
        if (wired.isEmpty()) return emptyList()
        val found = LinkedHashMap<String, Discovery.Endpoint>()
        for (link in wired.sortedBy { if (it.kind == "ethernet") 0 else 1 }) {
            val iface = try {
                NetworkInterface.getByName(link.name)
            } catch (_: Exception) {
                null
            } ?: continue
            val network = networkFor(link.name)
            val socket = try {
                DatagramSocket(null).apply {
                    reuseAddress = true
                    broadcast = true
                    soTimeout = 60
                    bind(InetSocketAddress(0))
                }
            } catch (_: Exception) {
                continue
            }
            try {
                // Ethernet next to Wi-Fi: Android routes through the default network unless bound.
                network?.bindSocket(socket)
                val probe = ByteBuffer.allocate(4).putInt(DISCOVER_MAGIC).array()
                for (address in iface.interfaceAddresses) {
                    address.broadcast?.let { send(socket, probe, it) }
                }
                if (iface.inetAddresses.toList().any { it is Inet6Address }) {
                    val allNodes = Inet6Address.getByAddress(
                        null, InetAddress.getByName("ff02::1").address, iface,
                    )
                    send(socket, probe, allNodes)
                }
                val deadline = System.nanoTime() + timeoutMs * 1_000_000L
                val buffer = ByteArray(128)
                while (System.nanoTime() < deadline) {
                    val packet = DatagramPacket(buffer, buffer.size)
                    try {
                        socket.receive(packet)
                    } catch (_: SocketTimeoutException) {
                        continue
                    }
                    if (packet.length < 6) continue
                    val reply = ByteBuffer.wrap(buffer, 0, packet.length)
                    if (reply.int != DISCOVER_MAGIC) continue
                    val port = reply.short.toInt() and 0xFFFF
                    val from = packet.address
                    val raw = from.hostAddress ?: continue
                    // Link-local IPv6 needs its interface to be usable: fe80::1%eth0.
                    val host = if (from is Inet6Address && from.isLinkLocalAddress) {
                        raw.substringBefore('%') + "%" + link.name
                    } else {
                        raw
                    }
                    found.putIfAbsent(host, Discovery.Endpoint(host, port, link.kind, network))
                }
            } catch (_: Exception) {
            } finally {
                socket.close()
            }
        }
        // IPv4 first: some stacks are slower to connect on link-local IPv6.
        return found.values.sortedBy { if (it.host.contains(':')) 1 else 0 }
    }

    private fun send(socket: DatagramSocket, data: ByteArray, to: InetAddress) {
        try {
            socket.send(DatagramPacket(data, data.size, to, Protocol.PORT))
        } catch (_: Exception) {
        }
    }

    /** The Android Network of an interface (Ethernet is one; tethering interfaces are not). */
    private fun networkFor(name: String): Network? = try {
        @Suppress("DEPRECATION")
        connectivity.allNetworks.firstOrNull { connectivity.getLinkProperties(it)?.interfaceName == name }
    } catch (_: Exception) {
        null
    }

    companion object {
        /** "SCRD" */
        const val DISCOVER_MAGIC = 0x53435244

        /** "eth…" = USB‑C Ethernet; "rndis…", "ncm…", "usb…" = USB tethering. */
        fun kindOf(name: String): String? = when {
            name.startsWith("eth") -> "ethernet"
            name.startsWith("rndis") || name.startsWith("ncm") || name.startsWith("usb") -> "tether"
            else -> null
        }

        fun describe(kind: String): String = when (kind) {
            "aoa" -> "USB direto"
            "adb" -> "USB (adb)"
            "ethernet" -> "Cabo de rede"
            "tether" -> "Ancoragem USB"
            "internet" -> "Internet"
            "wifi" -> "Wi‑Fi"
            else -> kind
        }
    }
}
