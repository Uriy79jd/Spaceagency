# Converts a glTF binary tree (trunk / branches / leaves primitives, base-colour textures, leaves alpha-masked) into
# the game's tree mesh + textures:
#   SpaceGame/Resources/Models/<name>.bin   "TRE1", u32 vertexCount, u32 indexCount, then Vertex records exactly as
#                                           Renderer/Mesh.swift's Vertex (3 × float4), then u32 indices
#       position.xyz (m, trunk base at the origin, y up), position.w = ambient occlusion
#       normal.xyz, normal.w = wind sway weight (0 at the trunk base → 1 at the crown's tips)
#       uv.xy = texture coordinates, uv.z = material (0 trunk bark, 1 branch bark, 2 leaves), uv.w = leaf shell 0…1
#   SpaceGame/Resources/Textures/<name>_trunk.jpg, _branches.jpg, _leaves.png (leaf colour bled into the cut-out so
#   the mip levels have no dark fringes)
# Usage: python3 tools/tree/convert_tree.py tree.glb SpaceGame/Resources tree_small_02     (numpy + Pillow)
import json, struct, sys, io
import numpy as np
from PIL import Image, ImageFilter

src, res, name = sys.argv[1], sys.argv[2], sys.argv[3]
b = open(src, 'rb').read()
o = 12; ch = {}
while o < len(b):
    cl, ct = struct.unpack('<II', b[o:o + 8]); ch[ct] = b[o + 8:o + 8 + cl]; o += 8 + cl
J = json.loads(ch[0x4E4F534A]); BIN = ch[0x004E4942]

def acc(i):
    a = J['accessors'][i]; bv = J['bufferViews'][a['bufferView']]
    comp = {5126: ('<f4', 4), 5125: ('<u4', 4), 5123: ('<u2', 2), 5121: ('u1', 1)}[a['componentType']]
    n = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[a['type']]
    off = bv.get('byteOffset', 0) + a.get('byteOffset', 0)
    stride = bv.get('byteStride', comp[1] * n)
    raw = np.frombuffer(BIN, dtype=np.uint8, count=stride * (a['count'] - 1) + comp[1] * n, offset=off)
    out = np.zeros((a['count'], n), dtype=np.dtype(comp[0]).newbyteorder('=') if comp[0] != 'u1' else np.uint8)
    for k in range(a['count']):
        out[k] = np.frombuffer(raw[k * stride: k * stride + comp[1] * n].tobytes(), dtype=comp[0])
    return out

mesh = J['meshes'][0]
verts, idx = [], []
mat_of = {m['name']: i for i, m in enumerate(J['materials'])}
for prim in mesh['primitives']:
    mname = J['materials'][prim['material']]['name']
    mid = {'trunk': 0, 'branches': 1, 'leaves': 2}[mname]
    P = acc(prim['attributes']['POSITION']).astype(np.float64)
    N = acc(prim['attributes']['NORMAL']).astype(np.float64)
    T = acc(prim['attributes']['TEXCOORD_0']).astype(np.float64)
    I = acc(prim['indices']).reshape(-1).astype(np.int64)
    used = np.unique(I); remap = {int(u): k for k, u in enumerate(used)}
    base = sum(len(v[0]) for v in verts)
    verts.append((P[used], N[used], T[used], np.full(len(used), mid)))
    idx.append(np.array([remap[int(i)] for i in I]) + base)
P = np.concatenate([v[0] for v in verts]); N = np.concatenate([v[1] for v in verts])
T = np.concatenate([v[2] for v in verts]); M = np.concatenate([v[3] for v in verts]); I = np.concatenate(idx)

# trunk base at the origin
trunk = P[M == 0]
low = trunk[trunk[:, 1] < trunk[:, 1].min() + 0.25]
base = np.array([low[:, 0].mean(), trunk[:, 1].min(), low[:, 2].mean()])
P = P - base
H = P[:, 1].max()
leaves = M == 2
crown = P[leaves].mean(0)
dc = np.linalg.norm((P - crown) * np.array([1, 1.2, 1]), axis=1)
shell = np.clip(dc / np.percentile(dc[leaves], 95), 0, 1)
radial = np.linalg.norm(P[:, [0, 2]], axis=1)
sway = np.clip((P[:, 1] - 0.25) / (H - 0.25), 0, 1) ** 1.5 * 0.8 + np.clip(radial / 2.5, 0, 1) * 0.35
sway = np.where(leaves, np.clip(sway + 0.15, 0, 1), np.clip(sway, 0, 1))
ao = np.where(leaves, 0.45 + 0.55 * shell, 0.55 + 0.45 * np.clip(P[:, 1] / 3.0, 0, 1))
N = N / (np.linalg.norm(N, axis=1, keepdims=True) + 1e-12)
V = np.zeros((len(P), 12), np.float32)
V[:, 0:3] = P; V[:, 3] = ao
V[:, 4:7] = N; V[:, 7] = sway
V[:, 8:10] = T; V[:, 10] = M; V[:, 11] = np.where(leaves, shell, 0)
with open(f'{res}/Models/{name}.bin', 'wb') as fh:
    fh.write(b'TRE1'); fh.write(struct.pack('<II', len(V), len(I)))
    fh.write(V.astype('<f4').tobytes()); fh.write(I.astype('<u4').tobytes())
print('tree', len(V), 'vertices', len(I) // 3, 'triangles', 'height', H, 'base', base,
      'extent x', P[:, 0].min(), P[:, 0].max(), 'z', P[:, 2].min(), P[:, 2].max())

def image(i):
    im = J['images'][i]; bv = J['bufferViews'][im['bufferView']]
    return Image.open(io.BytesIO(BIN[bv.get('byteOffset', 0): bv.get('byteOffset', 0) + bv['byteLength']]))
mtex = lambda mname: J['textures'][J['materials'][mat_of[mname]]['pbrMetallicRoughness']['baseColorTexture']['index']]['source']
image(mtex('trunk')).convert('RGB').save(f'{res}/Textures/{name}_trunk.jpg', quality=90)
image(mtex('branches')).convert('RGB').save(f'{res}/Textures/{name}_branches.jpg', quality=90)
lv = image(mtex('leaves')).convert('RGBA')
A = np.asarray(lv).astype(np.float64) / 255.0
rgb, a = A[..., :3], A[..., 3:4]
mask = (a > 0.5).astype(np.float64)
fill = rgb * mask; w = mask.copy()
acc_rgb, acc_w = fill.copy(), w.copy()
for r in (2, 4, 8, 16, 32, 64):
    bl = lambda x: np.asarray(Image.fromarray((x[..., 0] * 255).astype(np.uint8)).filter(ImageFilter.BoxBlur(r))).astype(np.float64)[..., None] / 255.0
    br = np.concatenate([bl(fill[..., k:k + 1] / max(fill.max(), 1e-6)) * max(fill.max(), 1e-6) for k in range(3)], -1)
    bw = bl(w)
    need = acc_w < 1e-3
    acc_rgb = np.where(need, br / np.maximum(bw, 1e-6) * (bw > 1e-4), acc_rgb / np.maximum(acc_w, 1e-6) * (acc_w > 0)) * 1.0
    acc_w = np.where(need, (bw > 1e-4).astype(np.float64), 1.0)
out = np.where(mask > 0.5, rgb, np.clip(acc_rgb, 0, 1))
mean = (rgb * mask).sum((0, 1)) / max(mask.sum(), 1)
out = np.where((mask < 0.5) & (out.sum(-1, keepdims=True) < 0.03), mean, out)      # far from any leaf: the mean leaf colour
Image.fromarray(np.concatenate([(out * 255).astype(np.uint8), (a * 255).astype(np.uint8)], -1), 'RGBA').save(f'{res}/Textures/{name}_leaves.png')
print('textures written')
