#!/usr/bin/env python3
"""Python mirror of SpaceGame/Physics/Orbit (CelestialBody.swift, OrbitalElements.swift, SOI.swift,
ManeuverPlanner.swift): bodies + Moon ephemeris, gravity (point mass + J2), orbital elements for every conic type,
Kepler (elliptic / hyperbolic / universal-variable propagation), patched-conic SOI and encounter prediction, burn
goals and the maneuver planners. Same constants, same formulas, same order of operations. Pure Python 3.

    python3 orbit_model.py        # the analytic checks of tools/tsr_harness/orbit_tests.swift (same lines)

tsr_model.py imports the gravity / SOI pieces from here (the ascent mirror).
Known, deliberate difference: the Moon SOI crossing check integrates with RK4 at 10 s (the Swift harness runs the
sim's own 50 Hz semi-implicit Euler: 30 M steps, too slow in Python); it prints its own line.
"""
import math

def add(a, b): return (a[0] + b[0], a[1] + b[1], a[2] + b[2])
def sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def mul(a, s): return (a[0] * s, a[1] * s, a[2] * s)
def dot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
def cross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def length(a): return math.sqrt(dot(a, a))
def norm(a):
    l = length(a)
    return (a[0] / l, a[1] / l, a[2] / l)
def clampd(x, a, b): return min(max(x, a), b)
ZERO = (0.0, 0.0, 0.0)
TWO_PI = 2 * math.pi

# ------------------------------------------------------------------------------------------------- bodies (CelestialBody)
MU_E = 398600.4418e9
R_E = 6_371_000.0
W_E = 7.2921159e-5
J2_E = 1.08262668e-3
J2_RE = 6_378_137.0
ATM_TOP_E = 140_000.0
MU_M = 4.9048695e12
R_M = 1_737_400.0
M_E = 5.9722e24
M_M = 7.342e22

MOON_A = 384_400_000.0
MOON_E = 0.0549
MOON_I = 28.58 * math.pi / 180
MOON_NODE = 270.0 * math.pi / 180
MOON_ARGP = 318.15 * math.pi / 180
MOON_M0 = 135.0 * math.pi / 180
MOON_MU = MU_E + MU_M
MOON_N = math.sqrt(MOON_MU / (MOON_A * MOON_A * MOON_A))
SOI_M = MOON_A * (M_M / M_E) ** 0.4

BODIES = {"earth": dict(name="Earth", mu=MU_E, radius=R_E, j2=J2_E, j2r=J2_RE, atm=ATM_TOP_E, soi=float("inf")),
          "moon": dict(name="Moon", mu=MU_M, radius=R_M, j2=0.0, j2r=R_M, atm=0.0, soi=SOI_M)}

def _moon_basis():
    cO, sO = math.cos(MOON_NODE), math.sin(MOON_NODE)
    cw, sw = math.cos(MOON_ARGP), math.sin(MOON_ARGP)
    ci, si = math.cos(MOON_I), math.sin(MOON_I)
    p = (cO * cw - sO * sw * ci, sO * cw + cO * sw * ci, sw * si)
    q = (-cO * sw - sO * cw * ci, -sO * sw + cO * cw * ci, cw * si)
    return p, q
MOON_P, MOON_Q = _moon_basis()
MOON_NORMAL = cross(MOON_P, MOON_Q)

def moon_state(t):
    e, a = MOON_E, MOON_A
    m = math.fmod(MOON_M0 + MOON_N * t, TWO_PI)
    if m < 0: m += TWO_PI
    E = eccentric_anomaly(m, e)
    cE, sE = math.cos(E), math.sin(E)
    b = math.sqrt(1 - e * e)
    xp = a * (cE - e); yp = a * b * sE
    r = a * (1 - e * cE)
    k = math.sqrt(MOON_MU * a) / r
    vx = -k * sE; vy = k * b * cE
    return add(mul(MOON_P, xp), mul(MOON_Q, yp)), add(mul(MOON_P, vx), mul(MOON_Q, vy))

def moon_accel(pos):
    r = length(pos)
    return mul(pos, -MOON_MU / (r * r * r))

J2_ENABLED = True

def j2_accel(p, mu, j2, re):
    r2 = dot(p, p); r = math.sqrt(r2); r5 = r2 * r2 * r
    k = 1.5 * j2 * mu * re * re / r5
    zz = 5 * p[2] * p[2] / r2
    return (k * p[0] * (zz - 1), k * p[1] * (zz - 1), k * p[2] * (zz - 3))

def gravity(rel, body, j2=J2_ENABLED):
    b = BODIES[body]
    r2 = dot(rel, rel); r = math.sqrt(r2); R = b["radius"]
    if r < R: return mul(rel, -b["mu"] / (R * R * R))
    a = mul(rel, -b["mu"] / (r2 * r))
    if j2 and b["j2"] != 0: a = add(a, j2_accel(rel, b["mu"], b["j2"], b["j2r"]))
    return a

def gravity_force_earth(p, m, j2=J2_ENABLED):
    """FlightSim.gravityForce for an Earth-referenced body above the surface (the original expression + J2)."""
    rr = length(p)
    F = mul(p, -MU_E * m / rr ** 3)
    if j2: F = add(F, mul(j2_accel(p, MU_E, J2_E, J2_RE), m))
    return F

# ------------------------------------------------------------------------------------------------- Kepler
def eccentric_anomaly(m, e):
    E = m + 0.85 * e * (1 if math.sin(m) >= 0 else -1)
    for _ in range(30):
        f = E - e * math.sin(E) - m
        fp = 1 - e * math.cos(E)
        d = f / max(fp, 1e-12)
        E -= d
        if abs(d) < 1e-14: break
    return E

def stumpff(psi):
    if psi > 1e-6:
        sp = math.sqrt(psi); return (1 - math.cos(sp)) / psi, (sp - math.sin(sp)) / (sp * psi)
    if psi < -1e-6:
        sp = math.sqrt(-psi); return (math.cosh(sp) - 1) / (-psi), (math.sinh(sp) - sp) / (sp * (-psi))
    return 0.5 - psi / 24 + psi * psi / 720, 1.0 / 6 - psi / 120 + psi * psi / 5040

def _round_half_away(x):
    """Swift's Double.rounded() (half away from zero)."""
    return math.floor(x + 0.5) if x >= 0 else -math.floor(-x + 0.5)

def propagate(r0, v0, dt, mu):
    if dt == 0: return r0, v0
    rm = length(r0)
    if rm <= 1: return r0, v0
    v2 = dot(v0, v0); sqmu = math.sqrt(mu); rdv = dot(r0, v0)
    alpha = 2 / rm - v2 / mu
    if alpha > 1e-15:
        period = TWO_PI / math.sqrt(mu * alpha ** 3)
        if abs(dt) > period / 2: dt -= period * _round_half_away(dt / period)
        if dt == 0: return r0, v0
    if alpha > 1e-12:
        x = sqmu * dt * alpha
    elif alpha < -1e-12:
        a = 1 / alpha; sgn = 1.0 if dt >= 0 else -1.0
        num = -2 * mu * alpha * dt
        den = rdv + sgn * math.sqrt(-mu * a) * (1 - rm * alpha)
        arg = num / den if abs(den) > 1e-30 else 1.0
        x = sgn * math.sqrt(-a) * math.log(max(abs(arg), 1e-30))
    else:
        x = sqmu * dt / rm
    ok = False; r = rm
    for _ in range(80):
        x2 = x * x; psi = x2 * alpha
        c, s = stumpff(psi)
        tof = (rdv / sqmu * x2 * c + (1 - rm * alpha) * x2 * x * s + rm * x) / sqmu
        r = x2 * c + rdv / sqmu * x * (1 - psi * s) + rm * (1 - psi * s)
        dx = (dt - tof) * sqmu / max(r, 1e-6)
        x += dx
        if abs(dx) < 1e-10 * max(1.0, abs(x)): ok = True; break
    if not ok or r <= 0: return r0, v0
    x2 = x * x; psi = x2 * alpha
    c, s = stumpff(psi)
    f = 1 - x2 / rm * c; g = dt - x2 * x / sqmu * s
    rN = add(mul(r0, f), mul(v0, g)); rn = length(rN)
    fd = sqmu / (rn * rm) * x * (psi * s - 1); gd = 1 - x2 / rn * c
    return rN, add(mul(r0, fd), mul(v0, gd))

# ------------------------------------------------------------------------------------------------- elements
def elements(rv, vv, body="earth"):
    """OrbitalElements.compute: dict with the same fields (None where Swift has nil)."""
    mu = BODIES[body]["mu"]; R = BODIES[body]["radius"]
    el = dict(shape="none", a=None, e=0.0, i=0.0, raan=0.0, argp=0.0, nu=0.0, energy=0.0, p=0.0, rp=0.0, ra=None,
              pe_alt=0.0, ap_alt=None, period=None, t_pe=None, t_ap=None, r=0.0, alt=0.0, speed=0.0, vr=0.0,
              vcirc=0.0, vesc=0.0, fpa=0.0, impacts=False)
    r = length(rv)
    if r <= 1: return el
    v2 = dot(vv, vv); rdotv = dot(rv, vv)
    hv = cross(rv, vv); h = length(hv)
    energy = v2 / 2 - mu / r
    ev = mul(sub(mul(rv, v2 - mu / r), mul(vv, rdotv)), 1 / mu)
    e = length(ev)
    el.update(r=r, alt=r - R, speed=math.sqrt(v2), vr=rdotv / r, vcirc=math.sqrt(mu / r), vesc=math.sqrt(2 * mu / r))
    el["fpa"] = math.asin(clampd(el["vr"] / el["speed"], -1, 1)) if el["speed"] > 1e-9 else 0.0
    el["energy"] = energy; el["p"] = h * h / mu
    radial = h < 1e-9 * r * max(el["speed"], 1e-3)
    parabolic = abs(energy) < 1e-10 * (mu / r)
    if radial: e = 1.0
    el["e"] = e
    el["shape"] = "radial" if radial else ("parabolic" if parabolic else ("elliptic" if energy < 0 else "hyperbolic"))
    if not parabolic: el["a"] = -mu / (2 * energy)
    el["rp"] = 0.0 if radial else el["p"] / (1 + e)
    el["pe_alt"] = el["rp"] - R
    if energy < 0 and not parabolic:
        a = el["a"]; ra = 2 * a - el["rp"]
        el["ra"] = ra; el["ap_alt"] = ra - R; el["period"] = TWO_PI * math.sqrt(a ** 3 / mu)
    if not radial:
        hh = mul(hv, 1 / h)
        el["i"] = math.acos(clampd(hh[2], -1, 1))
        nv = cross((0.0, 0.0, 1.0), hv); n = length(nv)
        equatorial = n < 1e-11 * h
        node = (1.0, 0.0, 0.0) if equatorial else mul(nv, 1 / n)
        if not equatorial:
            om = math.atan2(nv[1], nv[0])
            el["raan"] = om + TWO_PI if om < 0 else om
        nq = cross(hh, node)
        if e < 1e-9:
            nu = math.atan2(dot(rv, nq), dot(rv, node))
            el["nu"] = nu + TWO_PI if nu < 0 else nu
        else:
            eh = mul(ev, 1 / e)
            w = math.atan2(dot(eh, nq), dot(eh, node))
            el["argp"] = w + TWO_PI if w < 0 else w
            qh = cross(hh, eh)
            nu = math.atan2(dot(rv, qh), dot(rv, eh))
            el["nu"] = nu + TWO_PI if nu < 0 else nu
    else:
        el["i"] = math.acos(clampd(abs(rv[2]) / r, -1, 1))
        el["nu"] = 0.0 if rdotv >= 0 else math.pi
    shape = el["shape"]
    if shape == "elliptic" or (shape == "radial" and energy < 0):
        a = el["a"]
        if a and a > 0:
            sma = math.sqrt(mu * a)
            E = math.atan2(rdotv / sma, 1 - r / a)
            if E < 0: E += TWO_PI
            M = E - rdotv / sma
            n = math.sqrt(mu / a ** 3)
            tpe = (TWO_PI - M) / n
            if tpe >= TWO_PI / n: tpe -= TWO_PI / n
            dA = math.pi - M
            if dA < 0: dA += TWO_PI
            el["t_pe"] = None if shape == "radial" else tpe
            el["t_ap"] = dA / n
            if e < 1e-9: el["t_ap"] = None; el["t_pe"] = None
    elif shape in ("hyperbolic", "radial"):
        a = el["a"]
        if a and a < 0:
            sma = math.sqrt(-mu * a)
            th = clampd((rdotv / sma) / (1 - r / a), -1 + 1e-15, 1 - 1e-15)
            H = math.atanh(th)
            M = rdotv / sma - H
            n = math.sqrt(-mu / a ** 3)
            el["t_pe"] = -M / n if (M < 0 and shape != "radial") else None
    elif shape == "parabolic":
        p = el["p"]
        if p > 0:
            D = rdotv / math.sqrt(mu * p)
            t = 0.5 * math.sqrt(p ** 3 / mu) * (D + D ** 3 / 3)
            el["t_pe"] = -t if t < 0 else None
    if el["rp"] < R:
        el["impacts"] = True if (shape == "elliptic" or (shape == "radial" and energy < 0)) else rdotv < 0
    return el

# ------------------------------------------------------------------------------------------------- SOI
HYST = 1e-3
MOON_CHECK_R = MOON_A * (1 - MOON_E) - SOI_M * 1.01

def soi_reference(p, current, t):
    if current != "moon" and length(p) < MOON_CHECK_R: return "earth"
    d = length(sub(p, moon_state(t)[0]))
    if current == "moon": return "earth" if d > SOI_M * (1 + HYST) else "moon"
    if current == "earth": return "moon" if d < SOI_M * (1 - HYST) else "earth"
    return "moon" if d < SOI_M else "earth"

def soi_accel(p, ref, t, j2=J2_ENABLED):
    if ref == "moon":
        mp, mv = moon_state(t)
        return add(gravity(sub(p, mp), "moon", j2), moon_accel(mp))
    return gravity(p, "earth", j2)

def next_encounter(r, v, t, horizon):
    """SOI.nextEncounter for an Earth-referenced trajectory (Moon entry): (time, Moon-relative elements) or None."""
    el = elements(r, v)
    if el["impacts"]: return None
    if el["ra"] is not None and el["ra"] < MOON_CHECK_R: return None
    soi = SOI_M * (1 - HYST)
    def gap(dt):
        s = propagate(r, v, dt, MU_E)
        return length(sub(s[0], moon_state(t + dt)[0])) - soi
    step = max(60.0, min(1800.0, horizon / 400))
    a = 0.0
    if gap(0) < 0: return None
    while a < horizon:
        b = min(a + step, horizon)
        if gap(b) < 0:
            lo, hi = a, b
            while hi - lo > 1:
                mid = (lo + hi) / 2
                if gap(mid) < 0: hi = mid
                else: lo = mid
            s = propagate(r, v, hi, MU_E)
            mp, mv = moon_state(t + hi)
            return t + hi, elements(sub(s[0], mp), sub(s[1], mv), "moon")
        a = b
    return None

# ------------------------------------------------------------------------------------------------- burn goals / planner
def any_horizontal(rh):
    e = cross((0.0, 0.0, 1.0), rh); l = length(e)
    return mul(e, 1 / l) if l > 1e-9 else (1.0, 0.0, 0.0)

def horizontal_direction(r, inc, near):
    up = norm(r); east = any_horizontal(up); north = cross(up, east)
    cos_lat = max(math.sqrt(1 - up[2] * up[2]), 1e-9)
    s = clampd(math.cos(inc) / cos_lat, -1, 1)
    p1 = math.asin(s); p2 = math.pi - p1
    d1 = add(mul(north, math.cos(p1)), mul(east, math.sin(p1)))
    d2 = add(mul(north, math.cos(p2)), mul(east, math.sin(p2)))
    return d1 if dot(d1, near) >= dot(d2, near) else d2

def velocity_to_gain(goal, r, v, mu):
    """BurnGoal.velocityToGain; goal: dict(opp=, circular=, normal=, inc=, vh=, vr=, pdir=, fixed=)."""
    if goal.get("fixed") is not None: return goal["fixed"]
    rm = length(r)
    if rm <= 1: return ZERO
    rh = mul(r, 1 / rm); vr = dot(v, rh)
    vhv = sub(v, mul(rh, vr)); vh = length(vhv)
    d = mul(vhv, 1 / vh) if vh > 1e-6 else any_horizontal(rh)
    if goal.get("normal") is not None:
        c = cross(goal["normal"], rh); cl = length(c)
        if cl > 1e-9: d = mul(c, 1 / cl)
    elif goal.get("inc") is not None:
        d = horizontal_direction(r, goal["inc"], d)
    if goal.get("circular"):
        tgt = mul(d, math.sqrt(mu / rm))
    elif goal.get("opp") is not None and _apsis_conic(goal, rh, rm, d) is not None:
        e, p, sn, cn = _apsis_conic(goal, rh, rm, d)
        k = math.sqrt(mu / p)
        tgt = add(mul(rh, k * e * sn), mul(d, k * (1 + e * cn)))
    elif goal.get("opp") is not None:
        s = max(2 / rm - 2 / (rm + max(goal["opp"], 1)), 0)
        tgt = mul(d, math.sqrt(mu * s))
    else:
        vr_t = goal["vr"] if goal.get("vr") is not None else vr
        vh_t = goal["vh"] if goal.get("vh") is not None else vh
        tgt = add(mul(rh, vr_t), mul(d, vh_t))
    return sub(tgt, v)

def _apsis_conic(goal, rh, r, d):
    pd = goal.get("pdir")
    if pd is None: return None
    ro = goal["opp"]
    h = cross(rh, d)
    pin = sub(pd, mul(h, dot(pd, h))); pl = length(pin)
    if pl <= 1e-9: return None
    ph = mul(pin, 1 / pl); qh = cross(h, ph)
    cn = dot(rh, ph); sn = dot(rh, qh)
    if cn <= 0.5: return None
    den = ro + r * cn
    if den <= 0: return None
    e = (ro - r) / den; p = ro * (1 - e)
    if p <= 0: return None
    return e, p, sn, cn

def burn_time(veh, dv):
    if veh["thrust"] <= 0 or veh["ve"] <= 0 or veh["mass"] <= 0: return None
    return veh["mass"] * veh["ve"] / veh["thrust"] * (1 - math.exp(-abs(dv) / veh["ve"]))

def node(kind, ctx, t_node, goal):
    mu = BODIES[ctx["body"]]["mu"]
    s = propagate(ctx["r"], ctx["v"], t_node - ctx["t"], mu)
    dv = velocity_to_gain(goal, s[0], s[1], mu)
    mag = length(dv)
    veh = dict(ctx["veh"]); thr = 1.0
    if ctx.get("amax", 0) > 0 and veh["thrust"] > 0:
        thr = min(1.0, ctx["amax"] * veh["mass"] / veh["thrust"]); veh["thrust"] *= thr
    tb = burn_time(veh, mag) or 0.0
    th = burn_time(veh, mag / 2) or 0.0
    return dict(kind=kind, time=t_node, goal=goal, dv=dv, dvmag=mag, burn=tb, start=t_node - th, throttle=thr,
                after=elements(s[0], add(s[1], dv), ctx["body"]))

def hohmann_dv(r1, r2, mu):
    a = math.sqrt(mu / r1) * (math.sqrt(2 * r2 / (r1 + r2)) - 1)
    b = math.sqrt(mu / r2) * (1 - math.sqrt(2 * r1 / (r1 + r2)))
    return a, b

# ------------------------------------------------------------------------------------------------- checks (same lines as orbit_tests.swift)
FAIL = [0]
def check(name, got, want, tol):
    ok = abs(got - want) <= tol and math.isfinite(got)
    if not ok: FAIL[0] += 1
    print("  %s %-34s got %s  want %s  (tol %s)" % ("ok  " if ok else "FAIL", name, "%.6g" % got, "%.6g" % want, "%.2g" % tol))
def check_true(name, v):
    if not v: FAIL[0] += 1
    print("  %s %s" % ("ok  " if v else "FAIL", name))

def state_from(a, e, i, raan, argp, nu, mu):
    p = a * (1 - e * e); r = p / (1 + e * math.cos(nu))
    rp = (r * math.cos(nu), r * math.sin(nu), 0.0)
    k = math.sqrt(mu / p)
    vp = (-k * math.sin(nu), k * (e + math.cos(nu)), 0.0)
    def rot(v):
        cO, sO, ci, si, cw, sw = math.cos(raan), math.sin(raan), math.cos(i), math.sin(i), math.cos(argp), math.sin(argp)
        return ((cO * cw - sO * sw * ci) * v[0] + (-cO * sw - sO * cw * ci) * v[1],
                (sO * cw + cO * sw * ci) * v[0] + (-sO * sw + cO * cw * ci) * v[1],
                (sw * si) * v[0] + (cw * si) * v[1])
    return rot(rp), rot(vp)

def run_checks():
    d2r = math.pi / 180; mu = MU_E; R = R_E
    print("== orbit_elements")
    r0 = R + 400_000; vc = math.sqrt(mu / r0)
    el = elements((r0, 0, 0), (0, vc, 0))
    print("  circular 400 km:")
    check("eccentricity", el["e"], 0, 1e-12); check("semi-major axis (m)", el["a"], r0, 1e-3)
    check("apoapsis alt (m)", el["ap_alt"], 400_000, 1e-3); check("periapsis alt (m)", el["pe_alt"], 400_000, 1e-3)
    check("period (s)", el["period"], TWO_PI * math.sqrt(r0 ** 3 / mu), 1e-6)
    check("inclination (deg)", math.degrees(el["i"]), 0, 1e-12)
    check("circular speed (m/s)", el["vcirc"], vc, 1e-9); check("escape speed (m/s)", el["vesc"], vc * math.sqrt(2), 1e-9)
    check_true("time to Ap/Pe undefined (nil) on a circle", el["t_ap"] is None and el["t_pe"] is None)
    a, e = 10_000_000.0, 0.3
    r, v = state_from(a, e, 51.6 * d2r, 40 * d2r, 60 * d2r, 120 * d2r, mu)
    el = elements(r, v)
    print("  elliptical inclined:")
    check("semi-major axis (m)", el["a"], a, 1e-3); check("eccentricity", el["e"], e, 1e-12)
    check("inclination (deg)", math.degrees(el["i"]), 51.6, 1e-9); check("LAN (deg)", math.degrees(el["raan"]), 40, 1e-9)
    check("arg of periapsis (deg)", math.degrees(el["argp"]), 60, 1e-9); check("true anomaly (deg)", math.degrees(el["nu"]), 120, 1e-9)
    nu = 120 * d2r; Ea = 2 * math.atan(math.sqrt((1 - e) / (1 + e)) * math.tan(nu / 2)); M = Ea - e * math.sin(Ea)
    n = math.sqrt(mu / a ** 3)
    check("time to periapsis (s)", el["t_pe"], (TWO_PI - M) / n, 1e-6)
    check("time to apoapsis (s)", el["t_ap"], (math.pi - M) / n, 1e-6)
    e, rp = 1.5, 7_000_000.0; a = rp / (1 - e)
    r, v = state_from(a, e, 30 * d2r, 10 * d2r, 20 * d2r, -60 * d2r, mu)
    el = elements(r, v)
    print("  hyperbolic inbound:")
    check_true("shape hyperbolic", el["shape"] == "hyperbolic"); check("eccentricity", el["e"], e, 1e-12)
    check("periapsis radius (m)", el["rp"], rp, 1e-3)
    H = 2 * math.atanh(math.sqrt((e - 1) / (e + 1)) * math.tan(-30 * d2r)); M = e * math.sinh(H) - H
    check("time to periapsis (s)", el["t_pe"], -M / math.sqrt(-mu / a ** 3), 1e-6)
    el = elements((0, 7e6, 0), (0, 0, math.sqrt(2 * mu / 7e6)))
    print("  parabolic:")
    check_true("shape parabolic", el["shape"] == "parabolic"); check("periapsis radius (m)", el["rp"], 7e6, 1e-3)
    print("  radial up / suborbital:")
    el = elements((R + 100_000, 0, 0), (3000, 0, 0))
    check_true("shape radial", el["shape"] == "radial"); check_true("impacts", el["impacts"])
    print("== kepler_propagation")
    r, v = state_from(1e7, 0.3, 51.6 * d2r, 40 * d2r, 60 * d2r, 120 * d2r, mu)
    s = propagate(r, v, TWO_PI * math.sqrt(1e21 / mu), mu)
    check("ellipse after one period |dr| (m)", length(sub(s[0], r)), 0, 1e-3)
    m0, m1 = moon_state(0), moon_state(1000)
    mk = propagate(m0[0], m0[1], 1000, MOON_MU)
    check("Moon ephemeris vs Kepler propagate (m)", length(sub(mk[0], m1[0])), 0, 1e-3)
    check("Moon SOI radius (km)", SOI_M / 1000, 66_183, 30)
    print("== maneuver_planner")
    r0 = R + 275_000; vc = math.sqrt(mu / r0); r2 = R + 400_000
    dva, dvb = hohmann_dv(r0, r2, mu)
    veh = dict(thrust=1.0e6, ve=3700.0, mass=100_000.0)
    ctx = dict(r=(r0, 0, 0), v=(0, vc * math.cos(0.4537), vc * math.sin(0.4537)), t=0.0, body="earth", veh=veh)
    n1 = node("orbitChange", ctx, 90.0, dict(opp=r2))
    check("Hohmann burn 1 (m/s)", n1["dvmag"], dva, 1e-6)
    check("transfer apoapsis alt (m)", n1["after"]["ap_alt"], 400_000, 1e-3)
    check("burn time, rocket eq (s)", n1["burn"], 1e5 * 3700 / 1e6 * (1 - math.exp(-dva / 3700)), 1e-9)
    pc = node("planeChange", ctx, 0.0, dict(inc=30 * d2r))
    check("plane change 26->30 deg (m/s)", pc["dvmag"], 2 * vc * math.sin(abs(30 * d2r - 0.4537) / 2), 1e-6)
    print("== moon_soi_crossing (RK4, 10 s)")
    moon_crossing_rk4()
    print("ORBIT TESTS: ALL PASS" if FAIL[0] == 0 else "ORBIT TESTS: %d FAILED" % FAIL[0])

def moon_crossing_rk4():
    """Impulsive TLI found by a coarse window search + periselene bisection (planner logic, simplified), then RK4."""
    r0 = R_E + 275_000; vc = math.sqrt(MU_E / r0)
    lat = 25.9970 * math.pi / 180
    r = (r0 * math.cos(lat), 0.0, r0 * math.sin(lat)); v = (0.0, vc, 0.0)
    # Swift's planner picked this node for the same state (orbit_tests: "TLI: node T+149542 s"); reuse it
    t_node = 149542.0
    s = propagate(r, v, t_node, MU_E)
    ra = MOON_A; tof = 0.0
    for _ in range(3):
        a = (r0 + ra) / 2; tof = math.pi * math.sqrt(a ** 3 / MU_E); ra = length(moon_state(t_node + tof)[0])
    goal = dict(opp=ra, pdir=norm(s[0]))
    dv = velocity_to_gain(goal, s[0], s[1], MU_E)
    enc = next_encounter(s[0], add(s[1], dv), t_node, tof * 1.6)
    check_true("encounter predicted", enc is not None)
    if enc is None: return
    p, vel, t, ref = s[0], add(s[1], dv), t_node, "earth"
    h = 10.0; entry = None; min_alt = float("inf")
    def acc(pp, tt): return soi_accel(pp, ref, tt, j2=False)
    while t < t_node + 12 * 86400:
        k1v = acc(p, t); k1p = vel
        k2v = acc(add(p, mul(k1p, h / 2)), t + h / 2); k2p = add(vel, mul(k1v, h / 2))
        k3v = acc(add(p, mul(k2p, h / 2)), t + h / 2); k3p = add(vel, mul(k2v, h / 2))
        k4v = acc(add(p, mul(k3p, h)), t + h); k4p = add(vel, mul(k3v, h))
        p = add(p, mul(add(add(k1p, mul(k2p, 2)), add(mul(k3p, 2), k4p)), h / 6))
        vel = add(vel, mul(add(add(k1v, mul(k2v, 2)), add(mul(k3v, 2), k4v)), h / 6))
        t += h
        nr = soi_reference(p, ref, t)
        if nr != ref:
            if nr == "moon" and entry is None: entry = t
            if nr == "earth" and entry is not None: break
            ref = nr
        if ref == "moon": min_alt = min(min_alt, length(sub(p, moon_state(t)[0])) - R_M)
    print("  TLI node T+%.0f s, Δv %.1f m/s, predicted SOI entry T+%.2f h, periselene %.0f km" %
          (t_node, length(dv), enc[0] / 3600, enc[1]["pe_alt"] / 1000))
    check_true("entered the Moon's SOI", entry is not None)
    if entry is not None: check("SOI entry vs prediction (s)", entry - enc[0], 0, 600)
    check("periselene alt vs prediction (km)", min_alt / 1000, enc[1]["pe_alt"] / 1000, 150)

if __name__ == "__main__":
    run_checks()
