"""gen_tables.py - generate the pure-Dart Opus port's constant tables from the
pinned libopus sources (FIXED_POINT build), instead of hand-copying them.

For each C source, a tiny dumper program #includes the .c file (so its static
arrays are visible), prints the requested arrays, and is linked against the
reference DLL (tool/opus_ref/build_opus_ref.ps1) for any external symbols.
The values are written to Dart `const` lists.

Usage (from the package root, after building the reference DLL):
    python tool/opus_ref/gen_tables.py
"""

import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
REF = os.path.join(ROOT, '.opus-ref')
SRC = os.path.join(REF, 'opus-1.5.2')
OUT = os.path.join(ROOT, 'lib', 'src', 'opus_dart')

# kind: 's' scalar array, 'cpx' struct {r, i} array (flattened r0,i0,r1,i1..)
# Each entry: (C array name, Dart name, kind, element count or None=sizeof).
SPECS = {
    'celt/tables_cwrs.dart': ('celt/cwrs.c', [
        ('CELT_PVQ_U_DATA', 'pvqUData', 's', None),
    ]),
    'celt/tables_modes.dart': ('celt/modes.c', [
        ('eband5ms', 'eband5ms', 's', None),
        ('band_allocation', 'bandAllocation', 's', None),
        ('window120', 'window120', 's', None),
        ('logN400', 'logN400', 's', None),
        ('cache_index50', 'cacheIndex50', 's', None),
        ('cache_bits50', 'cacheBits50', 's', None),
        ('cache_caps50', 'cacheCaps50', 's', None),
        ('fft_twiddles48000_960', 'fftTwiddles48000_960', 'cpx', None),
        ('fft_bitrev480', 'fftBitrev480', 's', None),
        ('fft_bitrev240', 'fftBitrev240', 's', None),
        ('fft_bitrev120', 'fftBitrev120', 's', None),
        ('fft_bitrev60', 'fftBitrev60', 's', None),
        ('mdct_twiddles960', 'mdctTwiddles960', 's', None),
    ]),
    'celt/tables_quant_bands.dart': ('celt/quant_bands.c', [
        ('eMeans', 'eMeans', 's', None),
        ('e_prob_model', 'eProbModel', 'flat:unsigned char', None),
    ]),
    'silk/tables.dart': ([
        'silk/tables_gain.c', 'silk/tables_LTP.c', 'silk/tables_NLSF_CB_NB_MB.c',
        'silk/tables_NLSF_CB_WB.c', 'silk/tables_other.c',
        'silk/tables_pitch_lag.c', 'silk/tables_pulses_per_block.c',
        'silk/table_LSF_cos.c', 'silk/pitch_est_tables.c',
        'silk/resampler_rom.c',
    ], [
        ('silk_gain_iCDF', 'silk_gain_iCDF', 'flat:opus_uint8', None),
        ('silk_delta_gain_iCDF', 'silk_delta_gain_iCDF', 's', None),
        ('silk_LTP_per_index_iCDF', 'silk_LTP_per_index_iCDF', 's', None),
        ('silk_LTP_gain_iCDF_0', 'silk_LTP_gain_iCDF_0', 's', None),
        ('silk_LTP_gain_iCDF_1', 'silk_LTP_gain_iCDF_1', 's', None),
        ('silk_LTP_gain_iCDF_2', 'silk_LTP_gain_iCDF_2', 's', None),
        ('silk_LTP_gain_BITS_Q5_0', 'silk_LTP_gain_BITS_Q5_0', 's', None),
        ('silk_LTP_gain_BITS_Q5_1', 'silk_LTP_gain_BITS_Q5_1', 's', None),
        ('silk_LTP_gain_BITS_Q5_2', 'silk_LTP_gain_BITS_Q5_2', 's', None),
        ('silk_LTP_gain_vq_0', 'silk_LTP_gain_vq_0', 'flat:opus_int8', None),
        ('silk_LTP_gain_vq_1', 'silk_LTP_gain_vq_1', 'flat:opus_int8', None),
        ('silk_LTP_gain_vq_2', 'silk_LTP_gain_vq_2', 'flat:opus_int8', None),
        ('silk_LTP_gain_vq_0_gain', 'silk_LTP_gain_vq_0_gain', 's', None),
        ('silk_LTP_gain_vq_1_gain', 'silk_LTP_gain_vq_1_gain', 's', None),
        ('silk_LTP_gain_vq_2_gain', 'silk_LTP_gain_vq_2_gain', 's', None),
        ('silk_LTP_vq_sizes', 'silk_LTP_vq_sizes', 's', None),
        ('silk_NLSF_CB1_NB_MB_Q8', 'silk_NLSF_CB1_NB_MB_Q8', 's', None),
        ('silk_NLSF_CB1_Wght_Q9', 'silk_NLSF_CB1_Wght_Q9', 's', None),
        ('silk_NLSF_CB1_iCDF_NB_MB', 'silk_NLSF_CB1_iCDF_NB_MB', 's', None),
        ('silk_NLSF_CB2_SELECT_NB_MB', 'silk_NLSF_CB2_SELECT_NB_MB', 's', None),
        ('silk_NLSF_CB2_iCDF_NB_MB', 'silk_NLSF_CB2_iCDF_NB_MB', 's', None),
        ('silk_NLSF_CB2_BITS_NB_MB_Q5', 'silk_NLSF_CB2_BITS_NB_MB_Q5', 's', None),
        ('silk_NLSF_PRED_NB_MB_Q8', 'silk_NLSF_PRED_NB_MB_Q8', 's', None),
        ('silk_NLSF_DELTA_MIN_NB_MB_Q15', 'silk_NLSF_DELTA_MIN_NB_MB_Q15', 's', None),
        ('silk_NLSF_CB1_WB_Q8', 'silk_NLSF_CB1_WB_Q8', 's', None),
        ('silk_NLSF_CB1_WB_Wght_Q9', 'silk_NLSF_CB1_WB_Wght_Q9', 's', None),
        ('silk_NLSF_CB1_iCDF_WB', 'silk_NLSF_CB1_iCDF_WB', 's', None),
        ('silk_NLSF_CB2_SELECT_WB', 'silk_NLSF_CB2_SELECT_WB', 's', None),
        ('silk_NLSF_CB2_iCDF_WB', 'silk_NLSF_CB2_iCDF_WB', 's', None),
        ('silk_NLSF_CB2_BITS_WB_Q5', 'silk_NLSF_CB2_BITS_WB_Q5', 's', None),
        ('silk_NLSF_PRED_WB_Q8', 'silk_NLSF_PRED_WB_Q8', 's', None),
        ('silk_NLSF_DELTA_MIN_WB_Q15', 'silk_NLSF_DELTA_MIN_WB_Q15', 's', None),
        ('silk_stereo_pred_quant_Q13', 'silk_stereo_pred_quant_Q13', 's', None),
        ('silk_stereo_pred_joint_iCDF', 'silk_stereo_pred_joint_iCDF', 's', None),
        ('silk_stereo_only_code_mid_iCDF', 'silk_stereo_only_code_mid_iCDF', 's', None),
        ('silk_LBRR_flags_2_iCDF', 'silk_LBRR_flags_2_iCDF', 's', None),
        ('silk_LBRR_flags_3_iCDF', 'silk_LBRR_flags_3_iCDF', 's', None),
        ('silk_lsb_iCDF', 'silk_lsb_iCDF', 's', None),
        ('silk_LTPscale_iCDF', 'silk_LTPscale_iCDF', 's', None),
        ('silk_type_offset_VAD_iCDF', 'silk_type_offset_VAD_iCDF', 's', None),
        ('silk_type_offset_no_VAD_iCDF', 'silk_type_offset_no_VAD_iCDF', 's', None),
        ('silk_NLSF_interpolation_factor_iCDF', 'silk_NLSF_interpolation_factor_iCDF', 's', None),
        ('silk_Quantization_Offsets_Q10', 'silk_Quantization_Offsets_Q10', 'flat:opus_int16', None),
        ('silk_LTPScales_table_Q14', 'silk_LTPScales_table_Q14', 's', None),
        ('silk_uniform3_iCDF', 'silk_uniform3_iCDF', 's', None),
        ('silk_uniform4_iCDF', 'silk_uniform4_iCDF', 's', None),
        ('silk_uniform5_iCDF', 'silk_uniform5_iCDF', 's', None),
        ('silk_uniform6_iCDF', 'silk_uniform6_iCDF', 's', None),
        ('silk_uniform8_iCDF', 'silk_uniform8_iCDF', 's', None),
        ('silk_NLSF_EXT_iCDF', 'silk_NLSF_EXT_iCDF', 's', None),
        ('silk_Transition_LP_B_Q28', 'silk_Transition_LP_B_Q28', 'flat:opus_int32', None),
        ('silk_Transition_LP_A_Q28', 'silk_Transition_LP_A_Q28', 'flat:opus_int32', None),
        ('silk_pitch_lag_iCDF', 'silk_pitch_lag_iCDF', 's', None),
        ('silk_pitch_delta_iCDF', 'silk_pitch_delta_iCDF', 's', None),
        ('silk_pitch_contour_iCDF', 'silk_pitch_contour_iCDF', 's', None),
        ('silk_pitch_contour_NB_iCDF', 'silk_pitch_contour_NB_iCDF', 's', None),
        ('silk_pitch_contour_10_ms_iCDF', 'silk_pitch_contour_10_ms_iCDF', 's', None),
        ('silk_pitch_contour_10_ms_NB_iCDF', 'silk_pitch_contour_10_ms_NB_iCDF', 's', None),
        ('silk_max_pulses_table', 'silk_max_pulses_table', 's', None),
        ('silk_pulses_per_block_iCDF', 'silk_pulses_per_block_iCDF', 'flat:opus_uint8', None),
        ('silk_pulses_per_block_BITS_Q5', 'silk_pulses_per_block_BITS_Q5', 'flat:opus_uint8', None),
        ('silk_rate_levels_iCDF', 'silk_rate_levels_iCDF', 'flat:opus_uint8', None),
        ('silk_rate_levels_BITS_Q5', 'silk_rate_levels_BITS_Q5', 'flat:opus_uint8', None),
        ('silk_shell_code_table0', 'silk_shell_code_table0', 's', None),
        ('silk_shell_code_table1', 'silk_shell_code_table1', 's', None),
        ('silk_shell_code_table2', 'silk_shell_code_table2', 's', None),
        ('silk_shell_code_table3', 'silk_shell_code_table3', 's', None),
        ('silk_shell_code_table_offsets', 'silk_shell_code_table_offsets', 's', None),
        ('silk_sign_iCDF', 'silk_sign_iCDF', 's', None),
        ('silk_LSFCosTab_FIX_Q12', 'silk_LSFCosTab_FIX_Q12', 's', None),
        ('silk_CB_lags_stage2_10_ms', 'silk_CB_lags_stage2_10_ms', 'flat:opus_int8', None),
        ('silk_CB_lags_stage3_10_ms', 'silk_CB_lags_stage3_10_ms', 'flat:opus_int8', None),
        ('silk_Lag_range_stage3_10_ms', 'silk_Lag_range_stage3_10_ms', 'flat:opus_int8', None),
        ('silk_CB_lags_stage2', 'silk_CB_lags_stage2', 'flat:opus_int8', None),
        ('silk_CB_lags_stage3', 'silk_CB_lags_stage3', 'flat:opus_int8', None),
        ('silk_Lag_range_stage3', 'silk_Lag_range_stage3', 'flat:opus_int8', None),
        ('silk_nb_cbk_searchs_stage3', 'silk_nb_cbk_searchs_stage3', 's', None),
        ('silk_Resampler_3_4_COEFS', 'silk_Resampler_3_4_COEFS', 's', None),
        ('silk_Resampler_2_3_COEFS', 'silk_Resampler_2_3_COEFS', 's', None),
        ('silk_Resampler_1_2_COEFS', 'silk_Resampler_1_2_COEFS', 's', None),
        ('silk_Resampler_1_3_COEFS', 'silk_Resampler_1_3_COEFS', 's', None),
        ('silk_Resampler_1_4_COEFS', 'silk_Resampler_1_4_COEFS', 's', None),
        ('silk_Resampler_1_6_COEFS', 'silk_Resampler_1_6_COEFS', 's', None),
        ('silk_Resampler_2_3_COEFS_LQ', 'silk_Resampler_2_3_COEFS_LQ', 's', None),
        ('silk_resampler_frac_FIR_12', 'silk_resampler_frac_FIR_12', 'flat:opus_int16', None),
    ]),
}

CFLAGS = [
    '-DOPUS_BUILD', '-DFIXED_POINT=1', '-DDISABLE_FLOAT_API', '-DVAR_ARRAYS',
    '-DHAVE_LRINT', '-DHAVE_LRINTF',
    '-I' + os.path.join(SRC, 'include'), '-I' + os.path.join(SRC, 'celt'),
    '-I' + os.path.join(SRC, 'silk'), '-I' + os.path.join(SRC, 'silk', 'fixed'),
    '-I' + os.path.join(SRC, 'src'), '-I' + SRC,
]


def dump(csrc, arrays):
    srcs = csrc if isinstance(csrc, (list, tuple)) else [csrc]
    lines = ['#include "%s"' % os.path.join(SRC, s).replace('\\', '/')
             for s in srcs]
    lines += ['#include <stdio.h>', 'int main(void) {', '  size_t i;']
    for cname, _, kind, count in arrays:
        n = str(count) if count else 'sizeof(%s)/sizeof(%s[0])' % (cname, cname)
        lines.append('  printf("%s");' % cname)
        if kind == 'cpx':
            lines.append('  for (i = 0; i < %s; i++) printf(" %%lld %%lld", '
                         '(long long)%s[i].r, (long long)%s[i].i);' % (n, cname, cname))
        elif kind.startswith('flat:'):
            # Multi-dimensional array flattened as its element type.
            t = kind[5:]
            lines.append('  for (i = 0; i < sizeof(%s)/sizeof(%s); i++) '
                         'printf(" %%lld", (long long)((const %s *)%s)[i]);'
                         % (cname, t, t, cname))
        else:
            lines.append('  for (i = 0; i < %s; i++) printf(" %%lld", '
                         '(long long)%s[i]);' % (n, cname))
        lines.append('  printf("\\n");')
    lines += ['  return 0;', '}']
    with tempfile.TemporaryDirectory() as tmp:
        c = os.path.join(tmp, 'dump.c')
        exe = os.path.join(tmp, 'dump.exe')
        with open(c, 'w') as f:
            f.write('\n'.join(lines))
        subprocess.check_call(['gcc', '-O0', '-w', '-o', exe, c] + CFLAGS +
                              [os.path.join(REF, 'opus_ref.dll')])
        env = dict(os.environ, PATH=REF + os.pathsep + os.environ['PATH'])
        out = subprocess.check_output([exe], env=env, text=True)
    result = {}
    for line in out.splitlines():
        parts = line.split()
        result[parts[0]] = [int(v) for v in parts[1:]]
    return result


def dart_list(name, values):
    body, line = [], '  '
    for v in values:
        item = '%d, ' % v
        if len(line) + len(item) > 79:
            body.append(line.rstrip())
            line = '  '
        line += item
    body.append(line.rstrip())
    return 'const List<int> %s = [\n%s\n];\n' % (name, '\n'.join(body))


def main():
    if not os.path.exists(os.path.join(REF, 'opus_ref.dll')):
        sys.exit('build the reference DLL first (tool/opus_ref/build_opus_ref.ps1)')
    for dart_path, (csrc, arrays) in SPECS.items():
        values = dump(csrc, arrays)
        parts = ['// GENERATED by tool/opus_ref/gen_tables.py from libopus v1.5.2',
                 '// %s (FIXED_POINT). Do not edit.' % (csrc if isinstance(csrc, str) else ', '.join(csrc)),
                 '//',
                 '// Copyright (c) Xiph.Org Foundation and contributors.',
                 '// BSD 3-clause licence: LICENSES/opus.txt.',
                 '',
                 '// ignore_for_file: constant_identifier_names',
                 '']
        for cname, dname, kind, _ in arrays:
            note = ' (C `%s`%s)' % (cname, ', interleaved r,i' if kind == 'cpx' else '')
            parts.append('/// libopus table%s.' % note)
            parts.append(dart_list(dname, values[cname]))
        path = os.path.join(OUT, dart_path)
        with open(path, 'w', newline='\n') as f:
            f.write('\n'.join(parts))
        print('wrote', os.path.relpath(path, ROOT))


if __name__ == '__main__':
    main()
