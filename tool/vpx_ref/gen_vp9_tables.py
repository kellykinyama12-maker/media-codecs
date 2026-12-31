"""gen_vp9_tables.py - regenerate lib/src/vp9_dart/tables.g.dart.

Compiles gen_vp9_tables.c against the libvpx 1.16.0 source (unpacked and
configured by build_vpx_ref.py, whose DLL it links against) and writes its
output (not reformatted: it carries a `dart format off` marker).

Usage: python tool/vpx_ref/gen_vp9_tables.py
"""

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
REF = os.path.join(ROOT, '.vpx-ref')
SRC = os.path.join(REF, 'libvpx-1.16.0')
GEN = os.path.join(REF, 'gen')
OUT = os.path.join(ROOT, 'lib', 'src', 'vp9_dart', 'tables.g.dart')

if __name__ == '__main__':
    exe = os.path.join(REF, 'gen_vp9_tables.exe')
    r = subprocess.run(['gcc', '-O0', '-std=gnu99', '-w', '-I', GEN, '-I', SRC,
                        os.path.join(HERE, 'gen_vp9_tables.c'),
                        os.path.join(REF, 'vpx_ref.dll'), '-o', exe],
                       capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit('compile failed:\n' + r.stderr[-4000:])
    env = dict(os.environ, PATH=REF + os.pathsep + os.environ['PATH'])
    out = subprocess.run([exe], capture_output=True, text=True, check=True,
                         env=env).stdout
    with open(OUT, 'w', newline='\n') as f:
        f.write(out)
    print('wrote', OUT)
