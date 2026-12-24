# Build OpenHootKit's GGUF engine statically so a hardened, ad-hoc OpenHootCore can load it.
cmake_minimum_required(VERSION 3.21)
set(version 0.6.0)
set(digest ae169b69f2406878d61401c2779f7ba33e7de9328b6703362add4aabfcb28253)
if(NOT arch MATCHES "^(arm64|x86_64)$")
    message(FATAL_ERROR "Unsupported transcription architecture: ${arch}")
endif()
set(root "${CMAKE_CURRENT_LIST_DIR}/../../output/swift/transcribe")
set(prefix "${root}/${arch}")
file(MAKE_DIRECTORY "${prefix}")
file(LOCK "${root}/prepare.lock" GUARD PROCESS)
set(work "${CMAKE_CURRENT_LIST_DIR}/../../output/transcribe-build")
set(qwen "${CMAKE_CURRENT_LIST_DIR}/../../packages/core/native/QwenASR")
set(inputs "${CMAKE_CURRENT_LIST_FILE}" "${qwen}/qwen_stream.h")
if(arch STREQUAL "arm64")
    set(metal ON)
    set(backend_libs "-lggml-metal")
    # Qwen streaming ported from Vincent0700/voice-kit at 1e64a157dbf21dd23df68426241a88d776626175.
    set(qwen_patches qwen-stream.patch qwen-review.patch)
    set(qwen_files stream.inc review.hpp review_logits.hpp)
    foreach(input IN LISTS qwen_patches qwen_files)
        list(APPEND inputs "${qwen}/${input}")
    endforeach()
else()
    set(metal OFF)
    set(backend_libs "")
endif()
foreach(input IN LISTS inputs)
    file(SHA256 "${input}" hash)
    string(APPEND hashes "${hash}")
endforeach()
string(SHA256 recipe "${hashes}")
set(pc "${prefix}/lib/pkgconfig/openhoot-transcribe.pc")
# SwiftPM must recompile callers when transcribe.cpp changes its public struct layouts.
set(includedir "include-${version}")
set(qwen_header "${prefix}/${includedir}/transcribe/qwen_stream.h")
set(link_dir "${prefix}/lib-${recipe}")
if(EXISTS "${prefix}/installed" AND EXISTS "${pc}" AND EXISTS "${qwen_header}" AND EXISTS "${link_dir}/libtranscribe.a")
    file(READ "${prefix}/installed" installed)
    if(installed STREQUAL recipe)
        return()
    endif()
endif()

file(MAKE_DIRECTORY "${work}")
set(archive "${work}/transcribe-${version}.tar.gz")
file(DOWNLOAD "https://codeload.github.com/handy-computer/transcribe.cpp/tar.gz/refs/tags/v${version}"
    "${archive}" EXPECTED_HASH SHA256=${digest} TLS_VERIFY ON INACTIVITY_TIMEOUT 60)
if(metal)
    # Always patch a pristine tree. The Intel build shares only the verified archive.
    set(work "${work}/qwen-metal")
    file(REMOVE_RECURSE "${work}")
endif()
file(REMOVE "${prefix}/installed")
file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
set(source "${work}/transcribe.cpp-${version}")
if(metal)
    find_program(patch_program patch REQUIRED)
    foreach(input IN LISTS qwen_patches)
        execute_process(COMMAND "${patch_program}" -f -F 0 -p1 -i "${qwen}/${input}"
            WORKING_DIRECTORY "${source}" COMMAND_ERROR_IS_FATAL ANY)
    endforeach()
    foreach(input IN LISTS qwen_files)
        file(COPY_FILE "${qwen}/${input}" "${source}/src/arch/qwen3_asr/${input}")
    endforeach()
    file(COPY_FILE "${qwen}/qwen_stream.h" "${source}/include/transcribe/qwen_stream.h")
endif()
set(build "${work}/${arch}-${version}")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}"
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_INSTALL_PREFIX=${prefix}" -DCMAKE_INSTALL_LIBDIR=lib
    "-DCMAKE_INSTALL_INCLUDEDIR=${includedir}"
    "-DCMAKE_OSX_ARCHITECTURES=${arch}" -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
    -DTRANSCRIBE_BUILD_SHARED=OFF -DTRANSCRIBE_INSTALL=ON -DTRANSCRIBE_BUILD_TESTS=OFF
    -DTRANSCRIBE_BUILD_EXAMPLES=OFF -DTRANSCRIBE_X86_CONSERVATIVE=ON -DGGML_NATIVE=OFF
    "-DTRANSCRIBE_METAL=${metal}" -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_BLAS=OFF
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --parallel 8 COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --install "${build}" COMMAND_ERROR_IS_FATAL ANY)

file(COPY_FILE "${qwen}/qwen_stream.h" "${qwen_header}")
# swift.sh passes this path to the linker. Changing only the native patch must relink existing Swift products.
file(CREATE_LINK "lib" "${link_dir}" SYMBOLIC)
file(MAKE_DIRECTORY "${prefix}/lib/pkgconfig" "${prefix}/licenses")
file(COPY_FILE "${source}/LICENSE" "${prefix}/licenses/transcribe.cpp-LICENSE")
file(COPY_FILE "${source}/THIRD-PARTY-LICENSES.md" "${prefix}/licenses/transcribe.cpp-THIRD-PARTY-LICENSES.md")
file(CONFIGURE OUTPUT "${pc}" @ONLY CONTENT [=[
prefix=${pcfiledir}/../..
Name: openhoot-transcribe
Description: OpenHootKit local speech recognition
Version: @version@
Cflags: -I"${prefix}/@includedir@"
Libs: -L"${prefix}/lib" -ltranscribe -lggml @backend_libs@ -lggml-cpu -lggml-base
]=])
file(WRITE "${prefix}/installed" "${recipe}")
