"""CPU preview of the REMADE engine flame (Dec 2026): a numpy port of Shaders/Plume.metal (plumeFragment mode 0 +
plumeCoreFragment) fed by ShockTrain (Physics/ShockTrain.swift) and Renderer.plumeUniforms.
Orthographic side view, ray-marched through the axisymmetric volume, then bloom + the game's tonemap (plume.py).
Not an in-game screenshot: no scene lighting, no temporal resolve, no ground pass.

Keep this file in step with Plume.metal and ShockTrain.swift: every block names what it mirrors.

The physics, in short:
  * Shock positions come from the nozzle: exit Mach Me (expansion ratio), exit/ambient pressure n = Pe/Pa.
    Over-expanded (n < 1): an oblique lip shock with the pressure jump 1/n leaves the lip at angle beta and meets the
    axis at x1 = (Re - rM)/tan(beta). When the turn it imposes is more than the flow behind it can turn back (von
    Neumann criterion) the crossing becomes a Mach disk of radius rM (strongly over-expanded RS-25 class at sea level).
    Under-expanded (n > 1): Lewis & Carlson Mach disk distance xM = 0.69 De Me sqrt(gamma n).
  * Cell spacing after the first: Tam's s = 1.1 Dj sqrt(Mj^2 - 1), shrinking downstream as the shear layer eats the core.
  * Visible cells end with the supersonic (potential) core: Lau, Lc = Dj (4.2 + 1.1 Mj^2), shorter for a hot jet.
  * What glows: gas re-heated behind the shocks (Mach disk = near chamber temperature) -> bright diamonds with a crisp
    front and a soft tail, dark gaps where the flow re-expands. Near-field band emission (methalox blue-violet,
    hydrolox faint blue), soot glow (kerolox, blackbody 2300 K -> 1500 K), afterburning in the mixing layer
    with the air (turbulent flame tongues, blackbody 1400-2100 K), then smoke. Thin air / vacuum: a Simons-type fan,
    density ~ (Re/d)^2 cos(theta)^(2/(gamma-1)), lit faintly by the Sun.
"""
import math
import numpy as np
import noise as nz
from plume import (smoothstep, mix, col3, areaRatio, supMach, pratio, machFromPR, prandtlMeyer, P0, ENGINES,
                   bell_radius, bell_mask, finish, background)

BASE, DET = nz.build()


def clamp(x, a, b):
    return min(max(x, a), b)


# ---------------------------------------------------------------- ShockTrain.swift
def shock_train(Me, g, pe, pa, re, pc, eps, sep=0.0):
    """Shock-cell geometry of the free jet (all lengths in metres, physical exit radius re)."""
    o = dict(n=pe / max(pa, 1e-6), x1=0.0, s=1.0, rM=0.0, Lc=0.0, mj=Me, rj=re, off=0.0)
    if pa < 1.0 or Me < 1.05:
        return o
    n = o['n']
    mj = max(machFromPR(pc / pa, g), 1.05) if pc > pa else 1.05
    rj = re * min(math.sqrt(areaRatio(mj, g) / eps), 6.0)
    sTam = 1.1 * 2 * rj * math.sqrt(mj * mj - 1)
    if n < 1:
        pmax = 1 + 2 * g / (g + 1) * (Me * Me - 1)                 # normal-shock pressure jump
        xi = min(1 / max(n, 1e-4), pmax)
        mn1 = math.sqrt((xi * (g + 1) + (g - 1)) / (2 * g))
        beta = math.asin(min(mn1 / Me, 1.0))
        # strongly over-expanded (n below ~0.5, RS-25 class at sea level): Mach reflection, a flat disk whose
        # radius grows with the over-expansion (~0.45 Re at n = 0.2); near design: a regular crossing (no disk)
        rM = re * clamp(1.35 * (0.55 - n), 0, 0.6)
        rM = max(rM, re * 0.45 * min(sep * 3, 1))                    # separated in the bell: disk right at the exit
        x1 = (re - rM) / max(math.tan(beta), 0.05)
        x1 *= 1 - 0.85 * min(sep * 3, 1)
        s = sTam
    else:
        x1w = re * math.sqrt(Me * Me - 1)                            # weak: lip Mach wave to the axis
        xM = 0.69 * 2 * re * Me * math.sqrt(g * n)                   # Lewis & Carlson
        k = float(smoothstep(1.2, 3.0, n))
        x1 = mix(x1w, xM, k)
        rM = re * clamp(0.2 * (math.sqrt(n) - 1.4), 0, 2.5)
        s = mix(sTam, 1.05 * xM, k)
    o.update(x1=x1, s=max(s, 0.6 * re), rM=rM, mj=mj, rj=rj,
             Lc=2 * rj * (4.2 + 1.1 * mj * mj) * 0.75,               # Lau, shortened for a hot jet
             off=clamp(abs(math.log(max(n, 1e-4))) / 0.7, 0, 1))
    return o


def cell_start(k, x1, s):
    """Position of diamond k (k = 0 first): x1 + sum of shrinking spacings."""
    # sum_{i<k} s (1 - 0.06 i) = s (k - 0.03 k (k - 1))
    return x1 + s * (k - 0.03 * k * (k - 1))


# ---------------------------------------------------------------- RaptorSim.computePlume (the parts this reads)
def plume_state(eng, pa, pcFrac=1.0, combustion=1.0, formation=1.0, flash=0.0, thr=1.0, mixture_k=0.0, sep=None):
    e = ENGINES[eng]
    g = e['g']; re = e['De'] / 2
    Me = supMach(e['eps'], g)
    pc = max(pcFrac * e['pc'] * 1e5, 1)
    pe = pc * pratio(Me, g)
    p = {}
    lp = math.log10(max(pa, 1e-6))
    p['vacuumness'] = clamp((3 - lp) / 5, 0, 1)
    mj = max(machFromPR(pc / pa, g), 1.05) if pa > 1 else 12
    p['jetRadius'] = re * min(math.sqrt(areaRatio(mj, g) / e['eps']), 6)
    p['boundaryAngle'] = prandtlMeyer(mj, g) - prandtlMeyer(Me, g)
    if sep is None:   # Kalt-Badal: separated when Pe < 0.667 (pc/pa)^-0.2 pa
        psep = 0.667 * max(pc / max(pa, 1), 1) ** -0.2 * pa if pa > 0 else 0
        sep = clamp(1 - pe / max(psep, 1e-6), 0, 1) * 0.8 if pe < psep else 0.0
    p['separation'] = sep
    p['exitMach'] = Me; p['gamma'] = g; p['eps'] = e['eps']; p['pc'] = pc
    p['afterburn'] = combustion * min(pa / P0, 1) ** 0.7
    p['brightness'] = combustion * (0.35 + 0.65 * pcFrac) * (1 - 0.65 * p['vacuumness'])
    st = shock_train(Me, g, pe, pa, re, pc, e['eps'], sep)
    airK = float(smoothstep(2.7, 4.3, lp))
    p['diamondStrength'] = combustion * (0.55 + 0.45 * st['off']) * airK
    p['formation'] = formation
    p['length'] = 2 * re * (22 + 30 * thr) * (1 + 0.6 * (1 - min(pa / P0, 1) ** 0.3)) * (1 + 3 * p['vacuumness'])
    p['exitPressure'] = pe
    p['ambientPressure'] = pa
    p['flash'] = flash
    p['fuelRich'] = combustion * max(-mixture_k, 0)
    p['engineRich'] = combustion * max(mixture_k, 0)
    p['shock'] = st
    return p


# ---------------------------------------------------------------- Renderer.plumeUniforms (new)
def uniforms(eng, pl, rich=0.0, copper=None, time=0.0):
    e = ENGINES[eng]
    re = e['De'] / 2
    st = pl['shock']
    vac = pl['vacuumness']
    n = pl['exitPressure'] / max(pl['ambientPressure'], 1e-3)
    A = float(smoothstep(0.3, 2.3, math.log10(max(n, 1))))           # 0 dense air … 1 fan (n ≳ 200)
    fuelRich = pl.get('fuelRich', 0.0)
    prop = list(e['prop'])
    U = dict(Re=re, Rj=max(st['rj'], 0.05), vac=vac, A=A, bright=pl['brightness'], after=pl['afterburn'],
             copper=pl.get('engineRich', 0.0) if copper is None else copper, time=time, flash=pl['flash'],
             L=pl['length'], rich=max(rich, 0.8 * fuelRich), kero=prop[0], hydro=prop[1],
             soot=max(prop[2], 0.85 * fuelRich), Lb=e['Lb'], rt=e['rt'], gamma=pl['gamma'],
             x1=st['x1'], s=st['s'], rM=st['rM'], Lc=max(st['Lc'], 4 * re), sep=pl['separation'],
             dstr=pl['diamondStrength'] * (1 - vac))
    # visible cells: the ones inside the supersonic core, all formed ones at start / shutdown
    cells = 0
    while cells < 8 and cell_start(cells, U['x1'], U['s']) < U['Lc']:
        cells += 1
    cells = max(cells, 1)
    cells = max(1, math.ceil(cells * clamp(pl['formation'], 0, 1)))
    U['cells'] = cells
    rBig = max(re, U['Rj'])
    U['zEnd'] = cell_start(cells - 1, U['x1'], U['s']) + min(0.6 * U['s'] * (1 - 0.06 * (cells - 1)), 6 * rBig)
    U['Rc'] = max(re, U['Rj'] * 1.4, U['rM']) * 1.08
    U['coreGain'] = (1 - vac) if U['dstr'] > 0.001 else 0.0
    return U


# ---------------------------------------------------------------- shared colour helpers (ShaderCommon / Plume.metal)
def blackbody(T):
    """Approximate sRGB-linear colour of a blackbody at T kelvin, normalised to max channel 1 (flame range 1000-4000)."""
    t = np.asarray(T, np.float32) / 1000.0
    r = np.ones_like(t)
    g = np.clip(-0.25 + 0.50 * t - 0.055 * t * t, 0, 1)
    b = np.clip(-0.52 + 0.38 * t - 0.022 * t * t, 0, 1)
    return np.stack([r, g * g, b * b], -1)                            # display-ish fit squared -> linear


def jet_boundary(z, U):
    """Plume.metal jetBoundary: inviscid jet edge Rb(z) and the visible edge (shear layer half added)."""
    Re0 = U['Re'] * (1 - 0.45 * min(U['sep'] * 2, 1))
    Rj, s = U['Rj'], U['s']
    under = Rj > Re0
    osc = np.cos(2 * math.pi * z / s) * np.exp(-z / ((0.9 if under else 2.5) * s))
    Rb = np.where(under, Re0 + (Rj - Re0) * (1 - osc) * 0.75, Rj + (Re0 - Rj) * osc) if np.ndim(z) else \
        (Re0 + (Rj - Re0) * (1 - osc) * 0.75 if under else Rj + (Re0 - Rj) * osc)
    return Rb


# ---------------------------------------------------------------- Plume.metal plumeFragment mode 0 (body layer)
def body(qx, qy, z, U):
    """Emission (...,3) and extinction (...) of the jet body at points q (axis = +z, exit plane z = 0)."""
    Re, vac, A = U['Re'], U['vac'], U['A']
    bright, after, rich, copper = U['bright'], U['after'], U['rich'], U['copper']
    kero, hydro, soot, time, flash = U['kero'], U['hydro'], U['soot'], U['time'], U['flash']
    s, Lc, L = max(U['s'], 0.3), U['Lc'], max(U['L'], 1.0)
    air = 1 - vac
    Aeff = max(A, vac)
    r = np.sqrt(qx * qx + qy * qy)
    e = np.zeros(z.shape + (3,), np.float32)
    sigma = np.zeros(z.shape, np.float32)

    if flash > 0.01:
        fl = np.exp(-(z * z * 1.2 + r * r * 5.0)) * (r < Re * 1.2)
        e += col3(1.0, 0.86, 0.78) * (fl * flash * 220.0)[..., None]
        # ignition / hard-start fireball: grows with the square of the flash (a hard start's spike is the big one)
        fb = np.exp(-((z - 1.2 * Re) ** 2 / (2.0 * Re) ** 2 + r * r / (1.6 * Re) ** 2))
        e += blackbody(2100.0) * (fb * flash * flash * 30.0)[..., None]

    zp = np.maximum(z, 0)
    # ---- column (dense air): jet edge + shear layer
    Rb = jet_boundary(zp, U)
    # shear layer full width: closes onto the axis at the end of the supersonic core, then spreads faster
    delta = 2.0 * U['Rj'] * np.minimum(zp, Lc) / Lc + 0.14 * np.maximum(zp - Lc, 0) + 0.05 * max(kero, rich) * zp
    Redge = np.maximum(Rb + 0.5 * delta, 0.05)
    Rin = np.maximum(Rb - 0.5 * delta, 0)                            # inviscid core radius (0 past Lc)
    # ---- thin air / vacuum: Simons-type fan from a point source just inside the exit
    zs = zp + 0.6 * Re
    d = np.sqrt(zs * zs + r * r)
    cth = zs / np.maximum(d, 1e-3)
    fanK = 2.0 / max(U['gamma'] - 1, 0.1)
    fanDens = (Re / np.maximum(d, Re)) ** 2 * np.maximum(cth, 0) ** fanK
    # turbulence: flow-aligned streaks convecting downstream + slow big lumps
    Rn = np.maximum(Redge, 0.4)
    tp = np.stack([qx / (1.1 * Rn), z / (5.0 * Rn) - time * 2.4, qy / (1.1 * Rn)], -1)
    w = nz.sample(DET, tp * np.array([2.6, 1.0, 2.6]) + np.array([0, time * 0.9, 0]))[..., 0] - 0.5
    nb = nz.sample(BASE, tp + np.stack([w * 0.3, np.zeros_like(w), w * 0.3], -1))
    turb = np.clip((nb[..., 0] - 0.30) * 1.9, 0, 1)                   # 0 gaps … 1 dense eddy
    lump = nb[..., 1]
    x = r / Redge + (turb - 0.5) * 0.22 * smoothstep(0.0, 2.0 * s, zp) + w * 0.12
    xin = Rin / Redge
    inCore = 1 - smoothstep(xin - 0.06, xin + 0.06, x)                # inviscid supersonic core
    layer = smoothstep(xin - 0.10, xin + 0.12, x) * (1 - smoothstep(0.82, 1.02, x))
    fadeCol = 1 - smoothstep(0.7 * L, L, zp)
    pre = (z >= 0)
    # cell temperature: hot just behind each diamond, cool where the flow re-expands (mirrors the core pass)
    zc = (zp - U['x1']) / s
    ph = zc - np.floor(zc)
    hot = np.where(zp > U['x1'], np.exp(-ph / 0.35), smoothstep(0.0, max(U['x1'], 0.1), zp) * 0.3)

    # 1. near-field gas band emission (in the supersonic core): methalox blue-violet, hydrolox faint blue,
    #    kerolox: covered by its soot glow below
    nearK = np.exp(-zp / (0.55 * Lc))
    cBand = mix(col3(0.30, 0.34, 1.0), col3(0.78, 0.55, 1.0), (hot * 0.6)[..., None])
    cBand = mix(cBand, col3(0.40, 0.55, 1.0), hydro)
    cBand = mix(cBand, col3(0.25, 1.0, 0.40), min(copper * 1.4, 1.0))
    gasK = (1.0 - 0.88 * hydro) * (1 - 0.9 * kero)
    cBand = mix(cBand, col3(0.62, 0.62, 0.95), A * 0.6)                # thinner, cooler gas higher up: paler
    gas = inCore * nearK * (0.45 + 0.55 * hot) * pre * (1 - Aeff) * (1 - 0.5 * A)
    e += cBand * (gas * 11.0 * gasK * bright * air)[..., None]
    # white-hot root: the gas leaving the exit plane, densest and hottest (first ~1.5 De)
    root = np.exp(-zp / (1.8 * Re)) * (1 - smoothstep(0.2, 1.0, r / np.maximum(Rb, 0.05))) * pre
    cRoot = mix(col3(0.80, 0.78, 1.0), col3(1.0, 0.85, 0.55), kero)
    cRoot = mix(cRoot, col3(1.0, 0.62, 0.32), rich)
    cRoot = mix(cRoot, col3(0.55, 1.0, 0.55), min(copper * 1.3, 1.0))
    cRoot = mix(cRoot, col3(0.70, 0.80, 1.0), hydro)
    e += cRoot * (root * 10.0 * bright * (1 - 0.7 * hydro) * (1 - 0.5 * vac))[..., None]

    # 2. soot glow (kerolox, fuel-rich): luminous core, blackbody cooling 2300 K -> 1500 K down the jet, opaque
    sootT = 2500 - 900 * smoothstep(0.0, 1.3 * Lc, zp) + 250 * hot * (zp < Lc)
    sootBody = (1 - smoothstep(0.55, 1.05, x)) * pre * fadeCol * (0.55 + 0.45 * turb)
    sootE = sootBody * soot * np.exp(-zp / (1.1 * Lc)) * air * (1 - Aeff)
    e += blackbody(sootT) * (sootE * (30.0 + 110.0 * np.exp(-zp / (0.3 * Lc))) * bright)[..., None]
    sigma += sootE * 1.6

    # 3. afterburning flame in the mixing layer and, past the core, across the whole jet: turbulent tongues
    #    with clear gaps (fuel-rich exhaust + air), blackbody 1400-2100 K by local heat
    onAB = smoothstep(mix(1.2, 0.2, max(kero, rich)) * s, mix(3.5, 1.5, max(kero, rich)) * s, zp) * after * air * (1 - A) * pre
    whole = smoothstep(0.7 * Lc, 1.2 * Lc, zp) * (1 - smoothstep(0.6, 1.02, x))
    abW = np.maximum(layer, whole) * fadeCol * np.exp(-np.maximum(zp - Lc, 0) / (0.7 * Lc))
    fp = np.stack([qx / (1.6 * Rn), z / (3.0 * Rn) - time * 3.2, qy / (1.6 * Rn)], -1)
    fb2 = nz.sample(BASE, fp + np.array([0, 0, time * 0.37]))[..., 0]
    fd = nz.sample(DET, fp * np.array([2.7, 2.2, 2.7]) + np.array([0, -time * 2.1, 0]))[..., 0]
    flame = np.clip((fb2 * 0.7 + fd * 0.4 - 0.58) * 4.0, 0, 1) * (0.4 + 1.2 * smoothstep(0.3, 0.7, lump))
    heat = np.clip(flame * 0.9 - 0.35 * smoothstep(0.8 * Lc, 2.2 * Lc, zp) + 0.2 * kero, 0, 1)
    Tfl = 1350 + 1000 * heat
    cFl = blackbody(Tfl)
    # methalox: much less soot, the burning CO / H2 reads salmon-pink; hydrolox: almost invisible
    cFl = mix(cFl, cFl * col3(1.0, 0.78, 0.86), (1 - kero) * (1 - hydro) * 0.6)
    cFl = mix(cFl, col3(0.30, 1.0, 0.35), min(copper * 1.2, 1.0))
    abGain = (0.30 + 0.75 * kero + 0.8 * rich) * (1 - 0.96 * hydro)
    abD = flame * flame * onAB * abW * abGain
    e += cFl * (abD * 26.0 * bright)[..., None]
    sigma += abD * (0.02 + 0.6 * soot)
    # smoke past the flame (kerolox, fuel-rich): grey-brown absorber, lit a little by daylight
    smoke = soot * air * (1 - A) * smoothstep(0.6 * Lc, 2.0 * Lc, zp) * (1 - smoothstep(0.7, 1.1, x)) * fadeCol * turb
    sigma += smoke * 0.5
    e += col3(0.32, 0.30, 0.28) * (smoke * 0.25)[..., None]

    # 4. thin air / vacuum fan: faint glow of the expanding gas, strongest at the nozzle, lit by the Sun
    cFan = mix(col3(0.45, 0.50, 1.0), col3(1.0, 0.55, 0.28), kero)
    cFan = mix(cFan, col3(0.55, 0.65, 1.0), hydro)
    Lvis = mix(L, min(L, 60.0 * Re), Aeff)
    fan = fanDens * Aeff * pre * (1 - smoothstep(0.75 * Lvis, Lvis, zp))
    e += cFan * (fan * 110.0 * bright * (1 - 0.8 * hydro))[..., None]
    e += col3(1.0, 0.98, 0.95) * (fan * 0.35 * (1 + 2 * kero))[..., None]   # sunlit condensate / soot (day)

    # 5. stagnation-free far haze
    sigma += (gas * 0.03 + layer * 0.02 * air) * pre
    return e, sigma


# ---------------------------------------------------------------- Plume.metal plumeCoreFragment (shock layer)
def diamond_colors(U):
    kero, hydro, rich, copper = U['kero'], U['hydro'], U['rich'], U['copper']
    # behind the Mach disk the gas is near chamber temperature again: white, tinted by what it burns
    cHot = mix(col3(1.0, 0.90, 0.92), col3(1.0, 0.86, 0.62), hydro)     # methalox pink-white, hydrolox warm white
    cHot = mix(cHot, col3(1.0, 0.88, 0.55), kero)
    cRim = mix(col3(0.55, 0.45, 1.0), col3(1.0, 0.55, 0.25), hydro)     # cooler edge: methalox violet, hydrolox orange
    cRim = mix(cRim, col3(1.0, 0.60, 0.20), kero)
    cHot = mix(cHot, col3(1.0, 0.70, 0.40), rich); cRim = mix(cRim, col3(1.0, 0.45, 0.15), rich)
    cHot = mix(cHot, col3(0.60, 1.0, 0.62), min(copper * 1.1, 1.0)); cRim = mix(cRim, col3(0.25, 1.0, 0.40), min(copper * 1.3, 1.0))
    return cHot, cRim


def shock_layer_volume(z, r, U):
    """Volumetric part of the shock layer: diamond lenses behind every crossing / Mach disk, faint shock sheets."""
    Re, x1, s, rM, dstr, time = U['Re'], U['x1'], max(U['s'], 0.3), U['rM'], U['dstr'], U['time']
    cHot, cRim = diamond_colors(U)
    out = np.zeros(z.shape + (3,), np.float32)
    Re0 = Re * (1 - 0.45 * min(U['sep'] * 2, 1))
    for k in range(U['cells']):
        zk = cell_start(k, x1, s)
        sk = s * (1 - 0.06 * k)
        decay = 0.80 ** k
        # breathing: each cell wobbles a little with the chamber and the shear-layer eddies
        zk = zk + (nz.vnoise2(np.array([time * (6.0 + 1.5 * k), k * 3.7]))[()] - 0.5) * (0.04 + 0.02 * k) * sk
        rDisk = rM * (0.85 ** k)
        rCore = max(jet_boundary(np.array(zk), U)[()] , Re0 * 0.5)
        wMax = max(rDisk * 1.08, 0.42 * rCore) + 0.05 * rCore
        ell = min(0.55 * sk, 3.2 * rCore)
        u = z - zk
        # rhombus: widens from the front (disk or point) at the reflected-shock angle to wMax at 0.3 ell,
        # closes to a point at ell (the expansion fans meeting on the axis)
        um = 0.30 * ell
        wid = np.where(u < um, rDisk + (wMax - rDisk) * np.clip(u / um, 0, 1) ** 0.75,
                       wMax * np.clip((ell - u) / (ell - um), 0, 1) ** 1.1)
        front = smoothstep(-0.012 * sk - 0.02, 0.0, u)                  # crisp shock front
        edgeW = 0.04 * rCore + 0.10 * wid
        inside = smoothstep(wid + 0.5 * edgeW, wid - edgeW, r) * front * (u < ell)
        glow = np.exp(-np.maximum(u, 0) / (0.42 * ell)) * (0.55 + 0.45 * smoothstep(wid, 0.0, r))
        dia = inside * glow * decay
        tint = smoothstep(0.2, 1.0, r / max(wMax, 1e-3))
        col = mix(cHot, cRim, tint[..., None])
        out += col * (dia * 240.0)[..., None]
        # the incident shock sheet: a thin cone from the jet edge into the crossing (faint, the "X" lines)
        up = np.maximum(-u, 0)
        upLen = max((rCore - rDisk), 0.05) / max(math.tan(math.atan((Re0 - rM) / max(x1, 1e-3))), 0.05)
        rs = rDisk + up * (rCore - rDisk) / max(upLen, 1e-3)
        th = 0.035 * rCore + 0.02
        sheet = np.exp(-((r - rs) / th) ** 2) * (u < 0) * (up < upLen) * (1 - up / max(upLen, 1e-3)) * decay
        out += cRim * (sheet * 22.0)[..., None]
    # supersonic core between the diamonds: faint, cool blue (methalox) / clear (hydrolox) / yellow (kerolox)
    return out * dstr


# ---------------------------------------------------------------- one engine, side view
def render_engine(eng, U, W=220, H=660, xhalf=4.0, ztop=-2.4, zbot=24.0, N=72, seed=0):
    rng = np.random.default_rng(seed)
    xs = (np.arange(W) + 0.5) / W * 2 * xhalf - xhalf
    zs = ztop + (np.arange(H) + 0.5) / H * (zbot - ztop)
    Rmax = 3.2 * xhalf
    ys = (np.arange(N) + 0.5) / N * 2 * Rmax - Rmax
    dy = 2 * Rmax / N
    img = np.zeros((H, W, 3), np.float32)
    T = np.ones((H, W), np.float32)
    rows = 24
    # shock layer: finer sampling across the thin core cylinder
    Nc = 40
    yc = (np.arange(Nc) + 0.5) / Nc * 2 * U['Rc'] - U['Rc']
    dyc = 2 * U['Rc'] / Nc
    for r0 in range(0, H, rows):
        zr = zs[r0:r0 + rows]
        h = len(zr)
        jit = (rng.random((h, W, 1)) - 0.5) * dy
        Z = np.broadcast_to(zr[:, None, None], (h, W, N)).astype(np.float32)
        X = np.broadcast_to(xs[None, :, None], (h, W, N)).astype(np.float32)
        Y = (np.broadcast_to(ys[None, None, :], (h, W, N)) + jit).astype(np.float32)
        e, sg = body(X, Y, Z, U)
        Tm = np.exp(-np.cumsum(sg * dy, axis=2))
        Tprev = np.concatenate([np.ones((h, W, 1), np.float32), Tm[..., :-1]], 2)
        acc = (e * Tprev[..., None] * dy).sum(2)
        if U['coreGain'] > 0:
            Zc = np.broadcast_to(zr[:, None, None], (h, W, Nc)).astype(np.float32)
            Xc = np.broadcast_to(xs[None, :, None], (h, W, Nc)).astype(np.float32)
            Yc = np.broadcast_to(yc[None, None, :], (h, W, Nc)).astype(np.float32)
            rc = np.sqrt(Xc * Xc + Yc * Yc)
            mk = (Zc >= -0.05) & (Zc <= U['zEnd'])
            if mk.any():
                ce = shock_layer_volume(Zc, rc, U) * mk[..., None]
                acc += ce.sum(2) * dyc * U['bright'] * U['coreGain']
        img[r0:r0 + h] = acc
        T[r0:r0 + h] = Tm[..., -1]
    # Mach disks (analytic plates; side view = edge-on: a thin line of length 2 rD, emission x chord / thickness)
    if U['coreGain'] > 0 and U['rM'] > 0.01:
        cHot, _ = diamond_colors(U)
        dz = zs[1] - zs[0]
        for k in range(U['cells']):
            zk = cell_start(k, U['x1'], U['s'])
            rD = U['rM'] * 0.85 ** k
            if zk > U['zEnd']:
                break
            iz = int((zk - ztop) / dz)
            if 0 <= iz < H:
                chord = 2 * np.sqrt(np.clip(rD * rD - xs * xs, 0, None))
                band = chord * 900.0 * U['dstr']  # Plume.metal: (57 / thick) x min(thick / |cos|, chord) * 0.80 ** k * U['bright'] * U['coreGain']
                # thickness ~ one pixel row in the preview (in game: path / |cos| through the slab, capped)
                img[iz] += cHot * band[:, None] / 1.0
    return img, T, xs, zs


def panel(eng, U, exposure=0.03, W=220, H=660, xhalf=4.0, ztop=-2.4, zbot=24.0, N=72, bg=None, seed=0):
    img, T, xs, zs = render_engine(eng, U, W, H, xhalf, ztop, zbot, N, seed)
    sky = background(H, W) if bg is None else bg
    hdr = sky * T[..., None] + img
    a, bc = bell_mask(dict(U, bright=U['bright']), xs, zs, gain=0.4 / exposure)
    hdr = hdr * (1 - a[..., None]) + bc * a[..., None]
    return finish(hdr.astype(np.float32), exposure)
