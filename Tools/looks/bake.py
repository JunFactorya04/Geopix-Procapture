"""Bakes the 166 A7 IV colour files into the app's look pack.

  LOOK_REFERENCE=<a7c2-tools>/src/looks/looktool/r5fit/data \\
  python3 bake.py <sony-a7r5-custom-firmware>/m4-filters ../../GeopixProCapture/Looks

CameraLooks.json: list of {id, title, variant, brand, name, group, mean, p95, offset, length} in the order the app shows.
CameraLooks.bin:  per look one raw DEFLATE block of a 25-point cube, red fastest, RGB, 10 bit values as
                  16 bit differences along red (first of each row absolute), low bytes first, then high.
"""
import json, re, sys, zlib
from pathlib import Path
import numpy as np
from convert_looks import Native, bake, grid_scene

N = 25
SOURCES = [('富士数码-xe5', 'X-E5'), ('富士数码-gfx100s2', 'GFX100S II'), ('Fuji Positive', 'Fuji Slide'),
          ('Fuji Negative', 'Fuji Negative'), ('Kodak', 'Kodak'), ('Kodachrome', 'Kodachrome'), ('Nikon', 'Nikon'),
          ('Leica', 'Leica'), ('Canon', 'Canon'), ('理光', 'Ricoh'), ('Other', 'Other')]
# What each look is for: the maker's own purpose where there is one (Astia and Pro Neg. for portraits, Velvia
# for landscapes...), otherwise how it renders. The app shows the groups in this order.
USES = {
    'Portrait': 'AS-XE5 AS NH-XE5 NH NS-XE5 NS PORTRA400-B P400 PORTRA400-B-L PORTRA400-NB-L Kodak_Portra400 '
                'PORTRA160-B PORTRA160-NB PORTRA160-B-L PORTRA160-NB-L PORTRA800-B PORTRA800-NB PORTRA800-B-L PORTRA800-NB-L '
                '400H-B 400H-NB 400H-B-L 400H-NB-L 160NS-B 160NS-NB 160NS-B-L 160NS-NB-L NPORT NRTP CP CPSN CPST',
    'Landscape': 'VN-XE5 VN RVP50-B RVP50-NB RVP50-B-L RVP50-NB-L RVP100-B RVP100-NB RVP100-B-L RVP100-NB-L '
                 'RDP100-B RDP100-NB RDP100-B-L RDP100-NB-L EKT100-B EKT100-NB EKT100-B-L EKT100-NB-L Kodak_Ektar100 '
                 'E100-B E100-NB E100-B-L E100-NB-L NLAND NVIV LLVIV CLS CAH CEM CTW CCLR RVIV',
    'Everyday': 'PV-XE5 PV RA-XE5 RA NSTD NNEUT NFC NSUN LLSTD LLNAT LM9S LM9E M10R-ST CST CFA CNT CFD RSTD',
    'Street': 'CC-XE5 CC NC-XE5 NC SUP400-B SUP400-NB SUP400-B-L SUP400-NB-L RXP400-B RXP400-NB RXP400-B-L RXP400-NB-L '
              'LLCLS LLCON LLCHR LLMC RP RN GR3X_NEG GR3X_POSI GR_1996 FC',
    'Cinema': 'ET-XE5 ET EBB-XE5 EBB Kodak_5219 Kodak_5219_CraneGreen Kodak_5219_XH Kodak_5207 LLCIN LLTEA LLBL LLET '
              'RCIN-G RCIN-Y RBB RBB-W RBB-C NBLE NDRA NSOMB',
    'Vintage': 'NN NN-XE5 K64-87-B K64-87-NB K64-87-PR K64-09-B K64-09-NB K64-09-PR K25-B K25-NB K25-PR '
               'G200-B G200-NB G200-B-L G200-NB-L Kodak_Gold200 Fuji_C200 LLBR CNS RRETRO',
    'Soft': 'NDRE NMEL NMORN NPURE NFLAT NSIL LLPUR Kodak_SOFT_Cool',
    'B&W': 'NCHA NCAR NGRAPH NBLU LLGW LLBLU',
    'Creative': 'NPOP NPINK NRED NDEN NTOY RCP-B RCP-M RCP-Y',
}
USE = {key: use for use, keys in USES.items() for key in keys.split()}
FIX = {'P400': 'Kodak Portra 400 NB', 'NMEL': 'Nikon Melancholic', 'M10R-ST': 'Leica M10-R Standard',
       'LLMC': 'Leica MC', 'FC': 'Forte Chrome', 'GR3X_NEG': 'GR3X Negative',
       'GR3X_POSI': 'GR3X Positive', 'GR_1996': 'GR 1996', 'Fuji_C200': 'Fuji C200',
       'Kodak_5219_CraneGreen': 'Kodak 5219 Crane Green', 'Kodak_SOFT_Cool': 'Kodak Soft Cool'}
FUJI = {'ASTIA': 'Astia', 'CLASSIC CHROME': 'Classic Chrome', 'ETERNA BLEACH BYPASS': 'Eterna Bleach Bypass',
        'ETERNA': 'Eterna', 'CLASSIC Neg.': 'Classic Neg.', 'PRO Neg. Hi': 'Pro Neg. Hi', 'NOSTALGIC Neg.': 'Nostalgic Neg.',
        'PRO Neg. Std': 'Pro Neg. Std', 'PROVIA': 'Provia', 'REALA ACE': 'Reala Ace', 'Velvia': 'Velvia'}


# (title, variant) where the file name's own scheme does not give them.
FAMILY = {
    'P400': ('Portra 400', 'NB'), 'Kodak_Portra400': ('Portra 400', 'Alt'), 'Kodak_Gold200': ('Gold 200', 'Alt'),
    'Kodak_Ektar100': ('Ektar 100', 'Alt'), 'Kodak_5219': ('5219', 'Standard'), 'Kodak_5219_XH': ('5219', 'XH'),
    'Kodak_5219_CraneGreen': ('5219', 'Crane Green'), 'GR3X_NEG': ('GR3X', 'Negative'), 'GR3X_POSI': ('GR3X', 'Positive'),
    'RBB': ('Bleach Bypass', 'Standard'), 'RBB-W': ('Bleach Bypass', 'Warm'), 'RBB-C': ('Bleach Bypass', 'Cold'),
    'RCIN-G': ('Cinema', 'Green'), 'RCIN-Y': ('Cinema', 'Yellow'), 'RCP-B': ('Cross Process', 'Blue'),
    'RCP-M': ('Cross Process', 'Magenta'), 'RCP-Y': ('Cross Process', 'Yellow'), 'LM9E': ('M9', 'Embedded'),
    'LM9S': ('M9', 'Standard'),
}


def names(key, source, group):
    """(title of the family, variant or '', maker, full name). A family is one picture in the app."""
    n = FIX.get(key) or FUJI.get(source) or source
    n = re.sub(r'^Elite ', '', n).replace('_', ' ')
    n = re.sub(r'(Portra|Gold|Ektar|Superia|Velvia|Provia|Pro)(?=\d)', r'\1 ', n).replace('EktachromeE100', 'Ektachrome E100')
    n = n.replace('Cross processing', 'Cross Processing').replace(' (linear)', ' Linear')
    if n.startswith('LL '):
        n = 'Leica ' + n[3:]
    if group in ('X-E5', 'GFX100S II'):
        return n, group, 'Fujifilm', f'{n} · {group}'
    brand = {'Fuji Slide': 'Fuji', 'Fuji Negative': 'Fuji', 'Kodachrome': 'Kodak'}.get(group, group)
    if group == 'Other':
        first = n.split()[0]
        brand = first if first in ('Kodak', 'Fuji') else 'Ricoh' if first.startswith('GR') else 'Film'
    title, variant = n.removeprefix(brand + ' '), ''
    if key in FAMILY:
        title, variant = FAMILY[key]
    elif m := re.match(r'(.*?) ((?:(?:2009|1987) )?(?:B|NB|PR)(?: Linear)?)$', title):
        title, variant = m.groups()
    return title, variant, brand, n


def pack(table):
    q = np.round(table * 1023).astype(np.int32).reshape(-1, N, 3)
    q[:, 1:] -= q[:, :-1].copy()
    raw = (q & 0xffff).astype('<u2').reshape(-1)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress((raw & 255).astype(np.uint8).tobytes() + (raw >> 8).astype(np.uint8).tobytes()) + c.flush()


def main(source, out):
    scene = grid_scene(N, Native.st())
    index, blob, seen = [], b'', {}
    for folder, group in SOURCES:
        for path in sorted(Path(source, folder).glob('*.json')):
            if path.name.endswith('.meta.json'):
                continue
            meta = json.loads(path.with_suffix('.meta.json').read_text())
            fit = meta['training_error']
            assert fit['status'] == 'available' and fit['metric'] == 'ΔE00', path
            title, variant, brand, name = names(path.stem, meta['name'], group)
            data = pack(bake(Native.look(path), scene))
            if data in seen:
                print('same colours:', name, '=', seen[data])
            seen[data] = name
            index.append(dict(id='cam:' + path.stem, title=title, variant=variant, brand=brand, name=name, group=USE[path.stem],
                              mean=round(fit['mean'], 2), p95=round(fit['p95'], 2), offset=len(blob), length=len(data)))
            blob += data
    assert {r['id'][4:] for r in index} == set(USE), 'USES names a look that does not exist'
    order = [key for keys in USES.values() for key in keys.split()]
    index.sort(key=lambda r: order.index(r['id'][4:]))
    assert len({r['id'] for r in index}) == len(index) and len({r['name'] for r in index}) == len(index)
    Path(out, 'CameraLooks.bin').write_bytes(blob)
    Path(out, 'CameraLooks.json').write_text('[\n' + ',\n'.join(json.dumps(r, ensure_ascii=False) for r in index) + '\n]\n')
    print(len(index), 'looks', round(len(blob) / 1e6, 2), 'MB, nodes not repaired:', scene[2])


if __name__ == '__main__':
    main(*sys.argv[1:3])
