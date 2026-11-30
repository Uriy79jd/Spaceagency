"""Mirror of SpaceGame/Physics/F9Water.swift: per-slice buoyancy, drag and added damping against the Gerstner swell."""
import math
import numpy as np
import planet_surface as ps
import tsr_ground as tg
from tsr_model import add, sub, mul, dot, cross, length, norm, qact, qconj, MU, RE

RHO = 1025.0; CD_N = 1.0; CD_A = 0.8; LINEAR = 200.0; ADDED = 0.5; SLICE = 3.0; DT = 0.02


def volume(seg):
    r = tg.seg_radius(seg); L = seg.spec["length"]; name = seg.spec["name"]
    if name == "payload": return math.pi * r * r * L
    if name in ("booster", "upper"): return math.pi * r * r * L * 0.8
    return seg.spec["dry"][0] / 450.0


_hcache = {}


def _height(n):
    """PlanetSurface.height at n, cached on a ~0.5 m lattice (the harness is slow in pure numpy)."""
    k = tuple(np.round(n * 1.3e7).astype(np.int64))
    h = _hcache.get(k)
    if h is None:
        h = float(ps.height(np.array([n], np.float32))[0][0]); _hcache[k] = h
    return h


def surface_radius(q, pad_origin, tw):
    q = np.asarray(q, np.float64); r = np.linalg.norm(q); n = q / r
    hg = _height(n)
    if hg >= -0.1: return None, hg
    w = q - np.array([0.0, RE, 0.0]) + np.asarray(pad_origin)
    eta = ps.wave_height(ps.wave_phase(w[0], w[2]), ps.wave_time(tw))
    s = min(max((-hg - 0.1) / 3.9, 0.0), 1.0); s = s * s * (3 - 2 * s)
    return RE + eta * s, hg


def forces(b, t, tw, pad_origin=(0.0, 0.0, 0.0)):
    """-> (force ECI, torque body, wet fraction, entry point, buoyancy N)"""
    F = (0.0, 0.0, 0.0); T = (0.0, 0.0, 0.0)
    if b.alt - b.length() > 50: return F, T, 0.0, None, 0.0
    m, com, _ = b.mp
    wW = qact(b.q, b.w); comW = b.com_world()
    sl = []; vtot = 0.0
    for s in b.segments:
        L = s.spec["length"]; n = max(1, math.ceil(L / SLICE)); ds = L / n; v = volume(s) / n; vtot += volume(s)
        r = tg.seg_radius(s)
        for i in range(n):
            sl.append((s.to_body((0.0, (i + 0.5) * ds, 0.0)), s.vec_to_body((0.0, 1.0, 0.0)), r, ds, v, math.pi * r * r / n))
    mshare = m / len(sl)
    vwet = 0.0; deepest = -1e30; entry = None; buoy = 0.0
    for pb, ab, r, ds, vol, endA in sl:
        pW = b.to_world(pb)
        q = tg.earth_fixed(pW, t)
        rs, _ = surface_radius(q, pad_origin, tw)
        if rs is None: continue
        depth = rs - length(q)
        up = norm(pW); a = qact(b.q, ab); c = abs(dot(a, up))
        e = max(r * math.sqrt(max(0.0, 1 - c * c)) + 0.5 * ds * c, 1e-3)
        f = min(max((depth + e) / (2 * e), 0.0), 1.0)
        if f <= 0: continue
        vsub = f * vol; vwet += vsub
        if depth > deepest: deepest = depth; entry = pW
        g = MU / dot(pW, pW)
        fw = mul(up, RHO * g * vsub); buoy += RHO * g * vsub
        vrel = sub(add(b.vel, cross(wW, sub(pW, comW))), cross(tg.EW, pW))
        va = mul(a, dot(vrel, a)); vn = sub(vrel, va)
        an = 2 * r * ds * f; aa = endA * f
        fd = mul(vn, -(0.5 * RHO * CD_N * an * length(vn) + LINEAR * an))
        fd = add(fd, mul(va, -(0.5 * RHO * CD_A * aa * length(va) + LINEAR * aa)))
        fd = add(fd, mul(vrel, -(ADDED * RHO * vsub)))
        lim = mshare * length(vrel) / DT; fdl = length(fd)
        if fdl > lim and fdl > 0: fd = mul(fd, lim / fdl)
        fw = add(fw, fd)
        F = add(F, fw)
        T = add(T, cross(sub(pb, com), qact(qconj(b.q), fw)))
    return F, T, (vwet / vtot if vtot > 0 else 0.0), entry, buoy
