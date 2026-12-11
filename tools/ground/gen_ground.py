# Ground detail textures for the terrain and the site concrete, generated from tileable noise (no photos needed).
# Output (SpaceGame/Resources/Textures): ground_alb_<i>.png (sRGB albedo) and ground_nh_<i>.png (linear: R,G = normal
# x,y as 0.5 + 0.5 n, B = height 0..1, used for height blending and parallax depth), one pair per layer, 1024 x 1024,
# every one tiling seamlessly. Renderer+Ground.swift loads them into two texture arrays.
# Layers: 0 grass, 1 dry grass, 2 dirt, 3 sand, 4 rock, 5 gravel, 6 old cracked concrete, 7 forest floor (leaf litter).
# Usage: python3 tools/ground/gen_ground.py SpaceGame/Resources/Textures [--preview out.png]   (numpy, scipy, Pillow)
import os, sys, numpy as np
from PIL import Image
from scipy.spatial import cKDTree
from scipy.ndimage import gaussian_filter

N = int(os.environ.get("GROUND_N", "1024"))   # 1024 ships (High); the loader halves it on lower tiers
PXS = N / 512.0                               # pixel-sized blurs were tuned at 512
rng = np.random.default_rng(7)
yy, xx = np.meshgrid(np.arange(N) / N, np.arange(N) / N, indexing="ij")

def fnoise(beta=2.0, lo=2, hi=None, seed=None):
    """Tileable fractal noise (spectral synthesis), mean 0, std 1."""
    r = np.random.default_rng(seed) if seed is not None else rng
    w = r.standard_normal((N, N))
    F = np.fft.fft2(w)
    k = np.fft.fftfreq(N) * N
    kx, ky = np.meshgrid(k, k)
    kk = np.sqrt(kx * kx + ky * ky)
    amp = np.where(kk >= lo, 1.0 / np.maximum(kk, 1) ** (beta / 2), 0.0)
    if hi is not None:
        amp *= np.exp(-(kk / hi) ** 2)
    out = np.real(np.fft.ifft2(F * amp))
    return (out - out.mean()) / (out.std() + 1e-9)

def blurw(a, s):
    return gaussian_filter(a, s * PXS, mode="wrap")

def worley(npts, seed, k=2, warp=None):
    """Periodic Worley: distances (in texture units) to the k nearest of npts random points, and the nearest index.
    `warp` = (dy, dx) arrays bend the cells (wiggly cracks) without breaking the tiling."""
    r = np.random.default_rng(seed)
    pts = r.random((npts, 2))
    tree = cKDTree(pts, boxsize=1.0)
    wy, wx = warp if warp is not None else (0.0, 0.0)
    q = np.stack([(yy + wy).ravel(), (xx + wx).ravel()], -1) % 1.0
    d, i = tree.query(q, k=k)
    return d.reshape(N, N, k), i.reshape(N, N, k)[..., 0], pts

def splat_strokes(count, length, width, angle_fn, color_fn, height_fn, seed, base_alb, base_h, curl=0.0):
    """Draw tapered strokes (blades, needles, leaves, twigs) with a z-buffer on the height: vegetation seen from above.
    Vectorised: every stroke is sampled along its length and each sample stamps a small disc."""
    r = np.random.default_rng(seed)
    alb = base_alb.copy(); hgt = base_h.copy()
    steps = int(12 * PXS)
    x0 = r.random(count); y0 = r.random(count)
    ang = np.array([angle_fn(r) for _ in range(count)])
    L = length * (0.5 + r.random(count))
    cols = np.array([color_fn(r) for _ in range(count)])
    hh = np.array([height_fn(r) for _ in range(count)])
    c = curl * (r.random(count) - 0.5)
    t = np.linspace(0, 1, steps)[None, :]
    a = ang[:, None] + c[:, None] * t
    x = x0[:, None] + np.cos(a) * L[:, None] * t
    y = y0[:, None] + np.sin(a) * L[:, None] * t
    wpx = np.maximum(width * N * (1 - 0.7 * t), 0.6) * np.ones((count, 1))
    h = hh[:, :1] + (hh[:, 1:2] - hh[:, :1]) * t
    shade = 0.85 + 0.3 * t
    R = int(np.ceil(wpx.max()))
    P = []; C = []; H = []
    for dx in range(-R, R + 1):
        for dy in range(-R, R + 1):
            m = (dx * dx + dy * dy) <= wpx * wpx * 0.5 + 0.3
            if not m.any():
                continue
            bi, si = np.nonzero(m)
            P.append(np.stack([((y[bi, si] * N).astype(int) + dy) % N, ((x[bi, si] * N).astype(int) + dx) % N], -1))
            C.append(cols[bi] * shade[0, si][:, None])
            H.append(h[bi, si] - 0.02 / PXS * np.sqrt(dx * dx + dy * dy))
    P = np.concatenate(P); C = np.concatenate(C); H = np.concatenate(H)
    order = np.argsort(H, kind="stable")
    P, C, H = P[order], C[order], H[order]
    mask = H > hgt[P[:, 0], P[:, 1]]
    P, C, H = P[mask], C[mask], H[mask]
    alb[P[:, 0], P[:, 1]] = C
    hgt[P[:, 0], P[:, 1]] = H
    return alb, hgt

def col(*c):
    return np.array(c, dtype=np.float64)

def lerp(a, b, t):
    t = np.asarray(t, dtype=np.float64)
    if t.ndim >= 1 and t.shape[-1] not in (1, 3):
        t = t[..., None]
    return a + (b - a) * t

def sat(x):
    return np.clip(x, 0, 1)

def smooth(a, b, x):
    t = sat((x - a) / (b - a)); return t * t * (3 - 2 * t)

layers = []

# ---- 0 grass: a dense sward seen from above (tile 2 m), soil showing in the gaps ----
def grass(dry=False, seed=10):
    soil = lerp(col(0.13, 0.10, 0.07), col(0.20, 0.16, 0.11), sat(0.5 + 0.3 * fnoise(2.2, seed=seed)))
    base_h = 0.08 + 0.04 * fnoise(2.0, seed=seed + 1)
    patch = fnoise(2.6, lo=1, seed=seed + 2)
    if dry:
        greens = [col(0.42, 0.36, 0.20), col(0.55, 0.47, 0.29), col(0.33, 0.30, 0.17), col(0.62, 0.55, 0.36), col(0.27, 0.29, 0.14)]
    else:
        greens = [col(0.12, 0.20, 0.05), col(0.18, 0.27, 0.07), col(0.24, 0.31, 0.10), col(0.15, 0.24, 0.08), col(0.32, 0.33, 0.15)]
    def cf(r):
        c = greens[r.integers(len(greens))] * (0.8 + 0.4 * r.random())
        return c
    alb, h = splat_strokes(26000 if not dry else 22000, 0.032, 0.0024, lambda r: r.random() * 2 * np.pi, cf,
                           lambda r: (0.15 + 0.2 * r.random(), 0.55 + 0.45 * r.random()), seed + 3, soil, base_h, curl=1.2)
    # clover / broad-leaf weeds in the green sward, seed heads in the dry one
    if not dry:
        d, idx, _ = worley(420, seed + 4, k=1)
        leaf = d[..., 0] < 0.0042
        alb[leaf] = col(0.16, 0.30, 0.08) * (0.9 + 0.2 * rng.random((leaf.sum(), 1)))
        h[leaf] = np.maximum(h[leaf], 0.6)
    alb *= (0.88 + 0.12 * patch)[..., None]
    return alb, h, 1.2
a, h, s = grass(False, 10); layers.append((a, h, s))
a, h, s = grass(True, 20); layers.append((a, h, s))

# ---- 2 dirt: dry packed soil (tile 3 m) with pebbles, crumbs, fine cracks, a few dead stalks ----
def dirt(seed=30):
    n1 = fnoise(2.2, seed=seed); n2 = fnoise(1.4, lo=20, seed=seed + 1)
    alb = lerp(col(0.24, 0.18, 0.12), col(0.38, 0.29, 0.20), sat(0.5 + 0.25 * n1))[..., :] * (0.92 + 0.08 * n2)[..., None]
    h = 0.45 + 0.08 * n1 + 0.04 * n2
    # dried mud cracks (cell edges), sunk
    d, _, _ = worley(70, seed + 2, k=2, warp=(0.006 * fnoise(2.0, lo=4, hi=30, seed=seed + 3), 0.006 * fnoise(2.0, lo=4, hi=30, seed=seed + 9)))
    edge = d[..., 1] - d[..., 0]
    crack = 1 - smooth(0.0, 0.004, edge)
    crack *= sat(0.4 + 0.6 * fnoise(2.5, lo=1, seed=seed + 4))
    h -= 0.22 * crack
    alb *= (1 - 0.45 * crack)[..., None]
    # pebbles: rounded bumps
    d, idx, _ = worley(900, seed + 5, k=1)
    rad = 0.004 + 0.006 * np.random.default_rng(seed + 6).random(900)[idx]
    peb = sat(1 - (d[..., 0] / rad) ** 2)
    rr = np.random.default_rng(seed + 7)
    pc = (0.7 + 0.55 * rr.random((900, 1))) * col(0.25, 0.21, 0.16) + rr.random((900, 3)) * 0.02
    m = peb > 0
    shade = (0.55 + 0.45 * np.sqrt(peb[m]))[..., None]                     # lit tops, shaded rims
    alb[m] = lerp(alb[m] * (1 - 0.35 * sat(peb[m] * 4))[..., None], pc[idx[m]] * shade, sat(peb[m] * 3 - 0.2)[..., None])
    h = np.maximum(h, 0.5 + 0.35 * np.sqrt(peb))
    alb, h = splat_strokes(160, 0.03, 0.0016, lambda r: r.random() * 2 * np.pi, lambda r: col(0.45, 0.38, 0.24) * (0.8 + 0.4 * r.random()),
                           lambda r: (0.7, 0.75), seed + 8, alb, h)
    return alb, h, 1.6
layers.append(dirt())

# ---- 3 sand: fine grains (tile 2 m), faint wind ripples, darker heavy-mineral streaks, a few shell bits ----
def sand(seed=40):
    g = np.random.default_rng(seed).random((N, N))
    grain = blurw(g, 0.6) - 0.5
    n1 = fnoise(2.0, seed=seed + 1)
    warp = fnoise(3.0, lo=1, seed=seed + 2) * 0.05
    rip = np.sin(2 * np.pi * (9 * (xx * 0.89 + yy * 0.45) + warp * 9))           # integer cycles: tiles
    rip = np.sign(rip) * np.abs(rip) ** 0.7
    alb = lerp(col(0.60, 0.53, 0.40), col(0.74, 0.66, 0.50), sat(0.5 + 0.25 * n1))
    alb *= (1 + 0.35 * grain)[..., None]
    mineral = sat(smooth(0.3, 0.9, fnoise(1.8, lo=3, seed=seed + 3)) * (rip < -0.3))
    alb = lerp(alb, col(0.36, 0.32, 0.27), mineral * 0.5)
    h = 0.5 + 0.12 * rip + 0.06 * n1 + 0.12 * grain
    d, idx, _ = worley(120, seed + 4, k=1)
    shell = d[..., 0] < 0.003
    alb[shell] = col(0.86, 0.82, 0.74)
    h[shell] += 0.15
    return alb, h, 0.8
layers.append(sand())

# ---- 4 rock: fractured stone (tile 6 m) — bedding, joints that open into real cracks, lichen, weathering ----
def rock(seed=50):
    n1 = fnoise(1.8, lo=1, seed=seed); n2 = fnoise(1.2, lo=24, seed=seed + 1)
    bed = np.sin(2 * np.pi * (4 * yy + 0.15 * fnoise(2.6, lo=1, seed=seed + 2)))
    d, idx, _ = worley(46, seed + 3, k=2, warp=(0.01 * fnoise(2.0, lo=3, hi=20, seed=seed + 4), 0.01 * fnoise(2.0, lo=3, hi=20, seed=seed + 11)))
    edge = d[..., 1] - d[..., 0]
    joint = 1 - smooth(0.0, 0.006, edge)
    d2, _, _ = worley(260, seed + 5, k=2)
    fine = 1 - smooth(0.0, 0.0035, d2[..., 1] - d2[..., 0])
    fine *= sat(fnoise(2.2, lo=2, seed=seed + 6))
    blockTint = np.random.default_rng(seed + 7).random(46)[idx]
    alb = lerp(col(0.30, 0.28, 0.26), col(0.48, 0.45, 0.41), sat(0.5 + 0.22 * n1 + 0.2 * (blockTint - 0.5)))
    alb *= (0.9 + 0.06 * bed + 0.06 * n2)[..., None]
    alb = lerp(alb, alb * col(1.1, 0.98, 0.85), sat(0.5 + 0.5 * fnoise(2.4, lo=2, seed=seed + 8)) * 0.5)   # iron staining
    h = 0.55 + 0.16 * n1 + 0.05 * bed + 0.04 * n2 + 0.1 * (blockTint - 0.5)
    h -= 0.45 * joint + 0.15 * fine
    alb *= (1 - 0.6 * joint - 0.3 * fine)[..., None]
    lich = smooth(0.55, 0.8, fnoise(2.4, lo=3, seed=seed + 9)) * sat(h - 0.3)
    alb = lerp(alb, col(0.55, 0.56, 0.42), lich * 0.6)
    alb = lerp(alb, col(0.66, 0.45, 0.16), smooth(0.8, 0.95, fnoise(2.6, lo=6, seed=seed + 10)) * lich * 0.8)
    return alb, h, 2.4
layers.append(rock())

# ---- 5 gravel / scree: packed stones (tile 2 m) ----
def gravel(seed=60):
    d, idx, _ = worley(700, seed, k=2)
    r = np.random.default_rng(seed + 1)
    tint = r.random((700, 1)) * 0.28 * np.array([[1.0, 0.96, 0.9]]) + col(0.22, 0.21, 0.19) + r.random((700, 3)) * 0.025
    f = (d[..., 1] - d[..., 0]) / (d[..., 1] + d[..., 0] + 1e-6)          # 0 at the gaps, 1 at a stone's centre
    dome = blurw(sat(f * 2.2) ** 0.45, 1.2)                                  # rounded pebbles, not facets
    h = 0.2 + 0.7 * dome * (0.75 + 0.25 * r.random(700)[idx])
    alb = tint[idx] * (0.55 + 0.45 * dome)[..., None]
    alb *= (1 + 0.15 * blurw(np.random.default_rng(seed + 2).random((N, N)) - 0.5, 0.7))[..., None]
    alb = lerp(col(0.06, 0.055, 0.05), alb * 0.85, smooth(0.04, 0.45, dome))
    return alb, h, 2.0
layers.append(gravel())

# ---- 6 old concrete (tile 4 m): aggregate, pores, stains, patched repairs and open cracks with depth ----
def concrete(seed=70):
    n1 = fnoise(2.0, lo=1, seed=seed); n2 = fnoise(1.0, lo=40, seed=seed + 1)
    alb = lerp(col(0.40, 0.39, 0.37), col(0.58, 0.57, 0.54), sat(0.5 + 0.22 * n1))
    alb *= (1 + 0.06 * n2)[..., None]
    h = 0.62 + 0.03 * n1 + 0.015 * n2
    # exposed aggregate: small stones worn flush
    d, idx, _ = worley(2400, seed + 2, k=1)
    r = np.random.default_rng(seed + 3)
    rad = (0.0015 + 0.003 * r.random(2400))[idx]
    agg = d[..., 0] < rad
    ac = (r.random((2400, 1)) * 0.3 * np.array([[1.0, 0.97, 0.92]]) + col(0.26, 0.25, 0.23) + r.random((2400, 3)) * 0.03)[idx]
    worn = sat(0.5 + 0.5 * fnoise(2.0, lo=2, seed=seed + 4))
    alb[agg] = lerp(alb[agg], ac[agg], (0.35 + 0.5 * worn[agg])[..., None])
    # pores
    pores = np.random.default_rng(seed + 5).random((N, N)) > 0.9985
    alb[pores] *= 0.75; h[pores] -= 0.06
    # stains: rust drips, oil, dark water marks
    stain = smooth(0.4, 0.9, fnoise(2.4, lo=1, seed=seed + 6))
    alb = lerp(alb, alb * col(0.62, 0.6, 0.58), stain * 0.6)
    rust = smooth(0.75, 0.95, fnoise(2.8, lo=3, seed=seed + 7))
    alb = lerp(alb, col(0.45, 0.28, 0.16), rust * 0.35)
    # cracks: a branching network (Worley edges, broken up) — sunk deep with crumbled lips
    wv = (0.012 * fnoise(2.0, lo=3, hi=18, seed=seed + 9), 0.012 * fnoise(2.0, lo=3, hi=18, seed=seed + 16))
    d, _, _ = worley(14, seed + 8, k=2, warp=wv)
    e = (d[..., 1] - d[..., 0]) * (1 + 0.6 * sat(0.5 + 0.5 * fnoise(2.0, lo=2, seed=seed + 17)))   # crack width varies
    keep = sat(smooth(-0.6, 0.0, fnoise(1.6, lo=1, seed=seed + 10)))
    crack = (1 - smooth(0.0016, 0.0050, e)) * keep
    lip = (1 - smooth(0.0050, 0.012, e)) * keep
    d3, _, _ = worley(40, seed + 11, k=2, warp=(0.6 * wv[1], 0.6 * wv[0]))
    hair = (1 - smooth(0.0, 0.0016, d3[..., 1] - d3[..., 0]))
    hair *= sat(smooth(0.2, 0.7, fnoise(1.8, lo=2, hi=24, seed=seed + 13)))
    h -= 0.55 * crack + 0.08 * lip + 0.18 * hair
    alb *= (1 - 0.72 * crack - 0.12 * lip - 0.4 * hair)[..., None]
    # a patched repair: smoother, darker cement over part of the slab
    pd, _, _ = worley(3, seed + 14, k=1)
    patch = smooth(0.11, 0.10, pd[..., 0] + 0.02 * fnoise(2.0, lo=2, seed=seed + 15))
    alb = lerp(alb, col(0.36, 0.36, 0.35) * (1 + 0.05 * n2)[..., None], patch * 0.85)
    h = h * (1 - patch) + (0.64 + 0.01 * n1) * patch
    return alb, h, 1.4
layers.append(concrete())

# ---- 7 forest floor: leaf litter and twigs under the trees (tile 3 m) ----
def litter(seed=80):
    soil = lerp(col(0.10, 0.08, 0.06), col(0.17, 0.13, 0.09), sat(0.5 + 0.3 * fnoise(2.0, seed=seed)))
    h = 0.1 + 0.03 * fnoise(2.0, seed=seed + 1)
    leaves = [col(0.30, 0.18, 0.08), col(0.38, 0.26, 0.12), col(0.24, 0.19, 0.10), col(0.40, 0.31, 0.17), col(0.20, 0.13, 0.07),
              col(0.18, 0.18, 0.09)]
    alb, h = splat_strokes(5200, 0.02, 0.0085, lambda r: r.random() * 2 * np.pi,
                           lambda r: leaves[r.integers(len(leaves))] * (0.8 + 0.4 * r.random()),
                           lambda r: (0.3 + 0.4 * r.random(),) * 2, seed + 2, soil, h, curl=0.6)
    alb, h = splat_strokes(120, 0.07, 0.002, lambda r: r.random() * 2 * np.pi, lambda r: col(0.22, 0.16, 0.11),
                           lambda r: (0.8, 0.82), seed + 3, alb, h, curl=0.8)
    return alb, h, 1.5
layers.append(litter())

def normal_from_height(h, strength):
    dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * 0.5 * N / 64
    dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * 0.5 * N / 64
    nx, ny, nz = -dx * strength, dy * strength, np.ones_like(h)   # +y up the image (OpenGL convention)
    l = np.sqrt(nx * nx + ny * ny + nz * nz)
    return nx / l, ny / l

def save(out, i, alb, h, strength):
    h = blurw(h, 0.5)
    lo, hi = np.percentile(h, 0.5), np.percentile(h, 99.5)
    hn = sat((h - lo) / max(hi - lo, 1e-6))
    nx, ny = normal_from_height(hn, strength)
    srgb = np.where(alb <= 0.0031308, alb * 12.92, 1.055 * np.power(np.maximum(alb, 0), 1 / 2.4) - 0.055)
    Image.fromarray((sat(srgb) * 255 + 0.5).astype(np.uint8), "RGB").save(f"{out}/ground_alb_{i}.png", optimize=True)
    nh = np.stack([0.5 + 0.5 * nx, 0.5 + 0.5 * ny, hn], -1)
    Image.fromarray((sat(nh) * 255 + 0.5).astype(np.uint8), "RGB").save(f"{out}/ground_nh_{i}.png", optimize=True)
    return srgb, nh

if __name__ == "__main__":
    out = sys.argv[1]
    tiles = []
    for i, (alb, h, s) in enumerate(layers):
        srgb, nh = save(out, i, alb, h, s)
        avg = alb.reshape(-1, 3).mean(0)
        print(f"layer {i}: mean linear albedo ({avg[0]:.3f}, {avg[1]:.3f}, {avg[2]:.3f})")
        tiles.append((srgb, nh))
    if "--preview" in sys.argv:
        p = sys.argv[sys.argv.index("--preview") + 1]
        rows = []
        for srgb, nh in tiles:
            rows.append(np.concatenate([np.tile(srgb, (1, 2, 1))[:, :N + N // 2], nh], 1))
        img = np.concatenate([np.concatenate(rows[:4], 0), np.concatenate(rows[4:], 0)], 1)
        Image.fromarray((sat(img) * 255).astype(np.uint8)).resize((img.shape[1] // 2, img.shape[0] // 2)).save(p)
