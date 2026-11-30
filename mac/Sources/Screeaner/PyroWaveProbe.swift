import CoreVideo
import Foundation
import IOSurface
import Metal
import PyroWaveMetal
import ScreeanerCore

/// Proof of concept for PyroWave (docs/PYROWAVE.md): encodes a real captured frame
/// with the Metal port, times it, and hands the bitstream to the tablet, which
/// times the decode. Runs on the capture queue, on request from the tablet.
enum PyroWaveProbe {
    struct Result: Encodable {
        var ok = false
        var width = 0
        var height = 0
        /// Wall time from submitting the encode to the packets being ready.
        var encodeAvgMs = 0.0
        var encodeMinMs = 0.0
        var encodeMaxMs = 0.0
        var iterations = 0
        /// Bytes per frame at the budget below, and what that is per second at `fps`.
        var bytes = 0
        var budgetBytes = 0
        var fps = 0
        var mbps = 0.0
        var packets: [Int] = []
        var error: String?
    }

    /// Steam uses at least 250 Mbit/s; the probe spends that per frame at the stream's rate.
    static func run(_ pixelBuffer: CVPixelBuffer, fps: Int, iterations: Int = 60) -> (Result, Data) {
        var result = Result()
        result.width = CVPixelBufferGetWidth(pixelBuffer)
        result.height = CVPixelBufferGetHeight(pixelBuffer)
        result.fps = fps
        func failure(_ text: String) -> (Result, Data) {
            result.error = text
            return (result, Data())
        }
        guard let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return failure("o quadro capturado não tem IOSurface")
        }
        guard let mtl = MTLCreateSystemDefaultDevice(),
              pyrowave_device_is_supported(Unmanaged.passUnretained(mtl).toOpaque())
        else { return failure("GPU sem suporte ao PyroWave (precisa de Apple Silicon)") }

        var deviceInfo = pyrowave_device_create_info()
        deviceInfo.mtl_device = Unmanaged.passUnretained(mtl).toOpaque()
        var created: pyrowave_device?
        guard pyrowave_device_create(&deviceInfo, &created) == PYROWAVE_SUCCESS, let device = created else {
            return failure("não deu para iniciar o PyroWave no Metal")
        }
        defer { pyrowave_device_destroy(device) }

        var encoderInfo = pyrowave_encoder_create_info(
            device: device, width: Int32(result.width), height: Int32(result.height),
            chroma: PYROWAVE_CHROMA_SUBSAMPLING_420
        )
        var madeEncoder: pyrowave_encoder?
        guard pyrowave_encoder_create(&encoderInfo, &madeEncoder) == PYROWAVE_SUCCESS, let encoder = madeEncoder else {
            return failure("não deu para criar o encoder PyroWave em \(result.width)×\(result.height)")
        }
        defer { pyrowave_encoder_destroy(encoder) }

        var input = pyrowave_gpu_input()
        input.planes.0 = Unmanaged.passUnretained(surface).toOpaque()
        let budget = max(64_000, 250_000_000 / 8 / max(fps, 1))
        var rate = pyrowave_rate_control(maximum_bitstream_size: budget)
        let boundary = 1200 // one UDP datagram, as a real stream would packetize
        var count = 0
        var times: [Double] = []
        for _ in 0..<max(iterations, 2) {
            let start = DispatchTime.now().uptimeNanoseconds
            guard pyrowave_encoder_encode_gpu(encoder, &input, &rate) == PYROWAVE_SUCCESS else {
                return failure("o encode PyroWave falhou")
            }
            // Blocks until the GPU is done: the time a real frame would wait.
            guard pyrowave_encoder_compute_num_packets(encoder, boundary, &count) == PYROWAVE_SUCCESS else {
                return failure("o PyroWave não entregou os pacotes")
            }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        // The first encode warms things up; report the steady state.
        let steady = Array(times.dropFirst())
        result.iterations = steady.count
        result.encodeAvgMs = steady.reduce(0, +) / Double(steady.count)
        result.encodeMinMs = steady.min() ?? 0
        result.encodeMaxMs = steady.max() ?? 0

        var packets = [pyrowave_packet](repeating: pyrowave_packet(), count: max(count, 1))
        var scratch = Data(count: budget * 2 + count * 64)
        var written = 0
        let status = scratch.withUnsafeMutableBytes { raw in
            pyrowave_encoder_packetize(encoder, &packets, boundary, &written, raw.baseAddress, raw.count)
        }
        guard status == PYROWAVE_SUCCESS else { return failure("o PyroWave não montou os pacotes") }
        var bitstream = Data(capacity: budget)
        for packet in packets.prefix(written) where packet.offset + packet.size <= scratch.count {
            bitstream.append(scratch.subdata(in: packet.offset..<(packet.offset + packet.size)))
            result.packets.append(packet.size)
        }
        result.bytes = bitstream.count
        result.budgetBytes = budget
        result.mbps = Double(bitstream.count * 8 * fps) / 1e6
        result.ok = true
        return (result, bitstream)
    }

    /// [json length u32 BE][json][bitstream]
    static func message(_ result: Result, _ bitstream: Data) -> Data {
        let json = (try? JSONEncoder().encode(result)) ?? Data("{}".utf8)
        var out = Data(capacity: 4 + json.count + bitstream.count)
        out.appendBE(UInt32(json.count))
        out.append(json)
        out.append(bitstream)
        return out
    }
}
