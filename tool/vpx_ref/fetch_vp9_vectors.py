"""fetch_vp9_vectors.py - download libvpx's official VP9 decoder test vectors
(kVP9TestVectors from the libvpx source's test/test_vectors.cc) with their
per-frame MD5s into .vpx-ref/vp9-vectors/, converting WebM to IVF.

Only 8-bit vectors are fetched (profiles 0 and 1); the 10/12-bit vp92/vp93
vectors are skipped. Needs the libvpx source unpacked by build_vpx_ref.py.

Usage: python tool/vpx_ref/fetch_vp9_vectors.py
"""

import os
import re
import struct
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = os.path.join(ROOT, '.vpx-ref', 'libvpx-1.16.0')
OUT = os.path.join(ROOT, '.vpx-ref', 'vp9-vectors')
URL = 'https://storage.googleapis.com/downloads.webmproject.org/test_data/libvpx/'


def vector_names():
    text = open(os.path.join(SRC, 'test', 'test_vectors.cc')).read()
    body = text[text.index('kVP9TestVectors[]'):]
    body = body[:body.index('};')]
    names = re.findall(r'"([^"]+\.(?:webm|ivf))"', body)
    return [n for n in names if not n.startswith(('vp92', 'vp93'))]


# --- minimal WebM (Matroska) demuxer: video track frames in order ---------

SEGMENT, CLUSTER, BLOCKGROUP = 0x18538067, 0x1F43B675, 0xA0
SIMPLEBLOCK, BLOCK, TRACKS, TRACKENTRY = 0xA3, 0xA1, 0x1654AE6B, 0xAE
TRACKNUMBER, TRACKTYPE, CODECID = 0xD7, 0x83, 0x86
VIDEO, PIXELWIDTH, PIXELHEIGHT = 0xE0, 0xB0, 0xBA
MASTERS = {SEGMENT, CLUSTER, BLOCKGROUP, TRACKS, TRACKENTRY, VIDEO}


def _vint(b, i, keep_marker):
    first = b[i]
    n = 1
    while n <= 8 and not first & (0x80 >> (n - 1)):
        n += 1
    v = first if keep_marker else first & (0xFF >> n)
    for k in range(1, n):
        v = (v << 8) | b[i + k]
    return v, n


def _elements(b, start, end):
    i = start
    while i < end:
        eid, n = _vint(b, i, True)
        i += n
        size, n = _vint(b, i, False)
        i += n
        if size == (1 << (7 * n)) - 1:  # unknown size: runs to the parent end
            size = end - i
        yield eid, i, min(i + size, end)
        i += size


def webm_frames(data):
    """Returns (width, height, [frame bytes]) of the first video track."""
    track, w, h, frames = None, 0, 0, []

    def walk(start, end):
        nonlocal track, w, h
        for eid, s, e in _elements(data, start, end):
            if eid == TRACKENTRY:
                info = {}
                for cid, cs, ce in _elements(data, s, e):
                    if cid in (TRACKNUMBER, TRACKTYPE):
                        info[cid] = int.from_bytes(data[cs:ce], 'big')
                    elif cid == VIDEO:
                        for vid, vs, ve in _elements(data, cs, ce):
                            if vid in (PIXELWIDTH, PIXELHEIGHT):
                                info[vid] = int.from_bytes(data[vs:ve], 'big')
                if info.get(TRACKTYPE) == 1 and track is None:
                    track = info[TRACKNUMBER]
                    w, h = info.get(PIXELWIDTH, 0), info.get(PIXELHEIGHT, 0)
            elif eid in (SIMPLEBLOCK, BLOCK):
                num, n = _vint(data, s, False)
                flags = data[s + n + 2]
                if flags & 0x06:
                    raise ValueError('laced blocks are not supported')
                if num == track:
                    frames.append(bytes(data[s + n + 3:e]))
            elif eid in MASTERS:
                walk(s, e)

    walk(0, len(data))
    return w, h, frames


def download(url):
    # The download server drops connections now and then; retry with backoff.
    for attempt in range(12):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                return r.read()
        except OSError:
            if attempt == 11:
                raise
            time.sleep(min(2 ** attempt, 30))


def write_ivf(path, w, h, frames):
    with open(path, 'wb') as f:
        f.write(b'DKIF' + struct.pack('<HHIHHIII', 0, 32, 0x30395056, w, h,
                                      30, 1, len(frames)) + b'\0' * 4)
        for i, fr in enumerate(frames):
            f.write(struct.pack('<IQ', len(fr), i) + fr)


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    names = vector_names()
    for name in names:
        stem = name.rsplit('.', 1)[0]
        ivf = os.path.join(OUT, stem + '.ivf')
        md5 = os.path.join(OUT, stem + '.ivf.md5')
        if not os.path.exists(md5) or os.path.getsize(md5) == 0:
            open(md5, 'wb').write(download(URL + name + '.md5'))
        if os.path.exists(ivf) and os.path.getsize(ivf) > 0:
            continue
        data = download(URL + name)
        if name.endswith('.ivf'):
            open(ivf, 'wb').write(data)
        else:
            write_ivf(ivf, *webm_frames(data))
    print('%d vectors in %s' % (len(names), OUT))
