cmake_minimum_required(VERSION 3.20)
project(TypingAssistantModel LANGUAGES C CXX OBJC OBJCXX)
set(CMAKE_CXX_STANDARD 17)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "")
set(LLAMA_BUILD_COMMON OFF CACHE BOOL "")
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "")
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "")
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "")
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "")
set(LLAMA_BUILD_APP OFF CACHE BOOL "")
set(LLAMA_OPENSSL OFF CACHE BOOL "")
set(GGML_RPC OFF CACHE BOOL "")
set(GGML_NATIVE OFF CACHE BOOL "")
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "")
# Assertions compile __FILE__ into the helper, which would name the builder's home folder.
add_compile_options(
  "-ffile-prefix-map=${LLAMA_SOURCE}=llama.cpp"
  "-ffile-prefix-map=${CMAKE_BINARY_DIR}=build"
  "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=native/local-model")
add_subdirectory("${LLAMA_SOURCE}" llama)
set(CMAKE_OBJCXX_STANDARD 17)
add_executable(TypingAssistantModel main.cpp gguf.mm gemma.mm)
target_compile_options(TypingAssistantModel PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_link_libraries(TypingAssistantModel PRIVATE llama "-framework CoreML" "-framework Foundation")
