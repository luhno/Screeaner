# Builds PyroWave's Vulkan codec and its C API as a static library, `pyrowave-c`.
# PYROWAVE_DIR: a checkout of https://github.com/Themaister/pyrowave with the
# small part of Granite it needs (its checkout_granite.sh; see scripts/fetch-pyrowave.sh).
# Mirrors the settings PyroWave's own top-level CMakeLists uses for its standalone C API.

set(GRANITE_VULKAN_SHADER_MANAGER_RUNTIME_COMPILER OFF CACHE BOOL "" FORCE)
set(GRANITE_SHADER_COMPILER_OPTIMIZE OFF CACHE BOOL "" FORCE)
set(GRANITE_POSITION_INDEPENDENT ON CACHE BOOL "" FORCE)
set(GRANITE_SHIPPING ON CACHE BOOL "" FORCE)
set(GRANITE_VULKAN_SPIRV_CROSS OFF CACHE BOOL "" FORCE)
set(GRANITE_VULKAN_SYSTEM_HANDLES OFF CACHE BOOL "" FORCE)
set(GRANITE_RENDERER OFF CACHE BOOL "" FORCE)
set(GRANITE_VULKAN_FOSSILIZE OFF CACHE BOOL "" FORCE)
set(GRANITE_PLATFORM "null" CACHE STRING "" FORCE)
set(GRANITE_FFMPEG OFF CACHE BOOL "" FORCE)
set(GRANITE_FFMPEG_VULKAN OFF CACHE BOOL "" FORCE)
set(GRANITE_HIDDEN ON CACHE BOOL "" FORCE)

add_subdirectory(${PYROWAVE_DIR}/Granite ${CMAKE_CURRENT_BINARY_DIR}/granite EXCLUDE_FROM_ALL)
add_subdirectory(${PYROWAVE_DIR} ${CMAKE_CURRENT_BINARY_DIR}/pyrowave EXCLUDE_FROM_ALL)

add_library(pyrowave-c STATIC
        ${PYROWAVE_DIR}/pyrowave_c.cpp
        ${PYROWAVE_DIR}/Granite/video/scaler.cpp)
target_link_libraries(pyrowave-c PUBLIC pyrowave granite-vulkan granite-math)
target_compile_definitions(pyrowave-c PRIVATE PYROWAVE_EXPORT_SYMBOLS)
target_include_directories(pyrowave-c PRIVATE ${PYROWAVE_DIR}/shaders ${PYROWAVE_DIR}/Granite/video)
target_include_directories(pyrowave-c PUBLIC ${PYROWAVE_DIR})
set_target_properties(pyrowave-c PROPERTIES POSITION_INDEPENDENT_CODE ON)
