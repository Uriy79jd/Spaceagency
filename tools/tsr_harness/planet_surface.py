#!/usr/bin/env python3
"""numpy mirror of SpaceGame/Physics/PlanetSurface.swift (same constants, same order of operations).
Float32 throughout; Python has no vector fma, so a*b+c rounds twice here (Swift/Metal fuse it): the preview
matches to ~1 ulp per op, the integer hash / lattice values match exactly.
Usage: python3 planet_surface.py [out.png]   -> height map ~400 km around the pad."""
import sys
import numpy as np

f32 = np.float32
R = 6371000.0
LAND_T = f32(0.524)          # land threshold on the continent value (calibrated for ~29 % land)
COAST_D = f32(6.5924e-05)    # beach 420 m from the pad toward COAST_DIR (bearing ~153 deg, SSE), Gulf beyond
COAST_DIR = (f32(0.45), f32(0.893))
D6SQ = f32(8.869e-07)        # (6000/R)^2
D14SQ = f32(4.8288e-06)      # (14000/R)^2
OCEAN_EPS = f32(-0.1)


def u32(x):
    return np.asarray(x).astype(np.uint32)


def hash3(ix, iy, iz, seed):
    with np.errstate(over='ignore'):
        h = (u32(ix) * np.uint32(0x8da6b343) + u32(iy) * np.uint32(0xd8163841)
             + u32(iz) * np.uint32(0xcb1ab31f) + np.uint32(seed)).astype(np.uint32)
        h ^= h >> np.uint32(16)
        h = (h * np.uint32(0x7feb352d)).astype(np.uint32)
        h ^= h >> np.uint32(15)
        h = (h * np.uint32(0x846ca68b)).astype(np.uint32)
        h ^= h >> np.uint32(16)
    return (h >> np.uint32(8)).astype(f32) * f32(5.9604645e-08)


def vnoise(p, seed):
    fl = np.floor(p)
    f = (p - fl).astype(f32)
    i = fl.astype(np.int32)
    u = f * f * (f32(-2.0) * f + f32(3.0))
    ix, iy, iz = i[..., 0], i[..., 1], i[..., 2]
    def H(a, b, c):
        return hash3(ix + a, iy + b, iz + c, seed)
    lerp = lambda a, b, t: (t * (b - a) + a).astype(f32)
    x00 = lerp(H(0, 0, 0), H(1, 0, 0), u[..., 0]); x10 = lerp(H(0, 1, 0), H(1, 1, 0), u[..., 0])
    x01 = lerp(H(0, 0, 1), H(1, 0, 1), u[..., 0]); x11 = lerp(H(0, 1, 1), H(1, 1, 1), u[..., 0])
    return lerp(lerp(x00, x10, u[..., 1]), lerp(x01, x11, u[..., 1]), u[..., 2])


def fbm(p, octaves, seed):
    p = p.astype(f32)
    a = f32(0.5); s = np.zeros(p.shape[:-1], f32)
    for i in range(octaves):
        s = (a * vnoise(p, (seed + i * 0x9e3779b9) & 0xffffffff) + s).astype(f32)
        p = (p * f32(2.0) + np.array([1.7, 9.2, 3.1], f32)).astype(f32)
        a = f32(a * f32(0.5))
    return s


def smooth(a, b, inv, x):
    t = np.clip((x - f32(a)) * f32(inv), 0, 1).astype(f32)
    return t * t * (f32(-2.0) * t + f32(3.0))


def vec(n, k, off):
    return (n * f32(k) + np.array(off, f32)).astype(f32)


def pad_dist2(n):
    d2 = n[..., 0] * n[..., 0] + n[..., 2] * n[..., 2]
    return np.where(n[..., 1] > 0, d2, f32(4.0)).astype(f32)


def land_value(n):
    c = fbm(vec(n, 2.6, (11.3, 4.7, 2.9)), 5, 0x1234567)
    det = fbm(vec(n, 11.0, (3.1, 3.1, 3.1)), 3, 0x2345678)
    v = f32(0.18) * (det - f32(0.5)) + c
    d2 = pad_dist2(n)
    q = np.maximum(f32(1.0) - d2 * f32(25.0), 0).astype(f32)
    near = q * q * q
    wob = fbm(vec(n, 60.0, (7.7, 7.7, 7.7)), 4, 0x3456789) - f32(0.5)
    wamt = smooth(9e-6, 4e-4, 2564.1025, d2)
    x = (f32(0.03) * wob) * wamt + (COAST_D - (COAST_DIR[0] * n[..., 0] + COAST_DIR[1] * n[..., 2]))
    bias = np.clip(x * f32(14.0), -0.35, 0.35).astype(f32)
    v = near * bias + v
    core = f32(1.0) - smooth(0.0016, 0.0036, 500.0, d2)
    v = core * ((LAND_T + bias) - v) + v
    return (v - LAND_T).astype(f32)


def height(n):
    s = land_value(n)
    e = fbm(vec(n, 24.0, (5.1, 1.3, 8.7)), 10, 0x456789a)
    # land
    a = smooth(0.0, 0.05, 20.0, s)
    hills = f32(260.0) * (e * e) + f32(8.0)
    mtn = smooth(0.60, 0.78, 5.5555553, fbm(vec(n, 7.0, (2.2, 6.6, 4.4)), 4, 0x56789ab))
    r = f32(1.0) - np.abs(f32(2.0) * fbm(vec(n, 48.0, (0.7, 3.3, 9.9)), 6, 0x6789abc) - f32(1.0))
    hl = a * ((f32(1400.0) * mtn) * (r * r) + hills)
    m = range_mask(n, s)
    hl = np.where(m > 0, m * range_height(n) + hl, hl).astype(f32)
    # sea
    b = smooth(0.0, 0.08, 12.5, -s)
    shelf = f32(120.0) * smooth(0.0, 0.25, 4.0, b)
    deep = f32(3800.0) * smooth(0.25, 1.0, 1.3333334, b)
    hs = (f32(150.0) * (e - f32(0.5))) * (b * b) - (shelf + deep)
    h = np.where(s >= 0, hl, hs).astype(f32)
    # pad flattening
    d2 = pad_dist2(n)
    w = f32(1.0) - smooth(D6SQ, D14SQ, 253685.25, d2)
    y = n[..., 1]
    hpad = ((f32(R) * d2) / (y * (f32(1.0) + y)) - f32(0.05)).astype(f32)
    xd = ((COAST_DIR[0] * n[..., 0] + COAST_DIR[1] * n[..., 2]) * f32(R)).astype(f32)
    hnear = np.where(xd < 230.0, hpad, coast_profile(n, xd, hpad)).astype(f32)
    return (w * (hnear - h) + h).astype(f32), s


def coast_profile(n, xd, hpad):
    ux = (n[..., 0] * f32(R)).astype(f32); uz = (n[..., 2] * f32(R)).astype(f32)
    al = (f32(0.893) * ux - f32(0.45) * uz).astype(f32)
    z = np.zeros_like(ux)
    P = lambda a, b, c: np.stack([a, b, c], -1).astype(f32)
    dn = fbm(P(ux * f32(0.011), z + f32(0.5), uz * f32(0.011)), 3, 0xcdef123)
    hum = vnoise(P(ux * f32(0.045), z + f32(1.5), uz * f32(0.045)), 0xdef1234)
    cusp = (vnoise(P(al * f32(0.02), z + f32(2.5), z + f32(0.5)), 0xef12345) - f32(0.5)) * f32(24.0)
    x = (xd - cusp * smooth(300.0, 0, 0.016666668, xd)).astype(f32)
    crest = np.clip(f32(8.0) * (dn - f32(0.5)) + f32(3.6) + f32(1.2) * hum, 2.0, 6.0).astype(f32)
    xc = (f32(30.0) * (dn - f32(0.5)) + f32(272.0)).astype(f32)
    berm = f32(1.2)
    t1 = np.clip((x - f32(230.0)) / (xc - f32(230.0)), 0, 1); t1 = t1 * t1 * (3 - 2 * t1)
    t2 = np.clip((x - xc) / (f32(330.0) - xc), 0, 1); t2 = t2 * t2 * (3 - 2 * t2)
    hb = f32(-0.013333) * (x - f32(330.0)) + berm
    hb = np.where(hb < -1.6, f32(-0.0045) * (x - f32(540.0)) - f32(1.6), hb)
    h = np.where(x < xc, t1 * (crest - hpad) + hpad, np.where(x < 330.0, t2 * (berm - crest) + crest, hb)).astype(f32)
    rip = smooth(320.0, 0, 0.025, x) * (f32(1.0) - smooth(470.0, 0, 0.025, x))
    h = (h + rip * f32(0.08) * (vnoise(P(ux * f32(0.4), z + f32(3.5), uz * f32(0.4)), 0xf123456) - f32(0.5))).astype(f32)
    return h



# ---- mountain ranges (mirror of PlanetSurface.rangeMask / rangeHeight) ----
RANGE_NEAR_SQ = f32(5.543e-04)
RANGE_INV = f32(508.0)


def range_mask(n, s):
    far = smooth(RANGE_NEAR_SQ, 0, RANGE_INV, pad_dist2(n))
    inland = smooth(0.005, 0, 25.0, s)
    bn = fbm(vec(n, 3.2, (4.1, 7.3, 1.9)), 3, 0x789abcd)
    belt = f32(1.0) - smooth(0.012, 0, 33.333332, np.abs(bn - f32(0.5)))
    iv = smooth(0.25, 0, 4.0, fbm(vec(n, 9.0, (8.8, 2.4, 5.6)), 2, 0x89abcde))
    return (far * inland * belt * (f32(0.65) * iv + f32(0.35))).astype(f32)


def range_height(n):
    wx = fbm(vec(n, 40.0, (1.1, 5.5, 3.3)), 2, 0x9abcdef) - f32(0.5)
    wz = fbm(vec(n, 40.0, (6.2, 0.4, 7.9)), 2, 0xabcdef1) - f32(0.5)
    p = (n * f32(140.0)).astype(f32)
    p = p + np.stack([wx * f32(2.6), np.zeros_like(wx), wz * f32(2.6)], -1).astype(f32)
    sm = np.zeros(n.shape[:-1], f32); amp = f32(1.0); weight = np.ones(n.shape[:-1], f32)
    for i in range(6):
        v = vnoise(p, (0xbcdef12 + i * 0x9e3779b9) & 0xffffffff)
        sig = f32(1.0) - np.abs(f32(2.0) * v - f32(1.0))
        sig = (sig * sig * weight).astype(f32)
        weight = np.clip(sig * f32(2.0), 0, 1).astype(f32)
        sm = (sig * amp + sm).astype(f32)
        p = (p * f32(2.03) + np.array([3.7, 1.9, 6.1], f32)).astype(f32)
        amp = f32(amp * f32(0.5))
    r = sm * f32(0.5)
    return (r * (f32(6400.0) * r + f32(2200.0)) + f32(700.0)).astype(f32)


# ---- Gerstner swell (mirror of PlanetSurface.waveSpec / waves / waveHeight(world:time:); Double phases, no wrap) ----
WAVE_SPEC = [(140.0, 0, 0.50), (97.3, 23, 0.38), (71.1, -31, 0.28), (52.7, 47, 0.20), (38.3, -12, 0.15), (27.1, 65, 0.10),
             (19.7, -52, 0.075), (14.1, 8, 0.055), (10.3, 81, 0.040), (7.37, -73, 0.030), (5.31, 36, 0.022), (3.89, -20, 0.016)]


def _waves():
    out = []
    for lam, deg, amp in WAVE_SPEC:
        kl = 2 * np.pi / lam
        th = np.radians(deg)
        k = np.array([-np.cos(th), np.sin(th)]) * kl
        out.append((k, amp, 0.8 / (kl * amp * len(WAVE_SPEC)), np.sqrt(9.81 * kl)))
    return out
WAVES = _waves()


def wave_time(t): return float(t)


def wave_height_world(x, z, t):
    y = 0.0
    for k, amp, q, om in WAVES:
        y += amp * np.sin(k[0] * x + k[1] * z - om * t)
    return float(y)

def sphere_dirs(N):
    rng = np.random.default_rng(1)
    v = rng.normal(size=(N, 3)); v /= np.linalg.norm(v, axis=1, keepdims=True)
    return v.astype(f32)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else 'planet_height_pad.png'
    n = sphere_dirs(200000)
    h, s = height(n)
    print('global land fraction %.3f, h min %.0f max %.0f, land>800m %.4f' %
          ((h >= OCEAN_EPS).mean(), h.min(), h.max(), (h > 800).mean() / max((h >= 0).mean(), 1e-9)))
    # ~400 km box, 1 px = 1 km
    S = 400; half = 200e3
    xs = np.linspace(-half, half, S); zs = np.linspace(-half, half, S)
    X, Z = np.meshgrid(xs / R, zs / R)
    Y = np.sqrt(1 - X * X - Z * Z)
    n = np.stack([X, Y, Z], -1).astype(f32)
    h, _ = height(n)
    print('box: land %.3f  h range %.0f..%.0f  pad h %.3f' % ((h >= OCEAN_EPS).mean(), h.min(), h.max(), h[S//2, S//2]))
    # hillshade (light from NW)
    gz, gx = np.gradient(h.astype(np.float64), 1000.0)
    shade = np.clip(0.75 + 6.0 * (-gx * 0.6 + gz * -0.6), 0.35, 1.25)
    img = np.zeros((S, S, 3))
    land = h >= OCEAN_EPS
    t = np.clip(h / 1500.0, 0, 1)[..., None]
    lc = (1 - t) * np.array([0.42, 0.55, 0.28]) + t * np.array([0.62, 0.52, 0.38])
    lc = np.where((h > 900)[..., None], lc * 0.6 + 0.4 * np.array([0.9, 0.9, 0.9]) * np.clip((h - 900) / 600, 0, 1)[..., None] + lc * 0.4 * (1 - np.clip((h - 900) / 600, 0, 1))[..., None], lc)
    lc = lc * shade[..., None]
    d = np.clip(-h / 4000.0, 0, 1)[..., None]
    oc = (1 - np.sqrt(d)) * np.array([0.35, 0.70, 0.85]) + np.sqrt(d) * np.array([0.02, 0.08, 0.30])
    img = np.where(land[..., None], lc, oc)
    # pad marker + 6/14 km rings, 100 km grid ticks
    yy, xx = np.mgrid[0:S, 0:S]
    rr = np.hypot(xx - S / 2, yy - S / 2)
    img[np.abs(rr - 6) < 0.5] = [1, 1, 0]
    img[np.abs(rr - 14) < 0.5] = [1, 0.5, 0]
    img[(rr < 2)] = [1, 0, 0]
    img[(xx % 100 == 0) | (yy % 100 == 0)] *= 0.8
    from PIL import Image
    im = Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8)).resize((800, 800), Image.NEAREST)
    im.save(out)
    print('wrote', out)


if __name__ == '__main__':
    main()
