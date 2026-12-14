"""unifdef.py - resolve the configuration #ifs of a libopus source for the
pure-Dart port (reading aid only; output goes to .opus-ref/flat/).

Known-defined macros are kept, known-undefined ones dropped; any other
conditional is left untouched. Comments and blank lines are stripped.

Usage: python tool/opus_ref/unifdef.py celt/celt_decoder.c [more files...]
"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = os.path.join(ROOT, '.opus-ref', 'opus-1.5.2')
OUT = os.path.join(ROOT, '.opus-ref', 'flat')

DEFINED = {'FIXED_POINT', 'OPUS_BUILD', 'DISABLE_FLOAT_API', 'VAR_ARRAYS',
           'HAVE_LRINT', 'HAVE_LRINTF'}
UNDEFINED = {
    'CUSTOM_MODES', 'ENABLE_DEEP_PLC', 'ENABLE_DRED', 'ENABLE_OSCE',
    'ENABLE_QEXT', 'ENABLE_RES24', 'FUZZING', 'RESYNTH', 'MIPSr1_ASM',
    'OPUS_ARM_ASM', 'OPUS_ARM_MAY_HAVE_NEON_INTR', 'OPUS_X86_MAY_HAVE_SSE',
    'OPUS_X86_MAY_HAVE_SSE2', 'OPUS_X86_MAY_HAVE_SSE4_1',
    'OPUS_X86_MAY_HAVE_AVX2', 'OPUS_HAVE_RTCD', 'ENABLE_HARDENING',
    'ENABLE_ASSERTIONS', 'FIXED_DEBUG', 'SMALL_FOOTPRINT', 'DISABLE_UPDATE_DRAFT',
    'OPUS_CHECK_ASM', 'HAVE_ARM_NE10', 'OVERRIDE_FFT', 'MEASURE_NORM_MSE',
    'ENABLE_LOSSGEN', 'ANALYSIS_C', 'OPUS_CUSTOM_NOSTATIC_X', 'HAVE_CONFIG_H',
    'NORM_ALIASING_HACK', 'OPUS_ARM_INLINE_ASM', 'OPUS_ARM_INLINE_EDSP',
    'OPUS_ARM_PRESUME_AARCH64_NEON_INTR', 'TI_C5X_ASM', 'TI_C6X_ASM',
    'BFIN_ASM', 'FIXED_POINT_DEBUG', 'ENABLE_TI_DSPLIB', 'DEBUG_ANALYSIS',
    'MLP_TRAINING', 'COMPARE_REF', 'TEST_MODE',
}


def evaluate(expr):
    """Returns True/False if [expr] only involves known macros, else None."""
    e = expr.strip()
    names = set(re.findall(r'defined\s*\(?\s*(\w+)\s*\)?', e))
    bare = set(re.findall(r'\b([A-Z_][A-Z0-9_]*)\b', re.sub(r'defined\s*\(?\s*\w+\s*\)?', '', e)))
    if not names and not bare:
        try:
            return bool(eval(e.replace('&&', ' and ').replace('||', ' or ')
                             .replace('!', ' not ')))
        except Exception:
            return None
    allnames = names | bare
    if not allnames <= (DEFINED | UNDEFINED):
        return None
    py = re.sub(r'defined\s*\(?\s*(\w+)\s*\)?',
                lambda m: ' True ' if m.group(1) in DEFINED else ' False ', e)
    py = re.sub(r'\b([A-Z_][A-Z0-9_]*)\b',
                lambda m: ' 1 ' if m.group(1) in DEFINED else ' 0 ', py)
    py = py.replace('&&', ' and ').replace('||', ' or ')
    py = re.sub(r'!(?!=)', ' not ', py)
    try:
        return bool(eval(py))
    except Exception:
        return None


def process(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    text = re.sub(r'(?m)//.*$', '', text)
    text = re.sub(r'\\\n', ' ', text)
    out = []
    # Stack entries: (mode, taken_any) where mode is 'keep' (unknown cond,
    # lines kept with directives), True (emit), False (skip).
    stack = []

    def active():
        return all(s[0] is not False for s in stack)

    for line in text.split('\n'):
        s = line.strip()
        m = re.match(r'#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)', s)
        if not m:
            if active() and s:
                out.append(line.rstrip())
            continue
        kw, rest = m.group(1), m.group(2).strip()
        if kw in ('if', 'ifdef', 'ifndef'):
            if kw == 'ifdef':
                v = evaluate('defined(%s)' % rest)
            elif kw == 'ifndef':
                v = evaluate('!defined(%s)' % rest)
            else:
                v = evaluate(rest)
            if v is None:
                stack.append(['keep', False])
                if active():
                    out.append(line.rstrip())
            else:
                stack.append([v, v])
        elif kw == 'elif':
            top = stack[-1]
            if top[0] == 'keep':
                if active():
                    out.append(line.rstrip())
                continue
            v = evaluate(rest)
            if v is None:
                v = False  # conservative
            top[0] = (not top[1]) and v
            top[1] = top[1] or v
        elif kw == 'else':
            top = stack[-1]
            if top[0] == 'keep':
                if all(x[0] is not False for x in stack[:-1]):
                    out.append(line.rstrip())
                continue
            top[0] = not top[1]
            top[1] = True
        else:
            top = stack.pop()
            if top[0] == 'keep' and active():
                out.append(line.rstrip())
    return '\n'.join(out) + '\n'


def main():
    os.makedirs(OUT, exist_ok=True)
    for rel in sys.argv[1:]:
        with open(os.path.join(SRC, rel), encoding='latin-1') as f:
            flat = process(f.read())
        dst = os.path.join(OUT, rel.replace('/', '_').replace('\\', '_'))
        with open(dst, 'w') as f:
            f.write(flat)
        print(dst, len(flat.splitlines()), 'lines')


if __name__ == '__main__':
    main()
