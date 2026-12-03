#!/usr/bin/env python3
"""Regenerate the offline symbol database from its vendored source snapshot (requires PyYAML).

No network access. The source database and derived templates are ODbL 1.0; see
Vendor/Symbols/UPSTREAM.md. Catalog/previews are MIT licensed. One sample from
classes with >=3 examples is withheld from training for the ranking fixtures.
"""
from pathlib import Path
import argparse,base64,gzip,hashlib,json,re,shutil,struct
import yaml

ROOT=Path(__file__).resolve().parents[1]
def generate(source,output,fixtures):
    items=yaml.safe_load((source/'source-catalog.yaml').read_text())
    symbols=[]
    for item in items:
        if isinstance(item,str):symbols.append(dict(command=item,package='latex2e',fontenc='OT1',math=False,text=True))
        else:
            for mode in ['mathmode','textmode','bothmodes']:
                for cmd in item.get(mode,[]):symbols.append(dict(command=cmd,package=item.get('package','latex2e'),fontenc=item.get('fontenc','OT1'),math=mode!='textmode',text=mode!='mathmode'))
    css=(source/'source-previews.css').read_text();rects={}
    for match in re.finditer(r'img\.symbol([a-f0-9]+)\{width:(\d+)px;height:(\d+)px;background:[^}]+?\)\s*(-?\d+)px\s+(-?\d+)px',css):
        key,w,h,x,y=match.groups();rects[key]=[-int(x),-int(y),int(w),int(h)]
    with gzip.open(source/'source-snapshot.json.gz','rt') as stream:snapshot=json.load(stream)
    samples={base64.b64decode(k+'='*(-len(k)%4)).decode():v for k,v in snapshot.items()}
    records=[];training=[];held=[]
    for symbol in sorted(symbols,key=lambda s:(s['command'].lower(),s['package'],s['fontenc'])):
        raw=f"{symbol['package']}-{symbol['fontenc']}-{symbol['command'].replace(chr(92),'_')}"
        entries=samples.get(raw,[]);index=len(records)
        symbol.update(id=raw,preview=rects.get(hashlib.md5(raw.encode()).hexdigest()),samples=len(entries))
        records.append(symbol)
        if len(entries)>=3:held.append(dict(symbol=index,strokes=entries[-1]['strokes']));entries=entries[:-1]
        for example in entries:
            points=[p for stroke in example['strokes'] for p in stroke]
            if points:training.append((index,points))
    output.mkdir(parents=True,exist_ok=True);fixtures.mkdir(parents=True,exist_ok=True)
    (output/'catalog.json').write_text(json.dumps(dict(version=1,symbols=records),separators=(',',':')))
    with (output/'templates.bin').open('wb') as stream:
        stream.write(b'LWSYM001');stream.write(struct.pack('<I',len(training)))
        for index,points in training:
            stream.write(struct.pack('<HH',index,len(points)))
            for point in points:stream.write(struct.pack('<HH',*(max(0,min(65535,round(point[axis]*65535))) for axis in ['x','y'])))
    (fixtures/'held-out.json').write_text(json.dumps(held,separators=(',',':')))
    if source.resolve()!=output.resolve():
        for name in ['previews.png','source-catalog.yaml','source-previews.css','source-snapshot.json.gz','MIT-LICENSE-catalog.txt','MIT-LICENSE-recognizer.txt','ODbL-1.0.txt','UPSTREAM.md']:shutil.copy2(source/name,output/name)
    print(f'{len(records)} symbols, {len(training)} training examples, {len(held)} held-out examples')

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,default=ROOT/'Vendor/Symbols')
    parser.add_argument('--output',type=Path,default=ROOT/'Vendor/Symbols')
    parser.add_argument('--fixtures',type=Path,default=ROOT/'tests/Fixtures/Symbols')
    args=parser.parse_args();generate(args.source,args.output,args.fixtures)
