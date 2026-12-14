"""fetch_vp8_vectors.py - download the 62 official VP8 decoder test vectors
(libvpx's kVP8TestVectors) with their per-frame MD5s into .vpx-ref/vectors/.

Usage: python tool/vpx_ref/fetch_vp8_vectors.py
"""

import os
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, '.vpx-ref', 'vectors')
URL = 'https://storage.googleapis.com/downloads.webmproject.org/test_data/libvpx/'

NAMES = (
    ['vp80-00-comprehensive-%03d' % i for i in range(1, 19)] +
    ['vp80-01-intra-%d' % n for n in (1400, 1411, 1416, 1417)] +
    ['vp80-02-inter-%d' % n for n in (1402, 1412, 1418, 1424)] +
    ['vp80-03-segmentation-%s' % n for n in (
        '01', '02', '03', '04', '1401', '1403', '1407', '1408', '1409',
        '1410', '1413', '1414', '1415', '1425', '1426', '1427', '1432',
        '1435', '1436', '1437', '1441', '1442')] +
    ['vp80-04-partitions-%d' % n for n in (1404, 1405, 1406)] +
    ['vp80-05-sharpness-%d' % n for n in (
        1428, 1429, 1430, 1431, 1433, 1434, 1438, 1439, 1440, 1443)] +
    ['vp80-06-smallsize'])

if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for name in NAMES:
        for ext in ('.ivf', '.ivf.md5'):
            path = os.path.join(OUT, name + ext)
            if not os.path.exists(path) or os.path.getsize(path) == 0:
                urllib.request.urlretrieve(URL + name + ext, path)
    print('%d vectors in %s' % (len(NAMES), OUT))
