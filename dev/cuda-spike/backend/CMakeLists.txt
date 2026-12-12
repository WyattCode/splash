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

add_library(splash_cuda STATIC
    ${root}/runtime/cuda/CudaBackend.cpp
    ${root}/runtime/cuda/Kernels.cpp
    ${root}/runtime/cuda/kernels/row_copy.cu)
target_include_directories(splash_cuda PUBLIC ${root}/runtime)
target_link_libraries(splash_cuda PUBLIC CUDA::cudart Threads::Threads)
target_compile_options(splash_cuda PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:-Wall -Wextra -Werror -Wno-missing-field-initializers>)

add_executable(cuda-backend-test
    backend_test.cpp test_kernels.cu ${root}/runtime/ops/RowCopy.cpp)
target_link_libraries(cuda-backend-test PRIVATE splash_cuda)
add_test(NAME cuda-backend COMMAND cuda-backend-test)
set_tests_properties(cuda-backend PROPERTIES TIMEOUT 300)
