"""Bakes the 166 A7 IV colour files into the app's look pack.

  LOOK_REFERENCE=<a7c2-tools>/src/looks/looktool/r5fit/data \\
  python3 bake.py <sony-a7r5-custom-firmware>/m4-filters ../../GeopixProCapture/Looks

CameraLooks.json: list of {id, title, name, group, mean, p95, offset, length} in the order the app shows.
CameraLooks.bin:  per look one raw DEFLATE block of a 25-point cube, red fastest, RGB, 10 bit values as
                  16 bit differences along red (first of each row absolute), low bytes first, then high.
"""
import json, re, sys, zlib
from pathlib import Path
import numpy as np
from convert_looks import Native, bake, grid_scene

N = 25
GROUPS = [('富士数码-xe5', 'X-E5'), ('富士数码-gfx100s2', 'GFX100S II'), ('Fuji Positive', 'Fuji Slide'),
          ('Fuji Negative', 'Fuji Negative'), ('Kodak', 'Kodak'), ('Kodachrome', 'Kodachrome'), ('Nikon', 'Nikon'),
          ('Leica', 'Leica'), ('Canon', 'Canon'), ('理光', 'Ricoh'), ('Other', 'Other')]
FIX = {'P400': 'Kodak Portra 400 NB', 'NMEL': 'Nikon Melancholic', 'M10R-ST': 'Leica M10-R Standard',
       'LLMC': 'Leica MC', 'FC': 'Forte Chrome', 'GR3X_NEG': 'GR3X Negative',
       'GR3X_POSI': 'GR3X Positive', 'GR_1996': 'GR 1996', 'Fuji_C200': 'Fuji C200',
       'Kodak_5219_CraneGreen': 'Kodak 5219 Crane Green', 'Kodak_SOFT_Cool': 'Kodak Soft Cool'}
FUJI = {'ASTIA': 'Astia', 'CLASSIC CHROME': 'Classic Chrome', 'ETERNA BLEACH BYPASS': 'Eterna Bleach Bypass',
        'ETERNA': 'Eterna', 'CLASSIC Neg.': 'Classic Neg.', 'PRO Neg. Hi': 'Pro Neg. Hi', 'NOSTALGIC Neg.': 'Nostalgic Neg.',
        'PRO Neg. Std': 'Pro Neg. Std', 'PROVIA': 'Provia', 'REALA ACE': 'Reala Ace', 'Velvia': 'Velvia'}


def names(key, source, group):
    """(short title under the picture, full name)."""
    n = FIX.get(key) or FUJI.get(source) or source
    n = re.sub(r'^Elite ', '', n).replace('_', ' ')
    n = re.sub(r'(Portra|Gold|Ektar|Superia|Velvia|Provia|Pro)(?=\d)', r'\1 ', n).replace('EktachromeE100', 'Ektachrome E100')
    n = n.replace('Cross processing', 'Cross Processing')
    if n.startswith('LL '):
        n = 'Leica ' + n[3:]
    linear = n.endswith(' (linear)')
    n = n.removesuffix(' (linear)')
    if group in ('X-E5', 'GFX100S II'):
        return n, f'{n} · {group}'
    brand = {'Fuji Slide': 'Fuji', 'Fuji Negative': 'Fuji'}.get(group, group)
    t = n.removeprefix(brand + ' ') if group != 'Other' else n
    t = t.replace('Bleach Bypass', 'Bleach').replace('Cross Processing', 'Cross').replace('Kodachrome ', '')
    return (t + ' Lin', n + ' Linear') if linear else (t, n)


def pack(table):
    q = np.round(table * 1023).astype(np.int32).reshape(-1, N, 3)
    q[:, 1:] -= q[:, :-1].copy()
    raw = (q & 0xffff).astype('<u2').reshape(-1)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress((raw & 255).astype(np.uint8).tobytes() + (raw >> 8).astype(np.uint8).tobytes()) + c.flush()


def main(source, out):
    scene = grid_scene(N, Native.st())
    index, blob, seen = [], b'', {}
    for folder, group in GROUPS:
        rows = []
        for path in sorted(Path(source, folder).glob('*.json')):
            if path.name.endswith('.meta.json'):
                continue
            meta = json.loads(path.with_suffix('.meta.json').read_text())
            fit = meta['training_error']
            assert fit['status'] == 'available' and fit['metric'] == 'ΔE00', path
            title, name = names(path.stem, meta['name'], group)
            rows.append((title.endswith(' Lin'), path, title, name, fit))
        for _, path, title, name, fit in sorted(rows, key=lambda r: r[0]):
            table = bake(Native.look(path), scene)
            data = pack(table)
            if data in seen:
                print('same colours:', name, '=', seen[data])
            seen[data] = name
            index.append(dict(id='cam:' + path.stem, title=title, name=name, group=group, mean=round(fit['mean'], 2),
                              p95=round(fit['p95'], 2), offset=len(blob), length=len(data)))
            blob += data
    assert len({r['id'] for r in index}) == len(index) and len({r['name'] for r in index}) == len(index)
    Path(out, 'CameraLooks.bin').write_bytes(blob)
    Path(out, 'CameraLooks.json').write_text('[\n' + ',\n'.join(json.dumps(r, ensure_ascii=False) for r in index) + '\n]\n')
    print(len(index), 'looks', round(len(blob) / 1e6, 2), 'MB, nodes not repaired:', scene[2])


if __name__ == '__main__':
    main(*sys.argv[1:3])
