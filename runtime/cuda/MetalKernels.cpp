#include "cuda/MetalKernels.hpp"

#include "metal/MetalBackend.hpp"

#include <cuda.h>
#include <nvrtc.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace splash::cuda {

// runtime/cuda/msl/metal_stdlib, embedded by the build.
extern const char *const kMetalShim;

namespace {

constexpr uint32_t kConstants = 8;

struct Compiled {
  std::string name;
  std::vector<Slot> slots; // by binding index
  std::span<const MetalSlot> parameters;
  CUfunction function = nullptr;
  Kernel kernel;
};

[[noreturn]] void fail(const std::string &what) { throw metal::MetalBackendError("CUDA kernel " + what); }

void require(CUresult result, const std::string &what) {
  if (result == CUDA_SUCCESS) return;
  const char *reason = nullptr;
  cuGetErrorString(result, &reason);
  fail(what + ": " + (reason ? reason : "unknown driver error"));
}

cudaError_t launchCompiled(const Launch &launch) {
  const Compiled &compiled = *static_cast<const Compiled *>(launch.kernel->data);
  std::vector<const void *> pointers(compiled.parameters.size());
  std::vector<void *> arguments(compiled.parameters.size());
  for (size_t i = 0; i < compiled.parameters.size(); ++i) {
    const MetalSlot &slot = compiled.parameters[i];
    if (slot.kind == SlotKind::Bytes) {
      arguments[i] = const_cast<void *>(launch.bindings[slot.index]);
    } else {
      pointers[i] = launch.bindings[slot.index];
      arguments[i] = &pointers[i];
    }
  }
  // The driver's error codes are the runtime's.
  return static_cast<cudaError_t>(cuLaunchKernel(
      compiled.function, launch.grid.x, launch.grid.y, launch.grid.z, launch.block.x, launch.block.y,
      launch.block.z, 0, reinterpret_cast<CUstream>(launch.stream), arguments.data(), nullptr));
}

std::filesystem::path cacheDirectory() {
  if (const char *chosen = std::getenv("SPLASH_CUDA_CACHE")) return chosen;
  if (const char *home = std::getenv("HOME")) return std::filesystem::path(home) / ".cache/splash/cuda";
  return {};
}

// Two FNV-1a hashes of a build's whole input, which name its cached result.
std::string digest(const std::string &text) {
  uint64_t first = 0xcbf29ce484222325ULL, second = 0x84222325cbf29ce4ULL;
  for (const unsigned char byte : text) {
    first = (first ^ byte) * 0x100000001b3ULL;
    second = (second ^ (byte + 0x9eU)) * 0x100000001b3ULL;
  }
  char name[64];
  std::snprintf(name, sizeof(name), "%016llx%016llx-%zu.cubin", static_cast<unsigned long long>(first),
                static_cast<unsigned long long>(second), text.size());
  return name;
}

std::vector<char> compile(const std::string &name, const std::string &program,
                          const std::vector<std::string> &options) {
  nvrtcProgram handle = nullptr;
  const char *headers[] = {kMetalShim};
  const char *headerNames[] = {"metal_stdlib"};
  if (nvrtcCreateProgram(&handle, program.c_str(), (name + ".cu").c_str(), 1, headers, headerNames) != NVRTC_SUCCESS)
    fail(name + ": NVRTC cannot take its source");
  const std::unique_ptr<nvrtcProgram, void (*)(nvrtcProgram *)> owned(
      &handle, [](nvrtcProgram *p) { nvrtcDestroyProgram(p); });
  std::vector<const char *> arguments;
  for (const std::string &option : options) arguments.push_back(option.c_str());
  const nvrtcResult result = nvrtcCompileProgram(handle, static_cast<int>(arguments.size()), arguments.data());
  if (result != NVRTC_SUCCESS) {
    size_t length = 0;
    nvrtcGetProgramLogSize(handle, &length);
    std::string log(length, '\0');
    nvrtcGetProgramLog(handle, log.data());
    const size_t first = std::min(log.find("error"), log.size());
    fail(name + " does not compile: " + log.substr(first > 120 ? first - 120 : 0, 600));
  }
  size_t length = 0;
  if (nvrtcGetCUBINSize(handle, &length) != NVRTC_SUCCESS || !length) fail(name + " compiled to nothing");
  std::vector<char> binary(length);
  if (nvrtcGetCUBIN(handle, binary.data()) != NVRTC_SUCCESS) fail(name + " compiled to nothing");
  return binary;
}

std::vector<char> build(const MetalKernelSource &source, std::span<const uint32_t> constants) {
  int device = 0, major = 0, minor = 0;
  if (cudaGetDevice(&device) != cudaSuccess || cudaSetDevice(device) != cudaSuccess) fail("finds no device");
  require(cuDeviceGetAttribute(&major, CU_DEVICE_ATTRIBUTE_COMPUTE_CAPABILITY_MAJOR, device), "device query");
  require(cuDeviceGetAttribute(&minor, CU_DEVICE_ATTRIBUTE_COMPUTE_CAPABILITY_MINOR, device), "device query");

  std::vector<std::string> options{"--std=c++20", "--device-as-default-execution-space",
                                   "--gpu-architecture=sm_" + std::to_string(major) + std::to_string(minor),
                                   "-I" SPLASH_CUDA_INCLUDE_DIR};
  for (uint32_t i = 0; i < kConstants; ++i) {
    const bool defined = i < constants.size();
    options.push_back("-DSPLASH_CONSTANT_" + std::to_string(i) + "=" + std::to_string(defined ? constants[i] : 0));
    options.push_back("-DSPLASH_DEFINED_" + std::to_string(i) + "=" + (defined ? "1" : "0"));
  }
  const std::string program = std::string(source.source) + source.entry;

  std::string key = program + kMetalShim;
  for (const std::string &option : options) key += '\n' + option;
  const std::filesystem::path directory = cacheDirectory();
  const std::filesystem::path cached = directory.empty() ? directory : directory / digest(key);
  if (!cached.empty()) {
    std::ifstream file(cached, std::ios::binary);
    if (file) {
      std::vector<char> binary((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
      if (!binary.empty()) return binary;
    }
  }
  std::vector<char> binary = compile(source.name, program, options);
  if (!cached.empty()) {
    // A cache that cannot be written costs only the next start's time.
    std::error_code unwritable;
    std::filesystem::create_directories(directory, unwritable);
    const std::filesystem::path partial = cached.string() + ".partial";
    std::ofstream(partial, std::ios::binary).write(binary.data(), static_cast<std::streamsize>(binary.size()));
    std::filesystem::rename(partial, cached, unwritable);
  }
  return binary;
}

} // namespace

const Kernel *compiledKernel(std::string_view name, std::span<const uint32_t> constants) {
  static std::mutex mutex;
  static std::map<std::pair<std::string, std::vector<uint32_t>>, std::unique_ptr<Compiled>, std::less<>> built;
  if (constants.size() > kConstants) fail(std::string(name) + " takes too many function constants");
  const std::lock_guard lock(mutex);
  std::pair<std::string, std::vector<uint32_t>> key{std::string(name), {constants.begin(), constants.end()}};
  if (const auto found = built.find(key); found != built.end()) return &found->second->kernel;

  const auto sources = metalKernelSources();
  const auto source = std::find_if(sources.begin(), sources.end(),
                                   [name](const MetalKernelSource &one) { return name == one.name; });
  if (source == sources.end()) return nullptr;

  const std::vector<char> binary = build(*source, constants);
  auto compiled = std::make_unique<Compiled>();
  compiled->name = name;
  compiled->parameters = source->slots;
  CUmodule module = nullptr; // lives as long as the process, as the kernel does
  require(cuModuleLoadData(&module, binary.data()), compiled->name + " cannot be loaded");
  require(cuModuleGetFunction(&compiled->function, module, ("splash_" + compiled->name).c_str()),
          compiled->name + " has no entry");
  for (size_t i = 0; i < source->slots.size(); ++i) {
    const MetalSlot &slot = source->slots[i];
    if (slot.index >= compiled->slots.size()) compiled->slots.resize(slot.index + 1, Slot{SlotKind::Unused, 0});
    size_t offset = 0, bytes = 0;
    require(cuFuncGetParamInfo(compiled->function, i, &offset, &bytes), compiled->name + " parameter query");
    compiled->slots[slot.index] = {slot.kind, slot.kind == SlotKind::Bytes ? static_cast<uint32_t>(bytes) : 0};
  }
  compiled->kernel = {compiled->name, compiled->slots, launchCompiled, compiled.get()};
  const Kernel *result = &compiled->kernel;
  built.emplace(std::move(key), std::move(compiled));
  return result;
}

} // namespace splash::cuda
