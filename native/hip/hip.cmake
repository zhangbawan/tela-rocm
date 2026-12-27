# tela-rocm (new file): ROCm/HIP build of tela for AMD RDNA4 (gfx1201, RX 9070 series).
#
# Entered from the top of native/CMakeLists.txt when -DTELA_HIP=ON; the CUDA build below it is skipped.
# Same targets and sources as the CUDA build, except:
#   * every .cu file is compiled as HIP, with native/hip/include first on the include path so the CUDA
#     headers resolve to the HIP mapping (tela_hip/runtime.h);
#   * NVFP4 Blackwell kernels (*_120a.cu) are not built (no AMD equivalent), nor the Turing (sm_75) fallbacks
#     int8_sm75.cu / blas_sm75.cu, which only the CUDA paths call;
#   * blas.cpp (cuBLASLt) is replaced by hip/src/blas_hip.cu (hipBLASLt + hipBLAS fallback);
#   * CUB (SeedVR2's colour fix) resolves to hipCUB through hip/include/cub/;
#   * CUTLASS paths in int8.cu / convolve.cu take their TELA_HIP branches;
#   * no tela / tela_w4a4 shared libraries, no codec_gazer and no tela-bench (NVML).

if(NOT DEFINED CMAKE_HIP_ARCHITECTURES)
  if(DEFINED ENV{TELA_HIP_ARCH} AND NOT "$ENV{TELA_HIP_ARCH}" STREQUAL "")
    set(CMAKE_HIP_ARCHITECTURES "$ENV{TELA_HIP_ARCH}")
  else()
    set(CMAKE_HIP_ARCHITECTURES gfx1201)
  endif()
endif()
foreach(_tela_arch IN LISTS CMAKE_HIP_ARCHITECTURES)
  if(_tela_arch MATCHES "^gfx11")
    add_compile_definitions(TELA_HIP_GFX11=1)
  elseif(_tela_arch MATCHES "^gfx12")
    add_compile_definitions(TELA_HIP_GFX12=1)
  endif()
endforeach()
if(NOT DEFINED ROCM_PATH)
  if(DEFINED ENV{HIP_PATH})
    file(TO_CMAKE_PATH "$ENV{HIP_PATH}" ROCM_PATH)
  elseif(DEFINED ENV{ROCM_PATH})
    file(TO_CMAKE_PATH "$ENV{ROCM_PATH}" ROCM_PATH)
  endif()
endif()
if(ROCM_PATH)
  list(APPEND CMAKE_PREFIX_PATH "${ROCM_PATH}")
endif()

# utf8proc (the tokenizer's Unicode tables) is C; build it with the clang next to clang++.
if(NOT DEFINED CMAKE_C_COMPILER AND CMAKE_CXX_COMPILER MATCHES "clang\\+\\+(\\.exe)?$")
  string(REGEX REPLACE "clang\\+\\+(\\.exe)?$" "clang\\1" CMAKE_C_COMPILER "${CMAKE_CXX_COMPILER}")
endif()

project(tela LANGUAGES C CXX HIP)

option(TELA_TESTS "Build the tests" ON)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_HIP_STANDARD 20)
set(CMAKE_HIP_STANDARD_REQUIRED ON)
set(CMAKE_HIP_EXTENSIONS OFF)
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

find_package(hip REQUIRED CONFIG)
find_package(hipblas REQUIRED CONFIG)
find_package(hipblaslt REQUIRED CONFIG)
find_package(hipcub REQUIRED CONFIG)
find_package(Threads REQUIRED)

set(TELA_HIP_INCLUDE "${PROJECT_SOURCE_DIR}/hip/include")
add_compile_definitions(TELA_HIP=1 __HIP_PLATFORM_AMD__=1)
include_directories(BEFORE SYSTEM "${TELA_HIP_INCLUDE}")
if(WIN32)
  add_compile_definitions(_CRT_SECURE_NO_WARNINGS NOMINMAX WIN32_LEAN_AND_MEAN)
endif()
# RDNA wave32: a CUDA warp maps 1:1 onto an AMD wave (tela's kernels assume 32 lanes throughout).
# (wave32 is the RDNA default; tela_hip/runtime.h #errors if a build ever targets wave64.)
add_compile_options("-Wno-unused-result" "-Wno-unused-value"
                    "$<$<COMPILE_LANGUAGE:HIP>:-Wno-ignored-attributes>"
                    "$<$<COMPILE_LANGUAGE:HIP>:-Wno-pass-failed>")

# Compile every .cu as HIP.
function(tela_hip_sources)
  foreach(_src IN LISTS ARGN)
    if(_src MATCHES "\\.cu$")
      set_source_files_properties(${_src} PROPERTIES LANGUAGE HIP)
    endif()
  endforeach()
endfunction()

function(tela_library name)
  file(GLOB_RECURSE _sources CONFIGURE_DEPENDS ${ARGN})
  tela_hip_sources(${_sources})
  add_library(${name} STATIC ${_sources})
endfunction()

add_library(tela_utf8proc STATIC third_party/utf8proc/utf8proc.c)
target_include_directories(tela_utf8proc SYSTEM PUBLIC ${PROJECT_SOURCE_DIR}/third_party)
target_compile_definitions(tela_utf8proc PUBLIC UTF8PROC_STATIC)
target_compile_options(tela_utf8proc PRIVATE -w)

add_library(tela_seppia_text STATIC
  third_party/seppia_text/text/unicode.cpp
  third_party/seppia_text/text/pretokenize.cpp
  third_party/seppia_text/seppia_pretokenize_bridge.cpp
)
target_include_directories(tela_seppia_text
  PUBLIC ${PROJECT_SOURCE_DIR}/third_party/seppia_text/include
  PRIVATE ${PROJECT_SOURCE_DIR}/third_party/seppia_text
)
target_link_libraries(tela_seppia_text PRIVATE tela_utf8proc)

add_library(tela_os_host STATIC
  src/core/os/cpu.cpp
  src/core/os/proc.cpp
  src/core/os/term.cpp
  src/core/parse.cpp
)
target_include_directories(tela_os_host PUBLIC src include)
target_link_libraries(tela_os_host PUBLIC Threads::Threads)
if(UNIX)
  target_link_libraries(tela_os_host PRIVATE ${CMAKE_DL_LIBS})
elseif(WIN32)
  target_link_libraries(tela_os_host PRIVATE shell32)
endif()

add_library(tela_text STATIC
  src/text/bpe.cpp
  src/text/tokenizer.cpp
  src/text/tokenizer_json.cpp
  src/text/tokenizer_sp.cpp
)
target_include_directories(tela_text PUBLIC src)
target_include_directories(tela_text SYSTEM PRIVATE third_party)
target_link_libraries(tela_text PUBLIC tela_os_host tela_seppia_text PRIVATE tela_utf8proc)

add_library(tela_admission_host STATIC src/core/admission.cpp src/core/capacity_host.cpp)
target_include_directories(tela_admission_host PUBLIC src include)

add_library(tela_memory_plan_host STATIC src/gpu/memory_plan.cpp)
target_include_directories(tela_memory_plan_host PUBLIC src include)
target_link_libraries(tela_memory_plan_host PUBLIC tela_admission_host)

add_library(tela_core STATIC
  src/core/arena.cpp
  src/core/capacity.cpp
  src/core/check.cpp
  src/core/fetch.cpp
  src/core/heap.cpp
  src/core/log.cpp
  src/core/os/fs.cpp
  src/core/os/iommu.cpp
  src/core/os/mem.cpp
  src/core/os/nvml.cpp
  src/core/perf.cpp
  src/core/pinned_uploader.cpp
  src/core/ring.cpp
  src/core/safetensors.cpp
  src/core/spill_file.cpp
  # vram.cpp: cudaMemGetInfo net of other processes' VRAM (D3DKMT segment statistics on Windows).
  ${PROJECT_SOURCE_DIR}/hip/src/vram.cpp
)
target_include_directories(tela_core PUBLIC src include)
target_include_directories(tela_core SYSTEM PRIVATE third_party)
target_link_libraries(tela_core PUBLIC tela_os_host tela_admission_host hip::host)
if(UNIX)
  target_link_libraries(tela_core PRIVATE ${CMAKE_DL_LIBS})
elseif(WIN32)
  target_link_libraries(tela_core PUBLIC gdi32 shell32)
endif()

# l2.cu reports the build's GPU targets (TELA_CUDA_ARCHITECTURES_STR) in its startup diagnostics.
list(JOIN CMAKE_HIP_ARCHITECTURES "," _tela_hip_archs_str)
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/generated/tela_cuda_archs.h"
     CONTENT "#pragma once\n#define TELA_CUDA_ARCHITECTURES_STR \"@_tela_hip_archs_str@\"\n"
     @ONLY)

file(GLOB_RECURSE _tela_kernel_sources CONFIGURE_DEPENDS src/kernels/*.cpp src/kernels/*.cu)
list(FILTER _tela_kernel_sources EXCLUDE REGEX "(^|/)w4a4_c\\.cu$")
list(FILTER _tela_kernel_sources EXCLUDE REGEX "_120a\\.cu$")
list(FILTER _tela_kernel_sources EXCLUDE REGEX "(^|/)kernels/linear/(int8|blas)_sm75\\.cu$")
list(FILTER _tela_kernel_sources EXCLUDE REGEX "(^|/)kernels/linear/blas\\.cpp$")
list(APPEND _tela_kernel_sources "${PROJECT_SOURCE_DIR}/hip/src/blas_hip.cu")
tela_hip_sources(${_tela_kernel_sources})
add_library(tela_kernels STATIC ${_tela_kernel_sources})
target_link_libraries(tela_kernels PUBLIC tela_core roc::hipblaslt roc::hipblas)
target_include_directories(tela_kernels PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/generated")

add_library(tela_gpu STATIC src/gpu/profile.cpp)
target_link_libraries(tela_gpu PUBLIC tela_memory_plan_host tela_kernels)

tela_library(tela_plan src/plan/*.cpp src/plan/*.cu)
target_link_libraries(tela_plan PUBLIC tela_kernels)

tela_library(tela_lora src/lora/*.cpp src/lora/*.cu)
target_link_libraries(tela_lora PUBLIC tela_kernels)
target_include_directories(tela_lora SYSTEM PRIVATE third_party)

add_library(tela_nn STATIC src/nn/norm.cpp src/nn/linear.cpp src/nn/mlp.cpp)
target_link_libraries(tela_nn PUBLIC tela_kernels tela_lora)

# Static libraries with listed sources, every .cu compiled as HIP.
function(tela_hip_library name)
  tela_hip_sources(${ARGN})
  add_library(${name} STATIC ${ARGN})
endfunction()

tela_hip_library(tela_common
  src/models/common/blob_store.cpp
  src/models/common/dial.cpp
  src/models/common/graph.cpp
  src/models/common/horizon_basis.cu
  src/models/common/liteca.cpp
  src/models/common/liteca.cu
  src/models/common/plato_key.cpp
  src/models/common/sampler.cu
  src/models/common/guidance.cu
  src/models/common/spectral.cpp
  src/models/common/spectral_kernels.cu
  src/models/common/quantize.cpp
  src/models/common/hessian.cu
  src/models/common/fit.cpp
  src/models/common/tile.cpp
  src/models/common/resample.cpp
)
target_link_libraries(tela_common PUBLIC tela_nn tela_gpu tela_plan tela_text)
target_include_directories(tela_common SYSTEM PRIVATE third_party)
target_compile_definitions(tela_common PRIVATE TELA_ASSETS_DIR="${PROJECT_SOURCE_DIR}/assets")

add_library(tela_engine_util STATIC
  src/engine/options.cpp
  src/engine/banner.cpp
  src/engine/media.cpp
  src/engine/media/png.cpp
  src/engine/media/stream.cpp
  src/engine/inpaint.cpp
)
target_link_libraries(tela_engine_util PUBLIC tela_common)
target_include_directories(tela_engine_util SYSTEM PRIVATE third_party)
target_compile_definitions(tela_engine_util PRIVATE TELA_STATIC TELA_ASSETS_DIR="${PROJECT_SOURCE_DIR}/assets")

tela_hip_library(tela_h3_dit
  src/models/h3/adaln_prune.cpp
  src/models/h3/controlnet.cpp
  src/models/h3/layout.cpp
  src/models/h3/lora_policy.cpp
  src/models/h3/ref_lora.cpp
  src/models/h3/step_head.cpp
  src/models/h3/dit.cpp
  src/models/h3/dit_branch.cpp
  src/models/h3/dit_graph.cpp
  src/models/h3/dit_liteca.cpp
  src/models/h3/dit_quantize.cpp
  src/models/h3/dit_weights.cpp
  src/models/h3/dit_sampler.cpp
  src/models/h3/dit_spectral.cpp
  src/models/h3/dit_windowed.cpp
  src/models/h3/dwd_head.cpp
  src/models/h3/refmod.cpp
  src/models/h3/kernels/dit_embed.cu
  src/models/h3/kernels/liteca_gate.cu
  src/models/h3/kernels/dwd_kernels.cu
)
target_link_libraries(tela_h3_dit PUBLIC tela_common)
target_include_directories(tela_h3_dit SYSTEM PRIVATE third_party)

tela_hip_library(tela_h3_video_vae
  src/models/h3/video_vae.cpp
  src/models/h3/video_vae_encode.cpp
  src/models/h3/image_vae.cpp
  src/models/h3/tae.cpp
  src/models/h3/kernels/video_vae_attn.cu
  src/models/h3/kernels/video_vae_patch.cu
  src/models/h3/kernels/video_vae_quant.cu
  src/models/h3/kernels/video_vae_w4a4.cu
  src/models/h3/kernels/image_vae_kernels.cu
  src/models/h3/kernels/tae.cu
)
target_link_libraries(tela_h3_video_vae PUBLIC tela_common)

tela_hip_library(tela_h3_audio_vae
  src/models/h3/audio_vae.cpp
  src/models/h3/audio_vae_weights.cpp
  src/models/h3/kernels/audio_vae_kernels.cu
)
target_link_libraries(tela_h3_audio_vae PUBLIC tela_common)

tela_hip_library(tela_h3_latent_upscaler
  src/models/h3/latent_upscaler.cpp
  src/models/h3/kernels/latent_upscaler_kernels.cu
)
target_link_libraries(tela_h3_latent_upscaler PUBLIC tela_common)

tela_hip_library(tela_qwen3vl
  src/models/qwen3vl/qwen3vl.cpp
  src/models/qwen3vl/weights.cpp
  src/models/qwen3vl/tokens.cpp
  src/models/qwen3vl/kernels/ops.cu
)
target_link_libraries(tela_qwen3vl PUBLIC tela_common)
target_include_directories(tela_qwen3vl SYSTEM PRIVATE third_party)

tela_hip_library(tela_wan_vae
  src/models/wan_vae/weights.cpp
  src/models/wan_vae/encode.cpp
  src/models/wan_vae/lightvae_decode.cpp
  src/models/wan_vae/kernels/ops.cu
)
target_link_libraries(tela_wan_vae PUBLIC tela_common)

tela_hip_library(tela_seedvr2
  src/models/seedvr2/options.cpp
  src/models/seedvr2/window.cpp
  src/models/seedvr2/dit_weights.cpp
  src/models/seedvr2/dit.cpp
  src/models/seedvr2/vae.cpp
  src/models/seedvr2/vae_weights.cpp
  src/models/seedvr2/pipeline.cpp
  src/models/seedvr2/kernels/ops.cu
  src/models/seedvr2/kernels/vae_ops.cu
  src/models/seedvr2/kernels/color_fix.cu
)
target_link_libraries(tela_seedvr2 PUBLIC tela_engine_util hip::hipcub)
target_include_directories(tela_seedvr2 SYSTEM PRIVATE third_party)
target_compile_definitions(tela_seedvr2 PRIVATE TELA_STATIC)

tela_hip_library(tela_relayvsr
  src/models/relayvsr/options.cpp
  src/models/relayvsr/schedule.cpp
  src/models/relayvsr/dit_weights.cpp
  src/models/relayvsr/dit.cpp
  src/models/relayvsr/flash_vae.cpp
  src/models/relayvsr/pipeline.cpp
  src/models/relayvsr/kernels/ops.cu
)
target_link_libraries(tela_relayvsr PUBLIC tela_engine_util)
target_include_directories(tela_relayvsr SYSTEM PRIVATE third_party)
target_compile_definitions(tela_relayvsr PRIVATE TELA_STATIC)

tela_hip_library(tela_ideogram4
  src/models/ideogram4/options.cpp
  src/models/ideogram4/lora_policy.cpp
  src/models/ideogram4/snapback.cpp
  src/models/ideogram4/vae.cpp
  src/models/ideogram4/dit_weights.cpp
  src/models/ideogram4/dit.cpp
  src/models/ideogram4/pipeline.cpp
  src/models/ideogram4/kernels/ops.cu
  src/models/ideogram4/kernels/attn_d256.cu
)
target_link_libraries(tela_ideogram4 PUBLIC tela_qwen3vl tela_engine_util)
target_include_directories(tela_ideogram4 SYSTEM PRIVATE third_party)
target_compile_definitions(tela_ideogram4 PRIVATE TELA_STATIC TELA_ASSETS_DIR="${PROJECT_SOURCE_DIR}/assets")

# No codec_gazer (patched FFmpeg) on this build: the pipeline takes its plain ffmpeg path.
add_library(tela_h3_pipeline STATIC
  src/models/h3/av_latent.cpp
  src/models/h3/options.cpp
  src/models/h3/geometry.cpp
  src/models/h3/pack.cpp
  src/models/h3/request.cpp
  src/models/h3/cache.cpp
  src/models/h3/codecs.cpp
  src/models/h3/codecopsd.cpp
  src/models/h3/decode_latents.cpp
  src/models/h3/prompt_format.cpp
  src/models/h3/refmod_build.cpp
  src/models/h3/pipeline.cpp
  src/models/h3/pipeline/encode.cpp
  src/models/h3/pipeline/inpaint.cpp
  src/models/h3/pipeline/upscale.cpp
)
target_link_libraries(tela_h3_pipeline PUBLIC tela_h3_dit tela_h3_video_vae tela_h3_audio_vae tela_h3_latent_upscaler
                                              tela_qwen3vl tela_engine_util)
target_include_directories(tela_h3_pipeline SYSTEM PRIVATE third_party)
target_compile_definitions(tela_h3_pipeline PRIVATE TELA_STATIC TELA_ASSETS_DIR="${PROJECT_SOURCE_DIR}/assets")

add_library(tela_engine_core_obj OBJECT src/engine/engine.cpp)
target_link_libraries(tela_engine_core_obj PUBLIC tela_engine_util)
target_compile_definitions(tela_engine_core_obj PRIVATE TELA_STATIC)

add_library(tela_engine_core STATIC $<TARGET_OBJECTS:tela_engine_core_obj> src/engine/c_api.cpp)
target_link_libraries(tela_engine_core PUBLIC tela_engine_util)
target_compile_definitions(tela_engine_core PUBLIC TELA_STATIC)

add_library(tela_engine_deps INTERFACE)
target_link_libraries(tela_engine_deps INTERFACE tela_h3_pipeline tela_seedvr2 tela_relayvsr tela_ideogram4 tela_engine_util)

add_library(tela_engine STATIC $<TARGET_OBJECTS:tela_engine_core_obj> src/engine/registry.cpp src/engine/c_api.cpp)
target_link_libraries(tela_engine PUBLIC tela_engine_deps)
target_compile_definitions(tela_engine PUBLIC TELA_STATIC)

add_library(tela_httplib INTERFACE)
target_include_directories(tela_httplib SYSTEM INTERFACE ${PROJECT_SOURCE_DIR}/third_party/cpp-httplib)
target_link_libraries(tela_httplib INTERFACE Threads::Threads)
if(WIN32)
  target_link_libraries(tela_httplib INTERFACE ws2_32 crypt32)
endif()
add_library(httplib::httplib ALIAS tela_httplib)

# serve/studio.cpp and studio_*.cpp are tela studio: its /studio/* routes, hub and store.
add_library(tela_cli_support STATIC
  apps/tela/decode.cpp
  apps/tela/render_spec.cpp
  apps/tela/shots.cpp
  apps/tela/pull.cpp
  apps/tela/serve/jobs.cpp
  apps/tela/serve/routes.cpp
  apps/tela/serve/http.cpp
  apps/tela/serve/preview.cpp
  apps/tela/preview.cpp
  apps/tela/serve/studio.cpp
  apps/tela/studio_hub.cpp
  apps/tela/studio_store.cpp
)
target_include_directories(tela_cli_support PUBLIC ${PROJECT_SOURCE_DIR}/apps/tela)
target_include_directories(tela_cli_support SYSTEM PUBLIC ${PROJECT_SOURCE_DIR}/third_party)
target_link_libraries(tela_cli_support PUBLIC tela_engine httplib::httplib)

# hip/src/launch_profiler.cpp replaces hipLaunchKernel (TELA_HIP_PROFILE=<file>); it must be an object of the
# executable itself so the linker takes it ahead of amdhip64's import library.
add_executable(tela-cli
  apps/tela/main.cpp
  apps/tela/render.cpp
  apps/tela/quantize.cpp
  apps/tela/refmod.cpp
  hip/src/launch_profiler.cpp
)
set_target_properties(tela-cli PROPERTIES OUTPUT_NAME tela)
target_link_libraries(tela-cli PRIVATE tela_cli_support)
if(WIN32)
  target_sources(tela-cli PRIVATE apps/tela/tela.manifest)  # UTF-8 code page, long paths
endif()

# The studio page, embedded in tela.exe as byte arrays (generated/studio_assets.h).
set(_studio_assets ${PROJECT_SOURCE_DIR}/apps/tela/studio/index.html ${PROJECT_SOURCE_DIR}/apps/tela/studio/studio.css
                   ${PROJECT_SOURCE_DIR}/apps/tela/studio/studio.js)
set(_studio_header ${CMAKE_BINARY_DIR}/generated/studio_assets.h)
add_custom_command(OUTPUT ${_studio_header}
  COMMAND ${CMAKE_COMMAND} -DOUT=${_studio_header} "-DASSETS=${_studio_assets}" -P ${PROJECT_SOURCE_DIR}/cmake/embed_assets.cmake
  DEPENDS ${_studio_assets} ${PROJECT_SOURCE_DIR}/cmake/embed_assets.cmake
  COMMENT "Embedding the studio page" VERBATIM)
add_custom_target(studio_assets DEPENDS ${_studio_header})
set_source_files_properties(apps/tela/serve/studio.cpp PROPERTIES
  OBJECT_DEPENDS ${_studio_header} INCLUDE_DIRECTORIES ${CMAKE_BINARY_DIR}/generated)

add_executable(tela-validate apps/validate/main.cpp)
target_link_libraries(tela-validate PRIVATE tela_engine)

if(TELA_TESTS)
  enable_testing()
  add_library(tela_test_support INTERFACE)
  target_include_directories(tela_test_support INTERFACE
    ${PROJECT_SOURCE_DIR}/tests ${PROJECT_SOURCE_DIR}/apps/tela ${PROJECT_SOURCE_DIR}/apps/bench)
  target_include_directories(tela_test_support SYSTEM INTERFACE ${PROJECT_SOURCE_DIR}/third_party)
  target_link_libraries(tela_test_support INTERFACE tela_gpu)

  tela_hip_sources(tests/common/test_kernels.cu)
  add_library(test_common_kernels STATIC tests/common/test_kernels.cu)
  target_link_libraries(test_common_kernels PUBLIC tela_test_support tela_core)

  function(tela_add_test label name rel_src)
    set(_full_src "${PROJECT_SOURCE_DIR}/${rel_src}")
    if(NOT EXISTS "${_full_src}")
      message(FATAL_ERROR "Missing test source: ${_full_src}")
    endif()
    tela_hip_sources(${_full_src})
    add_executable(test_${name} "${_full_src}")
    target_link_libraries(test_${name} PRIVATE tela_test_support ${ARGN})
    add_test(NAME ${name} COMMAND test_${name})
    set_tests_properties(${name} PROPERTIES LABELS "${label}" SKIP_RETURN_CODE 77)
    if(label STREQUAL "l0" OR label STREQUAL "l1")
      set_tests_properties(${name} PROPERTIES RESOURCE_LOCK gpu)
    endif()
  endfunction()

  # CPU tests: the CUDA build's list, without the ones that need the tela / tela_w4a4 shared libraries
  # (kernels_w4a4_c, c_abi_concurrency, c_abi_smoke, abi_exports), which this build does not make.
  # tokenizer_cpu_topology_cgroup skips its tela.dll unload check for the same reason.
  tela_add_test(cpu audio_vae_resample tests/cpu/models/audio_vae_resample.cpp tela_h3_audio_vae)
  tela_add_test(cpu bench_samples tests/cpu/cli/bench_samples.cpp)
  tela_add_test(cpu cli_combinations tests/cpu/cli/cli_combinations.cpp tela_cli_support)
  add_dependencies(test_cli_combinations tela-cli)
  tela_add_test(cpu concurrency tests/cpu/core/concurrency.cpp tela_cli_support)
  tela_add_test(cpu core_admission tests/cpu/core/admission.cpp tela_core)
  tela_add_test(cpu core_arena tests/cpu/core/core_arena.cpp tela_core)
  tela_add_test(cpu core_bf16 tests/cpu/core/core_bf16.cpp tela_core)
  tela_add_test(cpu core_duty tests/cpu/core/core_duty.cpp tela_core)
  tela_add_test(cpu core_fetch tests/cpu/core/core_fetch.cpp tela_core)
  tela_add_test(cpu core_log tests/cpu/core/core_log.cpp tela_core)
  tela_add_test(cpu core_oom_report tests/cpu/core/core_oom_report.cpp tela_core)
  tela_add_test(cpu core_os tests/cpu/core/core_os.cpp tela_core)
  tela_add_test(cpu os_cpu_topology tests/cpu/core/os_cpu_topology.cpp tela_core)
  tela_add_test(cpu nvml_fault tests/cpu/core/nvml_fault.cpp tela_core)
  tela_add_test(cpu pinned_reserved_ledger tests/cpu/core/pinned_reserved_ledger.cpp tela_core tela_gpu)
  tela_add_test(cpu wsl2_wddm_matrix tests/cpu/gpu/wsl2_wddm_matrix.cpp tela_gpu tela_memory_plan_host)
  tela_add_test(cpu host_budget_matrix tests/cpu/gpu/host_budget_matrix.cpp tela_core)
  tela_add_test(cpu core_perf tests/cpu/core/core_perf.cpp tela_core)
  tela_add_test(cpu fastpath_contracts tests/cpu/engine/fastpath_contracts.cpp tela_cli_support)
  tela_add_test(cpu core_safetensors tests/cpu/core/core_safetensors.cpp tela_core)
  tela_add_test(cpu engine_banner tests/cpu/engine/engine_banner.cpp tela_engine_util)
  tela_add_test(cpu engine_cache tests/cpu/engine/engine_cache.cpp tela_engine)
  tela_add_test(cpu engine_codecopsd tests/cpu/engine/engine_codecopsd.cpp tela_engine)
  tela_add_test(cpu engine_failfast_guards tests/cpu/cli/engine_failfast_guards.cpp tela_engine)
  add_dependencies(test_engine_failfast_guards tela-cli)
  tela_add_test(cpu engine_geometry tests/cpu/engine/engine_geometry.cpp tela_engine)
  tela_add_test(cpu engine_inpaint tests/cpu/engine/engine_inpaint.cpp tela_engine)
  tela_add_test(cpu h3_av_latent tests/cpu/models/h3_av_latent.cpp tela_cli_support)
  add_dependencies(test_h3_av_latent tela-cli)
  tela_add_test(cpu engine_interactions tests/cpu/engine/engine_interactions.cpp tela_cli_support)
  tela_add_test(cpu engine_media tests/cpu/engine/engine_media.cpp tela_engine_util)
  tela_add_test(cpu remux_long_pcm_trim_and_sink_fsm tests/cpu/engine/remux_long_pcm_trim_and_sink_fsm.cpp tela_engine_util)
  tela_add_test(cpu host_ram_guard tests/cpu/core/host_ram_guard.cpp tela_engine_util)
  tela_add_test(cpu streaming_video_io tests/cpu/engine/streaming_video_io.cpp tela_cli_support)
  tela_add_test(cpu engine_modalities_samplers tests/cpu/engine/engine_modalities_samplers.cpp tela_engine)
  tela_add_test(cpu sampler_oracle tests/cpu/sampler/sampler_oracle.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu engine_options tests/cpu/engine/engine_options.cpp tela_cli_support)
  add_dependencies(test_engine_options tela-cli)
  tela_add_test(cpu engine_output_name tests/cpu/cli/engine_output_name.cpp tela_cli_support)
  tela_add_test(cpu engine_pack tests/cpu/engine/engine_pack.cpp tela_engine)
  tela_add_test(cpu engine_preview tests/cpu/cli/engine_preview.cpp tela_cli_support)
  tela_add_test(cpu engine_registry tests/cpu/engine/engine_registry.cpp tela_engine)
  tela_add_test(cpu engine_request tests/cpu/engine/engine_request.cpp tela_engine)
  tela_add_test(cpu engine_serve tests/cpu/serve/engine_serve.cpp tela_cli_support)
  tela_add_test(cpu serve_routes_model_and_virtual_clock tests/cpu/serve/serve_routes_model_and_virtual_clock.cpp tela_cli_support)
  tela_add_test(cpu multirequest_media_matrix tests/cpu/serve/multirequest_media_matrix.cpp tela_cli_support)
  tela_add_test(cpu dispatch_matrix tests/cpu/nn/dispatch_matrix.cpp tela_nn tela_gpu)
  tela_add_test(cpu serve_auth tests/cpu/serve/serve_auth.cpp tela_cli_support)
  add_dependencies(test_serve_auth tela-cli)
  tela_add_test(cpu engine_switch_cpu tests/cpu/engine/engine_switch_cpu.cpp tela_engine_util)
  tela_add_test(cpu studio_hub tests/cpu/serve/studio_hub.cpp tela_cli_support)
  tela_add_test(cpu studio_store tests/cpu/serve/studio_store.cpp tela_cli_support)
  tela_add_test(cpu studio_serve tests/cpu/serve/studio_serve.cpp tela_cli_support)
  tela_add_test(cpu gpu_pick tests/cpu/gpu/gpu_pick.cpp tela_gpu tela_engine)
  tela_add_test(cpu kernels_linear_int4_hsvd tests/cpu/kernels/kernels_linear_int4_hsvd.cpp tela_kernels)
  tela_add_test(cpu kernels_nvfp4_format tests/cpu/kernels/kernels_nvfp4_format.cpp tela_kernels tela_engine)
  tela_add_test(cpu spectral_trace tests/cpu/sampler/spectral_trace.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu layout_regroup tests/cpu/models/layout_regroup.cpp tela_h3_dit)
  tela_add_test(cpu liteca_basis tests/cpu/sampler/liteca_basis.cpp tela_common)
  tela_add_test(cpu liteca_solver tests/cpu/sampler/liteca_solver.cpp tela_common)
  tela_add_test(cpu liteca_forecast tests/cpu/sampler/liteca_forecast.cpp tela_common)
  tela_add_test(cpu liteca_compat_guards tests/cpu/sampler/liteca_compat_guards.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu lora_universal tests/cpu/lora/lora_universal.cpp tela_lora tela_h3_dit)
  tela_add_test(cpu model_anyflow2 tests/cpu/models/model_anyflow2.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu model_blob_store tests/cpu/models/model_blob_store.cpp tela_common tela_h3_pipeline)
  tela_add_test(cpu model_controlnet tests/cpu/models/model_controlnet.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu controlnet_plan tests/cpu/models/controlnet_plan.cpp tela_h3_dit tela_memory_plan_host)
  tela_add_test(cpu model_dial tests/cpu/models/model_dial.cpp tela_h3_dit tela_cli_support)
  tela_add_test(cpu cli_pull tests/cpu/cli/cli_pull.cpp tela_cli_support)
  tela_add_test(cpu model_modulation tests/cpu/models/model_modulation.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu h3_prefix_noise_aug tests/cpu/models/h3_prefix_noise_aug.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu model_nvfp4_cache tests/cpu/models/model_nvfp4_cache.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu model_pdd tests/cpu/models/model_pdd.cpp tela_h3_dit tela_engine tela_qwen3vl)
  tela_add_test(cpu model_pih3_adapter tests/cpu/lora/model_pih3_adapter.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu model_refmod tests/cpu/models/model_refmod.cpp tela_h3_dit tela_engine)
  tela_add_test(cpu model_w4a4_checkpoint tests/cpu/models/model_w4a4_checkpoint.cpp tela_h3_dit)
  tela_add_test(cpu h3_unpruned_adaln tests/cpu/models/h3_unpruned_adaln.cpp tela_h3_dit)
  set_tests_properties(h3_unpruned_adaln PROPERTIES TIMEOUT 180)
  tela_add_test(cpu plan_make tests/cpu/gpu/plan_make.cpp tela_plan tela_engine)
  tela_add_test(cpu plato_key tests/cpu/models/plato_key.cpp tela_common tela_qwen3vl tela_engine)
  tela_add_test(cpu text_encoder_nvfp4 tests/cpu/text/text_encoder_nvfp4.cpp tela_qwen3vl tela_engine)
  tela_add_test(cpu text_encoder_tokenizer tests/cpu/text/text_encoder_tokenizer.cpp tela_h3_pipeline tela_qwen3vl)
  tela_add_test(cpu text_encoder_tokens tests/cpu/text/text_encoder_tokens.cpp tela_h3_pipeline tela_qwen3vl)
  tela_add_test(cpu text_encoder_w4a8 tests/cpu/text/text_encoder_w4a8.cpp tela_qwen3vl tela_engine)
  tela_add_test(cpu vae_fit tests/cpu/models/vae_fit.cpp tela_h3_video_vae)
  tela_add_test(cpu tile_split1d_bounds_and_unity tests/cpu/models/tile_split1d_bounds_and_unity.cpp tela_common)
  tela_add_test(cpu vae_image tests/cpu/models/vae_image.cpp tela_h3_video_vae tela_cli_support)
  tela_add_test(cpu h3_preview_tae tests/cpu/models/h3_preview_tae.cpp tela_h3_video_vae tela_h3_pipeline tela_engine tela_cli_support)
  tela_add_test(cpu vram_pick tests/cpu/gpu/vram_pick.cpp tela_memory_plan_host tela_core)
  tela_add_test(cpu planner_properties tests/cpu/gpu/planner_properties.cpp tela_memory_plan_host)
  tela_add_test(cpu spill_file_lifecycle_and_stale_sweep tests/cpu/core/spill_file.cpp tela_core)
  tela_add_test(cpu spill_borrow_complement tests/cpu/gpu/spill_borrow_complement.cpp tela_h3_dit)
  tela_add_test(cpu safetensors_prefix_filter tests/cpu/core/safetensors_prefix_filter.cpp tela_core)
  tela_add_test(cpu tokenizer_gemma tests/cpu/text/tokenizer_gemma.cpp tela_text)
  tela_add_test(cpu tokenizer_encode_pool_threads_matrix tests/cpu/text/tokenizer_encode_pool_threads_matrix.cpp tela_text)
  tela_add_test(cpu tokenizer_sp_parallel_oracle tests/cpu/text/tokenizer_sp_parallel_oracle.cpp tela_text)
  tela_add_test(cpu tokenizer_encode_pool_tsan_torture tests/cpu/text/tokenizer_encode_pool_tsan_torture.cpp tela_text)
  tela_add_test(cpu tokenizer_cpu_topology_cgroup tests/cpu/text/tokenizer_cpu_topology_cgroup.cpp tela_text tela_core)
  tela_add_test(cpu regressions_v0518 tests/cpu/models/regressions_v0518.cpp tela_qwen3vl tela_cli_support)
  add_dependencies(test_regressions_v0518 tela-cli)
  tela_add_test(cpu convrot_quant_ssot tests/cpu/kernels/convrot_quant_ssot.cpp tela_common)
  tela_add_test(cpu seedvr2_probe_and_validation tests/cpu/models/seedvr2_probe_and_validation.cpp tela_seedvr2)
  tela_add_test(cpu seedvr2_window_and_chunk tests/cpu/models/seedvr2_window_and_chunk.cpp tela_seedvr2)
  tela_add_test(cpu relayvsr_probe_and_validation tests/cpu/models/relayvsr_probe_and_validation.cpp tela_relayvsr)
  tela_add_test(cpu relayvsr_schedule_and_rope tests/cpu/models/relayvsr_schedule_and_rope.cpp tela_relayvsr)
  tela_add_test(cpu upscaler_cli_and_policy tests/cpu/cli/upscaler_cli_and_policy.cpp tela_cli_support)
  tela_add_test(cpu residency tests/cpu/gpu/residency.cpp tela_memory_plan_host tela_core)
  tela_add_test(cpu release_matrix tests/cpu/engine/release_matrix.cpp tela_engine tela_ideogram4 tela_seedvr2 tela_relayvsr tela_qwen3vl)
  tela_add_test(cpu health_residency tests/cpu/serve/health_residency.cpp tela_cli_support)
  tela_add_test(cpu latent_upscaler_cpu tests/cpu/models/latent_upscaler_cpu.cpp tela_cli_support)
  tela_add_test(cpu ideogram4_cpu tests/cpu/models/ideogram4_cpu.cpp tela_ideogram4)
  tela_add_test(cpu stack_headroom tests/cpu/cli/stack_headroom.cpp tela_cli_support)
  tela_add_test(cpu fuzz_corpus_replay tests/fuzz/fuzz_corpus_replay.cpp tela_cli_support tela_h3_audio_vae)
  target_compile_definitions(test_fuzz_corpus_replay PRIVATE TELA_FUZZ_CORPUS_DIR="${PROJECT_SOURCE_DIR}/tests/fuzz/corpus")
  tela_add_test(cpu c_abi_reentrant_preview_and_concurrent_tsan tests/cpu/abi/c_abi_reentrant_preview_and_concurrent_tsan.cpp tela_engine)
  add_executable(test_seppia_pretokenize_smoke tests/cpu/text/seppia_pretokenize_smoke.cpp)
  target_link_libraries(test_seppia_pretokenize_smoke PRIVATE tela_seppia_text)
  add_test(NAME seppia_pretokenize_smoke COMMAND test_seppia_pretokenize_smoke)
  set_tests_properties(seppia_pretokenize_smoke PROPERTIES LABELS "cpu")
  set_tests_properties(
    cli_combinations
    concurrency
    core_admission
    core_duty
    core_oom_report
    engine_interactions
    engine_serve
    multirequest_media_matrix
    fastpath_contracts
    h3_preview_tae
    health_residency
    pinned_reserved_ledger
    regressions_v0518
    serve_auth
    serve_routes_model_and_virtual_clock
    streaming_video_io
    tokenizer_cpu_topology_cgroup
    PROPERTIES RUN_SERIAL TRUE
  )

  # GPU kernel parity tests: the oracle for the port (each compares a kernel against a reference).
  tela_add_test(l0 basis_head tests/l0/basis_head.cu tela_h3_dit)
  tela_add_test(l0 core_heap tests/l0/core_heap.cu tela_core tela_gpu)
  tela_add_test(l0 core_heap_alloc tests/l0/core_heap_alloc.cpp tela_core)
  tela_add_test(l0 core_heap_lifecycle tests/l0/core_heap_lifecycle.cpp tela_engine)
  tela_add_test(l0 core_io tests/l0/core_io.cu tela_core)
  tela_add_test(l0 engine_caps tests/l0/engine_caps.cpp tela_engine)
  tela_add_test(l0 engine_switch_lifecycle tests/l0/engine_switch_lifecycle.cpp tela_engine_core)
  tela_add_test(l0 gpu_read tests/l0/gpu_read.cpp tela_gpu)
  tela_add_test(l0 kernels_attn_quad_overflow tests/l0/kernels_attn_quad_overflow.cpp tela_kernels)
  tela_add_test(l0 kernels_attn_reblock_large tests/l0/kernels_attn_reblock_large.cpp tela_kernels)
  tela_add_test(l0 kernels_attn_window2d tests/l0/kernels_attn_window2d.cpp tela_kernels)
  tela_add_test(l0 kernels_conv_prepare tests/l0/kernels_conv_prepare.cpp tela_kernels)
  tela_add_test(l0 kernels_embed tests/l0/kernels_embed.cpp tela_kernels tela_h3_dit)
  tela_add_test(l0 kernels_flash tests/l0/kernels_flash.cpp tela_kernels)
  tela_add_test(l0 kernels_gqa_flash tests/l0/kernels_gqa_flash.cu tela_kernels)
  tela_add_test(l0 kernels_int8_rope tests/l0/kernels_int8_rope.cu tela_kernels)
  tela_add_test(l0 kernels_linear_bf16 tests/l0/kernels_linear_bf16.cu tela_kernels)
  tela_add_test(l0 kernels_linear_int4 tests/l0/kernels_linear_int4.cpp tela_kernels)
  tela_add_test(l0 kernels_linear_int8 tests/l0/kernels_linear_int8.cpp tela_kernels)
  tela_add_test(l0 kernels_linear_matrix tests/l0/kernels_linear_matrix.cpp tela_kernels)
  tela_add_test(l0 quant_loader_roundtrip tests/l0/quant_loader_roundtrip.cpp tela_common tela_kernels tela_gpu)
  tela_add_test(l0 adapters_zero_delta_matrix tests/l0/adapters_zero_delta_matrix.cpp tela_lora tela_common tela_h3_dit tela_kernels)
  tela_add_test(l0 kernels_linear_norm tests/l0/kernels_linear_norm.cpp tela_kernels)
  tela_add_test(l0 kernels_linear_w4a8 tests/l0/kernels_linear_w4a8.cu tela_kernels tela_lora tela_nn test_common_kernels)
  tela_add_test(l0 kernels_norm tests/l0/kernels_norm.cpp tela_kernels)
  tela_add_test(l0 kernels_philox tests/l0/kernels_philox.cu tela_kernels)
  tela_add_test(l0 kernels_spectral tests/l0/kernels_spectral.cpp tela_common)
  tela_add_test(l0 kernels_w4a8_moe tests/l0/kernels_w4a8_moe.cu tela_gpu)
  tela_add_test(l0 guidance_kernels tests/l0/guidance_kernels.cpp tela_common)
  tela_add_test(l0 liteca_kernels tests/l0/liteca_kernels.cu tela_h3_dit)
  tela_add_test(l0 model_branch_heap tests/l0/model_branch_heap.cpp tela_h3_dit)
  tela_add_test(l0 nn_primitives tests/l0/nn_primitives.cpp tela_nn)
  tela_add_test(l0 plato_key_gpu tests/l0/plato_key_gpu.cpp tela_common)
  tela_add_test(l0 vae_dec_attn tests/l0/vae_dec_attn.cpp tela_h3_video_vae)
  tela_add_test(l0 h3_prefix_noise_aug_gpu tests/l0/h3_prefix_noise_aug.cpp tela_h3_dit)
  tela_add_test(l0 h3_tae_gpu tests/l0/h3_tae_gpu.cpp tela_h3_video_vae)
  tela_add_test(l0 h3_latent_upscaler tests/l0/latent_upscaler_gpu.cu tela_h3_latent_upscaler)
  tela_add_test(l0 audio_vae_conv1d tests/l0/audio_vae_conv1d.cpp tela_h3_audio_vae)
  tela_add_test(l0 video_vae_patch_and_conv3d tests/l0/video_vae_patch_and_conv3d.cpp tela_h3_video_vae)
  # tela-rocm: conv3d_bf16 vs FP64 over its callers' parameter space, plus bit-exact repeats (RDNA4 WMMA kernel)
  tela_add_test(l0 conv3d_bf16_matrix hip/tests/l0/conv3d_bf16_matrix.cpp tela_common)
  # tela-rocm: dense_gemm past hipBLASLt's 65536-workgroup cap along m (row-chunked in blas_hip.cu)
  tela_add_test(l0 dense_gemm_tall_m hip/tests/l0/dense_gemm_tall_m.cpp tela_common)
  tela_add_test(l0 wan_vae_ops tests/l0/wan_vae_ops.cpp tela_wan_vae)
  tela_add_test(l0 seedvr2_ops tests/l0/seedvr2_ops.cpp tela_seedvr2)
  tela_add_test(l0 seedvr2_color_fix tests/l0/seedvr2_color_fix.cpp tela_seedvr2)
  tela_add_test(l0 seedvr2_vae tests/l0/seedvr2_vae.cpp tela_seedvr2)
  tela_add_test(l0 relayvsr_ops tests/l0/relayvsr_ops.cpp tela_relayvsr)
  tela_add_test(l0 relayvsr_streaming_parity tests/l0/relayvsr_streaming_parity.cpp tela_relayvsr)
  add_dependencies(test_relayvsr_streaming_parity tela-cli)
  tela_add_test(l0 ideogram4_attn_d256 tests/l0/ideogram4_attn_d256.cpp tela_ideogram4)
  tela_add_test(l0 ideogram4_ops_and_vae tests/l0/ideogram4_ops_and_vae.cpp tela_ideogram4)
  # New in v0.6.1, plus the ring and residency tests that cover the memory ledger.
  tela_add_test(l0 controlnet_ring_parity tests/l0/controlnet_ring_parity.cpp tela_h3_dit)
  tela_add_test(l0 dit_graph_hash_mutates_every_field tests/l0/dit_graph_hash_mutates_every_field.cpp tela_h3_dit)
  tela_add_test(l0 h3_serve_eviction_reload_loras tests/l0/h3_serve_eviction_reload_loras.cpp tela_h3_pipeline tela_h3_dit tela_lora tela_common)
  tela_add_test(l0 h3_streaming_decode_invariants tests/l0/h3_streaming_decode_invariants.cpp tela_h3_pipeline tela_h3_video_vae tela_h3_audio_vae tela_engine_util)
  tela_add_test(l0 kernels_epilogue_matrix tests/l0/kernels_epilogue_matrix.cpp tela_kernels tela_gpu)
  tela_add_test(l0 pinned_overlap_repin_and_rollback tests/l0/pinned_overlap_repin_and_rollback.cpp tela_core)
  tela_add_test(l0 ring_mid_piece0_unwind_and_fifo tests/l0/ring_mid_piece0_unwind_and_fifo.cpp tela_core)
  tela_add_test(l0 ring_dual_lease tests/l0/ring_dual_lease.cu tela_core)
  tela_add_test(l0 residency_and_graph_parity tests/l0/residency_and_graph_parity.cpp tela_seedvr2 tela_core)

  # Larger parity tests (moved to l1 upstream): the dense, sparse and conv kernels the port rewrote.
  tela_add_test(l1 kernels_attn_dense tests/l1/kernels_attn_dense.cpp tela_kernels)
  tela_add_test(l1 kernels_attn_spark tests/l1/kernels_attn_spark.cpp tela_kernels)
  tela_add_test(l1 kernels_conv_convolve tests/l1/kernels_conv_convolve.cpp tela_kernels)
endif()
