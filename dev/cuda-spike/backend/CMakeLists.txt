# The CUDA backend (runtime/cuda) and its test, for the CUDA spike only. Needs
# nvcc and, to run the test, an NVIDIA GPU. The Mac builds with the Makefile
# alone.
#
#   cmake -S dev/cuda-spike/backend -B build/cuda-backend -G Ninja \
#         -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc
#   cmake --build build/cuda-backend
#   ctest --test-dir build/cuda-backend --output-on-failure
cmake_minimum_required(VERSION 3.28)
project(splash_cuda_backend CXX CUDA)

set(root ${CMAKE_CURRENT_SOURCE_DIR}/../../..)
cmake_path(NORMAL_PATH root)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_CUDA_STANDARD 20)
set(CMAKE_CUDA_STANDARD_REQUIRED ON)
if(NOT CMAKE_CUDA_ARCHITECTURES_SET_BY_USER)
  set(CMAKE_CUDA_ARCHITECTURES 120-real) # the RTX 5090's sm_120
endif()
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
find_package(CUDAToolkit REQUIRED)
find_package(Threads REQUIRED)
enable_testing()

# The Metal kernel sources this backend compiles (cuda/generate_kernels.py).
set(metal_kernels
    shared/attention_qkv shared/block_residual_mix shared/block_residual_mix_rows shared/dense_attention
    shared/dense_linear shared/embedding shared/gguf_float shared/gguf_linear shared/gguf_repack
    shared/logit_finish shared/message_gate shared/normalization shared/paged_attention shared/rope
    shared/row_copy shared/short_convolution shared/state_codec
    decode/draft decode/gdn decode/linear_gguf_column decode/linear_gguf_matrix decode/linear_gguf_sgmatrix
    decode/sampling
    prefill/draft_context prefill/gdn
    shared/kv_path_commit shared/kv_stage)
list(TRANSFORM metal_kernels PREPEND ${root}/runtime/metal/kernels/)
list(TRANSFORM metal_kernels APPEND .metal)
# Kernels written for CUDA, in place of the Metal ones of their names.
list(APPEND metal_kernels ${root}/runtime/cuda/kernels/linear_gguf_decode.cu)
file(GLOB_RECURSE metal_headers CONFIGURE_DEPENDS
    ${root}/runtime/metal/kernels/common/*.h ${root}/runtime/metal/abi/*.h)
find_package(Python3 REQUIRED COMPONENTS Interpreter)
add_custom_command(
    OUTPUT ${CMAKE_BINARY_DIR}/metal_kernels.cpp
    COMMAND Python3::Interpreter -B ${root}/runtime/cuda/generate_kernels.py
        ${root}/runtime ${CMAKE_BINARY_DIR}/metal_kernels.cpp ${metal_kernels}
    DEPENDS ${root}/runtime/cuda/generate_kernels.py ${root}/runtime/cuda/msl/metal_stdlib
        ${metal_kernels} ${metal_headers}
    VERBATIM)

add_library(splash_cuda STATIC
    ${root}/runtime/cuda/CudaBackend.cpp
    ${root}/runtime/cuda/Kernels.cpp
    ${root}/runtime/cuda/MetalKernels.cpp
    ${CMAKE_BINARY_DIR}/metal_kernels.cpp)
target_include_directories(splash_cuda PUBLIC ${root}/runtime)
target_link_libraries(splash_cuda PUBLIC CUDA::cudart CUDA::cuda_driver CUDA::nvrtc Threads::Threads)
list(GET CUDAToolkit_INCLUDE_DIRS 0 cuda_include)
set_source_files_properties(${root}/runtime/cuda/MetalKernels.cpp PROPERTIES
    COMPILE_DEFINITIONS "SPLASH_CUDA_INCLUDE_DIR=\"${cuda_include}\"")
target_compile_options(splash_cuda PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:-Wall -Wextra -Werror -Wno-missing-field-initializers>)

# The model, operator and engine code on this backend: every C++ source they
# have, with the Linux stand-ins for their Objective-C++ ones. Linking it whole
# (link-check) keeps it free of missing symbols.
file(GLOB engine_sources CONFIGURE_DEPENDS
    ${root}/runtime/model/*.cpp ${root}/runtime/ops/*.cpp ${root}/runtime/engine/*.cpp
    ${root}/runtime/metal/*.cpp ${root}/runtime/ane/*.cpp)
add_library(splash_engine STATIC ${engine_sources})
target_link_libraries(splash_engine PUBLIC splash_cuda)
target_include_directories(splash_engine PUBLIC ${root}/runtime ${root}/dev)
# The probes read logits through model::RuntimeInstrumentation, as the Mac's
# benchmarks do.
target_compile_definitions(splash_engine PUBLIC SPLASH_RUNTIME_INSTRUMENTATION)
if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
  target_compile_options(splash_engine PUBLIC $<$<COMPILE_LANGUAGE:CXX>:-msse4.2>)
endif()

file(WRITE ${CMAKE_BINARY_DIR}/link_check.cpp "int main() {}\n")
add_executable(link-check ${CMAKE_BINARY_DIR}/link_check.cpp)
target_link_libraries(link-check PRIVATE $<LINK_LIBRARY:WHOLE_ARCHIVE,splash_engine>)

add_executable(cuda-backend-test
    backend_test.cpp test_kernels.cu ${root}/runtime/ops/RowCopy.cpp)
target_link_libraries(cuda-backend-test PRIVATE splash_cuda)
add_test(NAME cuda-backend COMMAND cuda-backend-test)
set_tests_properties(cuda-backend PROPERTIES TIMEOUT 300)

add_executable(load-probe load_probe.cpp)
target_link_libraries(load-probe PRIVATE splash_engine)

add_executable(decode-probe decode_probe.cpp)
target_link_libraries(decode-probe PRIVATE splash_engine)
