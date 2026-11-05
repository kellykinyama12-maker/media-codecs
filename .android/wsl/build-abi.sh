#!/bin/bash
# Build opus + libvpx + openh264 + mediacodecs_ffi.so for one Android ABI in WSL.
# Fresh-clones each codec per ABI (avoids cross-ABI/copied build state).
# Usage: build-abi.sh <abi>   abi = x86_64 | arm64-v8a
set -e

ABI="${1:?usage: build-abi.sh <abi>}"
API=26
NDK="$HOME/android-ndk-r26d"
TOOLS="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
WORK="$HOME/codecs"
SRC="$WORK/src/$ABI"
OUT="$WORK/out/$ABI"
FFISRC=/mnt/c/projects/zteams/media-codecs/native/mediacodecs_ffi
WINOUT=/mnt/c/projects/zteams/media-codecs/.android/out/$ABI

case "$ABI" in
  x86_64)
    TRIPLE=x86_64-linux-android$API
    VPX_TARGET=x86_64-android-gcc
    VPX_AS="--as=nasm"
    OH_ARCH=x86_64; OH_ASM="ASM=nasm"
    ;;
  arm64-v8a)
    TRIPLE=aarch64-linux-android$API
    VPX_TARGET=arm64-android-gcc
    VPX_AS=""
    OH_ARCH=arm64; OH_ASM=""
    ;;
  *) echo "unknown abi $ABI"; exit 1 ;;
esac

export PATH="$TOOLS:$PATH"
mkdir -p "$SRC" "$OUT"

# --- opus (CMake) -----------------------------------------------------------
echo "=== opus ($ABI) ==="
[ -d "$SRC/opus" ] || git clone --depth 1 --branch v1.5.2 \
  https://github.com/xiph/opus.git "$SRC/opus" 2>&1 | tail -1
cmake -S "$SRC/opus" -B "$WORK/build/$ABI/opus" \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-$API \
  -DBUILD_SHARED_LIBS=OFF -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$OUT" >/dev/null 2>&1
cmake --build "$WORK/build/$ABI/opus" --target install -j4 >/dev/null 2>&1
echo "opus: $(stat -c%s "$OUT/lib/libopus.a") bytes"

# --- libvpx (configure + make, in-tree, pristine) ---------------------------
echo "=== libvpx ($ABI) ==="
rm -rf "$SRC/libvpx"
git clone --depth 1 --branch v1.14.1 \
  https://chromium.googlesource.com/webm/libvpx "$SRC/libvpx" 2>&1 | tail -1
export CC="$TOOLS/clang --target=$TRIPLE" CXX="$TOOLS/clang++ --target=$TRIPLE"
export LD="$CC" AR="$TOOLS/llvm-ar" AS="$TOOLS/clang --target=$TRIPLE"
export STRIP="$TOOLS/llvm-strip" NM="$TOOLS/llvm-nm" RANLIB="$TOOLS/llvm-ranlib"
cd "$SRC/libvpx"
./configure --target="$VPX_TARGET" --prefix="$OUT" \
  --disable-examples --disable-tools --disable-docs --disable-unit-tests \
  --enable-pic --enable-static --disable-shared --enable-vp8 --enable-vp9 \
  $VPX_AS --extra-cflags="--target=$TRIPLE -fPIC" >/dev/null 2>&1
make -j4 >/dev/null 2>&1
make install >/dev/null 2>&1
unset CC CXX LD AR AS STRIP NM RANLIB
echo "libvpx: $(stat -c%s "$OUT/lib/libvpx.a") bytes"

# --- openh264 (make OS=android) ---------------------------------------------
echo "=== openh264 ($ABI) ==="
rm -rf "$SRC/openh264"
git clone --depth 1 --branch v2.4.1 \
  https://github.com/cisco/openh264.git "$SRC/openh264" 2>&1 | tail -1
cd "$SRC/openh264"
make -j4 OS=android NDKROOT="$NDK" NDKLEVEL=$API TARGET=android-$API \
  ARCH=$OH_ARCH $OH_ASM libraries >/dev/null 2>&1
mkdir -p "$OUT/lib" "$OUT/include/wels"
cp -f libopenh264.a "$OUT/lib/"
cp -f codec/api/wels/*.h "$OUT/include/wels/"
echo "openh264: $(stat -c%s "$OUT/lib/libopenh264.a") bytes"

# --- mediacodecs_ffi.so -----------------------------------------------------
echo "=== mediacodecs_ffi.so ($ABI) ==="
rm -rf "$WORK/build/$ABI/ffi"
cmake -S "$FFISRC" -B "$WORK/build/$ABI/ffi" \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-$API \
  -DCMAKE_FIND_ROOT_PATH="$OUT" -DCMAKE_BUILD_TYPE=Release 2>&1 \
  | grep -iE 'Opus|VPX|openh264' || true
cmake --build "$WORK/build/$ABI/ffi" -j4 >/dev/null 2>&1
mkdir -p "$WINOUT"
cp -f "$WORK/build/$ABI/ffi/libmediacodecs_ffi.so" "$WINOUT/"
echo "=== DONE $ABI: $(stat -c%s "$WINOUT/libmediacodecs_ffi.so") bytes staged ==="
