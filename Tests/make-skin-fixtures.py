# SPDX-License-Identifier: GPL-3.0-or-later
"""Original minimal Delta skin fixtures, no third-party skin assets."""
import copy,json,struct,sys,warnings,zipfile,zlib
from pathlib import Path
out=Path(sys.argv[1]);out.mkdir(parents=True,exist_ok=True)
def chunk(name,data):return struct.pack('>I',len(data))+name+data+struct.pack('>I',zlib.crc32(name+data))
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',2,2,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(b'\0'+b'\0\0\0\xff'*2+b'\0'+b'\0\0\0\xff'*2))+chunk(b'IEND',b'')
def rect(x,y,w,h):return dict(x=x,y=y,width=w,height=h)
def manifest(system):
 dual=system in ['3ds','ds']; keys=['a','b','start','select','menu']
 if system in ['3ds','ds','gba']:keys+=['l','r']
 if dual:keys+=['x','y']
 if system=='3ds':keys+=['circle']
 layouts={}
 for orientation,w,h in [('portrait',400,800),('landscape',800,400)]:
  items=[dict(inputs={k:k for k in ['up','down','left','right']},frame=rect(10,100,80,80))]
  for n,k in enumerate(keys):
   inputs={x:'leftThumbstick'+x.title() for x in ['up','down','left','right']} if k=='circle' else [k]
   items.append(dict(inputs=inputs,frame=rect(10+n%5*55,280+n//5*50,44,44)))
  screens=[dict(outputFrame=rect(120,40,240,144 if system=='3ds' else 180))]
  if dual:screens.append(dict(outputFrame=rect(120,190,100,75)))
  layouts[orientation]=dict(mappingSize=dict(width=w,height=h),assets=dict(resizable='controller.png'),screens=screens,items=items)
 return dict(name='Original '+system.upper()+' test skin',identifier='test.claw.'+system,gameTypeIdentifier='com.rileytestut.delta.game.'+('ds' if system=='ds' else system),representations=dict(iphone=dict(standard=layouts)))
def write(name,value,extra=None,compression=zipfile.ZIP_DEFLATED):
 with zipfile.ZipFile(out/(name+'.deltaskin'),'w',compression=compression) as z:
  z.writestr('info.json',json.dumps(value));z.writestr('controller.png',png)
  z.writestr('empty-credit.txt',b'')
  for n,data in (extra or {}).items():z.writestr(n,data)
for system in ['3ds','ds','gba','gb','gbc','nes']:write(system,manifest(system))
v=manifest('gb');v['gameTypeIdentifier']='public.aoshuang.game.gb';write('manic',v)
(out/'manic.manicskin').write_bytes((out/'manic.deltaskin').read_bytes())

# Original Manic-compatible packages exercise both common archive layouts.
# All variants reference the same two images so the installed cache must
# contain only two normalized files, even with multiple visually mapped keys.
def manic_skin(system, identifier):
    value = manifest(system)
    value['gameTypeIdentifier'] = identifier
    value['vendorSettings'] = {'controls': [{'futureProperty': True}], 'version': 99}
    layouts = value['representations']['iphone']
    for variant in layouts['standard'].values():
        variant['manicOptions'] = {'controls': None, 'layout': 'new'}
        variant['assets']['vendorMetadata'] = {'scale': 2}
        variant['items'][0]['inputs']['editor'] = {'snapToGrid': True}
        for item in variant['items']:
            if item['inputs'] == ['a']:
                item['inputs'] = 'A'
                item['asset'] = {'normal': 'Art/Key.PNG'}
                item['manicEffect'] = {'unknown': [1, 2, 3]}
            elif item['inputs'] == ['b']:
                item['asset'] = 'Art/Key.PNG'
            elif item['inputs'] in (['l'], ['r']):
                item['inputs'] = [item['inputs'][0].upper() + '1']
        variant['items'].append(dict(inputs=['unsupportedShortcut'], frame=rect(2, 2, 20, 20)))
    layouts['edgeToEdge'] = copy.deepcopy(layouts['standard'])
    return value

def write_manic(filename, value, folder='', background=png):
    with zipfile.ZipFile(out / filename, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        if folder:
            archive.writestr(folder, b'')
        archive.writestr(folder + ('Info.JSON' if folder else 'info.json'), json.dumps(value))
        name = value['representations']['iphone']['standard']['landscape']['assets']['resizable']
        archive.writestr(folder + name, background)
        archive.writestr(folder + 'Art/Key.PNG', png)

for platform, alias in [('3ds', 'N3DS'), ('ds', 'NDS'), ('gba', 'GameBoyAdvance'),
                        ('gb', 'GameBoy'), ('gbc', 'GameBoyColor'), ('nes', 'Famicom')]:
    tag = 'nds' if platform == 'ds' else platform
    write_manic(tag + '.MaNiCsKiN', manic_skin(platform, 'public.aoshuang.game.' + platform.upper()))
    write_manic(tag + '-wrapped.manicskin', manic_skin(platform, 'com.ManicEmu.game.' + alias + '.skin'), 'Wrapped/')

# Build a tiny one-page vector background without adding a PDF dependency to CI.
def vector_background():
    commands = b'0.5 g 5 5 20 20 re f\n'
    objects = [
        b'<< /Type /Catalog /Pages 2 0 R >>',
        b'<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
        b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 80] /Resources << >> /Contents 4 0 R >>',
        b'<< /Length %d >>\nstream\n' % len(commands) + commands + b'endstream',
    ]
    pdf = b'%PDF-1.4\n'
    table = b'xref\n0 5\n0000000000 65535 f \n'
    for index, obj in enumerate(objects, start=1):
        table += b'%010d 00000 n \n' % len(pdf)
        pdf += b'%d 0 obj\n' % index + obj + b'\nendobj\n'
    return pdf + table + b'trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % len(pdf)

vector = manic_skin('3ds', 'com.manic.game.nintendo3dsxl')
for trait in vector['representations']['iphone'].values():
    for variant in trait.values():
        variant['assets']['resizable'] = 'Art/Pad.pdf'
write_manic('3ds-pdf.manicskin', vector, 'Floating/', vector_background())
write_manic('unsupported.manicskin', manic_skin('nes', 'public.aoshuang.game.snes'))
missing = manic_skin('gb', 'public.aoshuang.game.gb')
missing['representations']['iphone']['standard']['portrait']['assets']['resizable'] = 'absent.png'
write_manic('missing-art.manicskin', missing, 'Wrapped/')
with zipfile.ZipFile(out / 'ambiguous.manicskin', 'w') as archive:
    for path in ['info.json', 'Wrapped/INFO.JSON']:
        archive.writestr(path, json.dumps(manifest('gb')))
    archive.writestr('controller.png', png)
    archive.writestr('Wrapped/controller.png', png)
write('stored',manifest('gb'),compression=zipfile.ZIP_STORED)
write('traversal',manifest('gb'),{'../escape.txt':b'no'})
v=manifest('gb');v['gameTypeIdentifier']='unsupported.psp';write('wrong-system',v)
v=manifest('gb');v['representations']['iphone']['standard']['portrait']['items']=[i for i in v['representations']['iphone']['standard']['portrait']['items'] if i['inputs']!=['menu']];write('missing-menu',v)
v=manifest('gb');v['representations']['iphone']['standard']['portrait']['assets']['resizable']='../controller.png';write('resource-traversal',v)
v=manifest('gb');v['representations']['iphone']['standard']['portrait']['items'][0]['frame']['width']=99999;write('bad-frame',v)
v=manifest('gb');v['representations']['iphone']['standard']['portrait']['items'].append(dict(inputs=['unsupportedExtension'],frame=rect(1,1,20,20)));write('optional-action',v)
with zipfile.ZipFile(out/'bad-image.deltaskin','w',compression=zipfile.ZIP_DEFLATED) as z:
 z.writestr('info.json',json.dumps(manifest('gb')));z.writestr('controller.png',b'not an image')
with warnings.catch_warnings():
 warnings.simplefilter('ignore')
 with zipfile.ZipFile(out/'duplicate.deltaskin','w') as z:
  z.writestr('info.json','{}');z.writestr('info.json','{}')
with zipfile.ZipFile(out/'symlink.deltaskin','w') as z:
 entry=zipfile.ZipInfo('link');entry.create_system=3;entry.external_attr=0o120777<<16;z.writestr(entry,'../outside')
b=bytearray((out/'stored.deltaskin').read_bytes());local=30+struct.unpack_from('<H',b,26)[0]+struct.unpack_from('<H',b,28)[0];b[local]^=1;(out/'corrupt.deltaskin').write_bytes(b)
b=bytearray((out/'gb.deltaskin').read_bytes());central=b.index(b'PK\x01\x02');struct.pack_into('<I',b,central+24,128*1024*1024);(out/'oversized.deltaskin').write_bytes(b)
(out/'not-a-skin.deltaskin').write_bytes(b'not a zip')

v=manifest('ds')
for variant in v['representations']['iphone']['standard'].values():
 item=copy.deepcopy(variant['items'][0]);item['frame']=rect(10,190,70,70)
 item['thumbstick']=dict(name='controller.png',width=70,height=70)
 variant['items'].append(item)
write('digital-thumbstick',v)

# The same input may intentionally appear in more than one visual region.
# Both frames must survive import and artwork drawing.
v=manifest('gb')
for variant in v['representations']['iphone']['standard'].values():
 item=copy.deepcopy(next(i for i in variant['items'] if i['inputs']==['a']))
 item['frame']=rect(300,10,40,40)
 variant['items'].append(item)
write('duplicate-controls',v)

# Both canvas kinds, used to verify edge-to-edge fill and standard fit.
v=manifest('gb');v['name']='Original edge-to-edge test skin'
v['representations']['iphone']['edgeToEdge']=copy.deepcopy(v['representations']['iphone']['standard'])
for orientation,w,h in [('portrait',390,844),('landscape',844,390)]:
 v['representations']['iphone']['edgeToEdge'][orientation]['mappingSize']=dict(width=w,height=h)
write('edge-to-edge',v)

# Valid, highly compressible 33.5M-pixel source. Build rows incrementally so the
# fixture generator itself never allocates the 128 MiB decoded bitmap.
compressor=zlib.compressobj()
compressed=[]
for _ in range(4096):compressed.append(compressor.compress(b'\0'*(1+8192*4)))
compressed.append(compressor.flush())
(out/'oversized-source.png').write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',8192,4096,8,6,0,0,0))+chunk(b'IDAT',b''.join(compressed))+chunk(b'IEND',b''))
