// Loads a model root on the CUDA backend and says what it holds, or where it
// stops. Usage: load-probe MODEL_ROOT

#include "model/ModelDescriptor.hpp"
#include "model/ModelFactory.hpp"
#include "model/SsdReaders.hpp"
#include "metal/MetalBackend.hpp"
#include "AwakeClock.hpp"

#include <cstdio>
#include <exception>

using namespace splash;



int main(int argc, char **argv) {
  if (argc != 2) {
    std::fprintf(stderr, "usage: load-probe MODEL_ROOT\n");
    return 2;
  }
  try {
    const auto started = AwakeClock::now();
    const model::ModelDescriptor descriptor = model::inspectModelRoot(argv[1]);
    std::printf("model %s, family %.*s\n", descriptor.name.c_str(),
                static_cast<int>(descriptor.family().size()), descriptor.family().data());
    metal::MetalBackend backend("");
    model::ModelLoadOptions options;
    options.readers = std::make_shared<model::SsdReaders>(model::kSsdReaders);
    const model::LoadedModel loaded = model::loadModel(backend, argv[1], descriptor, options);
    std::printf("loaded in %.1f s, %.2f GiB of buffers\n", millisecondsSince(started) / 1000.0,
                static_cast<double>(backend.memoryStats().allocatedBytes) / (1ULL << 30));
  } catch (const std::exception &failure) {
    std::fprintf(stderr, "stopped: %s\n", failure.what());
    return 1;
  }
  return 0;
}
