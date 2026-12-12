# The control plane's CPU tests on Linux, for the CUDA spike only: the tests of
# test-engine-cpu and test-sanitizers that dev/native.mk builds from the runtime
# sources they check, each with the same sources, arguments and sanitizer
# settings, and command-limits, which needs nothing of the engine library it is
# linked with there. The other tests linked with that library need the Metal
# backend or its Objective-C++ sources and are not here. The Mac builds with the
# Makefile alone.
#
#   cmake -S dev/cuda-spike/control-plane -B build/control-plane -G Ninja
#   cmake --build build/control-plane
#   ctest --test-dir build/control-plane -j8 --output-on-failure   (-L plain|asan|tsan)
cmake_minimum_required(VERSION 3.28)
project(splash_control_plane CXX)

if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
  message(FATAL_ERROR "this build is for Linux; the Mac builds with the Makefile")
endif()

set(root ${CMAKE_CURRENT_SOURCE_DIR}/../../..)
cmake_path(NORMAL_PATH root)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
find_package(Threads REQUIRED)
enable_testing()

set(flags -Wall -Wextra -Werror)
# GCC warns of these where Clang, which builds the Mac's, does not: designated
# initializers that leave members out, a range-for over a temporary list,
# ignored results glibc marks, and free in a test's own operator delete.
list(APPEND flags -Wno-missing-field-initializers -Wno-dangling-reference
     -Wno-unused-result -Wno-mismatched-new-delete)
# The persistent slot files' CRC-32C instructions (model/Crc32c.hpp).
if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
  list(APPEND flags -msse4.2)
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
  list(APPEND flags -march=armv8-a+crc)
endif()
set(plain_flags -O2)
# With any of these three checks GCC no longer takes the address of a constexpr
# object as a constant (ops/PagedKv.hpp, formatFacts); AddressSanitizer still
# stops at a null access.
set(asan_flags -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined
    -fno-sanitize=null,nonnull-attribute,returns-nonnull-attribute
    # A false positive of GCC's inside std::regex under its sanitizers.
    -Wno-maybe-uninitialized)
set(tsan_flags -O1 -g -fno-omit-frame-pointer -fsanitize=thread -Wno-maybe-uninitialized)

# Temporary files go beside the build: /tmp is often a tmpfs, whose pages are
# the files themselves, and the weight source test asks which pages of a file
# are in the page cache.
file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/tmp)
set(environment TMPDIR=${CMAKE_BINARY_DIR}/tmp)
set(plain_environment ${environment})
set(asan_environment ${environment} ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
    UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1)
set(tsan_environment ${environment} TSAN_OPTIONS=halt_on_error=1)
set(plain_suffix "")
set(asan_suffix -asan-ubsan)
set(tsan_suffix -tsan)

# splash_variants(<name> <sources>... [ASAN] [TSAN]): the binaries of a test,
# and in `variants` which were made.
function(splash_variants name)
  cmake_parse_arguments(T "ASAN;TSAN" "" "" ${ARGN})
  set(made plain)
  if(T_ASAN)
    list(APPEND made asan)
  endif()
  if(T_TSAN)
    list(APPEND made tsan)
  endif()
  list(TRANSFORM T_UNPARSED_ARGUMENTS PREPEND ${root}/)
  foreach(variant IN LISTS made)
    set(target ${name}${${variant}_suffix})
    add_executable(${target} ${T_UNPARSED_ARGUMENTS})
    target_include_directories(${target} PRIVATE ${root}/runtime ${root}/dev)
    target_compile_options(${target} PRIVATE ${flags} ${${variant}_flags})
    target_link_options(${target} PRIVATE ${${variant}_flags})
    target_link_libraries(${target} PRIVATE Threads::Threads ${CMAKE_DL_LIBS})
  endforeach()
  set(variants ${made} PARENT_SCOPE)
endfunction()

function(splash_add_test test variant)
  add_test(NAME ${test} COMMAND ${ARGN} WORKING_DIRECTORY ${root})
  set_tests_properties(${test} PROPERTIES ENVIRONMENT "${${variant}_environment}"
                       LABELS ${variant} TIMEOUT 3600)
endfunction()

# splash_test(<name> SOURCES <source>... [ARGS <arg>...] [ASAN] [TSAN])
function(splash_test name)
  cmake_parse_arguments(T "ASAN;TSAN" "" "SOURCES;ARGS" ${ARGN})
  set(sanitizers "")
  if(T_ASAN)
    list(APPEND sanitizers ASAN)
  endif()
  if(T_TSAN)
    list(APPEND sanitizers TSAN)
  endif()
  splash_variants(${name} ${T_SOURCES} ${sanitizers})
  foreach(variant IN LISTS variants)
    set(target ${name}${${variant}_suffix})
    splash_add_test(${target} ${variant} $<TARGET_FILE:${target}> ${T_ARGS})
  endforeach()
endfunction()

set(tests dev/tests/engine)
set(cache_sources
    runtime/engine/KvPool.cpp
    runtime/engine/KvCache.cpp
    runtime/engine/StateCache.cpp
    runtime/engine/Cache.cpp
    runtime/engine/WriteBehind.cpp)
set(backend_control_sources
    runtime/engine/Scheduler.cpp
    runtime/model/DraftContextPlan.cpp
    ${cache_sources}
    runtime/engine/Engine.cpp
    runtime/engine/EngineMemory.cpp
    runtime/engine/PassCommand.cpp
    runtime/engine/WeightResidency.cpp)
set(native_runtime_sources
    ${backend_control_sources}
    runtime/engine/Protocol.cpp
    runtime/engine/NativeRuntime.cpp)
set(governor_sources
    runtime/engine/MemoryGovernor.cpp
    runtime/engine/MemoryLedger.cpp)
set(plan_sources
    runtime/metal/DeviceCapabilities.cpp
    runtime/engine/MemoryPlan.cpp)

splash_test(slot-file ASAN TSAN SOURCES
    runtime/model/SlotFile.cpp runtime/model/SsdReaders.cpp ${tests}/slot_file_test.cpp)
splash_test(kv-slot-format ASAN SOURCES
    runtime/ops/KvSlotFormat.cpp ${tests}/kv_slot_format_test.cpp)
splash_test(kv-page-tier-host ASAN TSAN SOURCES
    runtime/ops/KvSlotFormat.cpp runtime/model/SlotFile.cpp runtime/model/SsdReaders.cpp
    runtime/model/KvCopyRead.cpp ${tests}/kv_page_tier_host_test.cpp)
splash_test(sparse-row-store ASAN TSAN SOURCES
    runtime/model/SparseRowStore.cpp runtime/model/SsdReaders.cpp runtime/model/WeightSource.cpp
    ${tests}/sparse_row_store_test.cpp)
splash_test(ssd-readers ASAN TSAN SOURCES
    runtime/model/SsdReaders.cpp ${tests}/ssd_readers_test.cpp)
splash_test(slot-recycler ASAN TSAN SOURCES
    runtime/model/SlotRecycler.cpp ${tests}/slot_recycler_test.cpp)
splash_test(expert-chunk-layout SOURCES ${tests}/expert_chunk_layout_test.cpp)
splash_test(command-limits SOURCES ${tests}/command_limits_test.cpp)
splash_test(verify-budget SOURCES
    ${tests}/verify_budget_test.cpp runtime/model/VerifyBudget.cpp runtime/model/StepCosts.cpp)
splash_test(lookup-proposals SOURCES
    ${tests}/lookup_proposals_test.cpp runtime/model/LookupProposals.cpp
    ARGS ${tests}/lookup_replay_fixture.txt)
splash_test(cache-directory ASAN TSAN SOURCES
    runtime/engine/CacheDirectory.cpp ${tests}/cache_directory_test.cpp)
splash_test(disk-space ASAN TSAN SOURCES
    runtime/engine/DiskSpace.cpp runtime/engine/CacheDirectory.cpp runtime/model/SlotFile.cpp
    ${tests}/disk_space_test.cpp)
splash_test(legacy-weight-cache SOURCES ${tests}/legacy_weight_cache_test.cpp)
splash_test(weight-source SOURCES ${tests}/weight_source_test.cpp runtime/model/WeightSource.cpp)
splash_test(gguf-file SOURCES
    ${tests}/gguf_file_test.cpp runtime/model/GgufFile.cpp runtime/model/WeightSource.cpp)
splash_test(ane-ffn-calibration ASAN TSAN SOURCES
    runtime/ops/AneFfnCalibration.cpp ${tests}/ane_ffn_calibration_test.cpp)
splash_test(ane-ffn-breaker ASAN SOURCES
    runtime/ops/AneFfnCalibration.cpp ${tests}/ane_ffn_breaker_test.cpp)
splash_test(engine-memory-plan ASAN SOURCES
    ${plan_sources} runtime/engine/StreamedMemoryPlan.cpp ${tests}/engine_memory_plan_test.cpp)
splash_test(kv-page-cache SOURCES
    runtime/engine/KvPool.cpp runtime/engine/KvCache.cpp ${tests}/kv_page_cache_test.cpp)
splash_test(engine-cache ASAN TSAN SOURCES
    ${cache_sources} runtime/engine/MemoryLedger.cpp runtime/model/SlotFile.cpp
    ${tests}/engine_cache_test.cpp)
splash_test(persistent-cache ASAN TSAN SOURCES
    ${cache_sources} runtime/engine/MemoryLedger.cpp runtime/model/SlotFile.cpp
    ${tests}/persistent_cache_test.cpp)
splash_test(draft-context-plan SOURCES
    runtime/model/DraftContextPlan.cpp ${tests}/draft_context_plan_test.cpp)
splash_test(ragged-scheduler ASAN TSAN SOURCES
    runtime/engine/Scheduler.cpp ${tests}/TimingProfile.cpp ${tests}/ragged_scheduler_test.cpp)
splash_test(model-boundary ASAN TSAN SOURCES ${tests}/model_boundary_test.cpp)
splash_test(weight-residency SOURCES
    runtime/engine/WeightResidency.cpp ${tests}/weight_residency_test.cpp)
splash_test(fake-memory ASAN TSAN SOURCES
    ${native_runtime_sources} ${governor_sources} runtime/engine/MemoryControl.cpp
    ${tests}/ProtocolPeer.cpp ${tests}/fake_memory_test.cpp)
splash_test(timing-profile ASAN TSAN SOURCES
    ${backend_control_sources} ${governor_sources}
    ${tests}/TimingProfile.cpp ${tests}/timing_profile_test.cpp)
splash_test(engine ASAN TSAN SOURCES
    ${backend_control_sources} ${governor_sources} runtime/model/SlotFile.cpp
    ${tests}/engine_requests_test.cpp ${tests}/engine_checkpoints_test.cpp
    ${tests}/engine_commands_test.cpp ${tests}/engine_memory_test.cpp
    ${tests}/engine_spill_test.cpp ${tests}/engine_disk_test.cpp
    ${tests}/engine_memory_rules_test.cpp ${tests}/engine_release_property_test.cpp
    ${tests}/TimingProfile.cpp ${tests}/engine_test_main.cpp)
splash_test(elastic-kv-pool ASAN TSAN SOURCES
    runtime/engine/KvPool.cpp ${tests}/elastic_kv_pool_test.cpp)
splash_test(protocol ASAN TSAN SOURCES
    runtime/engine/Protocol.cpp ${tests}/ProtocolPeer.cpp ${tests}/protocol_test.cpp
    ARGS ${tests}/protocol_golden.txt)
splash_test(native-engine-loop ASAN TSAN SOURCES
    ${native_runtime_sources} ${governor_sources} runtime/engine/MemoryControl.cpp
    ${tests}/ProtocolPeer.cpp ${tests}/native_loop_wire_test.cpp
    ${tests}/native_loop_weights_test.cpp ${tests}/native_loop_memory_test.cpp
    ${tests}/native_loop_test_main.cpp)
splash_test(native-fd-transport ASAN TSAN SOURCES
    ${native_runtime_sources} ${governor_sources} runtime/engine/FdTransport.cpp
    ${tests}/metal_stand_in.cpp ${tests}/ProtocolPeer.cpp
    ${tests}/native_fd_transport_test.cpp)
splash_test(runtime-metrics SOURCES
    ${backend_control_sources} ${governor_sources} ${tests}/runtime_metrics_test.cpp)
splash_test(memory-audit ASAN SOURCES
    ${plan_sources} runtime/engine/MemoryAudit.cpp ${tests}/memory_audit_test.cpp)
splash_test(memory-governor SOURCES
    ${plan_sources} ${governor_sources} ${tests}/memory_governor_test.cpp)
splash_test(memory-ledger ASAN SOURCES
    ${plan_sources} ${governor_sources} ${tests}/memory_ledger_test.cpp)
splash_test(runtime-status ASAN SOURCES
    ${plan_sources} runtime/engine/MemoryAudit.cpp runtime/engine/Status.cpp
    ${tests}/runtime_status_test.cpp
    ARGS ${tests}/status_golden.json ${tests}/status_variants_golden.jsonl)
splash_test(json-writer ASAN SOURCES ${tests}/json_writer_test.cpp)
splash_test(q8-paged-kv SOURCES ${tests}/q8_paged_kv_test.cc)

# cache-property's three tests take a third of its time each: the sanitizers
# run them apart, and the plain build runs them all.
splash_variants(cache-property ASAN TSAN
    ${cache_sources} runtime/engine/MemoryLedger.cpp runtime/model/SlotFile.cpp
    ${tests}/cache_property_test.cpp)
splash_add_test(cache-property plain $<TARGET_FILE:cache-property>)
foreach(variant asan tsan)
  set(target cache-property${${variant}_suffix})
  foreach(part runs take take-used)
    splash_add_test(${target}-${part} ${variant} $<TARGET_FILE:${target}> ${part})
  endforeach()
endforeach()

# engine-sim under the sanitizers runs every scenario but two too long for them
# (dev/native.mk, ENGINE_SIM_SANITIZER_SKIPPED); the plain build runs all.
splash_variants(engine-sim ASAN TSAN
    ${native_runtime_sources} ${governor_sources} runtime/engine/MemoryControl.cpp
    ${tests}/ProtocolPeer.cpp ${tests}/TimingProfile.cpp ${tests}/engine_sim_test.cpp)
splash_add_test(engine-sim plain $<TARGET_FILE:engine-sim>)
foreach(variant asan tsan)
  set(target engine-sim${${variant}_suffix})
  splash_add_test(${target} ${variant} ${CMAKE_COMMAND} -DSIM=$<TARGET_FILE:${target}>
                  -P ${CMAKE_CURRENT_SOURCE_DIR}/run_sanitized_sim.cmake)
endforeach()
