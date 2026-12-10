#!/usr/bin/env python3
"""Offline tree bake (round-trees, 2026-12-10): Poly Haven tree_small_02 (CC0, mid LOD glTF) → game resources.

Outputs (SpaceGame/Resources/Trees/):
  tree_small_02.tmsh        4 real-geometry LODs (no billboards / impostors) + their errors, one vertex + one uint16 index stream
  tree_bark_trunk.ktx       ASTC 6x6 sRGB, full mip chain
  tree_bark_branches.ktx    ASTC 6x6 sRGB, full mip chain
  tree_leaves.ktx           ASTC 5x5 sRGB+alpha, full mip chain, alpha rescaled per mip to keep the level-0 coverage

LODs (Trees.metal draws them instanced; a LOD is used only where its geometric error projects under ~1 px,
dither cross-fades between neighbours):
  0  the mid mesh as delivered (trunk 649 + twigs 540 + leaves 1788 tris)
  1  ~50 %   trunk: quadric edge collapse on the position-welded trunk (endpoints kept, per-corner UV recovered so
             the bark never smears over a seam); twigs: middle ring dropped (3-sided, 6 tris each);
             leaves: a spatially even half of the cards (farthest-point sampling), survivors grown √(A_all/A_kept)
             about their centre and pulled inward by the growth so the crown silhouette and leaf area stay put
  2  ~21 %   same; trunk 20 %, the longest half of the twigs, a fifth of the cards
  3  ~9 %    same; trunk 10 %, the longest fifth of the twigs, 8.5 % of the cards
Each LOD's error = p99 symmetric surface distance (wood + opaque leaf texels) to LOD 0, stored in the LOD table (µm).

Vertex (32 B on disk; Parts/TreeAsset.swift expands to Vertex):
  pos f32x3 · normal snorm16x3 · part u8 (0 trunk, 1 branch, 2 leaf) · rand u8 (per leaf card / per part)
  · uv unorm16x2 (×1/16384, range 0..4) · ao unorm16 · sway unorm16 · reserved u32
Per-vertex AO: hemisphere rays through a voxel density grid of the whole tree (leaf cards weighted by their
texture alpha, wood opaque) + the ground plane; i.e. height / inner-ness occlusion, alpha-aware.
Sway weight: 0 at the ground → 1 at the crown top ((y-0.35)/(H-0.35))^1.5.

Usage: python3 bake_tree.py [--astcenc /path/astcenc] [--out DIR]   (needs numpy, Pillow, pymeshlab)
"""
import argparse, io, json, os, struct, subprocess, sys, tempfile
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "source", "tree_small_02_mid.glb")
LEAF_CUTOFF = 0.5


# ---------------------------------------------------------------- glTF
def load_glb(path):
    b = open(path, "rb").read()
    jl = struct.unpack("<I", b[12:16])[0]
    j = json.loads(b[20:20 + jl])
    B = b[20 + jl + 8:]

    def view(i):
        v = j["bufferViews"][i]
        return B[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]]

    prims = j["meshes"][0]["primitives"]
    a = prims[0]["attributes"]
    acc = j["accessors"]
    def attr(k, n):
        ac = acc[a[k]]
        bv = j["bufferViews"][ac["bufferView"]]
        stride = bv.get("byteStride", 4 * n)
        cnt = ac["count"]
        off = ac.get("byteOffset", 0)
        allf = np.frombuffer(view(ac["bufferView"]), dtype=np.float32).reshape(-1, stride // 4)
        return allf[:cnt, off // 4:off // 4 + n].copy()
    P, N, UV = attr("POSITION", 3), attr("NORMAL", 3), attr("TEXCOORD_0", 2)
    parts = []
    for p in prims:
        ac = acc[p["indices"]]
        idx = np.frombuffer(view(ac["bufferView"]), dtype=np.uint32 if ac["componentType"] == 5125 else np.uint16)
        parts.append(idx[:ac["count"]].astype(np.int64).reshape(-1, 3))
    images = []
    for im in j["images"]:
        images.append(Image.open(io.BytesIO(view(im["bufferView"]))))
    return P, N, UV, parts, images


# ---------------------------------------------------------------- AO
def bake_ao(P, N, tris_by_part, leaf_img, grid_res=0.1, rays=40):
    """Hemisphere visibility through a voxel optical-depth grid (alpha-aware leaves) + ground plane."""
    rng = np.random.default_rng(7)
    lo = P.min(0) - 0.6
    lo[1] = min(lo[1], -0.3)
    hi = P.max(0) + 0.6
    dims = np.ceil((hi - lo) / grid_res).astype(int) + 1
    dens = np.zeros(dims, np.float32)
    la = np.asarray(leaf_img.convert("RGBA"))[..., 3].astype(np.float32) / 255.0
    H, W = la.shape

    def splat(pts, w):
        ijk = np.clip(((pts - lo) / grid_res).astype(int), 0, dims - 1)
        np.add.at(dens, (ijk[:, 0], ijk[:, 1], ijk[:, 2]), w)

    UV = tris_by_part["uv"]
    for part, tris in tris_by_part["tris"].items():
        a, b, c = P[tris[:, 0]], P[tris[:, 1]], P[tris[:, 2]]
        area = np.linalg.norm(np.cross(b - a, c - a), axis=1) * 0.5
        k = 24
        r1 = rng.random((len(tris), k)); r2 = rng.random((len(tris), k))
        s = np.sqrt(r1)
        u, v, w = 1 - s, s * (1 - r2), s * r2
        pts = a[:, None] * u[..., None] + b[:, None] * v[..., None] + c[:, None] * w[..., None]
        if part == 2:
            ta, tb, tc = UV[tris[:, 0]], UV[tris[:, 1]], UV[tris[:, 2]]
            uv = ta[:, None] * u[..., None] + tb[:, None] * v[..., None] + tc[:, None] * w[..., None]
            px = np.clip((uv[..., 0] * W).astype(int), 0, W - 1)
            py = np.clip((uv[..., 1] * H).astype(int), 0, H - 1)
            alpha = la[py, px]
        else:
            alpha = np.ones_like(u)
        wgt = (area[:, None] / k) * alpha
        splat(pts.reshape(-1, 3), wgt.reshape(-1))
    dens /= grid_res ** 3                      # m² of blocking surface per m³
    # soften (1-voxel box blur) so per-vertex AO varies smoothly
    for ax in range(3):
        dens = (np.roll(dens, 1, ax) + dens * 2 + np.roll(dens, -1, ax)) / 4
    sigma = 0.5 * dens                          # random orientation: projected area = ½ area

    # rays: cosine-weighted about a blend of the vertex normal and up (foliage reads sky from above)
    nv = len(P)
    up = np.array([0, 1, 0], np.float32)
    nb = N * 0.6 + up * 0.4
    nb /= np.linalg.norm(nb, axis=1, keepdims=True)
    t = np.cross(nb, np.where(np.abs(nb[:, 1:2]) < 0.9, up, np.array([1, 0, 0], np.float32)))
    t /= np.linalg.norm(t, axis=1, keepdims=True)
    bt = np.cross(nb, t)
    vis = np.zeros(nv, np.float32)
    step, n_steps, start = 0.08, 64, 0.14
    for r in range(rays):
        u1, u2 = (r + 0.5) / rays, ((r * 0.618034) % 1.0)
        sr = np.sqrt(u1)
        d = t * (sr * np.cos(2 * np.pi * u2)) + bt * (sr * np.sin(2 * np.pi * u2)) + nb * np.sqrt(1 - u1)
        tau = np.zeros(nv, np.float32)
        blocked = np.zeros(nv, bool)
        for s_ in range(n_steps):
            q = P + d * (start + s_ * step)
            blocked |= q[:, 1] < -0.02
            ijk = ((q - lo) / grid_res).astype(int)
            inside = np.all((ijk >= 0) & (ijk < dims), axis=1)
            ijk = np.clip(ijk, 0, dims - 1)
            tau += np.where(inside, sigma[ijk[:, 0], ijk[:, 1], ijk[:, 2]] * step, 0)
        vis += np.where(blocked, 0.0, np.exp(-tau))
    vis /= rays
    return np.clip(vis, 0, 1)


# ---------------------------------------------------------------- leaf card LOD
def card_lod(P, N, UV, leaf_tris, keep_frac, seed):
    """Keep an even spatial subset of the cards; grow survivors to keep the crown's total leaf area."""
    cards = leaf_tris.reshape(-1, 6)            # two triangles per card (4 unique verts)
    nc = len(cards)
    cv = [np.unique(c) for c in cards]
    centers = np.array([P[v].mean(0) for v in cv])
    areas = np.array([np.linalg.norm(np.cross(P[c[1]] - P[c[0]], P[c[2]] - P[c[0]])) * 0.5 +
                      np.linalg.norm(np.cross(P[c[4]] - P[c[3]], P[c[5]] - P[c[3]])) * 0.5 for c in cards])
    nk = max(8, int(round(nc * keep_frac)))
    if nk >= nc:
        return leaf_tris, None
    # farthest-point sampling (even coverage of the crown volume), seeded at the outermost card
    crown = centers.mean(0)
    rad = np.linalg.norm((centers - crown) * np.array([1, 1.3, 1]), axis=1)
    chosen = [int(np.argmax(rad))]
    dmin = np.linalg.norm(centers - centers[chosen[0]], axis=1)
    rng = np.random.default_rng(seed)
    jitter = 1 + 0.15 * rng.random(nc)          # break ties / regular patterns
    while len(chosen) < nk:
        i = int(np.argmax(dmin * jitter))
        chosen.append(i)
        dmin = np.minimum(dmin, np.linalg.norm(centers - centers[i], axis=1))
    chosen = np.array(sorted(chosen))
    g = np.sqrt(areas.sum() / areas[chosen].sum())
    newP = {}
    for i in chosen:
        vs = cv[i]
        c = centers[i]
        half = np.sqrt(areas[i]) * 0.5
        inward = crown - c
        L = np.linalg.norm(inward)
        shift = inward / max(L, 1e-6) * min((g - 1) * half * 0.8, L * 0.5)
        for v in vs:
            newP[v] = c + (P[v] - c) * g + shift
    return cards[chosen].reshape(-1, 3), newP


# ---------------------------------------------------------------- wood LOD
def trunk_lod(P, N, UV, tris, target):
    """Quadric edge collapse on the position-welded trunk (UV seams welded, so they do not lock the mesh), surviving
    vertices kept at original endpoints (optimalplacement off). Each output corner then takes the original duplicate
    (uv / normal) that keeps its face's UVs tightest, so the bark never smears across a seam."""
    import itertools
    import pymeshlab
    used = np.unique(tris)
    key = np.round(P[used], 5)
    uq, inv = np.unique(key, axis=0, return_inverse=True)
    inv = inv.reshape(-1)
    weld = np.zeros(len(P), np.int64); weld[used] = inv
    cand = [[] for _ in range(len(uq))]
    for v, w in zip(used, inv):
        cand[w].append(int(v))
    m = pymeshlab.Mesh(vertex_matrix=uq.astype(np.float64), face_matrix=weld[tris].astype(np.int32))
    ms = pymeshlab.MeshSet(); ms.add_mesh(m)
    ms.meshing_decimation_quadric_edge_collapse(targetfacenum=int(target), preserveboundary=True, boundaryweight=3.0,
                                                preservenormal=True, preservetopology=True, optimalplacement=False,
                                                planarquadric=True, qualitythr=0.4, autoclean=True)
    o = ms.current_mesh()
    VP = o.vertex_matrix()
    F = o.face_matrix()
    d2 = ((VP[:, None, :] - uq[None]) ** 2).sum(-1)
    back = np.argmin(d2, axis=1)
    assert np.sqrt(d2.min(1)).max() < 1e-5
    out = []
    for f in F:
        ws = back[f]
        best, bs = None, 1e9
        for combo in itertools.product(*[cand[w] for w in ws]):
            u = UV[list(combo)]
            spread = np.abs(u - u.mean(0)).sum()
            if spread < bs:
                bs, best = spread, combo
        out.append(best)
    return np.array(out, np.int64)


def twig_lod(P, tris, keep_frac):
    """The branches are 45 separate twigs, each a 3-sided tube of two segments (3 rings x 4 verts, 12 tris).
    LOD: drop the middle ring (6 tris, uv v kept so the bark stays in scale) and keep the longest `keep_frac` twigs
    (the short inner ones vanish first; they sit inside the crown)."""
    comps = tris.reshape(-1, 12, 3)
    out, lens = [], []
    for c in comps:
        vs = np.unique(c)
        assert len(vs) == 12 and vs[-1] - vs[0] == 11, "unexpected twig layout"
        b = vs[0]
        r0, r2 = [b + i for i in range(4)], [b + 8 + i for i in range(4)]
        f = []
        for i in range(3):
            a, bb, cc, d = r0[i], r0[i + 1], r2[i], r2[i + 1]
            f += [[a, bb, cc], [bb, d, cc]]
        out.append(np.array(f))
        lens.append(np.linalg.norm(P[r2].mean(0) - P[r0].mean(0)))
    order = np.argsort(lens)[::-1]
    nk = max(4, int(round(len(comps) * keep_frac)))
    return np.concatenate([out[i] for i in sorted(order[:nk])])


# ---------------------------------------------------------------- LOD geometric error
def surface_samples(P, UV, tris, leaf_alpha, is_leaf, density=900.0, seed=3):
    """Points on the visible surface: area-uniform, leaf cards kept only where the texture is opaque."""
    rng = np.random.default_rng(seed)
    a, b, c = P[tris[:, 0]], P[tris[:, 1]], P[tris[:, 2]]
    area = np.linalg.norm(np.cross(b - a, c - a), axis=1) * 0.5
    n = rng.poisson(area * density)
    ti = np.repeat(np.arange(len(tris)), n)
    r1, r2 = rng.random(len(ti)), rng.random(len(ti))
    sq = np.sqrt(r1)
    u, v, w = 1 - sq, sq * (1 - r2), sq * r2
    pts = a[ti] * u[:, None] + b[ti] * v[:, None] + c[ti] * w[:, None]
    if is_leaf:
        uv = UV[tris[ti, 0]] * u[:, None] + UV[tris[ti, 1]] * v[:, None] + UV[tris[ti, 2]] * w[:, None]
        H, W = leaf_alpha.shape
        al = leaf_alpha[np.clip((uv[:, 1] * H).astype(int), 0, H - 1), np.clip((uv[:, 0] * W).astype(int), 0, W - 1)]
        pts = pts[al >= 0.5]
    return pts


def lod_error(ref_pts, pts, q=99.0):
    """Symmetric surface distance (m), q-th percentile both ways: how far any visible bit of the LOD is from the
    full mesh and vice versa. The renderer switches to this LOD only where this projects to under ~1 px."""
    from scipy.spatial import cKDTree
    d1, _ = cKDTree(pts).query(ref_pts)
    d2, _ = cKDTree(ref_pts).query(pts)
    return float(max(np.percentile(d1, q), np.percentile(d2, q)))


# ---------------------------------------------------------------- textures
def dilate_rgb(rgba, iters=24):
    """Push colour into transparent texels so filtered / mipped edges never pull in black or magenta."""
    a = rgba[..., 3] > 8
    rgb = rgba[..., :3].astype(np.float32)
    known = a.copy()
    for _ in range(iters):
        acc = np.zeros_like(rgb); cnt = np.zeros(known.shape, np.float32)
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)):
            k = np.roll(np.roll(known, dy, 0), dx, 1)
            acc += np.roll(np.roll(rgb, dy, 0), dx, 1) * k[..., None]
            cnt += k
        new = (~known) & (cnt > 0)
        rgb[new] = acc[new] / cnt[new][:, None]
        known |= new
        if known.all():
            break
    rgb[~known] = rgb[known].mean(0)
    out = rgba.copy(); out[..., :3] = np.clip(rgb + 0.5, 0, 255).astype(np.uint8)
    return out


def srgb_to_lin(x):
    x = x / 255.0
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def lin_to_srgb(x):
    x = np.clip(x, 0, 1)
    return np.clip(np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1 / 2.4) - 0.055) * 255 + 0.5, 0, 255).astype(np.uint8)


def box_down(img_lin, alpha=None):
    h, w = img_lin.shape[:2]
    h2, w2 = max(1, h // 2), max(1, w // 2)
    if h == 1 or w == 1:
        return img_lin[:h2 * (h // h2):h // h2 or 1, :w2 * (w // w2):w // w2 or 1]
    x = img_lin[:h2 * 2, :w2 * 2]
    return x.reshape(h2, 2, w2, 2, -1).mean((1, 3))


def mip_chain(img, coverage_alpha=False, wrap=True):
    """Gamma-correct box mips; with coverage_alpha the alpha of each level is scaled so the fraction of texels
    above LEAF_CUTOFF matches level 0 (Castaño): alpha-tested canopies keep their density with distance."""
    rgba = np.asarray(img.convert("RGBA")).copy()
    if coverage_alpha:
        rgba = dilate_rgb(rgba)
    lin = np.concatenate([srgb_to_lin(rgba[..., :3].astype(np.float32)), rgba[..., 3:4].astype(np.float32) / 255.0], -1)
    target = (lin[..., 3] > LEAF_CUTOFF).mean()
    levels = [rgba]
    cur = lin
    while max(cur.shape[:2]) > 1:
        cur = box_down(cur)
        a = cur[..., 3]
        if coverage_alpha:
            lo_s, hi_s = 0.0, 8.0
            for _ in range(24):
                s = (lo_s + hi_s) / 2
                if (np.clip(a * s, 0, 1) > LEAF_CUTOFF).mean() < target: lo_s = s
                else: hi_s = s
            a_out = np.clip(a * (lo_s + hi_s) / 2, 0, 1)
        else:
            a_out = np.ones_like(a)
        lv = np.concatenate([lin_to_srgb(cur[..., :3]), np.clip(a_out[..., None] * 255 + 0.5, 0, 255).astype(np.uint8)], -1)
        levels.append(lv)
    return levels, target


def astc_encode(levels, block, astcenc, srgb=True, alpha=True):
    bx, by = block
    blobs = []
    with tempfile.TemporaryDirectory() as td:
        for i, lv in enumerate(levels):
            src = os.path.join(td, f"l{i}.png"); dst = os.path.join(td, f"l{i}.astc")
            Image.fromarray(lv, "RGBA").save(src)
            mode = "-cs" if srgb else "-cl"
            cmd = [astcenc, mode, src, dst, f"{bx}x{by}", "-thorough", "-silent"]
            subprocess.run(cmd, check=True)
            d = open(dst, "rb").read()
            assert d[:4] == b"\x13\xab\xa1\x5c"
            blobs.append(d[16:])
            # round-trip check (orientation + quality): decode and compare level 0
            if i == 0:
                back = os.path.join(td, "back.png")
                subprocess.run([astcenc, "-ds" if srgb else "-dl", dst, back, "-silent"], check=True)
                bb = np.asarray(Image.open(back).convert("RGBA")).astype(np.float32)
                ref = lv.astype(np.float32)
                psnr_rgb = 10 * np.log10(255 ** 2 / max(((bb[..., :3] - ref[..., :3]) ** 2).mean(), 1e-6))
                print(f"    astc {bx}x{by} level0 RGB PSNR {psnr_rgb:.1f} dB, alpha MAE {np.abs(bb[..., 3] - ref[..., 3]).mean():.2f}")
    return blobs


ASTC_GL = {  # glInternalFormat, sRGB variants (KHR_texture_compression_astc_ldr)
    (4, 4): (0x93B0, 0x93D0), (5, 5): (0x93B2, 0x93D2), (6, 6): (0x93B4, 0x93D4), (8, 8): (0x93B7, 0x93D7)}


def write_ktx(path, levels_bytes, w, h, block, srgb):
    gl = ASTC_GL[block][1 if srgb else 0]
    hdr = bytearray(b"\xABKTX 11\xBB\r\n\x1A\n")
    hdr += struct.pack("<13I", 0x04030201, 0, 1, 0, gl, 0x1908, w, h, 0, 0, 1, len(levels_bytes), 0)
    out = bytes(hdr)
    for d in levels_bytes:
        out += struct.pack("<I", len(d)) + d + b"\0" * ((4 - len(d) % 4) % 4)
    open(path, "wb").write(out)
    return len(out)


# ---------------------------------------------------------------- pack
def pack_vertices(P, N, UV, part, rand, ao, sway):
    n = len(P)
    rec = np.zeros(n, dtype=np.dtype([("p", "<f4", 3), ("n", "<i2", 3), ("part", "u1"), ("rand", "u1"),
                                      ("uv", "<u2", 2), ("ao", "<u2"), ("sway", "<u2"), ("res", "<u4")]))
    rec["p"] = P
    nn = N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-8)
    rec["n"] = np.round(nn * 32767).astype(np.int16)
    rec["part"] = part
    rec["rand"] = np.clip(np.round(rand * 255), 0, 255)
    assert UV.min() >= 0 and UV.max() < 4
    rec["uv"] = np.round(UV * 16384).clip(0, 65535)
    rec["ao"] = np.round(np.clip(ao, 0, 1) * 65535)
    rec["sway"] = np.round(np.clip(sway, 0, 1) * 65535)
    assert rec.itemsize == 32
    return rec.tobytes()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--astcenc", default=os.environ.get("ASTCENC", "/tmp/astc/bin/astcenc-neon"))
    ap.add_argument("--out", default=os.path.join(HERE, "..", "..", "SpaceGame", "Resources", "Trees"))
    ap.add_argument("--preview", default="")
    args = ap.parse_args()
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)

    P, N, UV, parts, images = load_glb(SRC)
    trunk, branch, leaf = parts
    # origin at the trunk base (yaw / scale pivot), ground at y = 0
    base = P[np.unique(trunk)]
    foot = base[base[:, 1] < base[:, 1].min() + 0.25]
    P = P - np.array([foot[:, 0].mean(), base[:, 1].min(), foot[:, 2].mean()], np.float32)
    H = P[:, 1].max()
    print(f"model: {len(P)} verts, height {H:.2f} m, x {P[:,0].min():.2f}..{P[:,0].max():.2f}, z {P[:,2].min():.2f}..{P[:,2].max():.2f}")

    part = np.zeros(len(P), np.int64)
    part[np.unique(branch)] = 1
    part[np.unique(leaf)] = 2
    rng = np.random.default_rng(11)
    rand = np.zeros(len(P), np.float32)
    for c in leaf.reshape(-1, 6):
        rand[np.unique(c)] = rng.random()
    rand[part == 0] = 0.15
    rand[part == 1] = 0.55
    sway = np.clip((P[:, 1] - 0.35) / (H - 0.35), 0, 1) ** 1.5

    print("AO bake …")
    ao = bake_ao(P, N, {"uv": UV, "tris": {0: trunk, 1: branch, 2: leaf}}, images[2])
    ao = 0.18 + 0.82 * ao
    for k, nm in ((0, "trunk"), (1, "branch"), (2, "leaf")):
        print(f"  ao {nm}: min {ao[part==k].min():.2f} mean {ao[part==k].mean():.2f} max {ao[part==k].max():.2f}")

    # LODs → one vertex stream: [all original verts] + [moved leaf-card verts per LOD]
    VP, VN, VUV, Vpart, Vrand, Vao, Vsw = [P], [N], [UV], [part], [rand], [ao], [sway]
    nvert = len(P)
    lods = []
    idx_all = []
    plans = [(1.0, 1.0, 1.0), (0.5, 1.0, 0.5), (0.2, 0.5, 0.2), (0.1, 0.2, 0.085)]   # (trunk, twigs kept, leaf cards)
    for li, (kt, kb, kl) in enumerate(plans):
        if li == 0:
            wt, wb, lf = trunk, branch, leaf
        else:
            wt = trunk_lod(P, N, UV, trunk, len(trunk) * kt)
            wb = twig_lod(P, branch, kb)
            lf, moved = card_lod(P, N, UV, leaf, kl, seed=li)
            if moved:
                ks = np.array(sorted(moved.keys()))
                remap = {int(v): nvert + i for i, v in enumerate(ks)}
                VP.append(np.array([moved[v] for v in ks], np.float32)); VN.append(N[ks]); VUV.append(UV[ks])
                Vpart.append(part[ks]); Vrand.append(rand[ks]); Vao.append(ao[ks]); Vsw.append(sway[ks])
                lf = np.vectorize(lambda x: remap[int(x)])(lf)
                nvert += len(ks)
        wood = np.concatenate([wt, wb])
        first = sum(len(x) for x in idx_all) * 3
        idx_all.append(wood); idx_all.append(lf)
        lods.append((first, len(wood) * 3, first + len(wood) * 3, len(lf) * 3))
        print(f"  LOD{li}: trunk {len(wt)} + branch {len(wb)} + leaves {len(lf)} = {len(wt)+len(wb)+len(lf)} tris")
    VP = np.concatenate(VP); VN = np.concatenate(VN); VUV = np.concatenate(VUV)
    Vpart = np.concatenate(Vpart); Vrand = np.concatenate(Vrand); Vao = np.concatenate(Vao); Vsw = np.concatenate(Vsw)
    # sway from the (possibly moved) final positions
    Vsw = np.clip((VP[:, 1] - 0.35) / (H - 0.35), 0, 1) ** 1.5
    idx = np.concatenate(idx_all).reshape(-1)
    assert idx.max() < 65535
    # LOD vertex usage (for the report)
    lod_meta = []
    for (wf, wc, lf_, lc) in lods:
        used = np.unique(idx[wf // 1:wf + wc]) if wc else np.array([])
        usedl = np.unique(idx[lf_:lf_ + lc])
        lod_meta.append(len(used) + len(usedl))
    # geometric error of each LOD against LOD 0 (wood + opaque leaf texels), in metres
    la = np.asarray(images[2].convert("RGBA"))[..., 3].astype(np.float32) / 255.0
    def lod_pts(k):
        wf, wc, lf_, lc = lods[k]
        w = idx[wf:wf + wc].reshape(-1, 3); l = idx[lf_:lf_ + lc].reshape(-1, 3)
        return np.concatenate([surface_samples(VP, VUV, w, la, False, seed=k), surface_samples(VP, VUV, l, la, True, seed=k + 10)])
    ref = lod_pts(0)
    errs = [0.0] + [lod_error(ref, lod_pts(k)) for k in range(1, len(lods))]
    print("  LOD geometric error (m, p99 symmetric): " + " ".join(f"{e:.3f}" for e in errs))
    lo, hi = VP.min(0), VP.max(0)
    blob = b"TMSH" + struct.pack("<4I", 1, len(VP), len(idx), len(lods)) + struct.pack("<6f", *lo, *hi)
    for (wf, wc, lf_, lc), nv, e in zip(lods, lod_meta, errs):
        blob += struct.pack("<6I", wf, wc, lf_, lc, int(round(e * 1e6)), nv)   # error in micrometres
    blob += pack_vertices(VP, VN, VUV, Vpart, Vrand, Vao, Vsw)
    blob += idx.astype("<u2").tobytes()
    mpath = os.path.join(out, "tree_small_02.tmsh")
    open(mpath, "wb").write(blob)
    print(f"mesh → {mpath} ({len(blob)} B), verts per LOD {lod_meta}")
    np.savez(os.path.join(HERE, "..", "..", "..", "trees", "baked.npz") if os.path.isdir(os.path.join(HERE, "..", "..", "..", "trees")) else "/tmp/baked.npz",
             P=VP, N=VN, UV=VUV, part=Vpart, rand=Vrand, ao=Vao, sway=Vsw, idx=idx, lods=np.array(lods))

    # textures
    for img, name, block, cov in ((images[0], "tree_bark_trunk", (6, 6), False),
                                  (images[1], "tree_bark_branches", (6, 6), False),
                                  (images[2], "tree_leaves", (5, 5), True)):
        levels, target = mip_chain(img, coverage_alpha=cov)
        if cov:
            covs = [((lv[..., 3] > 127).mean()) for lv in levels]
            print(f"  {name}: coverage per mip " + " ".join(f"{c:.2f}" for c in covs))
            Image.fromarray(levels[0], "RGBA").save(os.path.join("/tmp", name + "_l0.png"))
        blobs = astc_encode(levels, block, args.astcenc, srgb=True)
        n = write_ktx(os.path.join(out, name + ".ktx"), blobs, levels[0].shape[1], levels[0].shape[0], block, True)
        print(f"  {name}.ktx: {len(levels)} mips, ASTC {block[0]}x{block[1]} sRGB, {n} B")
        if args.preview:
            os.makedirs(args.preview, exist_ok=True)
            for i in (0, 3, 5):
                if i < len(levels):
                    Image.fromarray(levels[i], "RGBA").save(os.path.join(args.preview, f"{name}_mip{i}.png"))


if __name__ == "__main__":
    main()
