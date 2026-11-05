#!/bin/bash
# Compile mc_probe for Android x86_64 against the staged mediacodecs_ffi .so.
set -e
NDK="$HOME/android-ndk-r26d"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
A=/mnt/c/projects/zteams/media-codecs/.android
FFI=/mnt/c/projects/zteams/media-codecs/native/mediacodecs_ffi

"$TOOLS/x86_64-linux-android26-clang" \
  "$A/mc_probe.c" \
  -I"$FFI/include" \
  -L"$A/out/x86_64" -lmediacodecs_ffi \
  -o "$A/out/x86_64/mc_probe"
echo "probe built"
ls -la "$A/out/x86_64/mc_probe"
