"""build_vpx_ref.py - build the test-only libvpx reference DLL.

Compiles libvpx 1.16.0's VP8 and VP9 encoders and decoders (8-bit)
as plain C (generic
target: no SIMD, no runtime CPU detection, single-threaded) with gcc into
.vpx-ref/vpx_ref.dll, exporting every symbol so the Dart cross-check tests
in test/vp8/ and test/vp9/ can call libvpx's internal functions through
FFI.

The source file lists come from libvpx's own .mk files, evaluated for the
configuration below; rtcd headers are generated with libvpx's rtcd.pl
(needs a Perl, e.g. Git for Windows' usr/bin/perl.exe).

Usage: python tool/vpx_ref/build_vpx_ref.py
"""

import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REF = os.path.join(ROOT, '.vpx-ref')
SRC = os.path.join(REF, 'libvpx-1.16.0')
GEN = os.path.join(REF, 'gen')
OBJ = os.path.join(REF, 'obj')
URL = 'https://github.com/webmproject/libvpx/archive/refs/tags/v1.16.0.tar.gz'
SHIM = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'vpx_ref_shim.c')
SHIM_VP9 = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        'vpx_ref_shim_vp9.c')
SHIM_VP9ENC = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           'vpx_ref_shim_vp9enc.c')
SHIM_VP8ENC = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           'vpx_ref_shim_vp8enc.c')

ARCH = ['ARM', 'AARCH64', 'MIPS', 'X86', 'X86_64', 'PPC', 'LOONGARCH']
HAVE_SIMD = ['NEON_ASM', 'NEON', 'NEON_DOTPROD', 'NEON_I8MM', 'SVE', 'SVE2',
             'MIPS32', 'DSPR2', 'MSA', 'MIPS64', 'MMX', 'SSE', 'SSE2', 'SSE3',
             'SSSE3', 'SSE4_1', 'AVX', 'AVX2', 'AVX512', 'VSX', 'MMI', 'LSX',
             'LASX']
CONFIG_ON = {
    'PIC', 'GCC', 'VP8_ENCODER', 'VP8_DECODER', 'VP8', 'ENCODERS', 'DECODERS',
    'SPATIAL_RESAMPLING', 'OS_SUPPORT', 'TEMPORAL_DENOISING', 'STATIC',
    'VP9_DECODER', 'VP9', 'VP9_ENCODER',
}
CONFIG_OFF = {
    'DEPENDENCY_TRACKING', 'EXTERNAL_BUILD', 'INSTALL_DOCS', 'INSTALL_BINS',
    'INSTALL_LIBS', 'INSTALL_SRCS', 'DEBUG', 'GPROF', 'GCOV', 'RVCT', 'MSVS',
    'BIG_ENDIAN', 'CODEC_SRCS', 'DEBUG_LIBS', 'DEQUANT_TOKENS', 'DC_RECON',
    'RUNTIME_CPU_DETECT', 'POSTPROC', 'VP9_POSTPROC', 'MULTITHREAD',
    'INTERNAL_STATS', 'STATIC_MSVCRT',
    'REALTIME_ONLY', 'ONTHEFLY_BITPACKING', 'ERROR_CONCEALMENT', 'SHARED',
    'SMALL', 'POSTPROC_VISUALIZER', 'UNIT_TESTS', 'WEBM_IO', 'LIBYUV',
    'DECODE_PERF_TESTS', 'ENCODE_PERF_TESTS', 'MULTI_RES_ENCODING',
    'VP9_TEMPORAL_DENOISING', 'COEFFICIENT_RANGE_CHECKING',
    'VP9_HIGHBITDEPTH', 'BETTER_HW_COMPATIBILITY', 'EXPERIMENTAL',
    'SIZE_LIMIT', 'ALWAYS_ADJUST_BPM', 'BITSTREAM_DEBUG', 'MISMATCH_DEBUG',
    'FP_MB_STATS', 'EMULATE_HARDWARE', 'NON_GREEDY_MV',
    'COLLECT_COMPONENT_TIMING',
}

# make variable -> 'yes' / '' (unset)
MAKEVARS = {}
for a in ARCH:
    MAKEVARS['VPX_ARCH_' + a] = ''
for h in HAVE_SIMD:
    MAKEVARS['HAVE_' + h] = ''
for c in CONFIG_ON:
    MAKEVARS['CONFIG_' + c] = 'yes'
for c in CONFIG_OFF:
    MAKEVARS['CONFIG_' + c] = ''
MAKEVARS['HAVE_VPX_PORTS'] = 'yes'

MK = [('vpx', 'vpx/vpx_codec.mk'), ('vpx_mem', 'vpx_mem/vpx_mem.mk'),
      ('vpx_scale', 'vpx_scale/vpx_scale.mk'), ('vpx_util', 'vpx_util/vpx_util.mk'),
      ('vpx_ports', 'vpx_ports/vpx_ports.mk'), ('vpx_dsp', 'vpx_dsp/vpx_dsp.mk'),
      ('vp8', 'vp8/vp8_common.mk'), ('vp8', 'vp8/vp8cx.mk'), ('vp8', 'vp8/vp8dx.mk'),
      ('vp9', 'vp9/vp9_common.mk'), ('vp9', 'vp9/vp9dx.mk'),
      ('vp9', 'vp9/vp9cx.mk')]


def fetch():
    if os.path.isdir(SRC):
        return
    os.makedirs(REF, exist_ok=True)
    tgz = os.path.join(REF, 'libvpx.tgz')
    print('downloading', URL)
    urllib.request.urlretrieve(URL, tgz)
    with tarfile.open(tgz) as t:
        t.extractall(REF)


def expand(s):
    return re.sub(r'\$\((\w+)\)', lambda m: MAKEVARS.get(m.group(1), ''), s)


def cond(line):
    """Evaluates an ifeq/ifneq line; None if not understood."""
    m = re.match(r'(ifeq|ifneq)\s*\((.*),(.*)\)\s*$', line)
    if not m:
        return None
    a, b = m.group(2).strip(), m.group(3).strip()
    fm = re.match(r'\$\(filter\s+(\w+),(.*)\)$', a)
    if fm:
        words = expand(fm.group(2)).split()
        a = fm.group(1) if fm.group(1) in words else ''
    else:
        a = expand(a)
    b = expand(b)
    eq = a.strip() == b.strip()
    return eq if m.group(1) == 'ifeq' else not eq


def sources():
    files = []
    for prefix, mk in MK:
        stack = []
        for raw in open(os.path.join(SRC, mk)):
            line = raw.split('#', 1)[0].strip()
            if line.startswith(('ifeq', 'ifneq')):
                c = cond(line)
                stack.append(bool(c))
                continue
            if line == 'else':
                stack[-1] = not stack[-1]
                continue
            if line == 'endif':
                stack.pop()
                continue
            if not all(stack):
                continue
            m = re.match(r'\w+-(\S+)\s*\+=\s*(\S+\.c)$', line)
            if m and expand(m.group(1)) == 'yes':
                files.append(os.path.join(prefix, m.group(2)))
    out = []
    for f in files:
        if f not in out:
            out.append(f)
    return out


def _write_if_changed(path, text):
    # Keeps the mtime of an unchanged file so objects are not rebuilt.
    if os.path.exists(path) and open(path).read() == text:
        return
    open(path, 'w').write(text)


def generate():
    os.makedirs(os.path.join(GEN, 'vpx'), exist_ok=True)
    h = ['#ifndef VPX_CONFIG_H', '#define VPX_CONFIG_H',
         '#define RESTRICT', '#define INLINE inline']
    for a in ARCH:
        h.append('#define VPX_ARCH_%s 0' % a)
    for s in HAVE_SIMD:
        h.append('#define HAVE_%s 0' % s)
    h += ['#define HAVE_VPX_PORTS 1', '#define HAVE_PTHREAD_H 0',
          '#define HAVE_UNISTD_H 1']
    for c in sorted(CONFIG_ON):
        h.append('#define CONFIG_%s 1' % c)
    for c in sorted(CONFIG_OFF):
        h.append('#define CONFIG_%s 0' % c)
    h.append('#endif')
    _write_if_changed(os.path.join(GEN, 'vpx_config.h'), '\n'.join(h) + '\n')
    open(os.path.join(GEN, 'vpx_config.c'), 'w').write(
        '#include "vpx/vpx_codec.h"\n'
        'static const char *cfg = "vpx_ref generic";\n'
        'const char *vpx_codec_build_config(void) { return cfg; }\n')
    open(os.path.join(GEN, 'vpx_version.h'), 'w').write(
        '#define VERSION_MAJOR 1\n#define VERSION_MINOR 16\n'
        '#define VERSION_PATCH 0\n#define VERSION_EXTRA ""\n'
        '#define VERSION_PACKED ((VERSION_MAJOR<<16)|(VERSION_MINOR<<8)|(VERSION_PATCH))\n'
        '#define VERSION_STRING_NOSP "v1.16.0"\n#define VERSION_STRING " v1.16.0"\n')
    cfgmk = os.path.join(GEN, 'config.mk')
    with open(cfgmk, 'w', newline='\n') as f:
        for k, v in MAKEVARS.items():
            if v == 'yes':
                f.write('%s=yes\n' % k)
    perl = shutil.which('perl') or r'C:\Program Files\Git\usr\bin\perl.exe'
    for sym, defs in [('vp8_rtcd', 'vp8/common/rtcd_defs.pl'),
                      ('vp9_rtcd', 'vp9/common/vp9_rtcd_defs.pl'),
                      ('vpx_dsp_rtcd', 'vpx_dsp/vpx_dsp_rtcd_defs.pl'),
                      ('vpx_scale_rtcd', 'vpx_scale/vpx_scale_rtcd.pl')]:
        out = subprocess.run([perl, os.path.join(SRC, 'build/make/rtcd.pl'),
                              '--arch=generic', '--sym=' + sym,
                              '--config=' + cfgmk, os.path.join(SRC, defs)],
                             capture_output=True, text=True, check=True).stdout
        _write_if_changed(os.path.join(GEN, sym + '.h'), out)


def build():
    os.makedirs(OBJ, exist_ok=True)
    srcs = [os.path.join(SRC, s) for s in sources()]
    srcs.append(os.path.join(GEN, 'vpx_config.c'))
    srcs.append(SHIM)
    srcs.append(SHIM_VP9)
    srcs.append(SHIM_VP9ENC)
    srcs.append(SHIM_VP8ENC)
    flags = ['-O2', '-std=gnu99', '-I', GEN, '-I', SRC, '-DNDEBUG',
             '-w', '-fno-strict-aliasing']
    # Objects older than the generated configuration are rebuilt.
    cfg_time = max(os.path.getmtime(os.path.join(GEN, f))
                   for f in os.listdir(GEN) if f.endswith('.h'))
    objs = []
    for s in srcs:
        o = os.path.join(OBJ, os.path.relpath(s, ROOT).replace(os.sep, '_')
                         .replace(':', '') + '.o')
        if (not os.path.exists(o) or
                os.path.getmtime(o) < max(os.path.getmtime(s), cfg_time)):
            r = subprocess.run(['gcc', '-c', s, '-o', o] + flags,
                               capture_output=True, text=True)
            if r.returncode != 0:
                sys.exit('compile failed: %s\n%s' % (s, r.stderr))
        objs.append(o)
    dll = os.path.join(REF, 'vpx_ref.dll')
    r = subprocess.run(['gcc', '-shared', '-o', dll] + objs +
                       ['-Wl,--export-all-symbols'], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit('link failed:\n' + r.stderr[-6000:])
    print('Built:', dll, '(%d sources)' % len(srcs))


if __name__ == '__main__':
    fetch()
    generate()
    build()
