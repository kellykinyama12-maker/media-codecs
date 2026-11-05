#!/bin/bash
# Link mediacodecs_ffi.so for Android against the WSL-built codec staticlibs.
# Usage: build-ffi.sh <abi>   abi = x86_64 | arm64-v8a
set -e
ABI="${1:-x86_64}"
API=26
NDK="$HOME/android-ndk-r26d"
FFISRC=/mnt/c/projects/zteams/media-codecs/native/mediacodecs_ffi
OUT="$HOME/codecs/out/$ABI"
B="$HOME/codecs/build/$ABI/ffi"
WINOUT=/mnt/c/projects/zteams/media-codecs/.android/out/$ABI

rm -rf "$B"
cmake -S "$FFISRC" -B "$B" \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-$API \
  -DCMAKE_FIND_ROOT_PATH="$OUT" \
  -DCMAKE_BUILD_TYPE=Release 2>&1 | grep -iE 'Opus|VPX|openh264|error' || true
cmake --build "$B" -j4 2>&1 | tail -5

echo "=== result ==="
ls -la "$B/libmediacodecs_ffi.so"
# Stage a copy on the Windows side for bundling into the Flutter app.
mkdir -p "$WINOUT"
cp -f "$B/libmediacodecs_ffi.so" "$WINOUT/"
echo "staged -> $WINOUT/libmediacodecs_ffi.so"
