"""Check the actual app bundle. Optional source comparison needs LOOK_REFERENCE and m4-filters."""
import argparse, csv, hashlib, json, zlib
from collections import defaultdict
from pathlib import Path
import numpy as np

def unpack(block):
    n = 25
    raw = zlib.decompress(block, -15)
    b = np.frombuffer(raw, 'u1').reshape(2, n*n, n, 3).astype('i4')
    rgb = np.cumsum(b[0] + 256*b[1],axis=1) % 65536
    assert rgb.max() < 1024
    gray = rgb.reshape(-1,3)[::651,1]/1023.
    assert gray[0] < .12 and gray[-1] > .8 and np.min(np.diff(gray)) >= -.01
    return rgb.reshape(-1,3).astype('<u2')

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--source',type=Path)
    parser.add_argument('--report',type=Path,default=Path('look_checks.csv'))
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]/'GeopixProCapture/Looks'
    rows = json.loads((root/'CameraLooks.json').read_text())
    blob = (root/'CameraLooks.bin').read_bytes()
    assert len(rows)==len(set(x['id'] for x in rows))==166
    assert len(set(x['name'] for x in rows))==166
    assert len(set(x['group'] for x in rows))==9
    cursor=0
    for x in sorted(rows,key=lambda r:r['offset']):
        assert x['offset']==cursor and x['length']>0
        cursor+=x['length']
    assert cursor==len(blob)
    if args.source:
        from convert_looks import Native,scene_of,bake,sample,de00
        files={p.stem:p for p in args.source.glob('*/*.json') if not p.name.endswith('.meta.json')}
        rgb=np.random.default_rng(47).random((2048,3))
        scene=scene_of(rgb,Native.st())
    duplicates=defaultdict(list)
    report=[]
    errors=[]
    for row in rows:
        start=row['offset']
        lut=unpack(blob[start:start+row['length']])
        digest=hashlib.sha256(lut.tobytes()).hexdigest()
        duplicates[digest].append(row['id'])
        stats=dict(id=row['id'],name=row['name'],group=row['group'],rgb10_sha256=digest)
        if args.source:
            p=files[row['id'][4:]]
            meta=json.loads(p.with_suffix('.meta.json').read_text())
            assert hashlib.sha256(p.read_bytes()).hexdigest()==meta['sha256']
            assert meta['metric_source_model']=='r5' and not meta['camera_tested']
            assert all(round(meta['training_error'][key],2)==row[key] for key in ('mean','p95'))
            err=de00(bake(Native.look(p),scene),sample(lut/1023.,rgb))
            assert np.all(np.isfinite(err))
            stats.update(model_mean=float(err.mean()),model_p95=float(np.percentile(err,95)),model_max=float(err.max()))
            errors.append(err)
        report.append(stats)
    with args.report.open('w',encoding='utf-8-sig',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=report[0].keys())
        writer.writeheader()
        writer.writerows(report)
    print(len(rows),'IDs',len(duplicates),'distinct LUTs',len(set((x['title'],x['brand']) for x in rows)),'families')
    print('Duplicates:',[v for v in duplicates.values() if len(v)>1])
    if errors:
        print('Interpolation versus software model, NOT camera measurements')
        print('samples',np.size(errors),'mean',np.mean(errors),'p95',np.percentile(errors,95),'max',np.max(errors))
        print('Highest P95:',[(x['id'],round(x['model_p95'],4)) for x in sorted(report,key=lambda v:-v['model_p95'])[:5]])
if __name__=='__main__':main()
