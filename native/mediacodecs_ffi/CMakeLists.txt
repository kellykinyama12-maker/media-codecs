# CMakeLists.txt — builds the mediacodecs_ffi shared library.
#
# Each codec library (libopus / libvpx / openh264) is detected independently.
# When found, its HAVE_* macro is defined and the real implementation is
# compiled; otherwise that codec compiles as a no-op stub. So the library
# always builds, even with no codec libs present.
#
# Easiest acquisition on Windows is vcpkg:
#   vcpkg install opus libvpx openh264
#   cmake -S . -B build -G Ninja \
#     -DCMAKE_TOOLCHAIN_FILE=<vcpkg>/scripts/buildsystems/vcpkg.cmake
#   cmake --build build

cmake_minimum_required(VERSION 3.15)
project(mediacodecs_ffi LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)

add_library(mediacodecs_ffi SHARED
  src/version.cc
  src/opus.cc
  src/g722.cc
  src/vpx.cc
  src/h264.cc
)
target_include_directories(mediacodecs_ffi PRIVATE include)
set_target_properties(mediacodecs_ffi PROPERTIES OUTPUT_NAME "mediacodecs_ffi")

# --- Opus --------------------------------------------------------------------
find_path(OPUS_INC NAMES opus.h PATH_SUFFIXES opus)
find_library(OPUS_LIB NAMES opus)
if(OPUS_INC AND OPUS_LIB)
  message(STATUS "mediacodecs_ffi: Opus ENABLED (${OPUS_LIB})")
  target_compile_definitions(mediacodecs_ffi PRIVATE HAVE_OPUS=1)
  target_include_directories(mediacodecs_ffi PRIVATE "${OPUS_INC}")
  target_link_libraries(mediacodecs_ffi PRIVATE "${OPUS_LIB}")
else()
  message(STATUS "mediacodecs_ffi: Opus disabled (stub)")
endif()

# --- VPX (VP8/VP9) -----------------------------------------------------------
find_path(VPX_INC NAMES vpx/vpx_encoder.h)
find_library(VPX_LIB NAMES vpx vpxmd)
if(VPX_INC AND VPX_LIB)
  message(STATUS "mediacodecs_ffi: VPX ENABLED (${VPX_LIB})")
  target_compile_definitions(mediacodecs_ffi PRIVATE HAVE_VPX=1)
  target_include_directories(mediacodecs_ffi PRIVATE "${VPX_INC}")
  target_link_libraries(mediacodecs_ffi PRIVATE "${VPX_LIB}")
else()
  message(STATUS "mediacodecs_ffi: VPX disabled (stub)")
endif()

# --- openh264 ----------------------------------------------------------------
find_path(OPENH264_INC NAMES wels/codec_api.h)
find_library(OPENH264_LIB NAMES openh264 welsenc)
if(OPENH264_INC AND OPENH264_LIB)
  message(STATUS "mediacodecs_ffi: openh264 ENABLED (${OPENH264_LIB})")
  target_compile_definitions(mediacodecs_ffi PRIVATE HAVE_OPENH264=1)
  target_include_directories(mediacodecs_ffi PRIVATE "${OPENH264_INC}")
  target_link_libraries(mediacodecs_ffi PRIVATE "${OPENH264_LIB}")
else()
  message(STATUS "mediacodecs_ffi: openh264 disabled (stub)")
endif()

if(WIN32)
  target_link_libraries(mediacodecs_ffi PRIVATE ole32)
endif()
