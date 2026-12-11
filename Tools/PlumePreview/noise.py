"""Tileable 3D noise volumes matching Shaders/Noise.metal (noiseBase 64^3 rg, noiseDetail 32^3 r) + trilinear
repeat sampling (kNoiseSampler: linear, repeat). Cached as .npy next to this file."""
import numpy as np, os
HERE = os.path.dirname(os.path.abspath(__file__))
_rng = np.random.default_rng(1234)
_tab = _rng.random((256, 256, 256, 3), dtype=np.float32) if False else None

def _rand3(c, salt=0):
    # deterministic hash of integer lattice coords -> 3 floats in [0,1)
    x = (c[..., 0].astype(np.uint64) * np.uint64(73856093)) ^ (c[..., 1].astype(np.uint64) * np.uint64(19349663)) \
        ^ (c[..., 2].astype(np.uint64) * np.uint64(83492791)) ^ np.uint64(salt * 2654435761)
    out = []
    for k in range(3):
        x = (x * np.uint64(6364136223846793005) + np.uint64(1442695040888963407)) & np.uint64(0xFFFFFFFFFFFFFFFF)
        y = x ^ (x >> np.uint64(33))
        y = (y * np.uint64(0xff51afd7ed558ccd)) & np.uint64(0xFFFFFFFFFFFFFFFF)
        y ^= y >> np.uint64(33)
        out.append((y & np.uint64(0xFFFF)).astype(np.float32) / 65535.0)
    return np.stack(out, -1)

def _grid(N):
    a = (np.arange(N, dtype=np.float32) + 0.5) / N
    return np.stack(np.meshgrid(a, a, a, indexing='ij'), -1)

def perlin3(p, period):
    i0 = np.floor(p).astype(np.int64); f = p - i0
    u = f * f * f * (f * (f * 6 - 15) + 10)
    res = 0
    ns = []
    for k in range(8):
        o = np.array([k & 1, (k >> 1) & 1, (k >> 2) & 1])
        g = _rand3(np.mod(i0 + o, period), 5) * 2 - 1 + 1e-4
        g /= np.linalg.norm(g, axis=-1, keepdims=True)
        ns.append((g * (f - o)).sum(-1))
    x00 = ns[0] + (ns[1] - ns[0]) * u[..., 0]; x10 = ns[2] + (ns[3] - ns[2]) * u[..., 0]
    x01 = ns[4] + (ns[5] - ns[4]) * u[..., 0]; x11 = ns[6] + (ns[7] - ns[6]) * u[..., 0]
    y0 = x00 + (x10 - x00) * u[..., 1]; y1 = x01 + (x11 - x01) * u[..., 1]
    return (y0 + (y1 - y0) * u[..., 2]) * 1.6

def worley3(p, period):
    c = np.floor(p).astype(np.int64); f = p - c
    d = np.full(p.shape[:-1], 1e9, np.float32)
    for z in (-1, 0, 1):
        for y in (-1, 0, 1):
            for x in (-1, 0, 1):
                o = np.array([x, y, z])
                fp = o + _rand3(np.mod(c + o, period), 9)
                v = fp - f
                d = np.minimum(d, (v * v).sum(-1))
    return 1 - np.clip(np.sqrt(d), 0, 1)

def worleyFbm(uvw, freq):
    return worley3(uvw * freq, freq) * 0.625 + worley3(uvw * freq * 2, freq * 2) * 0.25 + worley3(uvw * freq * 4, freq * 4) * 0.125

def build():
    C = '/tmp/plume_preview_cache'; os.makedirs(C, exist_ok=True)
    fb = os.path.join(C, 'noise_base.npy'); fd = os.path.join(C, 'noise_detail.npy')
    if os.path.exists(fb) and os.path.exists(fd):
        return np.load(fb), np.load(fd)
    uvw = _grid(64)
    pf = 0; amp = 0.5; nrm = 0
    for o in range(4):
        per = 4 << o
        pf = pf + perlin3(uvw * per, per) * amp; nrm += amp; amp *= 0.5
    pf = np.clip(pf / nrm * 0.5 + 0.5, 0, 1)
    wf = worleyFbm(uvw, 4)
    pw = np.clip(wf + (pf - 0.0) * (1 - wf), 0, 1)
    low = worleyFbm(uvw, 3)
    base = np.stack([pw, low], -1).astype(np.float32)
    det = worleyFbm(_grid(32), 2).astype(np.float32)[..., None]
    np.save(fb, base); np.save(fd, det)
    return base, det

def sample(tex, p):
    """Trilinear, repeat addressing. tex (N,N,N,C), p (...,3) normalised coords. Returns (...,C)."""
    N = tex.shape[0]
    q = p * N - 0.5
    i0 = np.floor(q); f = (q - i0).astype(np.float32); i0 = i0.astype(np.int64)
    out = 0
    for k in range(8):
        o = np.array([k & 1, (k >> 1) & 1, (k >> 2) & 1])
        idx = np.mod(i0 + o, N)
        w = np.where(o[0], f[..., 0], 1 - f[..., 0]) * np.where(o[1], f[..., 1], 1 - f[..., 1]) * np.where(o[2], f[..., 2], 1 - f[..., 2])
        out = out + tex[idx[..., 0], idx[..., 1], idx[..., 2]] * w[..., None]
    return out

def vnoise2(p):
    """ShaderCommon.h vnoise2 with hash21."""
    i = np.floor(p); f = p - i; u = f * f * (3 - 2 * f)
    def h(q):
        p3 = np.stack([q[..., 0], q[..., 1], q[..., 0]], -1) * 0.1031
        p3 = p3 - np.floor(p3)
        d = (p3 * (np.stack([p3[..., 1], p3[..., 2], p3[..., 0]], -1) + 33.33)).sum(-1, keepdims=True)
        p3 = p3 + d
        v = (p3[..., 0] + p3[..., 1]) * p3[..., 2]
        return v - np.floor(v)
    a = h(i); b = h(i + np.array([1, 0])); c = h(i + np.array([0, 1])); d = h(i + np.array([1, 1]))
    return (a + (b - a) * u[..., 0]) + ((c + (d - c) * u[..., 0]) - (a + (b - a) * u[..., 0])) * u[..., 1]

if __name__ == '__main__':
    import time; t = time.time(); b, d = build(); print(b.shape, d.shape, b.mean(0).mean(0).mean(0), d.mean(), time.time() - t)
