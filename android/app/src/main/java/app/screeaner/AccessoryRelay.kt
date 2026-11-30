package app.screeaner

import android.content.Context
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket

/**
 * USB direto (Android Open Accessory): the Mac switched this tablet into
 * accessory mode ("Screeaner"/"Screeaner") and talks over two bulk endpoints,
 * without adb or USB debugging.
 *
 * The stream client connects to a local port here, as it does to adb's; each
 * connection is carried over USB as frames [type u8][length u32 BE][payload]
 * (OPEN, DATA, CLOSE), which the Mac relays to its own server (mac UsbDirect.swift).
 */
class AccessoryRelay(private val context: Context) {
    private val usb = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val lock = Any()
    private var descriptor: ParcelFileDescriptor? = null
    private var output: OutputStream? = null
    private var server: ServerSocket? = null
    @Volatile private var client: Socket? = null
    @Volatile private var openCount = 0

    /** The local port the stream client connects to, or 0 when no accessory is open. */
    @Volatile var port = 0
        private set

    /** Opens the Screeaner accessory if one is attached and allowed; true when ready. */
    fun openAttached(accessory: UsbAccessory? = null): Boolean {
        if (port != 0) return true
        val target = accessory ?: usb.accessoryList?.firstOrNull { isScreeaner(it) } ?: return false
        if (!isScreeaner(target) || !usb.hasPermission(target)) return false
        val fd = try {
            usb.openAccessory(target)
        } catch (e: Exception) {
            Log.w(TAG, "openAccessory failed", e)
            null
        } ?: return false
        val listening = try {
            ServerSocket(0, 2, InetAddress.getLoopbackAddress())
        } catch (e: IOException) {
            fd.close()
            return false
        }
        val generation: Int
        synchronized(lock) {
            descriptor = fd
            output = FileOutputStream(fd.fileDescriptor)
            server = listening
            generation = ++openCount
        }
        port = listening.localPort
        Thread({ readUsb(FileInputStream(fd.fileDescriptor), generation) }, "screeaner-aoa-in").start()
        Thread({ acceptLoop(listening, generation) }, "screeaner-aoa-accept").start()
        Log.i(TAG, "USB accessory open on port $port")
        return true
    }

    fun close() {
        val fd: ParcelFileDescriptor?
        val listening: ServerSocket?
        synchronized(lock) {
            fd = descriptor
            listening = server
            descriptor = null
            output = null
            server = null
            openCount++
        }
        port = 0
        closeQuietly(client)
        client = null
        try {
            listening?.close()
        } catch (_: IOException) {
        }
        try {
            fd?.close()
        } catch (_: IOException) {
        }
    }

    private fun isScreeaner(accessory: UsbAccessory) =
        accessory.manufacturer == "Screeaner" && accessory.model == "Screeaner"

    // A new local connection: tell the Mac to open one to its server, then pump.
    private fun acceptLoop(listening: ServerSocket, generation: Int) {
        while (generation == openCount) {
            val socket = try {
                listening.accept()
            } catch (_: IOException) {
                return
            }
            socket.tcpNoDelay = true
            closeQuietly(client)
            client = socket
            if (!write(TYPE_OPEN, ByteArray(0), 0)) break
            Thread({ pumpToUsb(socket) }, "screeaner-aoa-out").start()
        }
    }

    private fun pumpToUsb(socket: Socket) {
        val buffer = ByteArray(60 * 1024)
        try {
            val input = socket.getInputStream()
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (!write(TYPE_DATA, buffer, count)) break
            }
        } catch (_: IOException) {
        }
        if (client === socket) {
            client = null
            write(TYPE_CLOSE, ByteArray(0), 0)
        }
        closeQuietly(socket)
    }

    /** One frame; a transfer that is a multiple of the USB packet size is split so the Mac's read ends. */
    private fun write(type: Int, data: ByteArray, length: Int): Boolean = synchronized(lock) {
        val out = output ?: return false
        try {
            if ((5 + length) % 512 == 0 && length > 1) {
                out.write(frame(type, data, 0, length - 1))
                out.write(frame(type, data, length - 1, 1))
            } else {
                out.write(frame(type, data, 0, length))
            }
            true
        } catch (e: IOException) {
            false
        }
    }

    private fun frame(type: Int, data: ByteArray, offset: Int, length: Int): ByteArray {
        val frame = ByteArray(5 + length)
        frame[0] = type.toByte()
        frame[1] = (length ushr 24).toByte()
        frame[2] = (length ushr 16).toByte()
        frame[3] = (length ushr 8).toByte()
        frame[4] = length.toByte()
        System.arraycopy(data, offset, frame, 5, length)
        return frame
    }

    // Mac -> tablet frames, delivered to the current local connection.
    private fun readUsb(input: InputStream, generation: Int) {
        // Accessory reads must ask for at least a full USB transfer, or data is lost.
        val buffer = ByteArray(64 * 1024)
        var pending = ByteArray(256 * 1024)
        var size = 0
        try {
            while (generation == openCount) {
                val count = input.read(buffer)
                if (count < 0) break
                if (size + count > pending.size) pending = pending.copyOf(maxOf(pending.size * 2, size + count))
                System.arraycopy(buffer, 0, pending, size, count)
                size += count
                var start = 0
                while (size - start >= 5) {
                    val type = pending[start].toInt() and 0xFF
                    val length = ((pending[start + 1].toInt() and 0xFF) shl 24) or
                        ((pending[start + 2].toInt() and 0xFF) shl 16) or
                        ((pending[start + 3].toInt() and 0xFF) shl 8) or (pending[start + 4].toInt() and 0xFF)
                    if (length < 0 || size - start < 5 + length) break
                    deliver(type, pending, start + 5, length)
                    start += 5 + length
                }
                if (start > 0) {
                    System.arraycopy(pending, start, pending, 0, size - start)
                    size -= start
                }
            }
        } catch (e: IOException) {
            Log.i(TAG, "USB accessory closed", e)
        }
        if (generation == openCount) close()
    }

    private fun deliver(type: Int, data: ByteArray, offset: Int, length: Int) {
        val socket = client ?: return
        when (type) {
            TYPE_DATA -> try {
                socket.getOutputStream().write(data, offset, length)
            } catch (_: IOException) {
                closeQuietly(socket)
            }
            TYPE_CLOSE -> {
                if (client === socket) client = null
                closeQuietly(socket)
            }
        }
    }

    private fun closeQuietly(socket: Socket?) {
        try {
            socket?.close()
        } catch (_: IOException) {
        }
    }

    private companion object {
        const val TAG = "ScreeanerAoa"
        const val TYPE_OPEN = 1
        const val TYPE_DATA = 2
        const val TYPE_CLOSE = 3
    }
}
