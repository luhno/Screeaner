// PyroWave proof of concept (docs/PYROWAVE.md): times the decode, on this tablet's
// GPU through Vulkan, of a frame the Mac encoded with PyroWave.
#include <jni.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <string>
#include <vector>

#include <vulkan/vulkan.h>
#include "pyrowave.h"

namespace
{
void collect(void *userdata, const char *message)
{
	auto *text = static_cast<std::string *>(userdata);
	if (text->size() < 4000)
		text->append(message).append("\n");
}

std::string format_ms(double value)
{
	char buffer[32];
	snprintf(buffer, sizeof(buffer), "%.2f", value);
	return buffer;
}
}

extern "C" JNIEXPORT jstring JNICALL
Java_app_screeaner_PyroWave_nativeDecodeBench(JNIEnv *env, jclass, jint width, jint height,
                                              jbyteArray bitstream, jintArray packetSizes, jint iterations)
{
	std::string out;
	auto done = [&]() { return env->NewStringUTF(out.c_str()); };

	pyrowave_device device = nullptr;
	pyrowave_result result = pyrowave_create_default_device(&device);
	if (result != PYROWAVE_SUCCESS)
	{
		out = "erro: Vulkan indisponível para o PyroWave (" + std::to_string(int(result)) + ")";
		return done();
	}

	pyrowave_decoder_create_info info = {};
	info.device = device;
	info.width = width;
	info.height = height;
	info.chroma = PYROWAVE_CHROMA_SUBSAMPLING_420;
	info.fragment_path = pyrowave_decoder_device_prefers_fragment_path(device);
	pyrowave_decoder decoder = nullptr;
	result = pyrowave_decoder_create(&info, &decoder);
	if (result != PYROWAVE_SUCCESS)
	{
		out = "erro: não deu para criar o decoder (" + std::to_string(int(result)) + ")";
		pyrowave_device_destroy(device);
		return done();
	}

	const jsize total = env->GetArrayLength(bitstream);
	std::vector<uint8_t> data(static_cast<size_t>(total));
	env->GetByteArrayRegion(bitstream, 0, total, reinterpret_cast<jbyte *>(data.data()));
	const jsize count = env->GetArrayLength(packetSizes);
	std::vector<jint> sizes(static_cast<size_t>(count));
	env->GetIntArrayRegion(packetSizes, 0, count, sizes.data());

	auto push_frame = [&]() -> bool {
		pyrowave_decoder_clear(decoder);
		size_t offset = 0;
		for (jint size : sizes)
		{
			if (size <= 0 || offset + size_t(size) > data.size())
				return false;
			if (pyrowave_decoder_push_packet(decoder, data.data() + offset, size_t(size)) != PYROWAVE_SUCCESS)
				return false;
			offset += size_t(size);
		}
		return pyrowave_decoder_decode_is_ready(decoder, false);
	};

	// Planar 4:2:0 read back to memory: the GPU decode plus a copy a real
	// display path would skip (it would decode straight to the screen).
	const size_t w = size_t(width), h = size_t(height);
	std::vector<uint8_t> y(w * h), cb((w / 2) * (h / 2)), cr((w / 2) * (h / 2));
	pyrowave_cpu_buffer buffer = {};
	buffer.format = PYROWAVE_CPU_BUFFER_FORMAT_YUV420P;
	buffer.width = width;
	buffer.height = height;
	buffer.data[0] = y.data();
	buffer.data[1] = cb.data();
	buffer.data[2] = cr.data();
	buffer.row_stride_in_bytes[0] = w;
	buffer.row_stride_in_bytes[1] = w / 2;
	buffer.row_stride_in_bytes[2] = w / 2;
	buffer.plane_size_in_bytes[0] = y.size();
	buffer.plane_size_in_bytes[1] = cb.size();
	buffer.plane_size_in_bytes[2] = cr.size();

	std::string ignored;
	pyrowave_device_report_performance_stats(device, collect, &ignored, true); // starts GPU timing

	std::vector<double> times;
	for (jint i = 0; i < std::max(iterations, 2); i++)
	{
		if (!push_frame())
		{
			out = "erro: o quadro PyroWave chegou incompleto ou corrompido";
			break;
		}
		auto start = std::chrono::steady_clock::now();
		result = pyrowave_decoder_decode_cpu_buffer_synchronous(decoder, &buffer);
		auto end = std::chrono::steady_clock::now();
		if (result != PYROWAVE_SUCCESS)
		{
			out = "erro: o decode falhou (" + std::to_string(int(result)) + ")";
			break;
		}
		times.push_back(std::chrono::duration<double, std::milli>(end - start).count());
	}

	std::string gpu;
	pyrowave_device_report_performance_stats(device, collect, &gpu, true);
	pyrowave_decoder_destroy(decoder);
	pyrowave_device_destroy(device);

	if (out.empty() && times.size() > 1)
	{
		times.erase(times.begin()); // the first decode warms up
		std::sort(times.begin(), times.end());
		double sum = 0;
		for (double t : times)
			sum += t;
		out = "decode+leitura: média " + format_ms(sum / double(times.size())) +
		      " ms · mediana " + format_ms(times[times.size() / 2]) +
		      " · mín " + format_ms(times.front()) + " · máx " + format_ms(times.back()) +
		      " (" + std::to_string(times.size()) + "×, caminho " +
		      (info.fragment_path ? "fragment" : "compute") + ")";
		if (!gpu.empty())
			out += "\nGPU:\n" + gpu;
	}
	return done();
}
