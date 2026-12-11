"""Python mirror of the parts-library meshes: SpaceGame/Parts/{EngineDetailMesh, CraftPartMeshes, CraftCabinMesh,
CraftArticulation}.swift and CraftMesh.tank / copv. Same parameters, profiles and transforms as the Swift, built on
Tools/StackPreview/stack_geom.py (the MeshBuilder mirror), so the preview pictures show the in-game shapes.
Keep in step with the Swift when either changes. Part = (name, mesh, material).
"""
import math, os, sys
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "StackPreview"))
import stack_geom as G
from stack_geom import T, Rot, V, norm, clampf, lathe, cylinder, bolt, torus, box, beam, tube, append, empty, xform

PI = math.pi

def MAT(c, metal, rough, kind="standard", emissive=None):
    m = G.MAT(c, metal, rough, kind)
    if emissive is not None: m["emissive"] = np.array(emissive, float)
    return m

# ---------------------------------------------------------------- materials (Mesh.swift / CraftMesh / StackMesh)
nozzleBlack = G.nozzleBlack; coatedBlack = G.coatedBlack; darkSteelM = G.darkSteel; inconel = G.inconel
polishedSteel = G.polishedSteel; blackPlastic = G.blackPlastic
brushedSteel = MAT((0.75, 0.74, 0.72), 1.0, 0.26, "brushed")
stainless = MAT((0.74, 0.73, 0.71), 1.0, 0.27, "brushed")
stainlessDark = MAT((0.58, 0.57, 0.55), 1.0, 0.33, "brushed")
weld = MAT((0.62, 0.58, 0.52), 1.0, 0.38, "brushed")
heatShield = MAT((0.06, 0.06, 0.065), 0.1, 0.7, "paint")
cryoSteel = MAT((0.74, 0.73, 0.71), 1.0, 0.27, "brushed")
whitePaintC = MAT((0.86, 0.86, 0.84), 0.0, 0.42, "paint")
sofi = MAT((0.80, 0.38, 0.10), 0.0, 0.86)
carbon = MAT((0.09, 0.09, 0.10), 0.2, 0.32)
copvHoop = MAT((0.065, 0.065, 0.075), 0.25, 0.26)
# EngineDetailMesh
regenSteel = MAT((0.36, 0.30, 0.26), 1.0, 0.42, "brushed")
ablative = MAT((0.045, 0.043, 0.042), 0.0, 0.82, "nozzle")
niobium = MAT((0.30, 0.29, 0.30), 0.9, 0.38, "nozzle")
carbonExt = MAT((0.06, 0.06, 0.065), 0.1, 0.5, "nozzle")
printed = MAT((0.20, 0.20, 0.21), 0.8, 0.6, "nozzle")
linerMat = MAT((0.20, 0.17, 0.15), 1.0, 0.55, "nozzleInterior")
# CraftPartMeshes
titanium = MAT((0.46, 0.45, 0.43), 1.0, 0.48, "brushed")
legCarbon = MAT((0.055, 0.055, 0.06), 0.15, 0.4)
aluminium = MAT((0.80, 0.80, 0.80), 1.0, 0.3, "brushed")
solarCells = MAT((0.025, 0.04, 0.12), 0.55, 0.16)
panelBack = MAT((0.82, 0.82, 0.80), 0.0, 0.6, "paint")
mli = MAT((0.86, 0.62, 0.20), 1.0, 0.38, "brushed")
mliSilver = MAT((0.88, 0.88, 0.90), 1.0, 0.3, "brushed")
windowGlass = MAT((0.015, 0.02, 0.026), 0.0, 0.04)
rubberPad = MAT((0.09, 0.09, 0.09), 0.0, 0.85)
# CraftCabinMesh
cabinWhite = MAT((0.90, 0.90, 0.88), 0.0, 0.3, "paint")
cabinGrey = MAT((0.55, 0.56, 0.57), 0.0, 0.5)
cabinFloor = MAT((0.30, 0.31, 0.33), 0.2, 0.55)
cushion = MAT((0.10, 0.12, 0.16), 0.0, 0.85)
fabric = MAT((0.62, 0.66, 0.72), 0.0, 0.9)
stripLight = MAT((0.95, 0.95, 0.95), 0, 0.4, "emissive", (7, 6.9, 6.6))
screenGlow = MAT((0.1, 0.2, 0.3), 0, 0.2, "emissive", (0.9, 1.9, 3.2))
tankInside = MAT((0.55, 0.55, 0.54), 1.0, 0.35, "brushed")

def P(*parts):
    """[(name, mesh, mat)] dropping empty meshes."""
    return [p for p in parts if len(p[1]["I"]) > 0]

def add(m, b, M=None): return append(m, b, M)

def rotY(a): return Rot((0, 1, 0), a)

# ---------------------------------------------------------------- engines (EngineDetailMesh.swift)

class Pump:
    def __init__(self, angle, dist, top, length, radius, kind="turbo"):
        self.angle, self.dist, self.top, self.length, self.radius, self.kind = angle, dist, top, length, radius, kind

class Design:
    def __init__(self, **kw):
        self.__dict__.update(kw)
    @property
    def k(self): return max(self.rc / 0.34, 0.12)

# def figures (Craft.swift EngineModel.makeLibrary): heightM, exit diameter, expansion ratio
ENGINE_DEFS = {
    "halberd": (4.6, 1.72, 21), "corvid": (3.3, 0.88, 16), "lumenvac": (4.9, 2.8, 85), "ember": (4.1, 2.1, 280),
    "granite": (5.2, 2.3, 21.5), "colossus": (5.8, 3.55, 16), "pixie": (0.9, 0.28, 12), "pixievac": (1.35, 0.54, 60),
}
ENGINE_NAMES = {"halberd": "Halberd", "corvid": "Corvid", "lumenvac": "Lumen Vac", "ember": "Ember", "granite": "Granite",
                "colossus": "Colossus", "pixie": "Pixie", "pixievac": "Pixie Vac"}

def design(e):
    H, ex, eps = ENGINE_DEFS[e]
    re = ex / 2; rt = re / math.sqrt(max(eps, 1))
    b = dict(H=H, re=re, rt=rt)
    if e == "halberd":
        return Design(**b, throatY=-1.95, rc=0.34, chamberTop=-1.15, domeTop=-0.85, mountR=0.30,
                      pumps=[Pump(PI / 2, 0.58, -0.22, 1.05, 0.24)], preburner=True, gasGenerator=False, exhaust="none",
                      regenEnd=0.55, extStart=1, flutes=0, bands=[0.3, 0.72], manifoldT=0, bellMat=regenSteel, extMat=regenSteel)
    if e == "corvid":
        return Design(**b, throatY=-1.35, rc=0.20, chamberTop=-0.85, domeTop=-0.62, mountR=0.20,
                      pumps=[Pump(PI / 2, 0.36, -0.16, 0.66, 0.15)], preburner=True, gasGenerator=False, exhaust="none",
                      regenEnd=1, extStart=1, flutes=0, bands=[0.5], manifoldT=0, bellMat=nozzleBlack, extMat=nozzleBlack)
    if e == "lumenvac":
        return Design(**b, throatY=-1.25, rc=0.30, chamberTop=-0.78, domeTop=-0.52, mountR=0.26,
                      pumps=[Pump(PI / 2, 0.55, -0.15, 0.7, 0.2), Pump(-PI / 2, 0.5, -0.15, 0.55, 0.16)], preburner=False,
                      gasGenerator=False, exhaust="tapOff", regenEnd=0.16, extStart=0.16, flutes=0, bands=[0.38, 0.66, 0.9],
                      manifoldT=0, bellMat=regenSteel, extMat=niobium)
    if e == "ember":
        return Design(**b, throatY=-0.85, rc=0.14, chamberTop=-0.55, domeTop=-0.38, mountR=0.15,
                      pumps=[Pump(PI / 2, 0.3, -0.1, 0.36, 0.1), Pump(-PI / 2, 0.27, -0.12, 0.3, 0.08)], preburner=False,
                      gasGenerator=False, exhaust="none", regenEnd=0.1, extStart=0.42, flutes=0, bands=[0.42, 0.75], manifoldT=0,
                      bellMat=regenSteel, extMat=carbonExt)
    if e == "granite":
        return Design(**b, throatY=-2.0, rc=0.45, chamberTop=-1.25, domeTop=-0.95, mountR=0.36,
                      pumps=[Pump(PI / 2, 0.85, -0.3, 1.1, 0.3), Pump(-PI / 2, 0.8, -0.35, 0.9, 0.26)], preburner=False,
                      gasGenerator=True, exhaust="duct", regenEnd=0, extStart=0, flutes=0, bands=[0.45, 0.8], manifoldT=0,
                      bellMat=ablative, extMat=ablative)
    if e == "colossus":
        return Design(**b, throatY=-2.3, rc=0.55, chamberTop=-1.4, domeTop=-1.05, mountR=0.42,
                      pumps=[Pump(PI / 2, 1.0, -0.3, 1.4, 0.36)], preburner=False, gasGenerator=True, exhaust="manifold",
                      regenEnd=0.42, extStart=0.42, flutes=96, bands=[0.22, 0.85], manifoldT=0.42, bellMat=regenSteel, extMat=nozzleBlack)
    if e == "pixie":
        return Design(**b, throatY=-0.38, rc=0.07, chamberTop=-0.24, domeTop=-0.17, mountR=0.07,
                      pumps=[Pump(PI / 2, 0.13, -0.04, 0.16, 0.045, "electric"), Pump(-PI / 2, 0.13, -0.04, 0.16, 0.045, "electric")],
                      preburner=False, gasGenerator=False, exhaust="none", regenEnd=1, extStart=1, flutes=0, bands=[], manifoldT=0,
                      bellMat=printed, extMat=printed)
    if e == "pixievac":
        return Design(**b, throatY=-0.40, rc=0.07, chamberTop=-0.25, domeTop=-0.18, mountR=0.07,
                      pumps=[Pump(PI / 2, 0.13, -0.04, 0.16, 0.045, "electric"), Pump(-PI / 2, 0.13, -0.04, 0.16, 0.045, "electric")],
                      preburner=False, gasGenerator=False, exhaust="none", regenEnd=0.12, extStart=0.12, flutes=0, bands=[0.6],
                      manifoldT=0, bellMat=printed, extMat=niobium)
    raise KeyError(e)

def bellR(d, t): return d.rt + (d.re - d.rt) * (1 - (1 - t) ** 1.7)
def bellY(d, t): return d.throatY - t * (d.H + d.throatY)
def at(r, a, y): return V(r * math.sin(a), y, r * math.cos(a))
def ring(major, minor, y, segs=48): return torus(major, minor, segs, 8), T((0, y, 0))
def cyl(r, y0, y1, c, segs=24): return cylinder(r, abs(y0 - y1), segs), T((c[0], (y0 + y1) / 2, c[2]))

def fluted(prof, n, segments):
    rows = len(prof); S = segments + 1
    pos = np.zeros((rows, S, 3))
    for i in range(rows):
        r, y = prof[i]
        tubeR = PI * r / n
        a = np.arange(S) / segments * 2 * PI
        bump = np.sqrt(np.abs(np.cos(n * a / 2)))
        rr = r + tubeR * 0.9 * (bump - 1)
        pos[i] = np.stack([rr * np.sin(a), np.full(S, y), rr * np.cos(a)], 1)
    N = np.zeros_like(pos)
    for i in range(rows):
        for j in range(S):
            jp = 1 if j == segments else j + 1; jm = segments - 1 if j == 0 else j - 1
            ip, im = min(i + 1, rows - 1), max(i - 1, 0)
            du = pos[i, jp] - pos[i, jm]; dv = pos[ip, j] - pos[im, j]
            nn = norm(np.cross(dv, du))
            if nn @ V(pos[i, j][0], 0, pos[i, j][2]) < 0: nn = -nn
            N[i, j] = nn
    I = []
    for i in range(rows - 1):
        for j in range(segments):
            a = i * S + j; b = a + 1; c = (i + 1) * S + j; dd = c + 1
            I += [[a, c, b], [b, c, dd]]
    return G.mk(pos.reshape(-1, 3), N.reshape(-1, 3), I)

def engine(e):
    d = design(e)
    block = empty(); head = empty(); pumps = empty(); ducts = empty(); coated = empty()
    bell = empty(); ext = empty(); liner = empty()
    k = d.k; H = d.H
    segs = max(40, min(96, int(d.re * 60)))
    mr = d.mountR
    block = add(block, lathe([(0, 0), (mr, 0), (mr, -0.05 * k), (mr * 0.55, -0.1 * k), (mr * 0.45, -0.2 * k), (mr * 0.8, -0.26 * k),
                              (mr * 0.8, -0.3 * k), (0, -0.3 * k)], 40, 30))
    for i in range(4):
        a = i * PI / 2 + PI / 4
        block = add(block, beam(at(mr * 0.7, a, -0.28 * k), at(d.rc * 0.85, a, d.domeTop + 0.02 * k), 0.06 * k))
    chamberBottom = d.throatY + (d.rc - d.rt) * 1.3
    hp = [(0, d.domeTop + 0.05 * k), (d.rc * 0.45, d.domeTop), (d.rc * 0.85, d.domeTop - (d.domeTop - d.chamberTop) * 0.35),
          (d.rc * 1.08, d.chamberTop), (d.rc * 1.08, d.chamberTop - 0.04 * k), (d.rc, d.chamberTop - 0.05 * k), (d.rc, chamberBottom)]
    for i in range(1, 9):
        t = i / 8; s = 0.5 - 0.5 * math.cos(t * PI)
        hp.append((d.rc + (d.rt + 0.012 * k - d.rc) * s, chamberBottom + (d.throatY - chamberBottom) * t))
    head = add(head, lathe(hp, 48, 35))
    m, M = ring(d.rc * 1.1, 0.03 * k, d.chamberTop - 0.02 * k); ducts = add(ducts, m, M)
    m, M = ring(d.rc + 0.03 * k, 0.035 * k, chamberBottom + 0.05 * k); ducts = add(ducts, m, M)
    for i in range(16):
        a = i / 16 * 2 * PI
        block = add(block, bolt(0.018 * k, 0.03 * k), T(at(d.rc * 1.04, a, d.chamberTop + 0.01 * k)))
    n = 30
    outerRegen, outerExt, inner = [], [], []
    split = min(max(d.extStart, 0), 1)
    for i in range(n + 1):
        t = i / n
        p = (bellR(d, t) + 0.012 * k, bellY(d, t))
        if t <= split + 1e-4: outerRegen.append(p)
        if t >= split - 1e-4: outerExt.append(p)
    if 0.001 < split < 0.999: outerExt.insert(0, (bellR(d, split) + 0.012 * k, bellY(d, split)))
    if len(outerExt) >= 2: outerExt.append((d.re - 0.01 * k, -H))
    else: outerRegen.append((d.re - 0.01 * k, -H))
    if d.flutes > 0 and len(outerRegen) >= 2: bell = add(bell, fluted(outerRegen, d.flutes, d.flutes * 4))
    elif len(outerRegen) >= 2: bell = add(bell, lathe(outerRegen, segs, 40))
    if len(outerExt) >= 2: ext = add(ext, lathe(outerExt, segs, 40))
    for i in range(n, -1, -1):
        t = i / n; inner.append((bellR(d, t), bellY(d, t)))
    inner.append((0, d.throatY + 0.2 * k))
    liner = add(liner, lathe(inner, segs, 40))
    m, M = ring(d.re, 0.018 * k + 0.004, -H, segs); ducts = add(ducts, m, M)
    for t in d.bands:
        m, M = ring(bellR(d, t) + 0.02 * k, 0.025 * k, bellY(d, t), segs); ducts = add(ducts, m, M)
    if d.regenEnd > 0.02:
        t = min(d.regenEnd, 0.98)
        m, M = ring(bellR(d, t) + 0.05 * k, 0.055 * k, bellY(d, t), segs); ducts = add(ducts, m, M)
    for idx, p in enumerate(d.pumps):
        c = at(p.dist, p.angle, 0); yb = p.top - p.length
        if p.kind == "turbo":
            m, M = cyl(p.radius, p.top, yb + p.length * 0.25, c); pumps = add(pumps, m, M)
            pumps = add(pumps, torus(p.radius * 1.02, p.radius * 0.38, 32, 10), T((c[0], p.top - p.length * 0.35, c[2])))
            m, M = cyl(p.radius * 1.12, yb + p.length * 0.25, yb, c); pumps = add(pumps, m, M)
            m, M = ring(p.radius * 0.7, 0.03 * k, p.top + 0.01 * k, 24); ducts = add(ducts, m, T((c[0], 0, c[2])) @ M)
            ducts = add(ducts, tube([at(mr * 0.9, p.angle + 0.5, -0.02 * k), at(mr * 1.6, p.angle + 0.3, -0.06 * k),
                                     V(c[0], p.top + 0.12 * k, c[2])], p.radius * 0.42, 14))
            mid = at((p.dist + d.rc) * 0.55, p.angle + 0.35, (p.top - p.length * 0.35 + d.chamberTop) / 2)
            vol0 = at(p.dist + p.radius * 1.2, p.angle + 0.15, p.top - p.length * 0.35)
            inj = at(d.rc * 1.05, p.angle + 0.25, d.chamberTop + 0.04 * k)
            ducts = add(ducts, tube([vol0, mid, inj], p.radius * 0.32, 14))
            coated = add(coated, cylinder(p.radius * 0.5, p.radius * 0.9, 16), T(mid))
            coated = add(coated, box((p.radius * 0.5, p.radius * 0.4, p.radius * 0.6)), T(mid + V(0, p.radius * 0.6, 0)))
            if d.preburner or (d.gasGenerator and idx == 0):
                pr = p.radius * 0.62
                m, M = cyl(pr, yb, yb - p.length * 0.32, c); pumps = add(pumps, m, M)
                pumps = add(pumps, lathe([(pr, 0), (pr * 0.8, -pr * 0.45), (0, -pr * 0.6)], 20), T((c[0], yb - p.length * 0.32, c[2])))
                coated = add(coated, tube([V(c[0], yb - p.length * 0.2, c[2]) + at(pr, p.angle - 1.2, 0),
                                           at(d.rc * 1.1, p.angle - 0.6, d.chamberTop - 0.1 * k)], 0.025 * k, 8))
            if d.regenEnd > 0.02 and idx == 0:
                t = min(d.regenEnd, 0.98)
                ducts = add(ducts, tube([V(c[0], yb + p.length * 0.2, c[2]) + at(p.radius, p.angle - 0.4, 0),
                                         at(max(p.dist * 0.8, bellR(d, t * 0.5) + 0.2 * k), p.angle - 0.45, (yb + bellY(d, t)) / 2),
                                         at(bellR(d, t) + 0.07 * k, p.angle - 0.5, bellY(d, t) + 0.04 * k)], p.radius * 0.28, 12))
        else:
            m, M = cyl(p.radius, p.top, p.top - p.length * 0.45, c, 16); pumps = add(pumps, m, M)
            m, M = cyl(p.radius * 1.05, p.top - p.length * 0.45, yb, c, 16); coated = add(coated, m, M)
            for f in (0.2, 0.45, 0.7):
                m, M = ring(p.radius * 1.07, 0.006, p.top - p.length * (0.45 + f * 0.55), 16); ducts = add(ducts, m, T((c[0], 0, c[2])) @ M)
            ducts = add(ducts, tube([V(c[0], p.top - p.length * 0.25, c[2]), at(d.rc * 1.6, p.angle + 0.3, (p.top + d.chamberTop) / 2),
                                     at(d.rc * 1.05, p.angle + 0.2, d.chamberTop + 0.01)], p.radius * 0.28, 10))
            coated = add(coated, tube([V(c[0], yb, c[2]), at(p.dist * 1.2, p.angle - 0.4, yb + 0.05), at(mr * 1.3, p.angle - 0.8, -0.01)], 0.008, 6))
    if d.pumps:
        p = d.pumps[0]; c = at(p.dist, p.angle, 0); yb = p.top - p.length
        if d.exhaust == "duct":
            t1, t2 = 0.55, 0.8
            coated = add(coated, tube([V(c[0], yb + p.length * 0.1, c[2]) + at(p.radius * 1.1, p.angle + 0.6, 0), at(p.dist * 1.05, p.angle + 0.3, d.throatY),
                                       at(bellR(d, t1) + 0.25 * k, p.angle + 0.25, bellY(d, t1)), at(bellR(d, t2) + 0.22 * k, p.angle + 0.22, bellY(d, t2))],
                                      0.13 * k, 16, capEnds=False))
        elif d.exhaust == "manifold":
            t = d.manifoldT
            m, M = ring(bellR(d, t) + 0.14 * k, 0.12 * k, bellY(d, t), segs); pumps = add(pumps, m, M)
            ducts = add(ducts, tube([V(c[0], yb, c[2]), at(p.dist * 0.95, p.angle + 0.15, (yb + bellY(d, t)) / 2),
                                     at(bellR(d, t) + 0.2 * k, p.angle + 0.1, bellY(d, t) + 0.12 * k)], 0.16 * k, 16))
            coated = add(coated, box(V(0.3, 0.35, 0.3) * k), T(V(c[0], yb - 0.15 * k, c[2]) * 0.92))
        elif d.exhaust == "tapOff":
            ducts = add(ducts, tube([at(d.rc * 1.02, p.angle - 0.3, chamberBottom + 0.05 * k), at((d.rc + p.dist) * 0.5, p.angle - 0.2, (chamberBottom + yb) / 2),
                                     V(c[0], yb + 0.02, c[2])], 0.04 * k, 10))
            coated = add(coated, tube([V(c[0], yb, c[2]), at(p.dist * 1.05, p.angle + 0.4, d.throatY + 0.1 * k), at(bellR(d, 0.2) + 0.1 * k, p.angle + 0.5, bellY(d, 0.2))],
                                      0.07 * k, 12, capEnds=False))
    for a in (0.0, PI):
        top = at(mr * 2.1, a, -0.04 * k); bot = at(d.rc + 0.06 * k, a, d.chamberTop - 0.06 * k)
        mid = top + (bot - top) * 0.55
        coated = add(coated, tube([top, mid], 0.055 * k, 12))
        block = add(block, tube([mid, bot], 0.028 * k, 10))
        for e_ in (top, bot): block = add(block, box(V(0.07, 0.07, 0.07) * k), T(e_))
        coated = add(coated, tube([top + V(0, 0.02 * k, 0), at(mr * 1.3, a + 0.3, -0.02 * k)], 0.012 * k, 6))
    ca = PI * 0.25
    ctl = at(d.rc * 1.25 + 0.12 * k, ca, (d.domeTop + d.chamberTop) / 2)
    coated = add(coated, box(V(0.26, 0.2, 0.1) * k), T(ctl) @ rotY(ca))
    coated = add(coated, tube([ctl, at(d.rc * 1.1, ca + 0.3, d.chamberTop - 0.02 * k), at(d.rc + 0.02 * k, ca + 0.5, chamberBottom)], 0.014 * k, 6))
    coated = add(coated, tube([ctl, at(mr * 1.2, ca - 0.2, -0.05 * k)], 0.016 * k, 6))
    return P(("block", block, polishedSteel), ("head", head, darkSteelM), ("pumps", pumps, inconel), ("ducts", ducts, brushedSteel),
             ("coated", coated, coatedBlack), ("bell", bell, d.bellMat), ("nozzleInner", liner, linerMat), ("bellExt", ext, d.extMat))

# ---------------------------------------------------------------- tank / COPV (CraftMesh.swift)

WELD_PITCH = 1.83; BEAD = 0.02

def add_welds(m, r, y0, y1):
    if y1 - y0 <= 0.5: return m
    segs = max(24, min(96, int(r * 22)))
    y = y0 + WELD_PITCH; kk = 0
    while y < y1 - 0.1:
        m = add(m, torus(r + 0.004, BEAD, segs, 4), T((0, y, 0)))
        a = kk * 2.4 + 0.7
        p0 = V(math.sin(a) * (r + 0.004), y - WELD_PITCH, math.cos(a) * (r + 0.004))
        m = add(m, beam(p0, V(p0[0], y, p0[2]), BEAD * 1.6))
        y += WELD_PITCH; kk += 1
    return m

class Part:
    def __init__(self, kind, diameter, height, aftSkirt=0.0, forwardSkirt=0.0, propellant="methalox"):
        self.kind, self.diameter, self.height = kind, diameter, height
        self.aftSkirt, self.forwardSkirt, self.propellant = aftSkirt, forwardSkirt, propellant
    @property
    def radius(self): return self.diameter / 2
    @property
    def top(self): return self.aftSkirt + self.height + self.forwardSkirt
    @property
    def cabinFloorBase(self): return min(1.3, self.radius * 0.35)
    @property
    def cabinDecks(self): return max(1, int((self.height * 0.78 - self.cabinFloorBase) / 2.45))

def tank(p, cover=None):
    r = p.radius; a, h, f = p.aftSkirt, p.height, p.forwardSkirt
    top = a + h + f
    segs = max(32, min(128, int(r * 26)))
    skin = empty(); welds = empty(); dark = empty(); fittings = empty()
    domeH = min(r * 0.32, h * 0.3)
    skin = add(skin, lathe([(r - 0.03, top), (r, top - 0.03), (r, 0.03), (r - 0.03, 0)], segs))
    fd = [(0, a + h + domeH)] + [(r * math.sin(i / 8 * PI / 2) * 0.995, a + h + domeH * math.cos(i / 8 * PI / 2)) for i in range(1, 9)]
    if f < 0.05: skin = add(skin, lathe(fd, segs))
    else:
        dark = add(dark, lathe([(r - 0.04, a + h), (r - 0.04, top)], segs)); dark = add(dark, lathe(fd, segs))
    if a > 0.05:
        dark = add(dark, lathe([(r - 0.04, 0.0), (r - 0.04, a)], segs)); dark = add(dark, lathe([(r - 0.05, 0.0), (0, 0.0)], segs))
    else:
        ad = [(r * math.cos(i / 8 * PI / 2) * 0.995, -domeH * math.sin(i / 8 * PI / 2)) for i in range(9)]
        skin = add(skin, lathe(ad, segs))
    welds = add_welds(welds, r, 0, top)
    if a > 0.05: welds = add(welds, lathe([(r + 0.015, a + 0.12), (r + 0.015, a - 0.12)], segs))
    if f > 0.05: welds = add(welds, lathe([(r + 0.015, a + h + 0.12), (r + 0.015, a + h - 0.12)], segs))
    if r > 0.8 and top > 3:
        rw = min(0.34, r * 0.1); rd = min(0.18, r * 0.06); ln = top - 1.0
        fittings = add(fittings, box((rw, ln, rd)), T((0, 0.5 + ln / 2, r + rd / 2)))
        y = 1.2
        while y < top - 0.8:
            fittings = add(fittings, box((rw + 0.14, 0.1, rd + 0.05)), T((0, y, r + rd / 2))); y += WELD_PITCH * 2
        if r > 1.5:
            for kk, x in enumerate((-0.36, 0.36)):
                fittings = add(fittings, tube([V(x * r / 2.9, 0.6, r + 0.06), V(x * r / 2.9, top * 0.5, r + 0.06), V(x * r / 2.9, top - 0.3, r + 0.06)],
                                              0.045 - kk * 0.01, 10, 4))
        if cover is not None: fittings = add(empty(), fittings, Rot((0, 1, 0), PI / 2 - (cover.azimuth + PI)))
    skinMat = {"methalox": cryoSteel, "kerolox": whitePaintC, "hydrolox": sofi}[p.propellant]
    return P(("tankSkin", skin, skinMat), ("tankWelds", welds, weld if p.propellant == "methalox" else skinMat),
             ("tankAft", dark, heatShield), ("tankFittings", fittings, stainlessDark))

def copv(rIn, lIn):
    r = max(rIn, 0.12); L = max(lIn, 2 * r + 0.05)
    segs = max(24, min(64, int(r * 48)))
    domes = empty(); band = empty(); straps = empty(); boss = empty()
    n = 10
    topP = [(r * math.sin(i / n * PI / 2), L - r + r * math.cos(i / n * PI / 2)) for i in range(n + 1)]
    botP = [(r * math.sin(PI / 2 + i / n * PI / 2), r + r * math.cos(PI / 2 + i / n * PI / 2)) for i in range(n + 1)]
    domes = add(domes, lathe(topP, segs, 60)); domes = add(domes, lathe(botP, segs, 60))
    rb = r * 1.012
    band = add(band, lathe([(r, L - r), (rb, L - r - 0.01), (rb, r + 0.01), (r, r)], segs))
    barrel = L - 2 * r
    for y in ([r + barrel * 0.22, r + barrel * 0.78] if barrel > 0.5 else [L / 2]):
        straps = add(straps, lathe([(rb + 0.012, y + 0.035), (rb + 0.012, y - 0.035)], segs))
        straps = add(straps, box((0.05, 0.09, 0.08)), T((-(rb + 0.035), y, 0)))
    boss = add(boss, cylinder(r * 0.16, 0.06, 16), T((0, L - 0.01, 0)))
    boss = add(boss, box((0.09, 0.07, 0.07)), T((0, L + 0.08, 0)))
    boss = add(boss, cylinder(r * 0.12, 0.05, 16), T((0, -0.04, 0)))
    return P(("copvDomes", domes, carbon), ("copvBand", band, copvHoop), ("copvStraps", straps, stainless), ("copvBoss", boss, darkSteelM))

# ---------------------------------------------------------------- articulation (CraftArticulation.swift)

LEG_SWING = math.radians(118)
def legKnee(h): return h * 0.55
def legAnchor(h): return V(0.1, h * 0.15, 0)
def legKneeRest(h): return V(0.1, legKnee(h), 0)
ARRAY_ROOT = 0.55
def panelCount(p): return max(2, min(10, int(round(p.height / 1.3))))
def panelLength(p): return p.height / panelCount(p)

def smooth(x):
    t = clampf(x, 0, 1); return t * t * (3 - 2 * t)

def aim(pivot, frm, to):
    a, b = norm(frm), norm(to); c = np.cross(a, b); s = np.linalg.norm(c)
    if s <= 1e-6: return np.eye(4)
    return T(pivot) @ Rot(c / s, math.atan2(s, a @ b)) @ T(-pivot)

def articulation(p, name, deploy, track=0.0):
    f = clampf(deploy, 0, 1)
    if p.kind == "gridFin":
        if not name.startswith("fin"): return np.eye(4)
        return Rot((0, 0, 1), (1 - smooth(f)) * PI / 2) @ Rot((1, 0, 0), track * f)
    if p.kind == "landingLeg":
        h = p.height; swing = LEG_SWING * smooth(f)
        legRot = Rot((0, 0, 1), -swing)
        if name.startswith("leg"): return legRot
        kneeRest = legKneeRest(h); knee = (legRot @ np.r_[kneeRest, 1])[:3]; anchor = legAnchor(h)
        if name.startswith("strutOut"): return aim(anchor, kneeRest - anchor, knee - anchor)
        if name.startswith("strutIn"): return T(knee - kneeRest) @ aim(kneeRest, anchor - kneeRest, anchor - knee)
        return np.eye(4)
    if p.kind == "solarArray":
        wing = Rot((1, 0, 0), track)
        if name.startswith("boom"): return wing
        if not name.startswith("panel"): return np.eye(4)
        i = int(name[5:]); pl = panelLength(p)
        alpha = (1 - smooth(f)) * (PI / 2 - 0.02); c, s = math.cos(alpha), math.sin(alpha)
        stack = 0.035 * (1 - f)
        hinge = lambda kk: V(ARRAY_ROOT + kk * (pl * c + stack), 0, pl * s if kk % 2 == 1 else 0)
        mid = (hinge(i) + hinge(i + 1)) * 0.5
        ang = -alpha if i % 2 == 0 else alpha
        return wing @ T(mid) @ rotY(ang)
    return np.eye(4)

def articulate(p, parts, deploy, track=0.0):
    return [(n, xform(m, articulation(p, n, deploy, track)), mat) for n, m, mat in parts]

# ---------------------------------------------------------------- CraftPartMeshes.swift

def plate(a, b, w, t, up=(0, 1, 0)):
    a, b, up = np.asarray(a, float), np.asarray(b, float), np.asarray(up, float)
    d = b - a; ln = np.linalg.norm(d)
    if ln <= 1e-5: return empty()
    x = d / ln; y = up - x * (up @ x)
    if np.linalg.norm(y) < 1e-4: y = V(0, 0, 1) - x * x[2]
    y = norm(y); z = np.cross(x, y)
    M = np.eye(4); M[:3, 0] = x; M[:3, 1] = y; M[:3, 2] = z; M[:3, 3] = (a + b) * 0.5
    return xform(box((ln, w, t)), M)

def xCylinder(radius, x0, x1, y=0.0, z=0.0, segments=16):
    return xform(cylinder(radius, x1 - x0, segments), T(((x0 + x1) / 2, y, z)) @ Rot((0, 0, 1), -PI / 2))

def gridFin(p):
    S = max(p.height, 0.4); W = max(p.diameter, 0.4)
    chord = min(0.42, 0.12 + 0.16 * S)
    x0 = 0.16; x1 = x0 + S
    frame = empty(); lattice = empty(); root = empty(); mount = empty()
    ft = 0.05
    for z in (-W / 2, W / 2): frame = add(frame, plate((x0, 0, z), (x1, 0, z), chord, ft))
    for x in (x0, x1): frame = add(frame, plate((x, 0, -W / 2 - ft / 2), (x, 0, W / 2 + ft / 2), chord, ft))
    pitch = max(0.11, min(0.17, min(S, W) / 8)); step = pitch * math.sqrt(2)
    c = x0 - W / 2 + step / 2
    while c < x1 + W / 2:
        lo1 = max(x0 - c, -W / 2); hi1 = min(x1 - c, W / 2)
        if hi1 - lo1 > 0.03: lattice = add(lattice, plate((lo1 + c, 0, lo1), (hi1 + c, 0, hi1), chord, 0.012))
        c += step
    c = x0 - W / 2 + step / 2
    while c < x1 + W / 2:
        lo2 = max(c - x1, -W / 2); hi2 = min(c - x0, W / 2)
        if hi2 - lo2 > 0.03: lattice = add(lattice, plate((c - lo2, 0, lo2), (c - hi2, 0, hi2), chord, 0.012))
        c += step
    root = add(root, xCylinder(0.07, 0, x0 + 0.02))
    root = add(root, box((0.12, chord * 0.9, W * 0.5)), T((x0 - 0.02, 0, 0)))
    for z in (-0.09, 0.09): root = add(root, box((0.12, 0.14, 0.03)), T((0.04, 0, z)))
    mount = add(mount, box((0.08, 0.5, 0.5)), T((0.04, 0, 0)))
    mount = add(mount, cylinder(0.11, 0.3, 18), T((0.05, 0.26, 0)))
    for yy, zz in ((-0.2, -0.2), (-0.2, 0.2), (0.2, -0.2), (0.2, 0.2)): mount = add(mount, xCylinder(0.018, 0.08, 0.105, yy, zz, 8))
    mount = add(mount, tube([V(0.06, 0.4, 0.05), V(0.05, 0.9, 0.07), V(0.03, 1.4, 0.07)], 0.016, 8, 5))
    return P(("finFrame", frame, titanium), ("finLattice", lattice, titanium), ("finRoot", root, darkSteelM), ("mount", mount, darkSteelM))

def landingLeg(p):
    h = max(p.height, 2); w = max(p.diameter, 0.3)
    leg = empty(); legDark = empty(); pad = empty(); hinge = empty(); sOut = empty(); sIn = empty()
    n = 6
    for i in range(n):
        t0, t1 = i / n, (i + 1) / n
        y0 = 0.25 + (h - 0.6) * t0; y1 = 0.25 + (h - 0.6) * t1
        wd = w * (1.0 - 0.35 * (t0 + t1) / 2); th = 0.32 * (1.0 - 0.3 * (t0 + t1) / 2)
        leg = add(leg, box((th, y1 - y0 + 0.005, wd)), T((0.18 + th / 2, (y0 + y1) / 2, 0)))
    leg = add(leg, plate((0.5, 0.3, 0), (0.43, h - 0.4, 0), 0.1, w * 0.45, (1, 0, 0)))
    for z in (-w * 0.5, w * 0.5): legDark = add(legDark, plate((0.2, 0.3, z * 0.98), (0.2, h - 0.5, z * 0.66), 0.05, 0.03, (1, 0, 0)))
    kneeRest = legKneeRest(h)
    legDark = add(legDark, box((0.12, 0.3, 0.22)), T((0.15, kneeRest[1], 0)))
    legDark = add(legDark, cylinder(0.06, 0.26, 12), T(kneeRest) @ Rot((1, 0, 0), PI / 2))
    legDark = add(legDark, cylinder(0.1, w * 0.9, 16), T((0.25, 0.12, 0)) @ Rot((1, 0, 0), PI / 2))
    sw = LEG_SWING; padN = V(math.sin(sw), -math.cos(sw), 0)
    padC = V(0.34, h - 0.15, 0) + padN * 0.12
    up = V(0, 1, 0); ax = norm(np.cross(up, padN)); rot = Rot(ax, math.acos(up @ padN))
    pad = add(pad, cylinder(w * 0.62, 0.09, 24), T(padC) @ rot)
    pad = add(pad, cylinder(w * 0.3, 0.32, 16), T(padC - padN * 0.18) @ rot)
    for z in (-w * 0.5, w * 0.5): hinge = add(hinge, box((0.3, 0.42, 0.07)), T((0.15, 0.12, z)))
    anchor = legAnchor(h)
    hinge = add(hinge, box((0.1, 0.34, 0.3)), T((0.05, anchor[1], 0)))
    L = np.linalg.norm(kneeRest - anchor); dirUp = norm(kneeRest - anchor)
    sOut = add(sOut, tube([anchor, anchor + dirUp * (L * 0.8)], 0.075, 14, 1))
    sIn = add(sIn, tube([kneeRest, kneeRest - dirUp * (L * 0.8)], 0.05, 12, 1))
    return P(("legBeam", leg, legCarbon), ("legFittings", legDark, darkSteelM), ("legPad", pad, rubberPad), ("hinge", hinge, darkSteelM),
             ("strutOuter", sOut, legCarbon), ("strutInRod", sIn, polishedSteel))

def catchPin(p):
    r = max(p.radius, 0.15)
    base = empty(); pin = empty(); roller = empty()
    base = add(base, box((0.05, 0.75, 0.7)), T((0.025, 0, 0)))
    base = add(base, plate((0.05, 0, 0), (0.32, 0, 0), 0.55, 0.5))
    for yy, zz in ((-0.3, -0.28), (-0.3, 0.28), (0.3, -0.28), (0.3, 0.28), (0, -0.3), (0, 0.3)): base = add(base, xCylinder(0.022, 0.05, 0.08, yy, zz, 8))
    for z in (-0.2, 0.2): base = add(base, plate((0.06, -0.33, z), (0.3, -0.26, z), 0.16, 0.04))
    pin = add(pin, xCylinder(r * 0.42, 0.3, 0.9, segments=24)); pin = add(pin, xCylinder(r * 0.5, 0.86, 0.92, segments=24))
    roller = add(roller, xCylinder(r * 0.47, 0.42, 0.8, segments=24))
    return P(("pinBase", base, darkSteelM), ("pin", pin, polishedSteel), ("pinRoller", roller, blackPlastic))

def solarArray(p):
    W = max(p.diameter, 0.4); pl = panelLength(p); n = panelCount(p)
    drive = empty(); boom = empty()
    drive = add(drive, xCylinder(0.16, 0, 0.16, segments=20)); drive = add(drive, box((0.06, 0.5, 0.36)), T((0.03, 0, 0)))
    boom = add(boom, xCylinder(0.045, 0.14, ARRAY_ROOT, segments=12))
    boom = add(boom, plate((ARRAY_ROOT - 0.05, -W * 0.42, 0), (ARRAY_ROOT - 0.05, W * 0.42, 0), 0.06, 0.04, (1, 0, 0)))
    boom = add(boom, plate((0.16, 0, 0), (ARRAY_ROOT - 0.05, -W * 0.4, 0), 0.03, 0.03, (0, 0, 1)))
    boom = add(boom, plate((0.16, 0, 0), (ARRAY_ROOT - 0.05, W * 0.4, 0), 0.03, 0.03, (0, 0, 1)))
    parts = [("drive", drive, darkSteelM), ("boomYoke", boom, aluminium)]
    nx = max(2, int(round(pl / 0.36))); ny = max(2, int(round(W / 0.36))); gap = 0.022
    cw = (pl - 0.06) / nx; ch = (W - 0.06) / ny
    cells = empty(); back = add(empty(), box((pl - 0.02, W, 0.022)))
    for i in range(nx):
        for j in range(ny):
            cells = add(cells, box((cw - gap, ch - gap, 0.006)), T((-pl / 2 + 0.03 + cw * (i + 0.5), -W / 2 + 0.03 + ch * (j + 0.5), 0.013)))
    for x in (-pl / 2 + 0.01, pl / 2 - 0.01):
        for y in (-W * 0.35, W * 0.35): back = add(back, cylinder(0.018, 0.12, 8), T((x, y, 0)))
    for i in range(n):
        parts += [(f"panel{i}", cells, solarCells), (f"panel{i}", back, panelBack)]
    return P(*parts)

def window(p):
    r = max(p.radius, 0.1)
    toX = Rot((0, 0, 1), -PI / 2)
    frame = add(empty(), lathe([(r * 0.92, 0.07), (r + 0.1, 0.07), (r + 0.13, 0.03), (r + 0.13, 0)], 40, 30), toX)
    for kk in range(12):
        a = kk / 12 * 2 * PI
        frame = add(frame, xCylinder(0.012, 0.065, 0.085, (r + 0.065) * math.sin(a), (r + 0.065) * math.cos(a), 6))
    seal = add(empty(), lathe([(r * 0.92, 0.062), (r * 0.92, 0.035)], 40), toX)
    glass = add(empty(), lathe([(0, 0.045), (r * 0.93, 0.045)], 40), toX)
    return P(("windowFrame", frame, aluminium), ("windowSeal", seal, blackPlastic), ("windowGlass", glass, windowGlass))

def satBus(p):
    r = max(p.radius, 0.3); h = max(p.height, 0.4)
    body = empty(); rad = empty(); dark = empty(); ring_ = empty(); deck = empty()
    rf = r * 0.96
    body = add(body, lathe([(0, h - 0.04), (rf - 0.03, h - 0.04), (rf, h - 0.07), (rf, 0.12), (rf - 0.03, 0.09), (0, 0.09)], 8, 20))
    faceR = rf * math.cos(PI / 8)
    for s in (1, -1):
        rad = add(rad, box((0.02, h * 0.7, faceR * 0.75)), T((s * (faceR + 0.01), h * 0.5, 0)))
        for kk in range(-2, 3): rad = add(rad, box((0.012, h * 0.66, 0.015)), T((s * (faceR + 0.025), h * 0.5, kk * faceR * 0.14)))
    deck = add(deck, cylinder(rf * 0.98, 0.04, 8), T((0, h - 0.02, 0)))
    for kk, a in enumerate((0.6, 2.2)):
        pos = V(math.cos(a) * r * 0.55, h + 0.09, math.sin(a) * r * 0.55)
        dark = add(dark, box((0.12, 0.12, 0.12)), T(pos))
        dark = add(dark, lathe([(0.05, 0.26), (0.08, 0.26), (0.05, 0)], 16), T(pos + V(0, 0.05, 0)) @ Rot((1, 0, 0), 0.4 + kk * 0.3))
    for a in np.arange(0, 2 * PI - 1e-6, PI / 2):
        dark = add(dark, box((0.05, 0.03, 0.05)), T((math.cos(a + 0.4) * r * 0.8, h + 0.015, math.sin(a + 0.4) * r * 0.8)))
    for a in np.arange(PI / 8, 2 * PI, PI / 2):
        base = V(math.cos(a) * rf, 0.22, math.sin(a) * rf)
        for dy, tilt in ((0.0, 0.6), (0.12, -0.2)):
            dark = add(dark, lathe([(0.012, 0), (0.03, -0.07)], 10), T(base + V(0, dy, 0)) @ Rot((-math.sin(a), 0, math.cos(a)), PI / 2 + tilt))
    ring_ = add(ring_, lathe([(r * 0.62, 0.12), (r * 0.66, 0.05), (r * 0.66, 0), (r * 0.56, 0)], 48))
    for kk in range(12):
        a = kk / 12 * 2 * PI
        ring_ = add(ring_, box((0.05, 0.05, 0.03)), T((math.cos(a) * r * 0.67, 0.03, math.sin(a) * r * 0.67)))
    return P(("busMLI", body, mli), ("busRadiators", rad, mliSilver), ("busDeck", deck, panelBack), ("busKit", dark, darkSteelM), ("busRing", ring_, aluminium))

def antenna(p):
    R = max(p.radius, 0.15); mast = 0.7; f = R * 0.42
    toX = T((mast, 0, 0)) @ Rot((0, 0, 1), -PI / 2)
    prof = [(R * (10 - i) / 10, (R * (10 - i) / 10) ** 2 / (4 * f)) for i in range(11)]
    dish = add(empty(), lathe(prof, 48, 50), toX)
    dish = add(dish, lathe([(R + 0.02, R * R / (4 * f) + 0.02), (R + 0.02, R * R / (4 * f) - 0.03)], 48), toX)
    mastM = add(empty(), xCylinder(0.06, 0, mast, segments=14))
    mastM = add(mastM, box((0.18, 0.24, 0.24)), T((0.09, 0, 0)))
    mastM = add(mastM, xCylinder(0.12, mast - 0.1, mast + 0.02, segments=18))
    focus = V(mast + f, 0, 0); feed = empty()
    for kk in range(3):
        a = kk / 3 * 2 * PI
        rim = V(mast + R * R / (4 * f) * 0.9, R * 0.9 * math.sin(a), R * 0.9 * math.cos(a))
        feed = add(feed, tube([rim, focus], 0.012, 6, 1))
    feed = add(feed, lathe([(0.03, 0.1), (0.07, -0.05), (0.07, -0.08), (0, -0.08)], 16), T(focus) @ Rot((0, 0, 1), -PI / 2))
    return P(("antennaDishInner", dish, panelBack), ("antennaMast", mastM, darkSteelM), ("antennaFeed", feed, aluminium))

# ---------------------------------------------------------------- CraftCabinMesh.swift

def cut(m, margin=0.0):
    I = m["I"]
    if len(I) == 0: return m
    zc = m["P"][I][:, :, 2].mean(1)
    return {"P": m["P"], "N": m["N"], "I": I[zc <= margin]}

def wallM(angle, dist, y):
    return T((math.cos(angle) * dist, y, math.sin(angle) * dist)) @ rotY(-angle)

def seat():
    frame = empty(); pads = empty(); shell = empty()
    frame = add(frame, box((0.3, 0.32, 0.3)), T((0.05, 0.16, 0)))
    frame = add(frame, plate((0.05, 0.3, 0), (0.25, 0.75, 0), 0.08, 0.08, (0, 0, 1)))
    shell = add(shell, box((0.62, 0.08, 0.62)), T((-0.08, 0.42, 0)))
    shell = add(shell, plate((0.2, 0.45, 0), (0.48, 1.3, 0), 0.62, 0.08, (0, 0, 1)))
    pads = add(pads, box((0.56, 0.08, 0.54)), T((-0.08, 0.5, 0)))
    pads = add(pads, plate((0.14, 0.52, 0), (0.4, 1.22, 0), 0.54, 0.08, (0, 0, 1)))
    pads = add(pads, plate((0.42, 1.26, 0), (0.48, 1.46, 0), 0.3, 0.12, (0, 0, 1)))
    for z in (-0.32, 0.32):
        frame = add(frame, box((0.5, 0.06, 0.06)), T((-0.02, 0.72, z)))
        frame = add(frame, plate((0.3, 0.75, z), (0.45, 1.25, z * 0.6), 0.04, 0.04))
    return [(frame, cabinGrey), (shell, cabinWhite), (pads, cushion)]

def console(w):
    desk = empty(); scr = empty(); dark = empty()
    desk = add(desk, box((0.5, 0.85, w)), T((0.05, 0.425, 0)))
    desk = add(desk, box((0.62, 0.05, w + 0.1)), T((-0.02, 0.87, 0)))
    n = 3 if w > 1.6 else 2
    for s in range(n):
        z = (s - (n - 1) / 2) * (w / n)
        dark = add(dark, plate((0.12, 0.95, z), (0.26, 1.55, z), w / n - 0.08, 0.05, (0, 0, 1)))
        scr = add(scr, plate((0.095, 0.99, z), (0.23, 1.51, z), w / n - 0.16, 0.012, (0, 0, 1)), T((-0.02, 0, 0)))
    dark = add(dark, cylinder(0.03, 0.14, 10), T((-0.2, 0.96, w * 0.42)))
    return [(desk, cabinWhite), (scr, screenGlow), (dark, blackPlastic)]

def sleepPod(h):
    shell = empty(); bag = empty(); light = empty(); curtain = empty()
    d, w = 0.8, 0.95
    shell = add(shell, box((0.04, h, w)), T((d / 2, h / 2, 0)))
    for z in (-w / 2, w / 2): shell = add(shell, box((d, h, 0.04)), T((0, h / 2, z)))
    shell = add(shell, box((d, 0.04, w)), T((0, h, 0)))
    shell = add(shell, box((d, 0.32, w)), T((0, 0.16, 0)))
    bag = add(bag, box((d - 0.12, 0.16, w - 0.12)), T((0.02, 0.4, 0)))
    bag = add(bag, box((0.3, 0.1, w - 0.3)), T((0.18, 0.53, 0)))
    light = add(light, box((0.1, 0.03, 0.3)), T((0.2, h - 0.04, 0)))
    curtain = add(curtain, box((0.02, h - 0.4, w * 0.45)), T((-d / 2, 0.32 + (h - 0.4) / 2, w * 0.26)))
    return [(shell, cabinWhite), (bag, cushion), (light, stripLight), (curtain, fabric)]

def lockers(rows):
    doors = empty(); handles = empty()
    for i in range(max(1, rows)):
        y = 0.3 + i * 0.52 + 0.25
        doors = add(doors, box((0.55, 0.5, 0.46)), T((0, y, 0)))
        handles = add(handles, box((0.03, 0.04, 0.2)), T((-0.29, y + 0.12, 0)))
    doors = add(doors, box((0.55, 0.3, 0.46)), T((0, 0.15, 0)))
    return [(doors, cabinWhite), (handles, cabinGrey)]

def rack(h):
    frame = empty(); bags = empty(); lit = empty()
    frame = add(frame, box((0.6, h, 0.06)), T((0, h / 2, -0.4))); frame = add(frame, box((0.6, h, 0.06)), T((0, h / 2, 0.4)))
    y = 0.25
    while y < h - 0.3:
        frame = add(frame, box((0.6, 0.04, 0.8)), T((0, y, 0)))
        bags = add(bags, box((0.5, 0.32, 0.36)), T((0.02, y + 0.18, -0.18))); y += 0.46
    lit = add(lit, box((0.02, 0.22, 0.32)), T((-0.3, h * 0.6, 0.18)))
    return [(frame, cabinGrey), (bags, fabric), (lit, screenGlow)]

def crewCabin(p, cutaway):
    r = max(p.radius, 0.8); H = max(p.height, 2.2)
    ri = r - 0.09; domeH = min(r * 0.35, H * 0.22); Hb = H - domeH
    segs = max(48, min(112, int(r * 22)))
    skin = empty(); seams = empty(); port = empty(); wallIn = empty(); floors = empty(); ribs = empty(); lights = empty(); rails = empty()
    white = empty(); grey = empty(); cush = empty(); cloth = empty(); screens = empty(); ladder = empty()
    prof = [(r * math.sin(i / 10 * PI / 2), Hb + domeH * math.cos(i / 10 * PI / 2)) for i in range(11)] + [(r, 0.05), (r - 0.03, 0)]
    skin = add(skin, lathe(prof, segs)); skin = add(skin, lathe([(r - 0.03, 0), (0, 0)], segs))
    y = 1.25
    while y < Hb - 0.3:
        seams = add(seams, lathe([(r + 0.008, y + 0.025), (r + 0.008, y - 0.025)], segs)); y += 1.25
    pr = min(0.85, r * 0.45)
    port = add(port, lathe([(pr * 0.7, H + 0.32), (pr, H + 0.3), (pr, H - 0.05)], 40))
    port = add(port, lathe([(0, H + 0.3), (pr * 0.7, H + 0.3)], 40))
    for kk in range(3):
        a = kk / 3 * 2 * PI
        port = add(port, plate((math.cos(a) * pr * 0.85, H + 0.28, math.sin(a) * pr * 0.85), (math.cos(a) * pr * 0.55, H + 0.62, math.sin(a) * pr * 0.55),
                               pr * 0.5, 0.04, (-math.sin(a), 0, math.cos(a))))
    toX = Rot((0, 0, 1), -PI / 2)
    base = min(p.cabinFloorBase, Hb * 0.3)
    hatchY = base + min(1.0, Hb * 0.3)
    port = add(port, lathe([(0.5, 0.05), (0.62, 0.05), (0.64, 0)], 36), T((r - 0.01, hatchY, 0)) @ toX)
    port = add(port, box((0.04, 0.04, 0.3)), T((r + 0.06, hatchY, 0)))
    wallIn = add(wallIn, lathe([(ri, base), (ri, Hb)], segs))
    wallIn = add(wallIn, lathe([(ri * math.cos(i / 8 * PI / 2), Hb + (domeH - 0.12) * math.sin(i / 8 * PI / 2)) for i in range(9)], segs))
    nRibs = max(8, int(2 * PI * ri / 1.1))
    for kk in range(nRibs):
        a = kk / nRibs * 2 * PI
        ribs = add(ribs, box((0.05, Hb - base - 0.08, 0.07)), wallM(a, ri - 0.025, (Hb + base) / 2))
    decks = p.cabinDecks; deckH = (Hb - base) / decks
    hatchR = min(0.5, ri * 0.3); ladX = hatchR * 0.55
    for kd in range(decks):
        y0 = base + kd * deckH; y1 = Hb if kd == decks - 1 else y0 + deckH
        floors = add(floors, lathe([(0 if kd == 0 else hatchR, y0), (ri, y0)], segs))
        if kd == 0: floors = add(floors, lathe([(ri, y0 - 0.1), (0, y0 - 0.1)], segs))
        else:
            floors = add(floors, lathe([(ri, y0 - 0.1), (hatchR, y0 - 0.1)], segs))
            floors = add(floors, lathe([(hatchR, y0 - 0.1), (hatchR, y0)], 40))
            grey = add(grey, torus(hatchR + 0.03, 0.025, 40, 8), T((0, y0 + 0.02, 0)))
        lights = add(lights, torus(ri - 0.14, 0.03, segs, 6), T((0, y1 - 0.18, 0)))
        rails = add(rails, torus(ri - 0.12, 0.016, segs, 6), T((0, y0 + 1.05, 0)))
        role = -1 if decks == 1 else kd % 4
        items = []
        def put(lst, a, dd, yy):
            for mm, mat in lst: items.append((mm, mat, a, dd, yy))
        if role in (0, -1):
            n = 4 if ri > 2 else 2
            for s in range(n):
                off = (s - (n - 1) / 2) * 0.72
                put(seat(), math.atan2(off, ri * 0.35), max(0.9, ri * 0.4), y0)
            put(console(min(2.6, ri * 1.1)), PI, ri - 0.32, y0)
        if role == 1 or (role == -1 and ri > 1.6):
            n = (4 if ri > 2.2 else 2) if role == 1 else 2
            for s in range(n):
                a = (PI / 2 if role == -1 else 0) + (s + 0.5) / n * 2 * PI
                put(sleepPod(min(2.0, y1 - y0 - 0.35)), a, ri - 0.42, y0)
        if role in (2, -1):
            n = 5 if role == 2 else 2
            for s in range(n):
                a = (-PI / 2 if role == -1 else PI * 0.35) + s * 0.48
                put(lockers(min(4, int((y1 - y0 - 0.3) / 0.52))), a, ri - 0.3, y0)
            if role == 2:
                put([(cylinder(0.45, 0.05, 28), cabinWhite)], PI * 1.6, ri * 0.48, y0 + 0.92)
                put([(cylinder(0.05, 0.9, 10), cabinGrey)], PI * 1.6, ri * 0.48, y0 + 0.45)
        if decks == 2 and role in (0, 1):
            for a in (PI / 2, PI * 1.5): put(lockers(min(4, int((y1 - y0 - 0.3) / 0.52))), a, ri - 0.3, y0)
        if role == 3:
            for s in range(6): put(rack(min(2.0, y1 - y0 - 0.3)), s / 6 * 2 * PI + 0.3, ri - 0.36, y0)
        for mm, mat, a, dd, yy in items:
            M = wallM(a, dd, yy)
            c = M @ np.array([0, 0.5, 0, 1.0])
            if cutaway and c[2] > 0.1: continue
            if mat["kind"] == "emissive":
                if mat["emissive"][2] > mat["emissive"][0] * 1.5: screens = add(screens, mm, M)
                else: lights = add(lights, mm, M)
            elif mat["color"][0] > 0.8: white = add(white, mm, M)
            elif mat["rough"] > 0.84 and mat["color"][0] < 0.2: cush = add(cush, mm, M)
            elif mat["rough"] > 0.84: cloth = add(cloth, mm, M)
            else: grey = add(grey, mm, M)
    ladTop = base + max(decks - 1, 0) * deckH + 1.3
    for z in (-0.2, 0.2): ladder = add(ladder, box((0.04, ladTop - base, 0.04)), T((ladX, (ladTop + base) / 2, z)))
    ry = base + 0.3
    while ry < ladTop - 0.1:
        ladder = add(ladder, box((0.03, 0.03, 0.4)), T((ladX, ry, 0))); ry += 0.3
    if cutaway:
        skin, seams, wallIn, floors = cut(skin), cut(seams), cut(wallIn), cut(floors)
        ribs, lights, rails, port = cut(ribs, 0.05), cut(lights), cut(rails), cut(port, 0.4)
    return P(("cabinSkin", skin, whitePaintC), ("cabinSeams", seams, weld), ("cabinPort", port, aluminium),
             ("cabinInnerWall", wallIn, cabinWhite), ("cabinFloorInner", floors, cabinFloor), ("cabinRibs", ribs, cabinGrey),
             ("cabinLights", lights, stripLight), ("cabinRails", rails, cabinGrey), ("cabinFurniture", white, cabinWhite),
             ("cabinFittings", grey, cabinGrey), ("cabinCushions", cush, cushion), ("cabinFabric", cloth, fabric),
             ("cabinScreens", screens, screenGlow), ("cabinLadder", ladder, aluminium))

def tankCutaway(p):
    parts = [(n, cut(m, 0.02), mat) for n, m, mat in tank(p)]
    r = p.radius; a, h = p.aftSkirt, p.height; ri = r - 0.015
    segs = max(32, min(96, int(r * 20))); domeH = min(r * 0.32, h * 0.3)
    wallIn = add(empty(), lathe([(ri, a), (ri, a + h)], segs))
    fd = [(ri * math.cos(i / 8 * PI / 2), a + h + (domeH - 0.02) * math.sin(i / 8 * PI / 2)) for i in range(9)]
    ad = [(ri * math.cos(i / 8 * PI / 2), a - (domeH - 0.02) * math.sin(i / 8 * PI / 2)) for i in range(9)]
    wallIn = add(wallIn, lathe(fd, segs)); wallIn = add(wallIn, lathe(ad, segs))
    split = 0.62 if p.propellant == "hydrolox" else 0.45
    yb = a + h * split
    cb = [(ri * math.sin(i / 10 * PI / 2), yb - domeH * math.cos(i / 10 * PI / 2)) for i in range(11)]
    bulk = add(empty(), lathe(cb, segs))
    bulk = add(bulk, lathe([(ri, yb + 0.06), (ri - 0.06, yb + 0.06), (ri - 0.06, yb - 0.06)], segs))
    baffles = empty(); y = a + 1.2
    while y < a + h - 0.6:
        if abs(y - yb) > 0.7:
            baffles = add(baffles, lathe([(ri - min(0.45, r * 0.12), y), (ri, y)], segs))
            baffles = add(baffles, lathe([(ri, y - 0.03), (ri - min(0.45, r * 0.12), y - 0.03)], segs))
        y += 2.4
    stringers = empty(); nS = max(12, int(2 * PI * ri / 0.45))
    for kk in range(nS):
        ang = kk / nS * 2 * PI
        stringers = add(stringers, box((0.05, h - 0.1, 0.03)), T((math.cos(ang) * (ri - 0.025), a + h / 2, math.sin(ang) * (ri - 0.025))) @ rotY(-ang))
    dr = max(0.08, r * 0.07)
    feed = add(empty(), cylinder(dr, h * 0.98, 20), T((0, a + h * 0.49, 0)))
    sy = yb + 2.0
    while sy < a + h - 0.5:
        for ang in (PI, 0.5 * PI, 1.5 * PI): feed = add(feed, plate((0, sy, 0), (math.cos(ang) * ri, sy, math.sin(ang) * ri), 0.06, 0.06))
        sy += 3
    parts += [("tankInnerWall", cut(wallIn, 0.02), tankInside), ("tankBulkheadInner", cut(bulk, 0.02), weld),
              ("tankBafflesInner", cut(baffles, 0.02), darkSteelM), ("tankStringers", cut(stringers, 0.05), tankInside),
              ("tankDowncomer", cut(feed, 0.2), polishedSteel)]
    return P(*parts)

# ---------------------------------------------------------------- RCS thruster kinds (Physics/RCSStyle.swift,
# CraftMesh.rcsPod / CraftPartMeshes.rcsStyled). Part frame: origin on the skin, +X out, +Y up, +Z along the skin.
def _n(v): v = np.asarray(v, float); return v / np.linalg.norm(v)

RCS_STYLES = ("quad", "flush", "linear", "biprop")
RCS_INFO = {  # force N, isp s, dry kg (RCSStyle)
    "quad": (2000, 70, 95), "flush": (1500, 70, 45), "linear": (900, 70, 14), "biprop": (3500, 290, 150)}

def rcs_ports(style):
    """RCSStyle.localPorts: [(position, exhaust)] in the part frame."""
    cant = 0.30
    if style == "quad":
        return [((0.19, 0, 0.36), _n((0.25, 0, 1))), ((0.19, 0, -0.36), _n((0.25, 0, -1))),
                ((0.19, 0.45, 0), _n((0.25, 1, 0))), ((0.19, -0.45, 0), _n((0.25, -1, 0)))]
    if style == "flush":
        return [((0, 0, 0.20), _n((cant, 0, 1))), ((0, 0, -0.20), _n((cant, 0, -1))), ((0, 0.20, 0), _n((cant, 1, 0))),
                ((0, -0.20, 0), _n((cant, -1, 0))), ((0, 0, 0), _n((1, 0, 0)))]
    if style == "linear":
        return [((0.12, 0, 0), _n((1, 0, 0)))]
    c10 = 0.18
    return [((0.26, 0, 0.36), _n((c10, 0, 1))), ((0.26, 0, -0.36), _n((c10, 0, -1))),
            ((0.26, 0.50, 0), _n((c10, 1, 0))), ((0.26, -0.50, 0), _n((c10, -1, 0)))]

def yTo(d):
    d = _n(d); up = np.array((0.0, 1.0, 0.0)); ax = np.cross(up, d); s = np.linalg.norm(ax)
    if s > 1e-5: return Rot(ax / s, math.atan2(s, float(np.dot(up, d))))
    return np.eye(4) if np.dot(up, d) > 0 else Rot((1, 0, 0), PI)

def smallBell(rt, re, L):
    return lathe([(0, L - 0.015), (re * 0.86, L - 0.01), (re, L), (rt * 1.1, L * 0.25), (rt, 0), (0, 0)], 16, 40)

def rcsPod():
    body, noz = empty(), empty()
    sx, sy, sz = 0.34, 0.8, 0.6
    body = add(body, box((sx, sy, sz)), T((sx / 2 - 0.02, 0, 0)))
    toSide = Rot((1, 0, 0), PI / 2); toOut = Rot((0, 0, 1), PI / 2)
    for s in (-1, 1):
        noz = add(noz, cylinder(0.07, 0.12, 12), T((sx * 0.55, 0, s * (sz / 2 + 0.05))) @ toSide)
        noz = add(noz, cylinder(0.06, 0.1, 12), T((sx * 0.55, s * (sy / 2 + 0.04), 0)))
    noz = add(noz, cylinder(0.07, 0.1, 12), T((sx + 0.03, 0, 0)) @ toOut)
    return P(("rcsBody", body, whitePaintC), ("rcsNozzles", noz, darkSteelM))

def rcsStyled(style):
    if style == "quad": return rcsPod()
    body, noz, trim = empty(), empty(), empty()
    ports = rcs_ports(style)
    if style == "flush":
        body = add(body, box((0.02, 0.62, 0.62)), T((0.004, 0, 0)))
        for pos, ex in ports:
            pos = np.asarray(pos, float)
            noz = add(noz, cylinder(0.045, 0.05, 14), T(pos + (0.012, 0, 0)) @ yTo(ex))
            trim = add(trim, torus(0.055, 0.008, 16, 6), T(pos + (0.016, 0, 0)) @ yTo((1, 0, 0)))
        return P(("rcsPlate", body, titanium), ("rcsPorts", noz, darkSteelM), ("rcsPortRims", trim, aluminium))
    if style == "linear":
        body = add(body, cylinder(0.11, 0.06, 20), T((0.03, 0, 0)) @ yTo((1, 0, 0)))
        for pos, ex in ports:
            L = 0.07
            noz = add(noz, smallBell(0.025, 0.055, L), T(np.asarray(pos) - ex * L) @ yTo(ex))
        trim = add(trim, cylinder(0.035, 0.05, 12), T((0.07, 0, 0)) @ yTo((1, 0, 0)))
        return P(("rcsBoss", body, whitePaintC), ("rcsNozzles", noz, darkSteelM), ("rcsValve", trim, titanium))
    cowl = lathe([(0, 0.46), (0.12, 0.44), (0.19, 0.36), (0.21, 0.0), (0.19, -0.36), (0.12, -0.44), (0, -0.46)], 24, 50)
    squash = np.diag((0.62, 1, 1, 1.0))
    body = add(body, cowl, T((0.16, 0, 0)) @ squash)
    body = add(body, box((0.04, 0.9, 0.5)), T((0.02, 0, 0)))
    trim = add(trim, cylinder(0.212, 0.08, 24, False), T((0.16, 0.1, 0)) @ squash)
    for pos, ex in ports:
        L = 0.16
        noz = add(noz, smallBell(0.028, 0.07, L), T(np.asarray(pos) - ex * L) @ yTo(ex))
    return P(("rcsCowl", body, whitePaintC), ("rcsHeater", trim, mli), ("rcsNozzles", noz, darkSteelM))

# ---------------------------------------------------------------- one-side heat shield tiles + body flap (CraftTileMesh)
tileBlack = MAT((0.032, 0.032, 0.035), 0.0, 0.74, "paint")
tileFresh = MAT((0.058, 0.057, 0.060), 0.0, 0.66, "paint")
TILE_SIZE = 0.32
TILE_PITCH = 1.5 * TILE_SIZE

def ogive(R, L, cyl, tip):
    rho = (R * R + L * L) / (2 * R)
    og = lambda x: math.sqrt(max(rho * rho - x * x, 0)) + R - rho
    xCut = L
    for i in range(301):
        x = L * i / 300
        if og(x) <= tip: xCut = x; break
    capH = L - xCut
    prof = [(tip * math.sin(i / 4 * PI / 2), cyl + xCut + capH * math.cos(i / 4 * PI / 2)) for i in range(5)]
    prof += [(og(xCut * (1 - i / 24)), cyl + xCut * (1 - i / 24)) for i in range(1, 25)]
    return prof + [(R, 0.0)]

def nose(p):
    R, L = p.radius, p.height
    prof = ogive(R, L, 0, min(0.25, R * 0.08)); segs = max(32, min(128, int(R * 26)))
    skin = lathe(prof, segs); dark = lathe([(R - 0.04, 0), (0, 0.0)], segs)
    return P(("noseSkin", skin, stainless), ("noseBase", dark, heatShield))

class TileCover:
    def __init__(self, azimuth, arc=PI, rowPhase=0.0): self.azimuth, self.arc, self.rowPhase = azimuth, arc, rowPhase
    @property
    def flapFace(self): return 1.0 if math.sin(self.azimuth) >= 0 else -1.0

def tileProfile(p):
    R = p.radius
    if p.kind == "tank": return [(R, 0.0), (R, p.top)]
    if p.kind in ("interstage", "decoupler"): return [(R, 0.0), (R, p.height)]
    if p.kind == "noseCone":
        og = ogive(R, p.height, 0, min(0.25, R * 0.08))
        return [q for q in reversed(og) if q[0] >= 0.22 * R]
    return []

def tileKeepOut(p):
    r = p.radius
    if p.kind == "tank" and r > 0.8 and p.top > 3:
        rw = min(0.34, r * 0.1)
        return [(getattr(p, "raceway", PI / 2), max(rw / 2 + 0.07, 0.124 * r + 0.06 if r > 1.5 else 0) + 0.06, p.top)]
    if p.kind == "noseCone" and r > 2: return [(0.0, 0.14, p.height * 0.45), (PI, 0.14, p.height * 0.45)]
    return []

def tileHash(k, j):
    h = ((k * 73856093) & 0xFFFFFFFF) ^ ((j * 19349663) & 0xFFFFFFFF)
    h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
    h ^= h >> 16
    return (h & 0xFFFF) / 65536

class _Acc:
    def __init__(self): self.P, self.N, self.I = [], [], []
    def v(self, p, n): self.P.append(p); self.N.append(n); return len(self.P) - 1
    def tri(self, a, b, c, facing):
        e1 = np.subtract(self.P[b], self.P[a]); e2 = np.subtract(self.P[c], self.P[a])
        self.I.append((a, b, c) if np.dot(np.cross(e1, e2), facing) >= 0 else (a, c, b))
    def mesh(self): return G.mk(self.P, self.N, self.I) if self.I else empty()

def _hexTile(acc, pt, tg, nm, theta, a):
    gap, h1, h0 = 0.93, 0.042, 0.004
    def at(du, dv, h):
        r = pt[0] + dv * tg[0]; y = pt[1] + dv * tg[1]; th = theta + du / max(pt[0], 0.2)
        return np.array(((r + h * nm[0]) * math.cos(th), y + h * nm[1], (r + h * nm[0]) * math.sin(th)))
    def normal(du):
        th = theta + du / max(pt[0], 0.2)
        return norm(np.array((nm[0] * math.cos(th), nm[1], nm[0] * math.sin(th))))
    nC = normal(0); c0 = acc.v(at(0, 0, h1), nC)
    corners = [(math.cos(math.radians(30 + 60 * c)) * a * gap, math.sin(math.radians(30 + 60 * c)) * a * gap) for c in range(6)]
    top = [acc.v(at(du * 0.96, dv * 0.96, h1), normal(du)) for du, dv in corners]
    for c in range(6): acc.tri(c0, top[c], top[(c + 1) % 6], nC)
    ring = []
    for du, dv in corners:
        side = norm(norm(at(du, dv, h1) - at(0, 0, h1)) * 0.8 + normal(du) * 0.6)
        ring.append((acc.v(at(du * 0.96, dv * 0.96, h1), side), acc.v(at(du, dv, h0), side)))
    for c in range(6):
        (i0, i0b), (i1, i1b) = ring[c], ring[(c + 1) % 6]
        mu = (corners[c][0] + corners[(c + 1) % 6][0]) / 2; mv = (corners[c][1] + corners[(c + 1) % 6][1]) / 2
        f = norm(at(mu, mv, h1) - at(0, 0, h1))
        acc.tri(i0, i0b, i1, f); acc.tri(i1, i0b, i1b, f)

def tiles(p, cover):
    prof = tileProfile(p)
    if len(prof) < 2: return []
    a = TILE_SIZE
    prof = [np.array(q, float) for q in prof]
    cum = [0.0]
    for i in range(1, len(prof)): cum.append(cum[-1] + np.linalg.norm(prof[i] - prof[i - 1]))
    total = cum[-1]; pitch = 1.5 * a; width = math.sqrt(3) * a
    s0 = prof[0][1] + cover.rowPhase
    kLo, kHi = int(math.floor(s0 / pitch)) - 1, int(math.ceil((s0 + total) / pitch)) + 1
    keep = tileKeepOut(p)
    centre, half = cover.azimuth, cover.arc / 2
    dark, fresh = _Acc(), _Acc()
    for k in range(kLo, kHi + 1):
        s = k * pitch + pitch / 2 - s0
        if s < 0 or s >= total: continue
        i = 0
        while i < len(prof) - 2 and cum[i + 1] < s: i += 1
        seg = prof[i + 1] - prof[i]; segL = max(cum[i + 1] - cum[i], 1e-5)
        pt = prof[i] + seg * ((s - cum[i]) / segL); tg = seg / segL; nm = np.array((tg[1], -tg[0]))
        if pt[0] <= 0.2: continue
        odd = 0.5 if k % 2 == 1 else 0.0
        dth = width / pt[0]; room = half - 0.5 * width / pt[0]
        if room < 0: continue
        for j in range(int(math.ceil(-room / dth - odd)), int(math.floor(room / dth - odd)) + 1):
            th = centre + (j + odd) * dth
            if any(pt[1] < ky and abs(math.remainder(th - kt, 2 * PI)) * pt[0] < kh + 0.5 * width for kt, kh, ky in keep): continue
            _hexTile(fresh if tileHash(k, j) < 0.12 else dark, pt, tg, nm, centre + (j + odd) * dth, a)
    return [("tiles", dark.mesh(), tileBlack), ("tilesFresh", fresh.mesh(), tileFresh)]

def flapOutline(p):
    S, L = max(p.diameter, 0.6), max(p.height, 1.0)
    return [(0.28, 0.0), (S, L * 0.12), (S, L * 0.80), (0.28, L)]

def _slab(acc, ol, thick):
    for side in (1.0, -1.0):
        ids = [acc.v((q[0], q[1], side * thick(q[0]) / 2), (0, 0, side)) for q in ol]
        for i in range(1, len(ol) - 1): acc.tri(ids[0], ids[i], ids[i + 1], (0, 0, side))
    cx = np.mean(np.array(ol), 0)
    for i in range(len(ol)):
        a, b = np.array(ol[i]), np.array(ol[(i + 1) % len(ol)]); e = b - a
        n = np.array((e[1], -e[0]))
        if np.dot(n, (a + b) / 2 - cx) < 0: n = -n
        n = norm(n); nn = (n[0], n[1], 0.0)
        ids = [acc.v((q[0], q[1], s * thick(q[0]) / 2), nn) for q in (a, b) for s in (1, -1)]
        acc.tri(ids[0], ids[1], ids[2], nn); acc.tri(ids[2], ids[1], ids[3], nn)

def flap(p, cover=None):
    L = max(p.height, 1.0); ol = flapOutline(p)
    tRoot, tTip = 0.24, 0.12
    thick = lambda x: tRoot + (tTip - tRoot) * clampf((x - ol[0][0]) / max(ol[1][0] - ol[0][0], 0.1), 0, 1)
    body = _Acc(); _slab(body, ol, thick)
    spine = add(empty(), cylinder(0.13, L * 0.96, 16), T((0.14, L / 2, 0)))
    y = 0.5
    while y < L - 0.4: spine = add(spine, box((0.24, 0.16, 0.2)), T((0.22, y, 0))); y += 1.4
    cover_m = add(empty(), box((0.1, L * 0.5, 0.7)), T((0.05, L * 0.5, 0)))
    out = [("flapBody", body.mesh(), stainless), ("flapSpine", spine, darkSteelM), ("mount", cover_m, stainless)]
    if cover is not None:
        a = TILE_SIZE; pitch = 1.5 * a; width = math.sqrt(3) * a; face = cover.flapFace
        olA = np.array(ol); cx = olA.mean(0)
        edges = []
        for i in range(len(ol)):
            p0, p1 = olA[i], olA[(i + 1) % len(ol)]; e = norm(p1 - p0); n = np.array((e[1], -e[0]))
            if np.dot(n, cx - p0) < 0: n = -n
            edges.append((p0, n))
        inside = lambda q: all(np.dot(q - p0, n) >= a * 0.95 for p0, n in edges)
        yMax, xMin, xMax = olA[:, 1].max(), olA[:, 0].min(), olA[:, 0].max()
        dark, fresh = _Acc(), _Acc()
        for k in range(int(math.floor(cover.rowPhase / pitch)) - 1, int(math.ceil((cover.rowPhase + yMax) / pitch)) + 2):
            yy = k * pitch + pitch / 2 - cover.rowPhase; odd = 0.5 if k % 2 == 1 else 0.0; j = 0
            while True:
                x = xMin + width * (j + 0.5 + odd)
                if x > xMax: break
                j += 1
                if not inside(np.array((x, yy))): continue
                acc = fresh if tileHash(k, j) < 0.12 else dark
                z0, z1 = face * (thick(x) / 2 + 0.004), face * (thick(x) / 2 + 0.042); n = np.array((0, 0, face), float)
                c0 = acc.v((x, yy, z1), n)
                cs = [np.array((x + math.cos(math.radians(30 + 60 * c)) * a * 0.93, yy + math.sin(math.radians(30 + 60 * c)) * a * 0.93, 0)) for c in range(6)]
                top = [acc.v((q[0], q[1], z1), n) for q in cs]
                for c in range(6): acc.tri(c0, top[c], top[(c + 1) % 6], n)
                ring = []
                for q in cs:
                    o = norm(np.array((q[0] - x, q[1] - yy, 0)) * 0.8 + n * 0.6)
                    ring.append((acc.v((q[0], q[1], z1), o), acc.v((q[0], q[1], z0), o)))
                for c in range(6):
                    (i0, i0b), (i1, i1b) = ring[c], ring[(c + 1) % 6]
                    mid = (cs[c] + cs[(c + 1) % 6]) / 2; f = norm(np.array((mid[0] - x, mid[1] - yy, 0)))
                    acc.tri(i0, i0b, i1, f); acc.tri(i1, i0b, i1b, f)
        out += [("flapTiles", dark.mesh(), tileBlack), ("flapTilesFresh", fresh.mesh(), tileFresh)]
    return out
