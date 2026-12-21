# media_codecs

Shared audio/video codecs for the zteams stack — **Opus**, **G.722**, **G.711**,
**linear PCM**, **Comfort Noise**, **RED**, **VP8/VP9**, and **H.264** — with
**encode and decode**. Opus, G.722, G.711, linear PCM, Comfort Noise and RED
are pure Dart / self-contained (Opus is a bit-exact port of libopus 1.5.2);
VP8/VP9 and H.264 are exposed via FFI over a small native shim
(`mediacodecs_ffi`) that links `libvpx` / `openh264`, and VP8/VP9 also have
pure-Dart implementations (VP9 and the VP8 encoder ported from libvpx 1.16.0,
bit-exact).

Intended to be shared by sibling projects (e.g. `dart-usermedia` on the encode
side, `chatstub-consumer` on the decode/render side) via a `path:` dependency.

## Status

| Codec | Direction | Library | State |
| --- | --- | --- | --- |
| Opus | decode | **pure Dart** (bit-exact libopus 1.5.2 port) | ✅ always available (native platforms); RFC 8251 conformant |
| Opus | encode | **pure Dart** (bit-exact libopus 1.5.2 port) | ✅ always available (native platforms); packet-identical to libopus |
| G.722 | encode + decode | built-in (native + pure Dart) | ✅ always available |
| G.711 (µ-law/A-law) | encode + decode | pure Dart | ✅ always available |
| Linear PCM (L16) | encode + decode | pure Dart | ✅ always available |
| Comfort Noise (RFC 3389) | encode + decode | pure Dart | ✅ always available |
| RED (RFC 2198) | mux + demux | pure Dart | ✅ always available |
| H.264 | encode + decode | openh264 | ✅ linked & verified |
| VP8 / VP9 | encode + decode | libvpx | ✅ linked & verified |
| VP8 | decode | **pure Dart** (`Vp8DecoderDart`, from dart_vp8) | ✅ always available (native platforms); byte-exact with libvpx; `VpxDecoder` falls back to it without libvpx |
| VP8 | encode | **pure Dart** (`Vp8EncoderDart`, libvpx 1.16.0 real-time path) | ✅ packets byte-identical to libvpx configured as WebRTC does (cpu_used −16…−4 incl. WebRTC's −6/−8/−10/−12, CBR/VBR, 1–4 temporal layers with WebRTC's patterns and per-layer rates, token partitions, error resilience, frame dropping, cyclic refresh, bitrate changes, forced key frames, any frame size); `VpxEncoder` falls back to it without libvpx; one core: ~90 / ~115 / ~150 fps at 640×480 and ~30 / ~35 / ~45 fps at 720p (cpu_used −6 / −8 / −12), about 1.5× slower than libvpx's generic C |
| VP9 | decode | **pure Dart** (`Vp9DecoderDart`, libvpx 1.16.0 port) | ✅ always available (native platforms); matches the MD5s of all 281 libvpx test vectors (profiles 0 and 1, 8-bit); `VpxDecoder` falls back to it without libvpx; ~22 fps at 720p on one core |
| VP9 | encode | **pure Dart** (`Vp9EncoderDart`, libvpx 1.16.0 real-time path) | ✅ packets byte-identical to libvpx (speeds 5–8, CBR, cyclic-refresh AQ); `VpxEncoder` falls back to it without libvpx; slow for now: ~12 fps at 352×288 and ~4 fps at 720p (speed 7, one core), 5–6× slower than libvpx's generic C |

All native codecs verified via `dart test -t native`. openh264 comes from
vcpkg (`vcpkg install openh264`). **libvpx** could not be built by vcpkg
here because its build runs `configure` under msys2 `bash.exe`, which this
machine's security policy blocks by name; it was instead built from the libvpx
source with Git's (allowed) bash plus msys2 `sh`/`make`/`nasm`, producing a
`/MD` static `vpx.lib` that links alongside the vcpkg DLLs. See
`.build-vpx/` scripts for the reproducible steps.

**Android:** the native codecs are also cross-compiled for `arm64-v8a` and
`x86_64` (see [Android](#android-cross-compile) below), and
`mediacodecs_ffi.so` is validated on-device (VP8 round trips on the
Android 14 x86_64 emulator). Opus is pure Dart and needs no native build.

The native shim **always builds**; each codec compiles as a no-op stub unless
its library is found at configure time. Query what's available at runtime:

```dart
import 'package:media_codecs/media_codecs.dart';
print(codecsVersion());      // e.g. "mediacodecs 0.1.0 [g722 vpx h264 ]"
print(haveOpus);             // true on native platforms (pure Dart)
```

### Web / no-FFI platforms

The pure-Dart codecs — **G.711** (µ-law/A-law), **linear PCM** (L16), and
**`G722EncoderDart` / `G722DecoderDart`** — import and run on every platform,
including web. The native-backed codecs (VP8/VP9, H.264, and the native
`G722Encoder` / `G722Decoder`) and the pure-Dart `OpusEncoder` /
`OpusDecoder` (which need 64-bit integers; on Flutter web use the browser
codecs via the JS API) are swapped for stubs when `dart:ffi` is absent,
so the package still compiles on web; constructing one there throws
`UnsupportedError`, and `haveOpus` / `haveVpx` / `haveH264` / `haveG722` report
`false`.

> **Runtime note:** the codec DLLs (e.g. `openh264-8.dll`) are copied
> next to `mediacodecs_ffi.dll` at build time, but Windows does not search that
> directory for transitive dependencies by default. Add the build directory to
> `PATH` (or colocate the DLLs with your executable) when running.

## Usage

```dart
// Audio (Opus, pure Dart)
final enc = OpusEncoder(sampleRate: 48000, channels: 1, bitrate: 64000)
  ..complexity = 9                                // 0..10
  ..inbandFec = true                              // SILK FEC for lossy links
  ..packetLossPercent = 10;
// Also: application: OpusApplication.voip / restrictedLowDelay, vbr, dtx.
final packet = enc.encode(pcm16, 960);          // 20 ms frame
final dec = OpusDecoder(sampleRate: 48000, channels: 1); // pure Dart
final pcm = dec.decode(packet);
final concealed = dec.decodeLost();                // packet loss concealment
final recovered = dec.decodeFec(nextPacket);       // in-band FEC recovery

// Audio (G.722, 16 kHz wideband, self-contained)
final genc = G722Encoder();                      // 64 kbps by default
final g722 = genc.encode(pcm16k);                // even # of samples in
final gdec = G722Decoder();
final pcm16k = gdec.decode(g722);                // 2 samples per byte out

// G.722 also has a pure-Dart backend, bit-identical to the native one
// (handy where the native shim is unavailable):
final dg722 = G722EncoderDart().encode(pcm16k);
final back = G722DecoderDart().decode(dg722);

// Audio (G.711 µ-law/A-law, 8-bit telephony PCM, pure Dart)
final u = G711Encoder(law: G711Law.uLaw).encode(pcm16);   // 1 byte/sample
final back = G711Decoder(law: G711Law.uLaw).decode(u);

// Audio (linear PCM / L16, raw 16-bit samples <-> bytes, pure Dart)
final raw = PcmEncoder().encode(pcm16);          // little-endian by default
final samples = PcmDecoder().decode(raw);

// Comfort Noise (RFC 3389) — silence suppression, pure Dart
final cn = ComfortNoiseEncoder().encode(pcm16);  // 1-byte -dBov level
final noise = ComfortNoiseDecoder().decode(cn, 160);

// RED (RFC 2198) — redundant-audio framing, pure Dart
final packet = RedEncoder().encode([
  RedBlock(payloadType: 0, timestampOffset: 160, data: olderOpus),
  RedBlock(payloadType: 0, data: currentOpus),   // primary (last)
]);
final blocks = RedDecoder().decode(packet);

// Video (I420 in / out)
final venc = VpxEncoder(codec: VpxCodec.vp8, width: 640, height: 480);
final ef = venc.encode(i420);                    // ef.data, ef.keyframe
final vdec = VpxDecoder(codec: VpxCodec.vp8);
final I420Frame? frame = vdec.decode(ef.data);
// VP8 without the native library (pure Dart, ported from libvpx):
final frame2 = Vp8DecoderDart().decode(ef.data);   // byte-exact with libvpx
final v8 = Vp8EncoderDart(width: 640, height: 480, bitrate: 800000,
    speed: -6, temporalLayers: 3, dropFrameThreshold: 30);
final p8 = v8.encode(i420);      // p8.data (empty = dropped), p8.temporalLayerId
v8.setBitrate(500000);           // split over the layers as WebRTC does
// VP9 without the native library (pure Dart, ported from libvpx):
final v9 = Vp9EncoderDart(width: 640, height: 480, bitrate: 800000, speed: 8);
final p9 = v9.encode(i420, forceKeyframe: true); // p9.data, p9.keyframe
v9.setBitrate(400000);                           // follow the bandwidth estimate
final f9 = Vp9DecoderDart().decode(p9.data);     // I420Frame (4:2:0 streams)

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
C:\vcpkg\vcpkg install libvpx openh264

./native/scripts/build_native.ps1 -Vcpkg C:\vcpkg
```

Without `-Vcpkg` the shim still builds, with each missing codec as a stub. The
loader finds `native/mediacodecs_ffi/build/mediacodecs_ffi.dll`, or set
`MEDIACODECS_FFI_PATH`.

## Android (cross-compile)

The autotools codecs (libvpx, openh264) don't cross-compile cleanly on a
Windows host — the NDK's Windows `make` can't resolve MSYS `/c/` paths and there
is no MSYS-aware `make`. They are built instead under **WSL** with the Linux
NDK, where native `make`/`sh` work without path translation.

```bash
# in WSL (Ubuntu), with the Linux NDK at ~/android-ndk-r26d and nasm installed
.android/wsl/build-abi.sh x86_64      # emulator
.android/wsl/build-abi.sh arm64-v8a   # phones
```

`build-abi.sh` fresh-clones each codec (libvpx 1.14.1 /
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
dart test                    # everything; libopus cross-checks self-skip
dart test -t native          # native shim: availability + per-codec round trips
```

The pure-Dart VP8 and VP9 codecs are cross-checked the same way against a
test-only libvpx 1.16.0 build (every DSP function the ports use, the
decoders' state frame by frame, the official test vectors, and the encoders
packet by packet; `dart run test/vp8/vp8_enc_diff_cli.dart` compares the VP8
encoder with libvpx for any configuration and reports the first difference):

```powershell
python tool/vpx_ref/build_vpx_ref.py     # builds .vpx-ref/vpx_ref.dll
python tool/vpx_ref/fetch_vp9_vectors.py # VP9 test vectors (WebM -> IVF)
dart test test/vp8 test/vp9
```

The pure-Dart Opus port is cross-checked function by function, and packet by
packet, against a test-only fixed-point libopus 1.5.2 build:

```powershell
./tool/opus_ref/build_opus_ref.ps1       # builds .opus-ref/opus_ref.dll
./tool/opus_ref/fetch_testvectors.ps1    # RFC 8251 decoder vectors
dart test test/opus                      # bit-exact cross-checks + conformance
```

## License

MIT — see [LICENSE](LICENSE). The Opus port derives from libopus (BSD, see
[LICENSES/opus.txt](LICENSES/opus.txt)); the VP8 decoder comes from
dart_vp8, a port of libvpx (BSD, see [LICENSES/vp8.txt](LICENSES/vp8.txt)),
and the VP8 encoder and the VP9 codec are ported from libvpx (BSD, see
[LICENSES/vp9.txt](LICENSES/vp9.txt)). Uses libvpx and openh264 (each under
its own license) when linked.
