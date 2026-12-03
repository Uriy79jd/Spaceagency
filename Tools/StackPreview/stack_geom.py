"""Python mirror of SpaceGame/Renderer/{MeshBuilder (subset), StackMesh, LaunchPadMesh}.swift and Parts/RaptorMesh.swift.

Same parameters, same profiles, same transforms, so preview renders show the real in-game geometry.
Keep in step with the Swift when either changes. Pure numpy.
Mesh = dict(P=(N,3) float32, N=(N,3), I=(M,3) int32). Part = (name, mesh, material dict).
"""
import math
from dataclasses import dataclass, field
import numpy as np

# ---------------------------------------------------------------- math helpers (MathUtil.swift)

def T(t):
    m = np.eye(4, dtype=np.float64); m[:3, 3] = t; return m

def S(s):
    m = np.eye(4); m[0, 0] = m[1, 1] = m[2, 2] = s; return m

def Rot(axis, ang):
    a = np.asarray(axis, float); a = a / np.linalg.norm(a)
    x, y, z = a; c, s = math.cos(ang), math.sin(ang); C = 1 - c
    m = np.eye(4)
    m[:3, :3] = [[c + x * x * C, x * y * C - z * s, x * z * C + y * s],
                 [y * x * C + z * s, c + y * y * C, y * z * C - x * s],
                 [z * x * C - y * s, z * y * C + x * s, c + z * z * C]]
    return m

def V(*a): return np.array(a, dtype=np.float64)

def norm(v):
    l = np.linalg.norm(v); return v / l if l > 0 else v

def clampf(x, a, b): return min(max(x, a), b)

class XorShift:
    M = (1 << 64) - 1
    def __init__(self, seed): self.s = seed if seed else 0x9E3779B97F4A7C15
    def next(self):
        s = self.s
        s ^= (s << 13) & self.M; s ^= s >> 7; s ^= (s << 17) & self.M
        self.s = s; return s
    def unit(self): return float(self.next() >> 40) / float(1 << 24)

# ---------------------------------------------------------------- mesh data

def empty(): return {"P": np.zeros((0, 3)), "N": np.zeros((0, 3)), "I": np.zeros((0, 3), np.int64)}

def mk(P, N, I): return {"P": np.asarray(P, float).reshape(-1, 3), "N": np.asarray(N, float).reshape(-1, 3), "I": np.asarray(I, np.int64).reshape(-1, 3)}

def xform(m, M):
    P = m["P"] @ M[:3, :3].T + M[:3, 3]
    nm = np.linalg.inv(M[:3, :3]).T
    N = m["N"] @ nm.T
    l = np.linalg.norm(N, axis=1, keepdims=True); l[l == 0] = 1
    return {"P": P, "N": N / l, "I": m["I"].copy()}

def append(a, b, M=None):
    if M is not None: b = xform(b, M)
    return {"P": np.vstack([a["P"], b["P"]]), "N": np.vstack([a["N"], b["N"]]), "I": np.vstack([a["I"], b["I"] + len(a["P"])])}

def merge(lst):
    m = empty()
    for x in lst:
        m = append(m, x) if not isinstance(x, tuple) else append(m, x[0], x[1])
    return m

# ---------------------------------------------------------------- MeshBuilder mirror

def lathe_arc(profile, a0, a1, segments, crease=32.0):
    prof = [np.array(p, float) for p in profile]
    n = len(prof)
    if n < 2: return empty()
    segN = []
    for i in range(n - 1):
        d = prof[i + 1] - prof[i]; l = max(np.linalg.norm(d), 1e-6)
        segN.append(np.array([-d[1], d[0]]) / l)
    cc = math.cos(math.radians(crease))
    Ps, Ns, Is = [], [], []
    base = 0
    ang = a0 + (a1 - a0) * np.arange(segments + 1) / segments
    c, s = np.cos(ang), np.sin(ang)
    for k in range(n - 1):
        a, b = prof[k], prof[k + 1]
        na = nb = segN[k]
        if k > 0 and np.dot(segN[k - 1], segN[k]) > cc: na = norm(segN[k - 1] + segN[k])
        if k < n - 2 and np.dot(segN[k + 1], segN[k]) > cc: nb = norm(segN[k + 1] + segN[k])
        P = np.zeros((segments + 1, 2, 3)); N = np.zeros((segments + 1, 2, 3))
        for j, (p, nn) in enumerate([(a, na), (b, nb)]):
            P[:, j] = np.stack([p[0] * s, np.full_like(s, p[1]), p[0] * c], 1)
            N[:, j] = np.stack([nn[0] * s, np.full_like(s, nn[1]), nn[0] * c], 1)
        Ps.append(P.reshape(-1, 3)); Ns.append(N.reshape(-1, 3))
        kk = np.arange(segments) * 2 + base
        Is.append(np.stack([kk, kk + 1, kk + 2, kk + 2, kk + 1, kk + 3], 1).reshape(-1, 3))
        base += (segments + 1) * 2
    return mk(np.vstack(Ps), np.vstack(Ns), np.vstack(Is))

def lathe(profile, segments=64, crease=32.0): return lathe_arc(profile, 0.0, 2 * math.pi, segments, crease)

def cylinder(radius, height, segments=32, capped=True):
    h = height / 2
    prof = ([(0, h)] if capped else []) + [(radius, h), (radius, -h)] + ([(0, -h)] if capped else [])
    return lathe(prof, segments)

def bolt(radius, height):
    return lathe([(0, height), (radius * 0.8, height), (radius, height * 0.85), (radius, 0), (0, 0)], 6, 20)

def torus(major, minor, majorSegments=64, minorSegments=16):
    u = np.linspace(0, 2 * math.pi, majorSegments + 1)[:, None]
    v = np.linspace(0, 2 * math.pi, minorSegments + 1)[None, :]
    r = major + minor * np.cos(v) + 0 * u
    P = np.stack([r * np.sin(u), np.broadcast_to(minor * np.sin(v), r.shape), r * np.cos(u)], -1).reshape(-1, 3)
    N = np.stack([np.cos(v) * np.sin(u), np.broadcast_to(np.sin(v), r.shape), np.cos(v) * np.cos(u)], -1).reshape(-1, 3)
    st = minorSegments + 1
    i, j = np.meshgrid(np.arange(majorSegments), np.arange(minorSegments), indexing="ij")
    a = (i * st + j).ravel(); b = ((i + 1) * st + j).ravel()
    I = np.stack([a, b, a + 1, a + 1, b, b + 1], 1).reshape(-1, 3)
    return mk(P, N, I)

def box(size):
    h = np.asarray(size, float) / 2
    faces = [((1, 0, 0), (0, 0, -1), (0, 1, 0)), ((-1, 0, 0), (0, 0, 1), (0, 1, 0)), ((0, 1, 0), (1, 0, 0), (0, 0, -1)),
             ((0, -1, 0), (1, 0, 0), (0, 0, 1)), ((0, 0, 1), (1, 0, 0), (0, 1, 0)), ((0, 0, -1), (-1, 0, 0), (0, 1, 0))]
    P, N, I = [], [], []
    for n, u, v in faces:
        n, u, v = map(np.array, (n, u, v)); b = len(P)
        c = n * h; ul = np.linalg.norm(np.abs(u) * h); vl = np.linalg.norm(np.abs(v) * h)
        for su, sv in [(-1, -1), (1, -1), (-1, 1), (1, 1)]:
            P.append(c + u * ul * su + v * vl * sv); N.append(n)
        I += [[b, b + 1, b + 2], [b + 2, b + 1, b + 3]]
    return mk(P, N, I)

def _align_y(d):
    up = V(0, 1, 0); d = norm(d); ax = np.cross(up, d); s = np.linalg.norm(ax)
    if s > 1e-5: return Rot(ax / s, math.atan2(s, np.dot(up, d)))
    if np.dot(up, d) < 0: return Rot((1, 0, 0), math.pi)
    return np.eye(4)

def beam(a, b, width):
    a, b = np.asarray(a, float), np.asarray(b, float)
    L = np.linalg.norm(b - a)
    return xform(box((width, L, width)), T((a + b) / 2) @ _align_y(b - a))

def catmull(p0, p1, p2, p3, t):
    t2 = t * t; t3 = t2 * t
    return 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (3 * p1 - p0 - 3 * p2 + p3) * t3)

def tube(points, radius, radialSegments=20, samplesPerSpan=14, capEnds=True):
    pts0 = [np.asarray(p, float) for p in points]
    p = [pts0[0] + (pts0[0] - pts0[1])] + pts0 + [pts0[-1] + (pts0[-1] - pts0[-2])]
    pts = []
    for i in range(1, len(p) - 2):
        for s in range(samplesPerSpan):
            pts.append(catmull(p[i - 1], p[i], p[i + 1], p[i + 2], s / samplesPerSpan))
    pts.append(pts0[-1])
    tang = [norm(pts[min(i + 1, len(pts) - 1)] - pts[max(i - 1, 0)]) for i in range(len(pts))]
    nrm = norm(np.cross(tang[0], V(0, 1, 0) if abs(tang[0][1]) < 0.9 else V(1, 0, 0)))
    P, N = [], []
    th = np.linspace(0, 2 * math.pi, radialSegments + 1)
    for i in range(len(pts)):
        if i > 0:
            ax = np.cross(tang[i - 1], tang[i]); s = np.linalg.norm(ax)
            if s > 1e-6: nrm = Rot(ax / s, math.atan2(s, np.dot(tang[i - 1], tang[i])))[:3, :3] @ nrm
        bn = np.cross(tang[i], nrm)
        d = np.outer(np.cos(th), nrm) + np.outer(np.sin(th), bn)
        P.append(pts[i] + d * radius); N.append(d)
    st = radialSegments + 1
    i, j = np.meshgrid(np.arange(len(pts) - 1), np.arange(radialSegments), indexing="ij")
    a = (i * st + j).ravel(); b = ((i + 1) * st + j).ravel()
    m = mk(np.vstack(P), np.vstack(N), np.stack([a, a + 1, b, b, a + 1, b + 1], 1).reshape(-1, 3))
    if capEnds:
        for idx, sg in [(0, -1.0), (len(pts) - 1, 1.0)]:
            m = append(m, cylinder(radius * 1.18, radius * 0.5, radialSegments), T(pts[idx] + tang[idx] * sg * radius * 0.1) @ _align_y(tang[idx]))
    return m

def plane(x0, x1, z0, z1, y):
    return mk([(x0, y, z0), (x1, y, z0), (x0, y, z1), (x1, y, z1)], [(0, 1, 0)] * 4, [[0, 2, 1], [1, 2, 3]])

def quad(p0, p1, p2, p3, n):
    return mk([p0, p1, p2, p3], [n] * 4, [[0, 1, 2], [2, 1, 3]])

def wall(a, b, y0, y1, facing):
    return quad((a[0], y0, a[1]), (b[0], y0, b[1]), (a[0], y1, a[1]), (b[0], y1, b[1]), facing)

# ---------------------------------------------------------------- materials (Mesh.swift)

def MAT(c, metal, rough, kind="standard"): return {"color": np.array(c, float), "metal": metal, "rough": rough, "kind": kind}

nozzleBlack = MAT((0.028, 0.028, 0.030), 0.0, 0.62, "nozzle")
coatedBlack = MAT((0.035, 0.035, 0.037), 0.05, 0.55, "brushed")
darkSteel = MAT((0.30, 0.30, 0.31), 1.0, 0.42, "brushed")
inconel = MAT((0.62, 0.60, 0.56), 1.0, 0.33, "brushed")
polishedSteel = MAT((0.86, 0.85, 0.83), 1.0, 0.10, "brushed")
boltSteel = MAT((0.70, 0.69, 0.66), 1.0, 0.30, "brushed")
copperish = MAT((0.80, 0.55, 0.42), 1.0, 0.35, "brushed")
blueCap = MAT((0.05, 0.22, 0.62), 0.0, 0.38)
blackPlastic = MAT((0.02, 0.02, 0.022), 0.0, 0.45)
whitePaint = MAT((0.80, 0.80, 0.78), 0.0, 0.48, "paint")
structureGray = MAT((0.32, 0.33, 0.34), 0.0, 0.6, "paint")
nozzleInterior = MAT((0.20, 0.17, 0.15), 1.0, 0.55, "nozzleInterior")

# ---------------------------------------------------------------- RaptorMesh mirror

RAPTOR_H = 3.10; RAPTOR_EXIT = 0.665; BELL_TOP = -1.90

def bell_radius(y):
    t = clampf((BELL_TOP - y) / (RAPTOR_H + BELL_TOP), 0, 1)
    return 0.42 + 0.245 * (1 - (1 - t) ** 1.9)

def raptor():
    parts = {k: [] for k in ["fixedDark", "fixedPolished", "steelDark", "coated", "nozzle", "nozzleInner", "polished", "bolts", "inconel", "copper", "blue", "plastic"]}
    A = lambda k, m, M=None: parts[k].append((m, M) if M is not None else m)
    A("fixedDark", lathe([(0, 0), (0.105, 0), (0.118, -0.012), (0.118, -0.062), (0.13, -0.066)], 48))
    A("fixedPolished", lathe([(0.13, -0.066), (0.136, -0.072), (0.136, -0.150), (0.142, -0.156), (0.142, -0.200), (0.158, -0.212), (0.158, -0.262)], 64))
    A("steelDark", lathe([(0.158, -0.262), (0.255, -0.262), (0.255, -0.300), (0.205, -0.312)], 64))
    for i in range(24):
        a = i / 24 * 2 * math.pi; A("bolts", bolt(0.013, 0.032), T((0.222 * math.sin(a), -0.262, 0.222 * math.cos(a))))
    A("steelDark", lathe([(0.205, -0.312), (0.222, -0.330), (0.222, -0.600), (0.272, -0.640), (0.272, -0.700), (0.242, -0.720), (0.242, -0.880)], 64))
    A("copper", torus(0.274, 0.016, 64, 10), T((0, -0.62, 0)))
    toFront = Rot((1, 0, 0), math.pi / 2)
    for k, x in enumerate([-0.15, -0.04, 0.07]):
        z = 0.215
        A("steelDark", cylinder(0.058, 0.09, 28), T((x, -0.46, z)) @ toFront)
        A("plastic", cylinder(0.036, 0.012, 24), T((x, -0.46, z + 0.048)) @ toFront)
        A("inconel", torus(0.058, 0.008, 28, 8), T((x, -0.46, z + 0.04)) @ toFront)
        if k == 1: A("bolts", box((0.05, 0.03, 0.05)), T((x, -0.395, z)))
    rng = XorShift(3)
    for _ in range(9):
        p = (0.24 + rng.unit() * 0.2, -0.50 - rng.unit() * 0.26, -0.12 + rng.unit() * 0.26)
        s = (0.04 + rng.unit() * 0.06, 0.04 + rng.unit() * 0.07, 0.04 + rng.unit() * 0.06)
        A("steelDark" if rng.unit() < 0.5 else "inconel", box(s), T(p))
    A("steelDark", cylinder(0.060, 0.12, 24), T((0.41, -0.60, -0.02)))
    A("blue", lathe([(0, 0.04), (0.05, 0.04), (0.058, 0.03), (0.058, -0.035), (0, -0.035)], 28), T((0.41, -0.505, -0.02)))
    A("polished", tube([(0.20, -0.40, 0.10), (0.30, -0.36, 0.12), (0.37, -0.40, 0.08), (0.40, -0.47, 0.03)], 0.021))
    A("polished", tube([(-0.21, -0.38, -0.08), (-0.30, -0.40, -0.04), (-0.32, -0.52, 0.02), (-0.24, -0.62, 0.08)], 0.017))
    A("plastic", tube([(0.22, -0.66, 0.16), (0.34, -0.70, 0.14), (0.44, -0.66, 0.02), (0.40, -0.56, -0.08)], 0.010, capEnds=False))
    for (x, y, z) in [(0.30, -0.70, 0.16), (-0.27, -0.66, 0.12), (0.12, -0.74, 0.24)]:
        A("inconel", cylinder(0.028, 0.07, 16), T((x, y, z)) @ toFront)
    A("steelDark", lathe([(0.242, -0.880), (0.335, -0.880), (0.335, -0.930), (0.262, -0.940)], 64))
    for i in range(32):
        a = i / 32 * 2 * math.pi; A("bolts", bolt(0.012, 0.03), T((0.302 * math.sin(a), -0.880, 0.302 * math.cos(a))))
    A("coated", lathe([(0.262, -0.940), (0.52, -0.950), (0.552, -0.975), (0.552, -1.030), (0.50, -1.060), (0.30, -1.070)], 72))
    A("coated", lathe([(0.30, -1.070), (0.272, -1.10), (0.272, -1.45), (0.24, -1.52), (0.222, -1.56)], 64))
    for (ma, mi, y) in [(0.292, 0.044, -1.13), (0.286, 0.040, -1.27), (0.272, 0.034, -1.40)]:
        A("coated", torus(ma, mi), T((0, y, 0)))
    A("nozzle", lathe([(0.222, -1.56), (0.262, -1.62), (0.34, -1.72), (0.40, -1.78), (0.41, -1.86), (0.42, -1.90)], 72))
    A("coated", torus(0.405, 0.058, 72, 14), T((0, -1.82, 0)))
    nB = 40
    bp = [(bell_radius(BELL_TOP - i / nB * (RAPTOR_H + BELL_TOP)), BELL_TOP - i / nB * (RAPTOR_H + BELL_TOP)) for i in range(nB + 1)]
    bp += [(RAPTOR_EXIT - 0.004, -RAPTOR_H - 0.006), (RAPTOR_EXIT - 0.014, -RAPTOR_H)]
    A("nozzle", lathe(bp, 96, 40))
    inner = [(bell_radius(BELL_TOP - i / nB * (RAPTOR_H + BELL_TOP)) - 0.014, BELL_TOP - i / nB * (RAPTOR_H + BELL_TOP)) for i in range(nB, -1, -1)]
    inner += [(0.30, -1.80), (0.20, -1.68), (0.125, -1.56), (0.16, -1.42), (0.20, -1.30), (0.16, -1.16), (0.0, -1.12)]
    A("nozzleInner", lathe(inner, 72, 40))
    A("coated", tube([(0.24, -0.73, 0.17), (0.44, -0.80, 0.16), (0.50, -0.98, 0.20), (0.38, -1.36, 0.30), (0.16, -1.62, 0.36), (0.04, -1.76, 0.40)], 0.066))
    A("coated", tube([(0.24, -0.76, -0.06), (0.50, -0.86, -0.08), (0.58, -1.10, -0.04), (0.52, -1.46, 0.02), (0.42, -1.76, 0.08)], 0.07))
    A("coated", tube([(-0.26, -1.08, 0.14), (-0.36, -1.30, 0.18), (-0.40, -1.55, 0.16), (-0.36, -1.77, 0.18)], 0.028))
    A("coated", tube([(-0.20, -1.06, -0.22), (-0.30, -1.36, -0.26), (-0.33, -1.74, -0.22)], 0.024))
    mats = {"fixedDark": darkSteel, "fixedPolished": polishedSteel, "steelDark": darkSteel, "coated": coatedBlack, "nozzle": nozzleBlack,
            "nozzleInner": nozzleInterior, "polished": polishedSteel, "bolts": boltSteel, "inconel": inconel, "copper": copperish,
            "blue": blueCap, "plastic": blackPlastic}
    return [("raptor_" + k, merge(v), mats[k]) for k, v in parts.items() if v]

# ---------------------------------------------------------------- StackMesh mirror

@dataclass
class StackMeshConfig:
    radius: float = 3.0
    weldPitch: float = 1.83
    weldBead: float = 0.022
    boosterBodyHeight: float = 45.0
    interstageHeight: float = 5.0
    engineExitDiameter: float = 1.31
    engineRingRadius: float = 2.05
    engineRingCount: int = 8
    engineMountY: float = 0.9
    racewayWidth: float = 0.34
    racewayDepth: float = 0.18
    boosterRCSHeight: float = 3.0
    s2Height: float = 14.0
    rvacExitDiameter: float = 2.5
    rvacHeight: float = 4.2
    rvacMountY: float = 0.75
    s2RCSY: float = 12.6
    fairingHeight: float = 13.0
    fairingCylinderHeight: float = 4.5
    fairingNoseRadius: float = 0.3
    fairingThickness: float = 0.04
    fairingSeamGap: float = 0.006
    adapterHeight: float = 1.66
    adapterBaseRadius: float = 1.4
    adapterTopRadius: float = 0.18
    bananaLength: float = 0.20
    bananaRadius: float = 0.018
    bananaCurve: float = 0.035

    @property
    def engineScale(self): return (self.engineExitDiameter / 2) / RAPTOR_EXIT
    @property
    def s2Base(self): return self.boosterBodyHeight + self.interstageHeight
    @property
    def s2Top(self): return self.s2Base + self.s2Height
    @property
    def engineExitY(self): return self.engineMountY - RAPTOR_H * self.engineScale
    def enginePositions(self):
        p = [V(0, self.engineMountY, 0)]
        for i in range(self.engineRingCount):
            a = i / self.engineRingCount * 2 * math.pi
            p.append(V(self.engineRingRadius * math.sin(a), self.engineMountY, self.engineRingRadius * math.cos(a)))
        return p

stainless = MAT((0.74, 0.73, 0.71), 1.0, 0.27, "brushed")
stainlessDark = MAT((0.58, 0.57, 0.55), 1.0, 0.33, "brushed")
weldM = MAT((0.62, 0.58, 0.52), 1.0, 0.38, "brushed")
heatShield = MAT((0.06, 0.06, 0.065), 0.1, 0.7, "paint")
bananaYellow = MAT((0.93, 0.76, 0.12), 0.0, 0.55, "banana")
bananaBrown = MAT((0.28, 0.18, 0.07), 0.0, 0.7)

def weld_rings(c, r, y0, y1):
    out = []; y = y0 + c.weldPitch; k = 0
    while y < y1 - 0.1:
        out.append((torus(r + 0.004, c.weldBead, 96, 4), T((0, y, 0))))
        a = k * 2.4 + 0.7
        p0 = V(math.sin(a) * (r + 0.004), y - c.weldPitch, math.cos(a) * (r + 0.004)); p1 = V(p0[0], y, p0[2])
        out.append(beam(p0, p1, c.weldBead * 1.6))
        y += c.weldPitch; k += 1
    return out

def rcs_pod(body, nozzles, a, y, r, size):
    out = V(math.sin(a), 0, math.cos(a)); side = V(math.cos(a), 0, -math.sin(a))
    rot = Rot((0, 1, 0), a)
    centre = out * (r + size[2] / 2 - 0.02) + V(0, y, 0)
    body.append((box(size), T(centre) @ rot))
    toSide = Rot((0, 0, 1), math.pi / 2); toOut = Rot((1, 0, 0), math.pi / 2)
    for s in (-1, 1):
        nozzles.append((cylinder(0.07, 0.1, 12), T(centre + side * s * (size[0] / 2 + 0.04)) @ rot @ toSide))
    nozzles.append((cylinder(0.07, 0.1, 12), T(centre + out * (size[2] / 2 + 0.04)) @ rot @ toOut))

def booster(c):
    r, top = c.radius, c.boosterBodyHeight
    skin = [lathe([(0, top + 0.3), (r * 0.6, top + 0.22), (r - 0.05, top + 0.02), (r, top), (r, 0.0), (r - 0.06, -0.04)], 96)]
    welds = weld_rings(c, r, 0, top) + [lathe([(r + 0.02, 2.6), (r + 0.02, 2.2)], 96)]
    dark = [lathe([(r - 0.06, -0.04), (r - 0.1, -0.06), (0, -0.06)], 96)]
    rw, rd = c.racewayWidth, c.racewayDepth
    fit = [(box((rw, top - 1.2, rd)), T((0, 0.8 + (top - 1.2) / 2, r + rd / 2)))]
    for k, x in enumerate([-0.36, 0.36]):
        fit.append(tube([(x, 1.0, r + 0.07), (x, top * 0.5, r + 0.07), (x, top - 0.2, r + 0.07)], 0.045 - k * 0.01, 10, 4))
    y = 1.6
    while y < top - 1:
        fit.append((box((rw + 0.16, 0.12, rd + 0.06)), T((0, y, r + rd / 2)))); y += c.weldPitch * 2
    return [("boosterSkin", merge(skin), stainless), ("boosterWelds", merge(welds), weldM),
            ("boosterHeatShield", merge(dark), heatShield), ("boosterFittings", merge(fit), stainlessDark)]

def scaled_raptor(s):
    return [(n, xform(m, S(s)), mat) for n, m, mat in raptor()]

def interstage(c):
    r, h = c.radius, c.interstageHeight
    skin = [lathe([(r - 0.05, h), (r, h - 0.03), (r, 0)], 96), lathe([(r - 0.05, 0.1), (r - 0.05, h)], 96)]
    welds = weld_rings(c, r, 0, h) + [(torus(r - 0.02, 0.04, 96, 6), T((0, h - 0.02, 0)))]
    rcs = [(box((c.racewayWidth, h - 0.4, c.racewayDepth)), T((0, (h - 0.4) / 2, r + c.racewayDepth / 2)))]
    noz = []
    for i in range(4): rcs_pod(rcs, noz, i * math.pi / 2 + math.pi / 4, c.boosterRCSHeight, r, (0.7, 1.0, 0.36))
    # stowed grid fins (StackMesh.interstage / StackAssembly.gridFins: phase 45 deg, centre 0.8 m below the top)
    fins = []
    fy = h - 0.8
    for k in range(4):
        a = k * math.pi / 2 + math.pi / 4
        out = np.array([math.sin(a), 0.0, math.cos(a)])
        R = Rot((0, 1, 0), a)
        ctr = out * (r + 0.09) + np.array([0, fy, 0])
        def put(size, off):
            fins.append((box(size), T(tuple(ctr)) @ R @ T(off)))
        for sx in (-0.6, 0.6): put((0.06, 1.4, 0.14), (sx, 0, 0))
        for sy in (-0.7, 0.7): put((1.26, 0.06, 0.14), (0, sy, 0))
        for g in range(6):
            t = -0.5 + g * 0.2
            put((0.025, 1.36, 0.12), (t, 0, 0)); put((1.16, 0.025, 0.12), (0, t * 1.15, 0))
        fins.append((box((0.34, 0.12, 0.16)), T(tuple(ctr + np.array([0, 0.66, 0]) - out * 0.02)) @ R))
    return [("interstageSkin", merge(skin), stainless), ("interstageWelds", merge(welds), weldM),
            ("boosterRCS", merge(rcs), stainlessDark), ("boosterRCSNozzles", merge(noz), darkSteel),
            ("gridFins", merge(fins), darkSteel)]

def second_stage(c):
    r, h = c.radius, c.s2Height
    skin = [lathe([(0, h), (r - 0.04, h), (r, h - 0.04), (r, 0)], 96), lathe([(r - 0.04, 0), (r - 0.04, 1.9)], 96)]
    dome = [((r - 0.04) * (1 - t) + 0.45 * t, 1.9 - 1.05 * math.sin(t * math.pi / 2)) for t in [i / 8 for i in range(9)]] + [(0, 0.85)]
    welds = weld_rings(c, r, 0, h) + [(torus(r, 0.035, 96, 6), T((0, 0.03, 0)))]
    fit = [(box((c.racewayWidth, h - 1.0, c.racewayDepth)), T((0, 0.5 + (h - 1.0) / 2, r + c.racewayDepth / 2)))]
    noz = []
    for i in range(4): rcs_pod(fit, noz, i * math.pi / 2 + math.pi / 4, c.s2RCSY, r, (0.55, 0.8, 0.3))
    return [("s2Skin", merge(skin), stainless), ("s2Welds", merge(welds), weldM), ("s2Fittings", merge(fit), stainlessDark),
            ("s2RCSNozzles", merge(noz), darkSteel), ("s2AftDome", lathe(dome, 72), stainlessDark)]

def rvac_bell_radius(t, throat, ex): return throat + (ex - throat) * (1 - (1 - t) ** 1.7)

def rvac(c):
    H, re = c.rvacHeight, c.rvacExitDiameter / 2
    bt, th = -1.55, 0.2
    pol = lathe([(0, 0), (0.14, 0), (0.14, -0.25), (0.24, -0.27)], 48)
    head = lathe([(0.24, -0.27), (0.30, -0.30), (0.30, -0.85), (0.36, -0.9), (0.36, -0.95)], 64)
    coated = [lathe([(0.36, -0.95), (0.52, -0.97), (0.52, -1.05), (0.28, -1.1), (0.27, -1.4), (th, bt)], 64),
              (torus(0.33, 0.06, 64, 10), T((0, -1.75, 0))),
              tube([(0.3, -0.6, 0.1), (0.55, -0.9, 0.15), (0.45, -1.4, 0.2), (0.3, -1.72, 0.2)], 0.07),
              tube([(-0.3, -0.6, -0.1), (-0.55, -0.95, -0.12), (-0.42, -1.45, -0.2), (-0.28, -1.72, -0.2)], 0.06)]
    n = 36
    outer = [(rvac_bell_radius(i / n, th, re), bt - i / n * (H + bt)) for i in range(n + 1)] + [(re - 0.02, -H)]
    inner = [(rvac_bell_radius(i / n, th, re) - 0.02, bt - i / n * (H + bt)) for i in range(n, -1, -1)] + [(0, bt + 0.25)]
    for t in (0.35, 0.7):
        coated.append((torus(rvac_bell_radius(t, th, re) + 0.01, 0.03, 96, 6), T((0, bt - t * (H + bt), 0))))
    return [("rvacHead", head, darkSteel), ("rvacGimbal", pol, polishedSteel), ("rvacCoated", merge(coated), coatedBlack),
            ("rvacBell", lathe(outer, 96, 40), nozzleBlack), ("rvacLiner", lathe(inner, 96, 40), nozzleInterior)]

def fairing_profile(c):
    R, L, y0 = c.radius, c.fairingHeight - c.fairingCylinderHeight, c.fairingCylinderHeight
    rho = (R * R + L * L) / (2 * R)
    og = lambda x: math.sqrt(max(rho * rho - x * x, 0)) + R - rho
    xCut = L
    for i in range(401):
        x = L * i / 400
        if og(x) <= c.fairingNoseRadius: xCut = x; break
    capH = c.fairingHeight - (y0 + xCut)
    prof = [(c.fairingNoseRadius * math.sin(i / 4 * math.pi / 2), y0 + xCut + capH * math.cos(i / 4 * math.pi / 2)) for i in range(5)]
    for i in range(1, 29):
        x = xCut * (1 - i / 28); prof.append((og(x), y0 + x))
    prof.append((R, 0))
    return prof

def profile_radius(prof, y):
    for a, b in zip(prof[:-1], prof[1:]):
        if (a[1] - y) * (b[1] - y) <= 0 and abs(a[1] - b[1]) > 1e-6:
            return a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1])
    return prof[-1][0]

def edge_wall(outer, inner, a, sgn):
    d = V(math.sin(a), 0, math.cos(a)); n = V(math.cos(a), 0, -math.sin(a)) * sgn
    ms = []
    for i in range(min(len(outer), len(inner)) - 1):
        q = [d * p[0] + V(0, p[1], 0) for p in (outer[i], outer[i + 1], inner[i], inner[i + 1])]
        ms.append(quad(*q, n))
    return merge(ms)

def fairing_half(c, side):
    R = c.radius; prof = fairing_profile(c)
    a0 = 0.0 if side > 0 else math.pi; a1 = a0 + math.pi; g = c.fairingSeamGap
    inner = [(max(p[0] - c.fairingThickness, 0.0), p[1]) for p in reversed(prof)]
    skin = [lathe_arc(prof, a0 + g, a1 - g, 64), lathe_arc(inner, a0 + g, a1 - g, 64)]
    welds = []
    for a, sgn in [(a0 + g, -1.0), (a1 - g, 1.0)]:
        skin.append(edge_wall(prof, list(reversed(inner)), a, sgn))
        band = 0.035 / R; ba = a if sgn < 0 else a - band
        welds.append(lathe_arc([(p[0] + 0.012, p[1]) for p in prof], ba, ba + band, 1))
    y = c.weldPitch
    while y < c.fairingHeight - 1.5:
        rr = profile_radius(prof, y) + 0.008
        welds.append(lathe_arc([(rr, y + 0.02), (rr, y - 0.02)], a0 + g, a1 - g, 48)); y += c.weldPitch
    welds.append(lathe_arc([(R + 0.03, 0.16), (R + 0.03, 0.0), (R - 0.06, 0.0)], a0 + g, a1 - g, 48))
    M = T((-side * R, 0, 0)); tag = "A" if side > 0 else "B"
    return [(f"fairing{tag}Skin", xform(merge(skin), M), stainless), (f"fairing{tag}Welds", xform(merge(welds), M), weldM)]

def payload_adapter(c):
    h = c.adapterHeight
    m = lathe([(0, h), (c.adapterTopRadius, h), (c.adapterTopRadius, h - 0.06), (c.adapterTopRadius * 1.3, h - 0.5), (c.adapterBaseRadius, 0.12),
               (c.adapterBaseRadius + 0.08, 0.12), (c.adapterBaseRadius + 0.08, 0)], 64)
    ring = xform(torus(c.adapterTopRadius, 0.012, 40, 6), T((0, h - 0.03, 0)))
    return [("payloadAdapter", m, MAT((0.55, 0.56, 0.58), 0.9, 0.4, "brushed")), ("payloadClamp", ring, boltSteel)]

def sweep(pts, radii, sides, ridges, depth):
    pts = [np.asarray(p, float) for p in pts]; bz = V(0, 0, 1)
    P, N = [], []
    th = np.linspace(0, 2 * math.pi, sides + 1)
    for i in range(len(pts)):
        t = norm(pts[min(i + 1, len(pts) - 1)] - pts[max(i - 1, 0)])
        n = norm(np.cross(bz, t)); b = np.cross(t, n)
        rr = radii[i] * (1 + depth * np.cos(ridges * th))
        d = np.outer(np.cos(th), n) + np.outer(np.sin(th), b)
        P.append(pts[i] + d * rr[:, None]); N.append(d)
    st = sides + 1
    i, j = np.meshgrid(np.arange(len(pts) - 1), np.arange(sides), indexing="ij")
    a = (i * st + j).ravel(); b = ((i + 1) * st + j).ravel()
    return mk(np.vstack(P), np.vstack(N), np.stack([a, a + 1, b, b, a + 1, b + 1], 1).reshape(-1, 3))

def banana(c):
    L, sag, rM = c.bananaLength, c.bananaCurve, c.bananaRadius; n = 28
    pts, radii = [], []
    for i in range(n + 1):
        t = i / n; u = t - 0.5
        pts.append(V(u * L, 4 * sag * u * u, 0)); radii.append(max(rM * math.sin(math.pi * (0.04 + 0.92 * t)) ** 0.55, 0.003))
    peel = sweep(pts, radii, 10, 5, 0.07)
    te = norm(pts[n] - pts[n - 1]); ts = norm(pts[0] - pts[1])
    brown = merge([sweep([pts[n] - te * 0.004, pts[n] + te * 0.012, pts[n] + te * 0.026 + V(0, -0.002, 0)], [0.0045, 0.0042, 0.0048], 8, 0, 0),
                   sweep([pts[0] - ts * 0.002, pts[0] + ts * 0.005], [0.0038, 0.0025], 8, 0, 0)])
    return [("bananaPeel", peel, bananaYellow), ("bananaStem", brown, bananaBrown)]

def fairing_open(side, angle): return Rot((0, 0, 1), -side * angle)

def build_f9(c=StackMeshConfig()):
    """Returns dict name -> (parts, restTransform) in the vehicle frame (origin = booster heat-shield plane)."""
    comps = {}
    comps["booster"] = (booster(c), np.eye(4))
    ep = scaled_raptor(c.engineScale)
    for i, p in enumerate(c.enginePositions()):
        comps["engineCentre" if i == 0 else f"engineRing{i}"] = (ep, T(p))
    comps["interstage"] = (interstage(c), T((0, c.boosterBodyHeight, 0)))
    comps["s2"] = (second_stage(c), T((0, c.s2Base, 0)))
    comps["rvac"] = (rvac(c), T((0, c.s2Base + c.rvacMountY, 0)))
    comps["fairingA"] = (fairing_half(c, 1), T((c.radius, c.s2Top, 0)))
    comps["fairingB"] = (fairing_half(c, -1), T((-c.radius, c.s2Top, 0)))
    comps["payloadAdapter"] = (payload_adapter(c), T((0, c.s2Top, 0)))
    comps["banana"] = (banana(c), T((0, c.s2Top + c.adapterHeight + c.bananaRadius, 0)))
    return comps

# ---------------------------------------------------------------- LaunchPadMesh mirror

@dataclass
class LaunchPadConfig:
    padHalf: float = 26.0
    mountHeight: float = 6.0
    mountHalf: float = 4.7
    mountThickness: float = 1.0
    mountHoleRadius: float = 3.15
    legOffset: float = 4.1
    legWidth: float = 1.1
    openingHalf: float = 3.4
    openingDepth: float = 5.0

def square_ray(a, h, y):
    dx, dz = math.sin(a), math.cos(a); s = h / max(abs(dx), abs(dz)); return (dx * s, y, dz * s)

def table_top(half, R, y0, y1):
    ms = []; seg = 48
    for yy, up in [(y1, True), (y0, False)]:
        n = (0, 1 if up else -1, 0)
        for k in range(seg):
            a0 = k / seg * 2 * math.pi; a1 = (k + 1) / seg * 2 * math.pi
            ms.append(quad((math.sin(a0) * R, yy, math.cos(a0) * R), (math.sin(a1) * R, yy, math.cos(a1) * R), square_ray(a0, half, yy), square_ray(a1, half, yy), n))
    for nx, nz in [(1, 0), (-1, 0), (0, 1), (0, -1)]:
        n = V(nx, 0, nz); t = V(nz, 0, -nx); c = n * half
        ms.append(quad(c - t * half + V(0, y0, 0), c + t * half + V(0, y0, 0), c - t * half + V(0, y1, 0), c + t * half + V(0, y1, 0), n))
    ms.append(lathe([(R, y0), (R, y1)], seg))
    return merge(ms)

def route_z(route, x):
    for a, b in zip(route[:-1], route[1:]):
        if (a[0] - x) * (b[0] - x) <= 0 and abs(b[0] - a[0]) > 1e-5: return a[2] + (b[2] - a[2]) * (x - a[0]) / (b[0] - a[0])
    return route[0][2]

def build_pad(c=LaunchPadConfig()):
    H, oh, y = c.padHalf, c.openingHalf, 0.012
    deck = [plane(-H, H, -H, -oh, y), plane(-H, H, oh, H, y), plane(-H, -oh, -oh, oh, y), plane(oh, H, -oh, oh, y)]
    for s in (-1, 1):
        deck.append((box((2 * H + 0.6, 0.3, 0.3)), T((0, 0.15, s * (H + 0.15)))))
        deck.append((box((0.3, 0.3, 2 * H)), T((s * (H + 0.15), 0.15, 0))))
    d = c.openingDepth
    pit = [wall((-oh, -oh), (oh, -oh), -d, y, (0, 0, 1)), wall((-oh, oh), (oh, oh), -d, y, (0, 0, -1)),
           wall((-oh, -oh), (-oh, oh), -d, y, (1, 0, 0)), wall((oh, -oh), (oh, oh), -d, y, (-1, 0, 0)), plane(-oh, oh, -oh, oh, -d)]
    mount = []
    peak = -d + 2.2
    for sx in (-1, 1):
        mount.append(quad((0, peak, -oh), (0, peak, oh), (sx * oh, -d + 0.2, -oh), (sx * oh, -d + 0.2, oh), norm(V(sx * (peak + d), oh, 0))))
    mh, mt, M, R = c.mountHeight, c.mountThickness, c.mountHalf, c.mountHoleRadius
    mount.append(table_top(M, R, mh - mt, mh))
    lo, lw = c.legOffset, c.legWidth
    for sx in (-1, 1):
        for sz in (-1, 1):
            b = V(sx * lo, 0, sz * lo)
            mount.append((box((lw * 1.8, 0.35, lw * 1.8)), T(b + V(0, 0.175, 0))))
            mount.append((box((lw, mh - mt, lw)), T(b + V(0, (mh - mt) / 2, 0))))
            mount.append(beam(b + V(sx * lw * 0.3, 1.0, sz * lw * 0.3), b + V(-sx * 1.6, mh - mt, -sz * 1.6), 0.45))
    for a, b in [((-lo, 2.4, -lo), (lo, 2.4, -lo)), ((-lo, 2.4, lo), (lo, 2.4, lo)), ((-lo, 2.4, -lo), (-lo, 2.4, lo)), ((lo, 2.4, -lo), (lo, 2.4, lo))]:
        mount.append(beam(V(*a), V(*b), 0.4))
    for i in range(8):
        a = i / 8 * 2 * math.pi + math.pi / 8
        mount.append((box((0.5, 0.6, 0.7)), T((math.sin(a) * (R + 0.35), mh + 0.3, math.cos(a) * (R + 0.35))) @ Rot((0, 1, 0), a)))
    cryo, pipes, hoses, boxes, tanks, rails = [], [], [], [], [], []
    for s in (-1, 1):
        z = s * 6.0
        route = [V(-H - 1, 0.45, z), V(-17, 0.45, z), V(-13, 0.45, z - s * 1.8), V(-9, 0.45, z - s * 0.6), V(-6.2, 0.45, s * (lo + 0.8)),
                 V(-lo - 0.9, 0.9, s * (lo - 0.2)), V(-lo - 0.75, 3.4, s * (lo - 0.6)), V(-M + 0.4, mh - mt - 0.3, s * (lo - 1.2))]
        cryo.append(tube(route, 0.24, 14, 8))
        for x in (-22, -17, -12): pipes.append((box((0.3, 0.32, 0.8)), T((x, 0.16, route_z(route, x)))))
    for p in [[(-H - 1, 0.25, -2.2), (-16, 0.25, -2.4), (-10, 0.25, -1.4), (-6, 0.3, -2.8), (-lo - 0.6, 0.8, -lo + 0.6)],
              [(-H - 1, 0.25, 2.0), (-15, 0.25, 2.6), (-9, 0.25, 1.6), (-6, 0.3, 3.0), (-lo - 0.6, 0.8, lo - 0.6)],
              [(-H - 1, 0.2, 0.2), (-14, 0.2, 0.0), (-8, 0.2, 0.6), (-lo - 1.1, 0.2, 0.0), (-M, 1.2, 0.0)]]:
        pipes.append(tube(p, 0.12, 10, 8))
    for p in [[(-14, 0.6, -10.5), (-12, 0.12, -9.0), (-9, 0.12, -9.6), (-6.5, 0.12, -7.2), (-lo - 0.4, 1.5, -lo - 0.4)],
              [(-14, 0.6, -10.0), (-11.5, 0.1, -8.2), (-8, 0.1, -8.4), (-6, 0.1, -6.4), (-lo - 0.2, 2.2, -lo - 0.5)],
              [(-17.5, 0.5, 10.5), (-15, 0.1, 9.4), (-11, 0.1, 10.2), (-7, 0.1, 7.6), (-lo - 0.4, 1.8, lo + 0.4)],
              [(-21, 0.4, -14.5), (-18, 0.1, -12.0), (-15.5, 0.1, -11.4)]]:
        hoses.append(tube(p, 0.075, 8, 10))
    for p, s in [((-14, 0, -10.5), (1.6, 1.3, 1.2)), ((-17.5, 0, 10.5), (1.4, 1.1, 1.4)), ((-21, 0, -15), (2.4, 1.0, 1.4)),
                 ((9, 0, -12), (1.2, 1.5, 1.0)), ((12, 0, 14), (2.0, 1.2, 1.6)), ((-8, 0, 15), (1.0, 0.9, 0.8)), ((16, 0, -6), (1.0, 0.8, 1.0))]:
        p = V(*p)
        boxes.append((box(s), T(p + V(0, s[1] / 2 + 0.05, 0))))
        boxes.append((box((s[0] + 0.2, 0.1, s[2] + 0.2)), T(p + V(0, 0.05, 0))))
    for p in [(-18, 0, -18), (-16.6, 0, -18), (14, 0, 18), (18, 0, 9)]:
        tanks.append((lathe([(0, 2.3), (0.32, 2.22), (0.45, 2.0), (0.45, 0.25), (0.3, 0.0)], 24), T(p)))
    tanks.append((lathe([(0, 3.6), (0.8, 3.4), (1.1, 3.0), (1.1, -3.0), (0.8, -3.4), (0, -3.6)], 32), T((17, 1.5, -18)) @ Rot((0, 0, 1), math.pi / 2)))
    for dx in (-2, 2): boxes.append((box((0.4, 0.8, 2.0)), T((17 + dx, 0.4, -18))))
    for i in range(9): rails.append((cylinder(0.08, 1.1, 10), T((-H + 1.0, 0.55, -16 + i * 4))))
    rails.append(beam(V(-H + 1.0, 1.05, -16), V(-H + 1.0, 1.05, 16), 0.07))
    rails.append(beam(V(-H + 1.0, 0.6, -16), V(-H + 1.0, 0.6, 16), 0.06))
    for p in [(8, 0, 9), (-9, 0, -16), (20, 0, 2)]: rails.append((cylinder(0.14, 0.9, 12), T(V(*p) + V(0, 0.45, 0))))
    return [("f9PadDeck", merge(deck), MAT((0.40, 0.39, 0.36), 0, 0.85, "concrete")),
            ("f9PadOpening", merge(pit), MAT((0.18, 0.17, 0.16), 0, 0.9, "concrete")),
            ("f9PadMount", merge(mount), MAT((0.62, 0.61, 0.59), 1.0, 0.34, "brushed")),
            ("f9PadCryo", merge(cryo), MAT((0.84, 0.85, 0.86), 0.6, 0.4, "frost")),
            ("f9PadPipes", merge(pipes), MAT((0.45, 0.45, 0.46), 0.8, 0.45, "paint")),
            ("f9PadHoses", merge(hoses), blackPlastic),
            ("f9PadBoxes", merge(boxes), MAT((0.42, 0.40, 0.36), 0.3, 0.6, "paint")),
            ("f9PadTanks", merge(tanks), whitePaint),
            ("f9PadRails", merge(rails), structureGray)]
