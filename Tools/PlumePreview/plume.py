"""CPU preview of the engine flame: a numpy port of Shaders/Plume.metal (plumeFragment mode 0 free jet +
shockCoreEmission / plumeCoreFragment) fed by a port of RaptorSim.computePlume and Renderer.plumeUniforms.
Orthographic side view, ray-marched through the axisymmetric volume, then bloom + the game's tonemap
(Post.metal tonemapSaturated). Not an in-game screenshot: no scene lighting, no temporal resolve, no ground pass.

Keep this file in step with Plume.metal: every block below names the shader block it mirrors."""
import math
import numpy as np
import noise as nz

BASE, DET = nz.build()


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def mix(a, b, t):
    return a + (b - a) * t


def col3(*c):
    return np.array(c, np.float32)


# ---------------------------------------------------------------- engine physics (RaptorSim.computePlume)
def areaRatio(m, g):
    t = (2 / (g + 1)) * (1 + (g - 1) / 2 * m * m)
    return (1 / m) * t ** ((g + 1) / (2 * (g - 1)))


def supMach(eps, g):
    lo, hi = 1.0001, 50.0
    for _ in range(80):
        mid = 0.5 * (lo + hi)
        if areaRatio(mid, g) > eps:
            hi = mid
        else:
            lo = mid
    return 0.5 * (lo + hi)


def pratio(m, g):
    return (1 + (g - 1) / 2 * m * m) ** (-g / (g - 1))


def machFromPR(r, g):
    return math.sqrt(2 / (g - 1) * (r ** ((g - 1) / g) - 1)) if r > 1 else 0.0


def prandtlMeyer(m, g):
    if m <= 1:
        return 0.0
    a = math.sqrt((g + 1) / (g - 1))
    return a * math.atan(math.sqrt((g - 1) / (g + 1) * (m * m - 1))) - math.atan(math.sqrt(m * m - 1))


P0 = 101_325.0

ENGINES = {
    # name: exit diameter, chamber bar, expansion ratio, gamma, bell length (drawn), throat r, propellant look
    'methalox': dict(De=1.33, pc=350, eps=34.34, g=1.2, Lb=1.54, rt=0.125, prop=(0, 0, 0)),
    'kerolox': dict(De=0.92, pc=97, eps=16, g=1.2, Lb=1.15, rt=0.13, prop=(1, 0, 0.55)),
    'hydrolox': dict(De=2.4, pc=206, eps=69, g=1.2, Lb=2.6, rt=0.14, prop=(0, 1, 0)),
}


def plume_state(eng, pa, pcFrac=1.0, combustion=1.0, formation=1.0, flash=0.0, thr=1.0, mixture_k=0.0):
    """RaptorSim.computePlume (+ the new fuelRich output). mixture_k: <0 fuel-rich (LOX starved), >0 engine-rich."""
    e = ENGINES[eng]
    g = e['g']; re = e['De'] / 2
    Me = supMach(e['eps'], g)
    pc = max(pcFrac * e['pc'] * 1e5, 1)
    pe = pc * pratio(Me, g)
    p = {}
    lp = math.log10(max(pa, 1e-6))
    p['vacuumness'] = min(max((3 - lp) / 5, 0), 1)
    mj = machFromPR(pc / pa, g) if pa > 1 else 12
    mj = max(mj, 1.05)
    ar = areaRatio(mj, g) / e['eps']
    p['jetRadius'] = re * min(math.sqrt(ar), 6)
    p['boundaryAngle'] = prandtlMeyer(mj, g) - prandtlMeyer(Me, g)
    p['shockSpacing'] = 1.22 * 2 * p['jetRadius'] * math.sqrt(mj * mj - 1) * 0.45
    ratio = pe / max(pa, 1e-3)
    off = min(max(abs(math.log(max(ratio, 1e-4))) / 0.7, 0), 1)
    p['diamondStrength'] = combustion * min(pa / 30000, 1) ** 0.6 * (0.4 + 0.6 * off)
    p['afterburn'] = combustion * min(pa / P0, 1) ** 0.7
    p['brightness'] = combustion * (0.35 + 0.65 * pcFrac) * (1 - 0.65 * p['vacuumness'])
    p['formation'] = formation
    p['length'] = 2 * re * (22 + 30 * thr) * (1 + 0.6 * (1 - min(pa / P0, 1) ** 0.3)) * (1 + 3 * p['vacuumness'])
    p['exitPressure'] = pe
    p['ambientPressure'] = pa
    p['flash'] = flash
    p['fuelRich'] = combustion * max(-mixture_k, 0)
    p['engineRich'] = combustion * max(mixture_k, 0)
    return p


# ---------------------------------------------------------------- Renderer.plumeUniforms (modes 0 and 2)
def uniforms(eng, pl, rich=0.0, copper=None, time=0.0):
    e = ENGINES[eng]
    re = e['De'] / 2
    U = {}
    rj = max(pl['jetRadius'], re)
    L = pl['length']
    vac = pl['vacuumness']
    peRatio = pl['exitPressure'] / max(pl['ambientPressure'], 1e-3)
    under = float(smoothstep(0.15, 2.0, math.log10(max(peRatio, 1))))
    soft = max(under, vac)
    # visual shock-cell spacing: the sea-level calibration (1–1.5 exit diameters) blended toward the physical
    # Prandtl–Pack spacing as the jet turns under-expanded, so the cells grow with the jet instead of stretching
    sSL = min(max(pl['shockSpacing'], 2 * re), 2 * re * 1.5)
    sPhys = min(max(pl['shockSpacing'], 2 * re), 2 * re * 12)
    sVis = mix(sSL, sPhys, soft)
    dstr = pl['diamondStrength'] * (1 - 0.6 * under) * (1 - vac)
    fuelRich = pl.get('fuelRich', 0.0)
    prop = list(e['prop'])
    soot = max(prop[2], 0.85 * fuelRich)
    U.update(Re=re, Rj=rj, s=sVis, dstr=dstr, vac=vac, bright=pl['brightness'], after=pl['afterburn'],
             copper=pl.get('engineRich', 0.0) if copper is None else copper, time=time, flash=pl['flash'], L=L,
             A=under, rich=max(rich, 0.8 * fuelRich), kero=prop[0], hydro=prop[1], soot=soot, Lb=e['Lb'], rt=e['rt'],
             spreadTan=math.tan(min(max(pl['boundaryAngle'], 0.05), 1.15)) * 0.85)
    U['coreGain'] = (1 - vac) * (1 - 0.75 * under)
    # mode 2: shock core capsule
    cellsFull = float(int(6 - 4 * soft + 0.5))
    cells = max(1.0, math.ceil(cellsFull * min(max(pl['formation'], 0), 1)))
    rjCore = min(rj, re * mix(1.15, 3.0, under))
    U['RjCore'] = rjCore
    U['Rc'] = max(re, rjCore) * 1.05
    U['zEnd'] = cells * sVis
    return U


# ---------------------------------------------------------------- Plume.metal plumeFragment, mode 0 (free jet)
DEBUG = None


def _dbg(name, v):
    if DEBUG is not None:
        DEBUG[name] = DEBUG.get(name, 0) + v


def sheath(qx, qy, z, U):
    """Emission (…,3) and extinction (…) of the free jet at points q (axis = +z, exit plane z = 0)."""
    Re, Rj, s, vac, A = U['Re'], U['Rj'], max(U['s'], 0.3), U['vac'], U['A']
    bright, after, rich, copper = U['bright'], U['after'], U['rich'], U['copper']
    kero, hydro, soot, time, L, flash = U['kero'], U['hydro'], U['soot'], U['time'], max(U['L'], 1.0), U['flash']
    air = 1 - vac
    Aeff = max(A, vac)
    Lthin = Re * (30 - 16 * vac)
    tanFan = 0.5 + 0.5 * A + 0.6 * vac
    Lc = mix(L, min(L, 2.75 * Lthin), Aeff)
    r = np.sqrt(qx * qx + qy * qy)
    e = np.zeros(z.shape + (3,), np.float32)
    sigma = np.zeros(z.shape, np.float32)

    if flash > 0.01:
        fl = np.exp(-(z * z * 1.2 + r * r * 5.0)) * (r < Re * 1.2)
        e += col3(1.0, 0.85, 1.0) * (fl * flash * 260.0)[..., None]
        # hard start: the over-pressure fireball balloons out of the bell
        fb = np.exp(-((z - 1.2 * Re) ** 2 / (2.5 * Re) ** 2 + r * r / (2.2 * Re) ** 2))
        e += col3(1.0, 0.62, 0.30) * (fb * flash * 40.0)[..., None]

    valid = (z >= 0) & (z <= min(Lc, 1e9))
    amp = (Re - Rj) * (1 - A) * (1 - A) * (0.45 if Rj > Re else 1.0)   # NEW: softer bulges once under-expanded
    Rb = Rj + amp * np.cos(2 * math.pi * z / s) * np.exp(-z / (2.5 * s * (1 - 0.6 * A)))
    zz = np.minimum(z, 20.0)
    grow = 0.045 * zz + 0.06 * np.maximum(z - 20.0, 0) + 0.15 * Re * smoothstep(0.5 * s, 3.0 * s, z)
    Rfan = Re + z * tanFan
    R = mix(Rb + grow, Rfan, Aeff)
    R = np.maximum(R, 0.05)
    farT = smoothstep(4.0 * s, 0.45 * L, z) * air
    Rn = np.maximum(R, 0.5)
    tp = np.stack([qx / (0.9 * Rn), z / (7.0 * Rn) - time * 2.2, qy / (0.9 * Rn)], -1)
    w = nz.sample(DET, tp * np.array([2.3, 1.0, 2.3]) + np.array([0, time * 0.9, 0]))[..., 0] - 0.5
    nb = nz.sample(BASE, tp + np.stack([w * 0.25, np.zeros_like(w), w * 0.25], -1))
    streak = np.clip((nb[..., 0] - 0.38) * 2.2, 0, 1)
    rag = 1 - 0.75 * Aeff
    x = r / R + ((streak - 0.5) * (0.08 + 0.45 * smoothstep(0.5 * s, 6.0 * s, z)) + w * 0.15 * farT) * rag
    inside = valid & (x < 1.2)
    bodySL = smoothstep(0.95, 0.25, x)
    bodySoft = np.exp(-2.4 * x * x) * smoothstep(1.2, 0.85, x)
    body = mix(bodySL, bodySoft, Aeff)
    sh = (x - 0.74) / 0.20
    shell = np.exp(-sh * sh) * (1 - 0.8 * Aeff)
    fadeSL = np.exp(-z / (0.55 * L))
    fadeThin = np.exp(-z / (0.55 * Lthin))
    fade = mix(fadeSL, fadeThin, Aeff) * (1 - smoothstep(0.75 * Lc, Lc, z))
    lipIn = smoothstep(-0.05, mix(0.6 * s, 0.5 * Re, Aeff), z)
    streakD = mix(0.08 + 2.2 * streak * streak, 0.55 + 0.5 * streak, Aeff)
    dens = (0.45 * body + 0.9 * shell) * streakD * fade * lipIn * mix(1.0, 0.35, A)
    zc = z / s
    c = mix(col3(0.45, 0.35, 1.0), col3(1.0, 0.18, 0.70), smoothstep(0.2, 1.5, zc)[..., None])
    c = mix(c, col3(1.0, 0.30, 0.65), smoothstep(2.0, 6.0, zc)[..., None])
    c = mix(c, col3(1.0, 0.60, 0.80), smoothstep(0.22 * L, 0.70 * L, z)[..., None])
    c = mix(c, col3(0.62, 0.32, 1.0), (smoothstep(0.75, 1.20, x) * 0.5)[..., None])
    c = mix(c, col3(0.38, 0.40, 1.0), (smoothstep(0.55, 0.30, nb[..., 1]) * 0.5 * (1 - smoothstep(0.2 * L, 0.6 * L, z)))[..., None])
    c = mix(c, col3(1.0, 0.45, 0.15), rich)
    # NEW: copper burning (engine-rich): saturated green, strongest in the streaks
    c = mix(c, col3(0.25, 1.0, 0.40), (min(copper * 1.4, 1.0) * (0.55 + 0.45 * streak))[..., None])
    c = mix(c, col3(0.60, 0.72, 1.0), 0.8 * float(smoothstep(0.2, 0.8, Aeff)))
    cK = mix(col3(1.0, 0.82, 0.40), col3(1.0, 0.52, 0.16), smoothstep(0.15 * L, 0.6 * L, z)[..., None])
    cK = mix(cK, col3(0.45, 0.22, 0.10), (soot * smoothstep(0.70, 1.10, x) * air)[..., None])
    cK = mix(cK, col3(1.0, 0.70, 0.40), 0.5 * Aeff)
    c = mix(c, cK, kero)
    c = mix(c, mix(col3(0.78, 0.86, 1.0), col3(0.92, 0.95, 1.0), smoothstep(0.2, 1.0, x)[..., None]), hydro)
    propGain = (1 + 0.6 * kero) * (1 - 0.9 * hydro) * (1 + 0.8 * copper)
    spreadSL = np.clip(2.0 * Rj / R, 0.25, 1.0)
    kArea = np.maximum(np.clip(1.3 * Re / R, 0, 1) ** 1.2, 0.002)
    spread = mix(spreadSL, 0.45 * kArea, Aeff)
    m = inside.astype(np.float32)
    # NEW: past the first shock cells in air the glowing sheath hands over to the burning mixing layer (below):
    # the coloured gas column thins out so the flame tongues, with clear gaps between them, carry the light
    handK = after * air * (1 - A) * smoothstep(mix(2.5, 1.0, max(kero, rich)) * s, mix(6.0, 3.5, max(kero, rich)) * s, z)
    dens = dens * (1 - 0.72 * handK)
    e += c * (dens * 11.0 * bright * spread * air * propGain * m)[..., None]
    _dbg('body', c * (dens * 11.0 * bright * spread * air * propGain * m)[..., None])
    sigma += dens * 0.05 * air * (1 - 0.8 * A) * (1 - hydro) * m
    sigma += dens * soot * (0.35 + 1.4 * smoothstep(0.6, 1.1, x)) * air * (1 - 0.7 * A) * m

    # NEW: white-hot root. The gas leaving the exit plane is at its hottest and densest: a bright, slightly
    # pinched glow filling the first ~1.5 exit diameters (it is what makes the flame read as hot at the nozzle).
    root = np.exp(-z / (2.6 * Re)) * smoothstep(1.0, 0.15, r / np.maximum(mix(Rb, Rfan, Aeff), 0.05)) * (z >= 0)
    cRoot = mix(col3(1.0, 0.86, 1.0), col3(1.0, 0.80, 0.52), kero)
    cRoot = mix(cRoot, col3(1.0, 0.62, 0.32), rich)
    cRoot = mix(cRoot, col3(0.55, 1.0, 0.55), min(copper * 1.3, 1.0))
    cRoot = mix(cRoot, col3(0.80, 0.88, 1.0), hydro)
    _dbg('root', cRoot * (root * 9.0 * bright * (1 - 0.75 * hydro) * (1 - 0.6 * vac))[..., None])
    e += cRoot * (root * 9.0 * bright * (1 - 0.75 * hydro) * (1 - 0.6 * vac))[..., None]

    # NEW (stronger, earlier, temperature-coloured) afterburning flame: the fuel-rich exhaust meets the air in the
    # mixing layer and burns in ragged, fast-moving tongues; each tongue has a hot centre and a cooler deep-orange
    # edge (blackbody ramp), so the flame reads as burning gas, not a coloured fog. Kerolox strongest, methalox
    # salmon-orange, hydrolox faint; none in thin air.
    # methalox keeps its clear violet jet and bright diamonds for the first few cells and catches fire further
    # down; kerolox and fuel-rich exhaust burn almost from the lip
    early = max(kero, rich)
    onAB = smoothstep(mix(2.5, 0.8, early), mix(6.0, 3.0, early), z / s) * (1 - smoothstep(0.6 * Lc, Lc, z))
    ringAB = smoothstep(0.10, 0.60, x) * (1 - smoothstep(1.05, 1.30, x))
    abK = after * air * (1 - A) * onAB * ringAB * m
    Rl = np.maximum(R, 0.5) * 1.6
    fp = np.stack([qx / Rl, z / (2.2 * Rl) - time * 3.4, qy / Rl], -1)
    fb = nz.sample(BASE, fp + np.array([0, 0, time * 0.37]))
    fd = nz.sample(DET, fp * np.array([2.7, 2.2, 2.7]) + np.array([0, -time * 2.1, 0]))[..., 0]
    # large slow eddies (billows) modulate the tongues: the flame breathes in lumps, not as an even fog
    big = nz.sample(BASE, fp * np.array([0.35, 0.30, 0.35]) + np.array([0.31, -time * 0.55, 0.17]))[..., 1]
    flame = np.clip((fb[..., 0] * 0.75 + fd * 0.35 - 0.58) * 6.0, 0, 1) * (0.35 + 1.3 * smoothstep(0.30, 0.70, big))
    heat = np.clip(flame * 0.80 - 0.40 * smoothstep(0.3 * L, 0.9 * L, z) + 0.15 * kero, 0, 1)
    cFl = mix(col3(0.70, 0.12, 0.02), col3(1.0, 0.42, 0.08), heat[..., None])
    cFl = mix(cFl, col3(1.0, 0.72, 0.30), (heat * heat)[..., None])
    cFl = mix(cFl, col3(1.0, 0.92, 0.75), (np.maximum(heat - 0.8, 0) * 1.5)[..., None])
    cFl = mix(cFl, col3(0.30, 1.0, 0.35), min(copper * 1.2, 1.0))
    abGain = (1 - 0.98 * hydro) * (0.75 + 0.9 * kero + 0.8 * rich)
    abD = flame * flame * abK * abGain
    e += cFl * (abD * 34.0 * bright * spread)[..., None]
    _dbg("flame", cFl * (abD * 34.0 * bright * spread)[..., None])
    sigma += abD * (0.03 + 0.5 * soot)

    az = np.arctan2(qx, qy)
    ripple = 0.5 + 0.5 * np.sin(az * 16.0 + z * 5.0 + 6.0 * w)
    ls = (r / R - 0.93) / 0.09
    lip = np.exp(-ls * ls) * np.exp(-z / (2.2 * Re)) * (0.35 + 0.65 * ripple ** 3) * air * (1 - A) * m
    cLip = mix(col3(0.35, 0.45, 1.0), col3(1.0, 0.5, 0.2), rich)
    cLip = mix(cLip, col3(1.0, 0.62, 0.25), kero)
    cLip = mix(cLip, col3(0.30, 1.0, 0.40), min(copper * 1.3, 1.0))
    e += cLip * (lip * 8.0 * bright * (1 - 0.7 * hydro))[..., None]
    vplume = body * vac * fade * kArea * m
    e += mix(col3(0.42, 0.60, 1.0), col3(1.0, 0.66, 0.36), kero) * (vplume * 0.9 * bright * (1 - 0.5 * hydro))[..., None]
    return e, sigma


# ---------------------------------------------------------------- Plume.metal shockCoreEmission (mode 2)
def core(z, r, U):
    s, Rj, dstr = max(U['s'], 0.3), U['RjCore'], U['dstr']
    rich, copper, time, kero, hydro = U['rich'], U['copper'], U['time'], U['kero'], U['hydro']
    soft = max(U['A'], U['vac'])
    Re = U['Re']
    zc0 = z / s
    k0 = np.floor(zc0)
    wob = (nz.vnoise2(np.stack([time * (6.0 + 1.5 * k0), k0 * 3.7], -1)) - 0.5) * (0.05 + 0.025 * k0) * (1 - 0.6 * soft)
    zc = zc0 + wob
    k = np.floor(zc)
    uu = zc - k
    decay = mix(0.74, 0.5, soft) ** k
    # NEW: under-expanded jets: the first cell is a barrel that already starts open at the lip (no point apex) and
    # every diamond is as wide as the jet it sits in (RjCore grows with the jet), so higher up the cells grow
    # into big soft lenses inside the bloom instead of stretching into thin needles
    a0 = mix(0.10, -0.30, soft)
    up, a1 = 0.64, 0.93
    prof = np.where(uu < up, (uu - a0) / (up - a0), (a1 - uu) / (a1 - up))
    prof = np.clip(prof, 0, 1)
    wD = Rj * np.where(k < 0.5, 0.40, 0.34) * mix(1.0, 1.35, soft) * (1 + 0.06 * k)
    rD = wD * prof ** 0.8
    edge = 0.018 + 0.12 * rD + 0.5 * soft * rD
    dia = smoothstep(rD + 0.5 * edge, rD - edge, r) * (prof > 1e-3) * (0.30 + 0.70 * prof)
    dd = (uu - up) / (0.045 * (1 + 2 * soft))
    disk = np.exp(-dd * dd) * smoothstep(wD * 1.05, wD * 0.6, r)
    shimmer = 0.78 + 0.44 * nz.vnoise2(np.stack([np.full_like(k, time * 21.0), k * 5.3 + 1.7], -1))
    dia = (dia + 0.8 * disk) * decay * (1 - 0.5 * soft) * shimmer
    rc = Rj * (0.60 + 0.20 * np.cos(2 * math.pi * (uu - up)))
    # NEW: in thin air the supersonic core is a short bright cone at the nozzle (≈4 exit diameters), not a column
    # that grows with the cell spacing: it no longer stretches into a long breathing blue string higher up
    rcThin = Re * 0.85 * np.maximum(1 - z / (8.0 * Re), 0)
    rc = np.maximum(mix(rc, rcThin, soft), 0.02)
    zDec = mix(2.4 * s, 3.0 * Re, soft)
    flick = 0.82 + 0.36 * nz.vnoise2(np.stack([z * 1.6 / s - time * 36.0, time * 4.0 + k * 0.7], -1))
    corev = smoothstep(rc, rc * 0.45, r) * np.exp(-z / zDec) * (1 + 1.5 * np.exp(-z / (0.45 * s))) * flick
    cCore = mix(col3(0.06, 0.32, 1.0), col3(1.0, 0.45, 0.12), rich)
    cDia = mix(col3(0.62, 0.80, 1.0), col3(0.20, 0.45, 1.0), smoothstep(0.25, 1.0, r / np.maximum(wD, 1e-3))[..., None])
    # NEW: shock-heated gas behind each Mach disk glows white-hot at its centre
    cDia = mix(cDia, col3(1.0, 0.94, 1.0), (smoothstep(0.5, 0.0, r / np.maximum(wD, 1e-3)) * 0.6)[..., None])
    cDia = mix(cDia, col3(1.0, 0.75, 0.45), rich)
    cCore = mix(cCore, col3(0.25, 1.0, 0.45), min(copper * 1.3, 1.0))
    cDia = mix(cDia, col3(0.55, 1.0, 0.60), min(copper * 1.1, 1.0))
    cCore = mix(mix(cCore, col3(1.0, 0.62, 0.20), kero), col3(0.55, 0.70, 1.0), hydro)
    cDia = mix(mix(cDia, col3(1.0, 0.85, 0.55), kero), col3(0.85, 0.92, 1.0), hydro)
    coreK = (1 - 0.6 * hydro) * (1 + 0.8 * copper)
    diaK = (1.5 - kero) * (1 + 0.3 * hydro)
    return cCore * (corev * 16.0 * coreK)[..., None] + cDia * (dia * dstr * 80.0 * diaK)[..., None]


# ---------------------------------------------------------------- one engine, side view
def bell_radius(d, Lb, rt, re):
    t = np.clip(d / Lb, 0, 1)
    return rt + (re - rt) * (1 - (1 - t) ** 2.2)


def render_engine(eng, U, W=220, H=660, xhalf=4.0, ztop=-2.4, zbot=24.0, N=72, seed=0):
    """HDR image (H, W, 3) of one engine seen from the side, exit plane at z = 0, flame downwards."""
    rng = np.random.default_rng(seed)
    xs = (np.arange(W) + 0.5) / W * 2 * xhalf - xhalf
    zs = ztop + (np.arange(H) + 0.5) / H * (zbot - ztop)
    Rmax = min(max(U['Re'], U['Rj']) * 4.0 + 0.2 * min(U['L'], zbot), 3.2 * xhalf)
    ys = (np.arange(N) + 0.5) / N * 2 * Rmax - Rmax
    dy = 2 * Rmax / N
    img = np.zeros((H, W, 3), np.float32)
    T = np.ones((H, W), np.float32)
    rows = 24
    for r0 in range(0, H, rows):
        zr = zs[r0:r0 + rows]
        h = len(zr)
        jit = (rng.random((h, W, 1)) - 0.5) * dy
        Z = np.broadcast_to(zr[:, None, None], (h, W, N)).astype(np.float32)
        X = np.broadcast_to(xs[None, :, None], (h, W, N)).astype(np.float32)
        Y = (np.broadcast_to(ys[None, None, :], (h, W, N)) + jit).astype(np.float32)
        e, sg = sheath(X, Y, Z, U)
        # front-to-back along +Y (the camera looks along +Y)
        Tm = np.exp(-np.cumsum(sg * dy, axis=2))
        Tprev = np.concatenate([np.ones((h, W, 1), np.float32), Tm[..., :-1]], 2)
        acc = (e * Tprev[..., None] * dy).sum(2)
        # additive core capsule
        r = np.sqrt(X * X + Y * Y)
        mk = (r < U['Rc']) & (Z >= 0) & (Z <= U['zEnd'])
        if U['coreGain'] > 0 and mk.any():
            ce = np.zeros(Z.shape + (3,), np.float32)
            ce[mk] = core(Z[mk], r[mk], U)
            acc += ce.sum(2) * dy * U['bright'] * U['coreGain']
        img[r0:r0 + h] = acc
        T[r0:r0 + h] = Tm[..., -1]
    return img, T, xs, zs


def bell_mask(U, xs, zs, engine_top=-3.1, gain=1.0):
    """Opaque nozzle silhouette and its shading (side view): returns alpha (H, W) and colour (H, W, 3)."""
    Lb, rt, Re = U['Lb'], U['rt'], U['Re']
    Zg, Xg = np.meshgrid(zs, xs, indexing='ij')
    d = Zg + Lb
    rb = np.where(d >= 0, bell_radius(d, Lb, rt, Re) * 1.02 + 0.02, rt * 1.6 + 0.12 * np.clip(-d, 0, 1))
    top = -Lb + engine_top
    inside = (np.abs(Xg) < rb) & (Zg < 0) & (Zg > top)
    nx = np.clip(Xg / np.maximum(rb, 1e-3), -1, 1)
    shade = 0.10 + 0.30 * np.clip(0.6 - 0.8 * nx, 0, 1) * np.sqrt(np.clip(1 - nx * nx, 0, 1))
    base = np.stack([shade * 1.0, shade * 0.97, shade * 0.95], -1)
    # plume light on the lower bell (lit from the flame below)
    lit = np.exp(np.clip(Zg, -50, 0) / 0.6)[..., None] * col3(1.0, 0.65, 0.55) * 0.9
    return inside.astype(np.float32), (base + lit * U['bright']) * gain


# ---------------------------------------------------------------- post (bloom + Post.metal tonemapSaturated)
def blur(img, rad):
    if rad < 1:
        return img
    k = int(rad)
    out = img
    for _ in range(3):
        c = np.cumsum(np.pad(out, ((k + 1, k), (0, 0), (0, 0)), mode='edge'), 0)
        out = (c[2 * k + 1:] - c[:-2 * k - 1]) / (2 * k + 1)
        c = np.cumsum(np.pad(out, ((0, 0), (k + 1, k), (0, 0)), mode='edge'), 1)
        out = (c[:, 2 * k + 1:] - c[:, :-2 * k - 1]) / (2 * k + 1)
    return out


def acesFitted(v):
    inM = np.array([[0.59719, 0.35458, 0.04823], [0.07600, 0.90834, 0.01566], [0.02840, 0.13383, 0.83777]])
    outM = np.array([[1.60475, -0.53108, -0.07367], [-0.10208, 1.10813, -0.00605], [-0.00327, -0.07276, 1.07602]])
    v = v @ inM.T
    a = v * (v + 0.0245786) - 0.000090537
    b = v * (0.983729 * v + 0.4329510) + 0.238081
    return np.clip((a / b) @ outM.T, 0, 1)


def acesCurve(x):
    return np.clip((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0, 1)


def tonemap(v, keep=1.0):
    a = acesFitted(v)
    m = v.max(-1)
    n = v.min(-1)
    sat = np.where(m > 1e-5, (m - n) / np.maximum(m, 1e-5), 0)
    hcol = v * (acesCurve(m) / np.maximum(m, 1e-5))[..., None]
    hcol = mix(hcol, acesCurve(m)[..., None] * np.ones(3), (smoothstep(6.0, 40.0, m) * 0.5)[..., None])
    w = keep * smoothstep(0.45, 0.85, sat)
    out = mix(a, hcol, w[..., None])
    lo = out * 12.92
    hi = 1.055 * np.power(np.maximum(out, 0), 1 / 2.4) - 0.055
    return np.where(out <= 0.0031308, lo, hi)


def finish(hdr, exposure, bloom=0.08):
    b = 0
    for rad, wgt in ((2, 0.5), (6, 0.3), (16, 0.2)):
        b = b + blur(hdr, rad) * wgt
    h = hdr + b * bloom * 4
    return tonemap(h * exposure * 0.9)


def background(H, W, top=(0.010, 0.014, 0.030), bottom=(0.030, 0.026, 0.040)):
    t = np.linspace(0, 1, H)[:, None, None]
    return (np.array(top) * (1 - t) + np.array(bottom) * t) * np.ones((1, W, 1))


def panel(eng, U, exposure=0.16, W=220, H=660, xhalf=4.0, ztop=-2.4, zbot=24.0, N=72, bg=None, seed=0):
    img, T, xs, zs = render_engine(eng, U, W, H, xhalf, ztop, zbot, N, seed)
    sky = background(H, W) if bg is None else bg
    hdr = sky * T[..., None] + img
    a, bc = bell_mask(U, xs, zs, gain=0.4 / exposure)
    hdr = hdr * (1 - a[..., None]) + bc * a[..., None]
    return finish(hdr.astype(np.float32), exposure)
