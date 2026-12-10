#!/usr/bin/env python3
"""Offline sanity render of the baked tree with the Trees.metal asset-path shading math (CPU rasterizer, numpy).
Checks: texture orientation (glTF uv → KTX rows), leaf alpha cut-out, two-sided lighting + translucency, AO,
species tint, and how the 4 LODs compare at the pixel sizes they are used at.
Reads the .tmsh the game loads (same unpack as Parts/TreeAsset.swift) and mip chains rebuilt by bake_tree.py.
Usage: python3 preview_tree.py OUTDIR
"""
import os, struct, sys
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import bake_tree as bt

RES = os.path.join(HERE, "..", "..", "SpaceGame", "Resources", "Trees")

# ---- mirrors of Trees.metal constants (keep in sync) ----
LEAF_TEX_MEAN = None              # filled from the texture (the shader uses the baked constant TREE_LEAF_MEAN)
MESQ = np.array([0.30, 0.34, 0.17]); OAK = np.array([0.13, 0.20, 0.09])


def load_tmsh(path):
    b = open(path, "rb").read()
    assert b[:4] == b"TMSH"
    ver, nv, ni, nl = struct.unpack("<4I", b[4:20])
    bb = struct.unpack("<6f", b[20:44])
    off = 44
    lods = []
    for i in range(nl):
        lods.append(struct.unpack("<6I", b[off:off + 24])); off += 24
    dt = np.dtype([("p", "<f4", 3), ("n", "<i2", 3), ("part", "u1"), ("rand", "u1"),
                   ("uv", "<u2", 2), ("ao", "<u2"), ("sway", "<u2"), ("res", "<u4")])
    rec = np.frombuffer(b[off:off + nv * 32], dt); off += nv * 32
    idx = np.frombuffer(b[off:off + ni * 2], "<u2").astype(np.int64)
    V = dict(p=rec["p"].astype(np.float32), n=rec["n"].astype(np.float32) / 32767.0, part=rec["part"].astype(int),
             rand=rec["rand"] / 255.0, uv=rec["uv"].astype(np.float32) / 16384.0, ao=rec["ao"] / 65535.0,
             sway=rec["sway"] / 65535.0)
    return V, idx, lods


def srgb2lin(x):
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def lin2srgb(x):
    x = np.clip(x, 0, 1)
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1 / 2.4) - 0.055)


class Tex:
    def __init__(self, levels, wrap):
        self.lv = [np.concatenate([srgb2lin(l[..., :3] / 255.0), l[..., 3:4] / 255.0], -1) for l in levels]
        self.wrap = wrap

    def sample(self, uv, lod):
        lod = np.clip(lod, 0, len(self.lv) - 1)
        l0 = np.floor(lod).astype(int); f = (lod - l0)[:, None]
        a = self._bil(uv, l0); b = self._bil(uv, np.minimum(l0 + 1, len(self.lv) - 1))
        return a * (1 - f) + b * f

    def _bil(self, uv, lv):
        out = np.zeros((len(uv), 4))
        for L in np.unique(lv):
            m = lv == L; t = self.lv[L]; H, W = t.shape[:2]
            x = uv[m, 0] * W - 0.5; y = uv[m, 1] * H - 0.5
            x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int); fx = (x - x0)[:, None]; fy = (y - y0)[:, None]
            def g(xx, yy):
                if self.wrap: xx %= W; yy %= H
                else: xx = np.clip(xx, 0, W - 1); yy = np.clip(yy, 0, H - 1)
                return t[yy, xx]
            out[m] = (g(x0, y0) * (1 - fx) + g(x0 + 1, y0) * fx) * (1 - fy) + (g(x0, y0 + 1) * (1 - fx) + g(x0 + 1, y0 + 1) * fx) * fy
        return out


def render(V, idx, lod, size, cam_dist, cam_h, yaw_cam, oak=0.0, sun=(0.45, 0.62, 0.35), ss=3, texs=None,
           backlit=False, bg=(0.55, 0.68, 0.85), fov=0.92, scale=1.0):
    wf, wc, lf, lc, _, _ = lod
    tris = np.concatenate([idx[wf:wf + wc], idx[lf:lf + lc]]).reshape(-1, 3)
    W = H = size * ss
    # instance transform (mirror of treeAssetVertex: species stretch, scale)
    sx = 1.22 + (1.06 - 1.22) * oak; sy = 0.9 + (1.0 - 0.9) * oak
    P = V["p"] * np.array([sx, sy, sx]) * scale
    Nn = V["n"] / np.array([sx, sy, sx]); Nn /= np.linalg.norm(Nn, axis=1, keepdims=True) + 1e-9
    ctr = np.array([0, 2.4 * sy * scale, 0])
    eye = ctr + np.array([np.sin(yaw_cam) * cam_dist, cam_h, np.cos(yaw_cam) * cam_dist])
    f = ctr - eye; f /= np.linalg.norm(f); r = np.cross(f, [0, 1, 0]); r /= np.linalg.norm(r); u = np.cross(r, f)
    rel = P - eye
    x = rel @ r; y = rel @ u; z = rel @ f
    t = 1 / np.tan(fov / 2)
    sxp = (x / z * t * 0.5 + 0.5) * W; syp = (0.5 - y / z * t * 0.5) * H
    L = np.array(sun) / np.linalg.norm(sun)
    if backlit:
        # sun low behind the tree as seen from the camera (toward-light vector points away from the camera)
        L = f * np.array([1, 0, 1]); L[1] = 0.35; L /= np.linalg.norm(L)
    img = np.zeros((H, W, 3)); img[:] = srgb2lin(np.array(bg))
    zb = np.full((H, W), np.inf)
    leaf_mean = LEAF_TEX_MEAN
    tint = (MESQ + (OAK - MESQ) * oak) / leaf_mean
    for tri in tris:
        a, b, c = tri
        X = np.array([sxp[a], sxp[b], sxp[c]]); Y = np.array([syp[a], syp[b], syp[c]]); Z = np.array([z[a], z[b], z[c]])
        if (Z < 0.1).any(): continue
        x0, x1 = int(max(np.floor(X.min()), 0)), int(min(np.ceil(X.max()), W - 1))
        y0, y1 = int(max(np.floor(Y.min()), 0)), int(min(np.ceil(Y.max()), H - 1))
        if x1 < x0 or y1 < y0: continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        d = (Y[1] - Y[2]) * (X[0] - X[2]) + (X[2] - X[1]) * (Y[0] - Y[2])
        if abs(d) < 1e-9: continue
        w0 = ((Y[1] - Y[2]) * (gx - X[2]) + (X[2] - X[1]) * (gy - Y[2])) / d
        w1 = ((Y[2] - Y[0]) * (gx - X[2]) + (X[0] - X[2]) * (gy - Y[2])) / d
        w2 = 1 - w0 - w1
        m = (w0 >= 0) & (w1 >= 0) & (w2 >= 0)
        if not m.any(): continue
        iz = w0 / Z[0] + w1 / Z[1] + w2 / Z[2]
        pc = np.stack([w0 / Z[0], w1 / Z[1], w2 / Z[2]], -1) / iz[..., None]
        zz = 1 / iz
        m &= zz < zb[y0:y1 + 1, x0:x1 + 1]
        if not m.any(): continue
        pcm = pc[m]
        def it(A): return pcm @ A[[a, b, c]]
        uv = it(V["uv"]); n = it(Nn); ao = it(V["ao"][:, None])[:, 0]
        part = V["part"][a]; rnd = V["rand"][a]
        wp = it(P)
        # texture lod from the triangle's uv / screen area ratio
        tex = texs[part]
        uvA = abs(np.cross(np.append(V["uv"][b] - V["uv"][a], 0), np.append(V["uv"][c] - V["uv"][a], 0))[2]) * tex.lv[0].shape[0] ** 2
        scA = abs(d) / 2 / ss ** 2          # real (non-supersampled) pixels, like the GPU
        lodv = np.full(len(uv), 0.5 * np.log2(max(uvA / max(scA, 1e-6), 1e-6)))
        s = tex.sample(uv, lodv)
        if part == 2:
            keep = s[:, 3] >= 0.5
            if not keep.any(): continue
            idxm = np.argwhere(m)[keep]
            s = s[keep]; n = n[keep]; ao = ao[keep]; wp = wp[keep]
        else:
            idxm = np.argwhere(m)
        n /= np.linalg.norm(n, axis=1, keepdims=True) + 1e-9
        Vv = eye - wp; Vv /= np.linalg.norm(Vv, axis=1, keepdims=True)
        alb = s[:, :3]
        if part == 2:
            alb = alb * tint * (0.88 + 0.24 * rnd)
            ndl = n @ L
            wrap = np.clip((ndl + 0.45) / 1.45, 0, 1)
            selfsh = 0.3 + 0.7 * np.clip((ao - 0.25) / 0.6, 0, 1) ** 2 * (3 - 2 * np.clip((ao - 0.25) / 0.6, 0, 1))
            thin = 0.35 + 0.65 * ao
            back = np.clip(-ndl, 0, 1) * 0.3 + np.clip(-(Vv @ L), 0, 1) ** 5 * 0.9
            sunc = 4.6 * np.array([1.0, 0.94, 0.86])
            col = alb * (sunc * (wrap * selfsh)[:, None] / np.pi + 0.55 * ao[:, None] * srgb2lin(np.array(bg)))
            col += alb * sunc * (back * thin)[:, None] * np.array([1.0, 1.08, 0.55]) * 1.3 / np.pi
        else:
            alb = alb * (0.9 if part == 0 else 1.0)
            ndl = np.abs(n @ L) * np.sign(np.sum(n * Vv, 1)) if False else n @ L
            fl = np.sum(n * Vv, 1) < 0
            ndl = np.where(fl, -ndl, ndl)
            lam = np.clip((ndl + 0.15) / 1.15, 0, 1)
            selfsh = 0.3 + 0.7 * np.clip((ao - 0.25) / 0.6, 0, 1)
            sunc = 4.6 * np.array([1.0, 0.94, 0.86])
            col = alb * (sunc * (lam * selfsh)[:, None] / np.pi + 0.55 * ao[:, None] * srgb2lin(np.array(bg)))
        yy = idxm[:, 0] + y0; xx = idxm[:, 1] + x0
        zb[yy, xx] = zz[idxm[:, 0], idxm[:, 1]]
        img[yy, xx] = col
    # exposure-ish tonemap
    out = lin2srgb(img / (1 + img * 0.15))
    out = out.reshape(size, ss, size, ss, 3).mean((1, 3))
    return Image.fromarray((out * 255 + 0.5).astype(np.uint8))


def main():
    global LEAF_TEX_MEAN
    outd = sys.argv[1] if len(sys.argv) > 1 else "/tmp/treeprev"
    os.makedirs(outd, exist_ok=True)
    V, idx, lods = load_tmsh(os.path.join(RES, "tree_small_02.tmsh"))
    _, _, _, _, images = bt.load_glb(bt.SRC)
    lv_t, _ = bt.mip_chain(images[0]); lv_b, _ = bt.mip_chain(images[1]); lv_l, _ = bt.mip_chain(images[2], coverage_alpha=True)
    texs = {0: Tex(lv_t, True), 1: Tex(lv_b, True), 2: Tex(lv_l, False)}
    l0 = texs[2].lv[0]; mk = l0[..., 3] > 0.5
    LEAF_TEX_MEAN = l0[..., :3][mk].mean(0)
    print("leaf texture mean linear albedo", np.round(LEAF_TEX_MEAN, 4))
    # 1: hero views, LOD0, mesquite + oak, front-lit and back-lit
    ims = [render(V, idx, lods[0], 360, 7.5, 0.6, 0.6, oak=0.0, texs=texs),
           render(V, idx, lods[0], 360, 7.5, 0.6, 2.4, oak=1.0, texs=texs),
           render(V, idx, lods[0], 360, 7.5, 0.6, 0.6, oak=0.0, texs=texs, backlit=True)]
    strip = Image.new("RGB", (360 * 3, 360)); [strip.paste(im, (360 * i, 0)) for i, im in enumerate(ims)]
    strip.save(os.path.join(outd, "tree_lod0_views.png"))
    # 2: the 4 LODs side by side, same framing (large, to see what was removed)
    ims = [render(V, idx, lods[i], 300, 10, 0.8, 0.6, texs=texs) for i in range(4)]
    strip = Image.new("RGB", (300 * 4, 300)); [strip.paste(im, (300 * i, 0)) for i, im in enumerate(ims)]
    strip.save(os.path.join(outd, "tree_lods_large.png"))
    # 3: each LOD next to its finer neighbour at the size where the renderer switches (its baked error = 1 px):
    #    tree height in px = H_tree / (error · k) for an average tree (k = 1.3, H_tree ≈ 4.9 m); the tree fills
    #    ~0.49 of the frame height in these renders. Shown enlarged ×(150 / px) with nearest filtering.
    errs = [l[4] * 1e-6 for l in lods]
    rows = []
    for (a, b) in ((0, 1), (1, 2), (2, 3)):
        tree_px = 4.9 / (errs[b] * 1.3)
        px = int(round(tree_px / 0.49))
        ra = render(V, idx, lods[a], px, 10, 0.8, 0.6, texs=texs, ss=4)
        rb = render(V, idx, lods[b], px, 10, 0.8, 0.6, texs=texs, ss=4)
        diff = np.abs(np.asarray(ra, float) - np.asarray(rb, float)).mean()
        print(f"  LOD{a}→{b}: switch at ~{tree_px:.0f} px tree height; mean |Δ| {diff:.2f}/255 per channel")
        row = Image.new("RGB", (px * 2 + 2, px), (255, 255, 255)); row.paste(ra, (0, 0)); row.paste(rb, (px + 2, 0))
        rows.append(row.resize(((px * 2 + 2) * 150 // px, 150), Image.NEAREST))
    Wt = max(r.size[0] for r in rows)
    sheet = Image.new("RGB", (Wt, 150 * 3 + 8), (255, 255, 255))
    for i, r in enumerate(rows): sheet.paste(r, (0, i * 154))
    sheet.save(os.path.join(outd, "tree_lod_switch_pixels.png"))


if __name__ == "__main__":
    main()
