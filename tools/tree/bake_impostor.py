# Bakes the far-tree impostor atlas from the real tree mesh, so a distant tree is a picture of the same tree the
# player walks up to (no procedural blob that "grows" into the tree).
#   in : SpaceGame/Resources/Models/tree_small_02.bin (+ its trunk / branches / leaves textures)
#   out: SpaceGame/Resources/Textures/tree_imp_alb.png   RGBA  sRGB colour (untinted) + coverage
#        SpaceGame/Resources/Textures/tree_imp_nrm.png   RGBA  tree-local normal (0.5 + 0.5 n) + packed AO / leaf flag
# 16 views round the tree (view i looks from local azimuth a = i · 2π/16, camera direction (sin a, 0, cos a)),
# laid out 4 × 4, each cell orthographic: u along (cos a, 0, −sin a) over [−HALF_W, HALF_W], v = height over
# [V0, V0 + 2 HALF_W]. Keep these numbers in step with treeImpostorVertex / treeImpostorFragment (Trees.metal).
# alpha in the normal map: wood 0.5 · ao, leaves 0.5 + 0.5 · ao.
# Usage: python3 tools/tree/bake_impostor.py SpaceGame/Resources tree_small_02     (numpy + Pillow + scipy)
import struct, sys
import numpy as np
from PIL import Image
from scipy import ndimage

res, name = sys.argv[1], sys.argv[2]
VIEWS, GRID, CELL, SS = 16, 4, 256, 4
HALF_W, V0 = 2.95, -0.25

b = open(f'{res}/Models/{name}.bin', 'rb').read()
nv, ni = struct.unpack('<II', b[4:12])
V = np.frombuffer(b, '<f4', nv * 12, 12).reshape(nv, 12).astype(np.float64)
I = np.frombuffer(b, '<u4', ni, 12 + nv * 48).reshape(-1, 3)
P, AO, Nrm, UV, MAT, SHELL = V[:, 0:3], V[:, 3], V[:, 4:7], V[:, 8:10], V[:, 10], V[:, 11]

def srgb_lin(t): return np.where(t <= 0.04045, t / 12.92, ((t + 0.055) / 1.055) ** 2.4)
def lin_srgb(t): return np.where(t <= 0.0031308, t * 12.92, 1.055 * np.power(np.maximum(t, 0), 1 / 2.4) - 0.055)
tex = [np.asarray(Image.open(f'{res}/Textures/{name}_{n}').convert('RGBA'), np.float64) / 255.0
       for n in ('trunk.jpg', 'branches.jpg', 'leaves.png')]
for t in tex: t[..., :3] = srgb_lin(t[..., :3])

def sample(t, uv, wrap):
    h, w = t.shape[:2]
    u = uv[:, 0] * w - 0.5; v = uv[:, 1] * h - 0.5
    x0 = np.floor(u).astype(int); y0 = np.floor(v).astype(int); fx = (u - x0)[:, None]; fy = (v - y0)[:, None]
    def at(x, y):
        if wrap: x %= w; y %= h
        else: x = np.clip(x, 0, w - 1); y = np.clip(y, 0, h - 1)
        return t[y, x]
    return (at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx) * (1 - fy) + (at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx) * fy

R = CELL * SS
leafAO = np.where(MAT > 1.5, AO * (0.55 + 0.45 * np.clip((SHELL - 0.2) / 0.7, 0, 1) ** 2 * (3 - 2 * np.clip((SHELL - 0.2) / 0.7, 0, 1))), AO)
alb_atlas = np.zeros((GRID * CELL, GRID * CELL, 4)); nrm_atlas = np.zeros((GRID * CELL, GRID * CELL, 4))
for vi in range(VIEWS):
    a = vi * 2 * np.pi / VIEWS
    c = np.array([np.sin(a), 0, np.cos(a)]); r = np.array([np.cos(a), 0, -np.sin(a)])
    sx = (P @ r + HALF_W) / (2 * HALF_W) * R                  # pixel x
    sy = (1 - (P[:, 1] - V0) / (2 * HALF_W)) * R              # pixel y (top = 0)
    sz = P @ c                                                # toward the camera = nearer
    zb = np.full((R, R), -1e9); col = np.zeros((R, R, 3)); nor = np.zeros((R, R, 3)); ao = np.zeros((R, R)); lf = np.zeros((R, R))
    for tri in I:
        x, y, z = sx[tri], sy[tri], sz[tri]
        x0, x1 = max(int(np.floor(x.min())), 0), min(int(np.ceil(x.max())), R - 1)
        y0, y1 = max(int(np.floor(y.min())), 0), min(int(np.ceil(y.max())), R - 1)
        if x1 < x0 or y1 < y0: continue
        den = (y[1] - y[2]) * (x[0] - x[2]) + (x[2] - x[1]) * (y[0] - y[2])
        if abs(den) < 1e-12: continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        w0 = ((y[1] - y[2]) * (gx - x[2]) + (x[2] - x[1]) * (gy - y[2])) / den
        w1 = ((y[2] - y[0]) * (gx - x[2]) + (x[0] - x[2]) * (gy - y[2])) / den
        w2 = 1 - w0 - w1
        ins = (w0 >= 0) & (w1 >= 0) & (w2 >= 0)
        if not ins.any(): continue
        W = np.stack([w0[ins], w1[ins], w2[ins]], 1)
        pz = W @ z
        py, px = gy[ins].astype(int), gx[ins].astype(int)
        m = int(round(MAT[tri[0]]))
        uv = W @ UV[tri]
        s = sample(tex[m], uv, wrap=m < 2)
        keep = pz > zb[py, px]
        if m == 2: keep &= s[:, 3] > 0.5
        if not keep.any(): continue
        py, px, pz, W, s = py[keep], px[keep], pz[keep], W[keep], s[keep]
        n = W @ Nrm[tri]; n /= np.linalg.norm(n, axis=1, keepdims=True) + 1e-9
        n = np.where((n @ c)[:, None] < 0, -n, n)               # two-sided: face the viewer
        zb[py, px] = pz; col[py, px] = s[:, :3]; nor[py, px] = n; ao[py, px] = W @ leafAO[tri]; lf[py, px] = 1.0 if m == 2 else 0.0
    mask = (zb > -1e8).astype(np.float64)
    def down(x):
        sh = (CELL, SS, CELL, SS) + x.shape[2:]
        return x.reshape(sh).sum(axis=(1, 3))
    cov = down(mask) / SS ** 2
    wsum = down(mask)[..., None] + 1e-9
    c_ = down(col * mask[..., None]) / wsum; n_ = down(nor * mask[..., None]) / wsum
    a_ = down(ao * mask)[..., None] / wsum; l_ = down(lf * mask)[..., None] / wsum
    n_ /= np.linalg.norm(n_, axis=2, keepdims=True) + 1e-9
    # bleed colour / normal into the empty texels (no dark fringes in the mip levels)
    filled = cov > 0
    if (~filled).any():
        idx = ndimage.distance_transform_edt(~filled, return_distances=False, return_indices=True)
        c_ = c_[idx[0], idx[1]]; n_ = n_[idx[0], idx[1]]; a_ = a_[idx[0], idx[1]]; l_ = l_[idx[0], idx[1]]
    gy_, gx_ = divmod(vi, GRID)
    sl = (slice(gy_ * CELL, (gy_ + 1) * CELL), slice(gx_ * CELL, (gx_ + 1) * CELL))
    alb_atlas[sl] = np.concatenate([lin_srgb(c_), cov[..., None]], 2)
    packed = np.where(l_ > 0.5, 0.5 + 0.5 * a_, 0.5 * a_)
    nrm_atlas[sl] = np.concatenate([n_ * 0.5 + 0.5, packed], 2)
    print('view', vi, 'coverage', round(cov.mean(), 3), flush=True)
Image.fromarray((np.clip(alb_atlas, 0, 1) * 255 + 0.5).astype(np.uint8), 'RGBA').save(f'{res}/Textures/tree_imp_alb.png', optimize=True)
Image.fromarray((np.clip(nrm_atlas, 0, 1) * 255 + 0.5).astype(np.uint8), 'RGBA').save(f'{res}/Textures/tree_imp_nrm.png', optimize=True)
