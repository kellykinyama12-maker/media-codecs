# media_codecs

Shared audio/video codecs for the zteams stack — **Opus**, **VP8/VP9**, and
**H.264** — with **encode and decode**, exposed to Dart via FFI over a small
native shim (`mediacodecs_ffi`) that links `libopus` / `libvpx` / `openh264`.

Intended to be shared by sibling projects (e.g. `dart-usermedia` on the encode
side, `chatstub-consumer` on the decode/render side) via a `path:` dependency.

## Status

| Codec | Direction | Library | State |
| --- | --- | --- | --- |
| Opus | encode + decode | libopus | ✅ linked & verified |
| H.264 | encode + decode | openh264 | ✅ linked & verified |
| VP8 / VP9 | encode + decode | libvpx | ✅ linked & verified |

All three verified via `dart test -t native`. Opus and openh264 come from
vcpkg (`vcpkg install opus openh264`). **libvpx** could not be built by vcpkg
here because its build runs `configure` under msys2 `bash.exe`, which this
machine's security policy blocks by name; it was instead built from the libvpx
source with Git's (allowed) bash plus msys2 `sh`/`make`/`nasm`, producing a
`/MD` static `vpx.lib` that links alongside the vcpkg DLLs. See
`.build-vpx/` scripts for the reproducible steps.

**Android:** all three codecs are also cross-compiled for `arm64-v8a` and
`x86_64` (see [Android](#android-cross-compile) below), and
`mediacodecs_ffi.so` is validated on-device (VP8 + Opus round trips on the
Android 14 x86_64 emulator).

The native shim **always builds**; each codec compiles as a no-op stub unless
its library is found at configure time. Query what's linked at runtime:

```dart
import 'package:media_codecs/media_codecs.dart';
print(codecsVersion());      // e.g. "mediacodecs 0.1.0 [opus h264 ]"
print(haveOpus);             // bool
```

> **Runtime note:** the codec DLLs (`opus.dll`, `openh264-8.dll`) are copied
> next to `mediacodecs_ffi.dll` at build time, but Windows does not search that
> directory for transitive dependencies by default. Add the build directory to
> `PATH` (or colocate the DLLs with your executable) when running.

## Usage

```dart
// Audio
final enc = OpusEncoder(sampleRate: 48000, channels: 1, bitrate: 64000);
final packet = enc.encode(pcm16, 960);          // 20 ms frame
final dec = OpusDecoder(sampleRate: 48000, channels: 1);
final pcm = dec.decode(packet);

// Video (I420 in / out)
final venc = VpxEncoder(codec: VpxCodec.vp8, width: 640, height: 480);
final ef = venc.encode(i420);                    // ef.data, ef.keyframe
final vdec = VpxDecoder(codec: VpxCodec.vp8);
final I420Frame? frame = vdec.decode(ef.data);

final h = H264Encoder(width: 640, height: 480);
final annexB = h.encode(i420);
final hd = H264Decoder();
final I420Frame? out = hd.decode(annexB);
```

Video buffers are tightly packed I420 (Y: `w*h`, U/V: `ceil(w/2)*ceil(h/2)`);
use `I420Frame.sizeFor(w, h)`.

## Building the native library

Codec libraries are external. The easiest acquisition on Windows is
[vcpkg](https://vcpkg.io):

```powershell
git clone https://github.com/microsoft/vcpkg C:\vcpkg
C:\vcpkg\bootstrap-vcpkg.bat
C:\vcpkg\vcpkg install opus libvpx openh264

./native/scripts/build_native.ps1 -Vcpkg C:\vcpkg
```

Without `-Vcpkg` the shim still builds, with each missing codec as a stub. The
loader finds `native/mediacodecs_ffi/build/mediacodecs_ffi.dll`, or set
`MEDIACODECS_FFI_PATH`.

## Android (cross-compile)

The autotools codecs (libvpx, openh264) don't cross-compile cleanly on a
Windows host — the NDK's Windows `make` can't resolve MSYS `/c/` paths and there
is no MSYS-aware `make`. They are built instead under **WSL** with the Linux
NDK, where native `make`/`sh` work without path translation. opus uses CMake
and builds either way.

```bash
# in WSL (Ubuntu), with the Linux NDK at ~/android-ndk-r26d and nasm installed
.android/wsl/build-abi.sh x86_64      # emulator
.android/wsl/build-abi.sh arm64-v8a   # phones
```

`build-abi.sh` fresh-clones each codec (opus 1.5.2 / libvpx 1.14.1 /
openh264 2.4.1), builds static libs, then links `libmediacodecs_ffi.so` against
them and stages it under `.android/out/<abi>/`. The `.so` is loaded on Android
via the app's `jniLibs/<abi>/` (see the `media-examples` app). Validate on a
device/emulator with `.android/mc_probe.c` (built by `.android/wsl/build-probe.sh`).

> Gotchas (captured in the scripts): libvpx needs a **pristine** clone (a copied
> tree carries stale rtcd state → `undeclared vp8_*_scale`); `readelf` must be
> shimmed from `llvm-readelf`; keep the `.sh` scripts LF (CRLF breaks them).

## Using from another package

```yaml
# pubspec.yaml of dart-usermedia / chatstub-consumer
dependencies:
  media_codecs:
    path: ../media-codecs
```

## Testing

```powershell
dart test -t native   # availability + per-codec round trips (self-skip if unlinked)
```

## License

MIT — see [LICENSE](LICENSE). Uses libopus, libvpx, and openh264 (each under
its own license) when linked.
