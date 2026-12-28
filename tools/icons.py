#!/usr/bin/env python3
"""icons.py MINECRAFT_DIR CLIENT_JAR OUT_DIR [namespace:item ...]
Draws 16x16 inventory icons of all items from the mod files, for panel.lua on a ComputerCraft computer.
OUT/<ns>.idx: "\npath offset\n" lines; OUT/<ns>.bin at offset: n, n*(r,g,b), 256 colour numbers (0 = clear).
With item names it only writes a preview, preview.png. Run it again after adding mods."""
import sys, os, io, re, json, glob, zipfile, functools, hashlib, multiprocessing as mp
import numpy as np
from PIL import Image

MC, CLIENT, OUT = sys.argv[1:4]
S, TILE = 48, (0x1C, 0x25, 0x31)
WANT = re.compile(r'^assets/([^/]+)/(models/.+\.json|textures/.+\.png)$')

def sources():
    """asset path -> (jar, nested jar, name) or a file; later ones win, KubeJS last"""
    where = {}
    def scan(z, jar, inner):
        for n in z.namelist():
            if WANT.match(n): where[n] = (jar, inner, n)
    for jar in [CLIENT] + sorted(glob.glob(MC + '/mods/*.jar')):
        try:
            z = zipfile.ZipFile(jar)
            for n in z.namelist():
                if n.startswith('META-INF/jarjar/') and n.endswith('.jar'):
                    try: scan(zipfile.ZipFile(io.BytesIO(z.read(n))), jar, n)
                    except zipfile.BadZipFile: pass
            scan(z, jar, None)
        except zipfile.BadZipFile: pass
    base = MC + '/kubejs/'
    for root, _, files in os.walk(base + 'assets'):
        for f in files:
            p = os.path.relpath(os.path.join(root, f), base)
            if WANT.match(p): where[p] = (None, None, os.path.join(root, f))
    return where

WHERE = {}
@functools.lru_cache(None)
def opened(jar, inner):
    z = zipfile.ZipFile(jar)
    return zipfile.ZipFile(io.BytesIO(z.read(inner))) if inner else z
def load(path):
    w = WHERE.get(path)
    if not w: return None
    try: return opened(w[0], w[1]).read(w[2]) if w[0] else open(w[2], 'rb').read()
    except Exception: return None

def split(ref):
    ns, _, p = ref.partition(':')
    return (ns, p) if p else ('minecraft', ns)
@functools.lru_cache(20000)
def raw_model(ns, path):
    b = load(f'assets/{ns}/models/{path}.json')
    if not b: return None
    try: m = json.loads(b.decode('utf-8-sig'), strict=False)
    except Exception: return None
    return m if isinstance(m, dict) else None
@functools.lru_cache(4000)
def texture(ref):
    ns, p = split(ref)
    b = load(f'assets/{ns}/textures/{p}.png')
    if not b: return None
    try: im = Image.open(io.BytesIO(b)).convert('RGBA')
    except Exception: return None
    w, h = im.size
    if h > w and h % w == 0: im = im.crop((0, 0, w, w)) # first frame of an animation
    if im.size[0] > 64: im = im.resize((64, max(1, 64 * im.size[1] // im.size[0])), Image.BOX)
    return np.asarray(im, dtype=np.float32) / 255

def flatten(m, depth=0):
    """follows the parents: textures, elements, gui transform, generated?, loader model"""
    out = {'textures': {}, 'elements': None, 'gui': None, 'flat': False, 'entity': False, 'loader': None, 'light': None}
    while m and depth < 20:
        for k, v in (m.get('textures') or {}).items():
            if isinstance(v, dict): v = v.get('sprite') or v.get('texture')
            if isinstance(v, str): out['textures'].setdefault(k, v)
        if out['elements'] is None and m.get('elements'): out['elements'] = m['elements']
        gui = (m.get('display') or {}).get('gui') if isinstance(m.get('display'), dict) else None
        if out['gui'] is None and gui: out['gui'] = gui
        if out['light'] is None and m.get('gui_light'): out['light'] = m['gui_light']
        if out['loader'] is None and m.get('loader'): out['loader'] = m
        parent = m.get('parent')
        if not isinstance(parent, str): break
        ns, p = split(parent)
        if p == 'builtin/generated' or (ns == 'minecraft' and p in ('item/generated', 'item/handheld')): out['flat'] = True
        if p == 'builtin/entity': out['entity'] = True
        m = raw_model(ns, p)
        depth += 1
    return out
def tex_of(textures, ref):
    for _ in range(12):
        if not isinstance(ref, str): return None
        if ref.startswith('#'): ref = textures.get(ref[1:])
        elif ref in textures and ':' not in ref and '/' not in ref: ref = textures[ref]
        else: return texture(ref)
    return None

def rot(axis, deg):
    a = np.radians(deg); c, s = np.cos(a), np.sin(a)
    return np.array({'x': [[1, 0, 0], [0, c, -s], [0, s, c]], 'y': [[c, 0, s], [0, 1, 0], [-s, 0, c]], 'z': [[c, -s, 0], [s, c, 0], [0, 0, 1]]}[axis])
def corners(d, f, t):
    """corner points in the order top left, bottom left, top right of the texture"""
    (a, b, c), (x, y, z) = f, t
    return {'north': [(x, y, c), (x, b, c), (a, y, c)], 'south': [(a, y, z), (a, b, z), (x, y, z)],
            'west': [(a, y, c), (a, b, c), (a, y, z)], 'east': [(x, y, z), (x, b, z), (x, y, c)],
            'up': [(a, y, c), (a, y, z), (x, y, c)], 'down': [(a, b, z), (a, b, c), (x, b, z)]}[d]
def default_uv(d, f, t):
    (a, b, c), (x, y, z) = f, t
    return {'north': (16 - x, 16 - y, 16 - a, 16 - b), 'south': (a, 16 - y, x, 16 - b), 'west': (c, 16 - y, z, 16 - b),
            'east': (16 - z, 16 - y, 16 - c, 16 - b), 'up': (a, c, x, z), 'down': (a, 16 - z, x, 16 - c)}[d]
SHADE = {'up': 1.0, 'down': 0.5, 'north': 0.8, 'south': 0.8, 'west': 0.6, 'east': 0.6}
GUI = {'rotation': [30, 225, 0], 'scale': [0.625] * 3, 'translation': [0, 0, 0]}
PX = np.stack(np.meshgrid(np.arange(S) + .5, np.arange(S) + .5), -1).astype(np.float32)

def draw(parts, gui, flatlight, green):
    r, sc, tr = (list(gui.get(k) or d) for k, d in (('rotation', [0, 0, 0]), ('scale', [1, 1, 1]), ('translation', [0, 0, 0])))
    M = rot('x', r[0]) @ rot('y', r[1]) @ rot('z', r[2]) @ np.diag(sc)
    img = np.zeros((S, S, 4), np.float32); depth = np.full((S, S), -1e9, np.float32)
    faces = []
    for textures, elements in parts:
        for e in elements[:400]:
            f, t = e['from'], e['to']
            R, org = np.eye(3), np.zeros(3)
            er = e.get('rotation')
            if er and 'axis' in er:
                R = rot(er['axis'], er.get('angle', 0)); org = np.array(er.get('origin', [8, 8, 8]), float)
                if er.get('rescale'):
                    k = 1 / np.cos(np.radians(er.get('angle', 0))); R = R @ np.diag([1 if a == er['axis'] else k for a in 'xyz'])
            for d, face in (e.get('faces') or {}).items():
                if d not in SHADE: continue
                p = np.array(corners(d, f, t), float)
                p = ((p - org) @ R.T + org - 8) @ M.T + np.array(tr)
                p[:, 0] = (p[:, 0] + 8) * S / 16; p[:, 1] = (8 - p[:, 1]) * S / 16
                u, v = p[2] - p[0], p[1] - p[0]
                det = u[0] * v[1] - u[1] * v[0]
                if det <= 1e-3: continue # seen from behind or edge-on
                faces.append((p, u, v, det, face, d, textures, f, t))
    clear = []
    def paint(p, u, v, det, face, d, textures, f, t, late):
        tex = tex_of(textures, face.get('texture'))
        if tex is None: return
        if not late and np.any((tex[..., 3] > .05) & (tex[..., 3] < .95)): clear.append((p, u, v, det, face, d, textures, f, t)); return
        x0, x1 = max(0, int(min(p[0][0], p[0][0] + u[0], p[0][0] + v[0], p[0][0] + u[0] + v[0]))), min(S, int(max(p[0][0], p[0][0] + u[0], p[0][0] + v[0], p[0][0] + u[0] + v[0])) + 1)
        y0, y1 = max(0, int(min(p[0][1], p[0][1] + u[1], p[0][1] + v[1], p[0][1] + u[1] + v[1]))), min(S, int(max(p[0][1], p[0][1] + u[1], p[0][1] + v[1], p[0][1] + u[1] + v[1])) + 1)
        if x0 >= x1 or y0 >= y1: return
        q = PX[y0:y1, x0:x1] - p[0][:2]
        a = (q[..., 0] * v[1] - q[..., 1] * v[0]) / det
        b = (u[0] * q[..., 1] - u[1] * q[..., 0]) / det
        z = p[0][2] + a * u[2] + b * v[2]
        ok = (a >= 0) & (a < 1) & (b >= 0) & (b < 1) & (z > depth[y0:y1, x0:x1] - (0 if late else -1e-4))
        if not ok.any(): return
        for _ in range(int(face.get('rotation', 0)) // 90 % 4): a, b = b, 1 - a
        uv = face.get('uv') or default_uv(d, f, t)
        h, w = tex.shape[:2]
        c = tex[np.clip(((uv[1] + (uv[3] - uv[1]) * b) / 16 * h).astype(int), 0, h - 1), np.clip(((uv[0] + (uv[2] - uv[0]) * a) / 16 * w).astype(int), 0, w - 1)].copy()
        ok &= c[..., 3] > .05
        c[..., :3] *= 1 if flatlight else SHADE[d]
        if green and face.get('tintindex', -1) >= 0: c[..., :3] *= (.48, .75, .34)
        view = img[y0:y1, x0:x1]
        al = c[..., 3:4]
        mix = np.concatenate([c[..., :3] * al + view[..., :3] * (1 - al), al + view[..., 3:4] * (1 - al)], -1)
        view[ok] = mix[ok]
        depth[y0:y1, x0:x1][ok] = z[ok]
    for f in faces: paint(*f, False)
    for f in sorted(clear, key=lambda f: f[0][:, 2].mean()): paint(*f, True)
    return img
def flat(layers):
    out = np.zeros((S, S, 4), np.float32)
    for t in layers:
        if t is None: continue
        n = t.shape[0], t.shape[1]
        c = t[(np.arange(S) * n[0] // S)][:, (np.arange(S) * n[1] // S)]
        al = c[..., 3:4]
        out = np.concatenate([c[..., :3] * al + out[..., :3] * (1 - al), al + out[..., 3:4] * (1 - al)], -1)
    return out # colours are already multiplied by alpha

def parts_of(m, depth=0):
    """[(textures, elements)] of a model, through NeoForge's composite and separate_transforms"""
    f = flatten(m); L = f['loader']
    if L and depth < 4:
        kids = []
        name = str(L.get('loader'))
        if 'composite' in name and isinstance(L.get('children'), dict): kids = list(L['children'].values())
        elif 'separate_transforms' in name: kids = [(L.get('perspectives') or {}).get('gui') or L.get('base')]
        elif isinstance(L.get('base'), dict): kids = [L['base']]
        elif isinstance(L.get('model'), dict): kids = [L['model']]
        got, gui, layers = [], f['gui'], []
        for k in kids:
            if not isinstance(k, dict): continue
            k = dict(k); k['textures'] = {**f['textures'], **(k.get('textures') or {})}
            p, g, l, _ = parts_of(k, depth + 1); got += p; gui = gui or g; layers += l
        if got or layers: return got, gui, layers, f
    layers = []
    if not f['elements']:
        for i in range(8):
            if f'layer{i}' in f['textures']: layers.append(tex_of(f['textures'], f'#layer{i}'))
    return ([(f['textures'], f['elements'])] if f['elements'] else []), f['gui'], layers, f

def box(f, t, uv): return {'from': f, 'to': t, 'faces': {d: {'texture': '#0', 'uv': [n / 4 for n in u]} for d, u in uv.items()}}
def chest(tex):
    return [({'0': tex}, [box([1, 0, 1], [15, 10, 15], {'north': (42, 33, 28, 43), 'east': (14, 43, 0, 33), 'south': (28, 43, 14, 33), 'west': (14, 43, 0, 33)}),
        box([1, 9, 1], [15, 14, 15], {'up': (28, 14, 14, 0), 'north': (28, 19, 14, 14), 'east': (14, 19, 0, 14), 'south': (28, 19, 14, 14), 'west': (14, 19, 0, 14)}),
        box([7, 7, 0], [9, 11, 1], {'north': (1, 1, 3, 5), 'east': (0, 1, 1, 5), 'west': (0, 1, 1, 5), 'up': (1, 0, 3, 1)})])]
CHESTS = {'minecraft:chest': 'entity/chest/normal', 'minecraft:trapped_chest': 'entity/chest/trapped', 'minecraft:ender_chest': 'entity/chest/ender'}

def icon(ns, path):
    m = raw_model(ns, 'item/' + path)
    if f'{ns}:{path}' in CHESTS: img = draw(chest(CHESTS[f'{ns}:{path}']), GUI, False, False)
    else:
        if not m: return None
        parts, gui, layers, f = parts_of(m)
        img = None
        green = re.search('leaves|grass|fern|vine|lily|bush', path) is not None
        if parts: img = draw(parts, gui or GUI, f['light'] == 'front', green)
        if any(l is not None for l in layers): img = flat(layers) if img is None or not img.any() else img
        if img is None or not img[..., 3].any(): # special models: the best picture we can find
            for ref in (f'{ns}:item/{path}', f'{ns}:block/{path}', '#particle', '#all', '#front', '#side', '#texture', '#0'):
                t = tex_of(f['textures'], ref)
                if t is not None and t[..., 3].any(): img = flat([t]); break
            else:
                for ref in f['textures'].values():
                    t = tex_of(f['textures'], ref)
                    if t is not None: img = flat([t]); break
                else: return None
    k = S // 16
    img = img.reshape(16, k, 16, k, 4).mean((1, 3))
    if img[..., 3].max() < .1: return None
    return img
def pack(img):
    al = img[..., 3:4]
    rgb = np.clip((img[..., :3] + (1 - al) * np.array(TILE) / 255) * 255 + .5, 0, 255).astype(np.uint8)
    q = Image.fromarray(rgb).quantize(56, method=Image.MEDIANCUT, dither=Image.Dither.NONE)
    idx = np.asarray(q); used = sorted(set(idx[al[..., 0] > .1].tolist()))
    pal = q.getpalette(); new = np.zeros(256, np.uint8)
    for i, u in enumerate(used): new[u] = i + 1
    out = np.where(al[..., 0] > .1, new[idx], 0).astype(np.uint8)
    return bytes([len(used)]) + b''.join(bytes(pal[u * 3:u * 3 + 3]) for u in used) + out.tobytes()

def work(job):
    ns, names = job
    out, bad = [], 0
    for n in names:
        try: i = icon(ns, n)
        except Exception: i = None
        if i is None: bad += 1
        else: out.append((n, pack(i)))
    return ns, out, bad

def main():
    global WHERE
    WHERE = sources()
    if len(sys.argv) > 4:
        sheet = Image.new('RGB', (12 * 68, (len(sys.argv) - 4 + 11) // 12 * 68), TILE)
        for i, name in enumerate(sys.argv[4:]):
            img = icon(*split(name))
            if img is None: print('none', name); continue
            b = pack(img); n = b[0]; pal = [TILE] + [tuple(b[1 + j * 3:4 + j * 3]) for j in range(n)]
            im = Image.new('RGB', (16, 16)); im.putdata([pal[c] for c in b[1 + 3 * n:]])
            sheet.paste(im.resize((64, 64), Image.NEAREST), (i % 12 * 68, i // 12 * 68))
        sheet.save('preview.png'); return
    items = {}
    for p in WHERE:
        m = re.match(r'assets/([^/]+)/models/item/(.+)\.json$', p)
        if m: items.setdefault(m[1], []).append(m[2])
    jobs = [(ns, l[i:i + 200]) for ns, l in items.items() for i in range(0, len(l), 200)]
    done, bad = {}, 0
    with mp.get_context('fork').Pool(12) as pool:
        for ns, out, b in pool.imap_unordered(work, jobs):
            done.setdefault(ns, []).extend(out); bad += b
    os.makedirs(OUT, exist_ok=True); size = 0
    for ns, l in done.items():
        data, at, idx = bytearray(), {}, ['']
        for n, b in sorted(l):
            if b not in at: at[b] = len(data); data += b
            idx.append(f'{n} {at[b]}')
        open(f'{OUT}/{ns}.bin', 'wb').write(data); open(f'{OUT}/{ns}.idx', 'w').write('\n'.join(idx) + '\n'); size += len(data)
    print(f'{sum(map(len, done.values()))} icons, {bad} without a picture, {size / 1e6:.1f} MB')
main()
