"""Mirror of SpaceGame/Physics/F9Ground.swift: solid-ground contact (land + seafloor, PlanetSurface heights) and
sleeping on the rotating Earth. Used by tsr_model.Sim.integrate. Vectors are tuples, heights via planet_surface (numpy)."""
import math
import numpy as np
import planet_surface as ps
from tsr_model import (add, sub, mul, dot, cross, length, norm, qact, qconj, qmul, qaxis, rotz,
                       RE, WE, UP0, EAST0, SOUTH0, Q_PAD0, R, BANANA_L)

OMEGA0 = 20.0
RESTITUTION = 0.1
_l = math.log(RESTITUTION)
ZETA = -_l / math.sqrt(math.pi * math.pi + _l * _l)
MU_F = 0.6
SLEEP_SPEED = 0.05
SLEEP_RATE = 0.01
SLEEP_TIME = 1.0
MAX_SPIN = 30.0
EW = (0.0, 0.0, WE)


def pad_vector(v, t):
    e = rotz(-WE * t, v)
    return (dot(e, EAST0), dot(e, UP0), dot(e, SOUTH0))


def earth_fixed(p, t):
    e = sub(rotz(-WE * t, p), mul(UP0, RE))
    return (dot(e, EAST0), dot(e, UP0) + RE, dot(e, SOUTH0))


def eci_vector(v, t):
    e = add(add(mul(EAST0, v[0]), mul(UP0, v[1])), mul(SOUTH0, v[2]))
    return rotz(WE * t, e)


_gcache = {}


def ground_radius(dirs):
    """dirs: (N,3) unit vectors (Earth-fixed pad frame) -> solid ground radius (m). Cached on a ~0.5 m lattice
    (pure-numpy harness speed only; the Swift sim queries PlanetSurface directly)."""
    dirs = np.atleast_2d(np.asarray(dirs, np.float64))
    keys = [tuple(k) for k in np.round(dirs * 1.3e7).astype(np.int64)]
    miss = [i for i, k in enumerate(keys) if k not in _gcache]
    if miss:
        h, _ = ps.height(dirs[miss].astype(np.float32))
        for i, hv in zip(miss, h): _gcache[keys[i]] = float(hv)
    return np.array([ps.R + _gcache[k] for k in keys])


def ground_normal(up, spacing=2.0):
    up = np.asarray(up, np.float64); up = up / np.linalg.norm(up)
    a = np.array([0.0, 1.0, 0.0]) if abs(up[1]) < 0.9 else np.array([1.0, 0.0, 0.0])
    t = np.cross(up, a); t /= np.linalg.norm(t)
    b = np.cross(up, t)
    e = spacing / ps.R
    d = np.array([up, up + t * e, up + b * e]); d /= np.linalg.norm(d, axis=1, keepdims=True)
    r = ground_radius(d)
    p0, pt, pb = d[0] * r[0], d[1] * r[1], d[2] * r[2]
    n = np.cross(pt - p0, pb - p0); n /= np.linalg.norm(n)
    if np.dot(n, up) < 0: n = -n
    return tuple(n)


def seg_radius(seg):
    return BANANA_L * 0.1 if seg.spec["name"] == "payload" else R


def contact_points(seg):
    r = seg_radius(seg); L = seg.spec["length"]; side = seg.spec.get("side", 0)
    out = []
    for y in (0.0, L):
        for (x, z) in ((r, 0.0), (-r, 0.0), (0.0, r), (0.0, -r)):
            if side != 0 and x * side < 0: continue
            out.append(seg.to_body((x, y, z)))
    if side != 0: out.append(seg.to_body((0.0, L, 0.0)))
    return out


def contact(b, t):
    """-> (force ECI, torque body, touching, impact speed)"""
    F = (0.0, 0.0, 0.0); T = (0.0, 0.0, 0.0); touching = False; vimp = 0.0
    if b.alt - b.length() > 2000.0: return F, T, touching, vimp
    m, com, I = b.mp
    qi = qconj(b.q)
    def meff(d, u):
        x = cross(d, qact(qi, u))
        return 1.0 / (1.0 / m + x[0] * x[0] / I[0] + x[1] * x[1] / I[1] + x[2] * x[2] / I[2])
    wW = qact(b.q, b.w); comW = b.com_world()
    pts = [pb for s in b.segments for pb in contact_points(s)]
    pW = [b.to_world(pb) for pb in pts]
    q = np.array([earth_fixed(p, t) for p in pW])
    rq = np.linalg.norm(q, axis=1)
    clr = rq - ground_radius(q / rq[:, None])
    hits = np.nonzero(clr < 0)[0]
    if len(hits) == 0: return F, T, touching, vimp
    touching = True; share = 1.0 / len(hits)
    for i in hits:
        n = eci_vector(ground_normal(q[i] / rq[i]), t)
        vrel = sub(add(b.vel, cross(wW, sub(pW[i], comW))), cross(EW, pW[i]))
        vn = dot(vrel, n)
        vimp = max(vimp, -vn)
        d = sub(pts[i], com)
        me = meff(d, n) * share
        fn = max(0.0, me * OMEGA0 * OMEGA0 * (-clr[i]) - 2 * ZETA * me * OMEGA0 * vn)
        f = mul(n, fn)
        vt = sub(vrel, mul(n, vn)); vts = length(vt)
        if vts > 1e-9:
            mt = meff(d, mul(vt, 1 / vts)) * share
            f = sub(f, mul(vt, min(MU_F * fn, 2 * ZETA * mt * OMEGA0 * vts, mt * vts / 0.02) / vts))
        F = add(F, f)
        T = add(T, cross(d, qact(qi, f)))
    return F, T, touching, vimp


def relative_motion(b):
    v = length(sub(b.vel, cross(EW, b.com_world())))
    w = length(sub(qact(b.q, b.w), EW))
    return v, w


def sleep(b, t):
    b.resting = True
    e = sub(rotz(-WE * t, b.pos), mul(UP0, RE))
    b.rest_pos = (dot(e, EAST0), dot(e, UP0), dot(e, SOUTH0))
    b.rest_q = qmul(qconj(Q_PAD0), qmul(qaxis(-WE * t, (0, 0, 1)), b.q))
    carry(b, t)


def carry(b, t):
    b.q = qmul(qaxis(WE * t, (0, 0, 1)), qmul(Q_PAD0, b.rest_q))
    b.pos = add(eci_vector(b.rest_pos, t), mul(rotz(WE * t, UP0), RE))
    b.vel = cross(EW, b.com_world())
    b.w = qact(qconj(b.q), EW)
    b.alt = length(b.com_world()) - RE
