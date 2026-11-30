package app.screeaner

/**
 * PyroWave proof of concept (docs/PYROWAVE.md): the Mac encodes the current
 * frame with PyroWave and sends it; this decodes it on the tablet's GPU (Vulkan)
 * and times it. The native part is only in builds that fetched PyroWave
 * (android/scripts/fetch-pyrowave.sh), on arm64 tablets.
 */
object PyroWave {
    val available: Boolean = try {
        System.loadLibrary("screeaner_pyrowave")
        true
    } catch (_: Throwable) {
        false
    }

    /** Decodes the frame [iterations] times; returns a summary for people, or an "erro: …" line. */
    fun decodeBench(width: Int, height: Int, bitstream: ByteArray, packetSizes: IntArray, iterations: Int = 60): String =
        if (!available) "erro: PyroWave não incluído neste build (só arm64)" else try {
            nativeDecodeBench(width, height, bitstream, packetSizes, iterations)
        } catch (e: Throwable) {
            "erro: ${e.message ?: e.javaClass.simpleName}"
        }

    @JvmStatic
    private external fun nativeDecodeBench(
        width: Int, height: Int, bitstream: ByteArray, packetSizes: IntArray, iterations: Int,
    ): String
}
