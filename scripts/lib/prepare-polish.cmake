# Build the same llama.cpp server as OpenHootKit, statically linked so its GGML never
# shares a process with transcribe.cpp and ad-hoc builds need no library exceptions.
cmake_minimum_required(VERSION 3.21)
set(build_number 12948)
set(version b${build_number})
set(digest c4e97bbe2155f6e9c30e0254428b2991cef8a1f06e1945074d3e31b467d0483b)
if(NOT arch MATCHES "^(arm64|x86_64)$")
    message(FATAL_ERROR "Unsupported polish architecture: ${arch}")
endif()
set(work "${CMAKE_CURRENT_LIST_DIR}/../../output/polish-build")
set(prefix "${CMAKE_CURRENT_LIST_DIR}/../../output/swift/polish/${arch}")
file(MAKE_DIRECTORY "${work}" "${prefix}")
file(LOCK "${work}/prepare.lock" GUARD PROCESS)
set(entry "${CMAKE_CURRENT_LIST_DIR}/../../packages/core/native/OpenHootPolish/main.cpp")
file(SHA256 "${entry}" entry_hash)
file(SHA256 "${CMAKE_CURRENT_LIST_FILE}" recipe_hash)
set(recipe "${recipe_hash}-${entry_hash}")
if(EXISTS "${prefix}/installed" AND EXISTS "${prefix}/OpenHootPolish" AND EXISTS "${prefix}/licenses/llama.cpp-LICENSE")
    file(READ "${prefix}/installed" installed)
    if(installed STREQUAL recipe)
        return()
    endif()
endif()
set(archive "${work}/llama-${version}.tar.gz")
file(DOWNLOAD "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/refs/tags/${version}" "${archive}"
    EXPECTED_HASH SHA256=${digest} TLS_VERIFY ON INACTIVITY_TIMEOUT 60)
set(source "${work}/llama.cpp-${version}")
file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "${work}")
# Keep the upstream server and replace its three-line launcher with OpenHootCore's lifetime-bound entry.
file(COPY_FILE "${entry}" "${source}/tools/server/main.cpp" ONLY_IF_DIFFERENT)
set(build "${work}/${arch}-${version}")
if(arch STREQUAL "arm64")
    set(metal ON)
else()
    set(metal OFF)
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${source}" -B "${build}" -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_SYSTEM_NAME=Darwin "-DCMAKE_SYSTEM_PROCESSOR=${arch}" "-DCMAKE_OSX_ARCHITECTURES=${arch}" -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
    "-DLLAMA_BUILD_NUMBER=${build_number}" -DLLAMA_BUILD_COMMIT=18264f8ee545896fbca793f5ddeb48b4e53d5d4b
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF "-DGGML_METAL=${metal}"
    -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
    -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --target llama-server --parallel 8 COMMAND_ERROR_IS_FATAL ANY)
file(COPY_FILE "${build}/bin/llama-server" "${prefix}/OpenHootPolish")
file(MAKE_DIRECTORY "${prefix}/licenses")
file(COPY_FILE "${source}/licenses/LICENSE-jsonhpp" "${prefix}/licenses/llama.cpp-jsonhpp-LICENSE")
file(COPY_FILE "${source}/vendor/cpp-httplib/LICENSE" "${prefix}/licenses/llama.cpp-httplib-LICENSE")
file(COPY_FILE "${source}/LICENSE" "${prefix}/licenses/llama.cpp-LICENSE")
file(WRITE "${prefix}/installed" "${recipe}")
