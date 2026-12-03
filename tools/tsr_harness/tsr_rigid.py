#!/usr/bin/env python3
"""Python mirror of the phys-rigid-aero modules (SpaceGame/Physics/MassProperties.swift, RigidBody.swift, Aero.swift,
Structure.swift) and of the checks in tools/tsr_harness/rigid_checks.swift. Same equations, same constants, same order
of operations; pure Python 3 (uses the vector / quaternion helpers and the atmosphere of tsr_model.py).

    python3 tsr_rigid.py          # the checks: precession, crosswind stability, a structural load case

Its check lines are expected to match `th checks` (rigid_checks.swift) digit for digit where they print the same
quantity. MERGE NOTE: tsr_model.py (the flight mirror) still flies the pre-rigid-aero model (diagonal inertia, explicit
gyro term, whole-body aero_config); wiring these functions into Sim.integrate / Sim.aero is the follow-up (see
work/round-physics-rigid-notes.md, "Python mirror").
"""
import math
import sys
import os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tsr_model import add, sub, mul, dot, cross, length, norm, clampd, smoothstep, qmul, qconj, qnorm, qact, qaxis, atmosphere  # noqa: E402

DT = 0.02

# ----------------------------------------------------------------------------------------------------------------------
# inertia tensors (xx, yy, zz, xy, xz, yz)   (Swift: InertiaTensor + MassProperties.swift)
# ----------------------------------------------------------------------------------------------------------------------

def t_diag(d): return (d[0], d[1], d[2], 0.0, 0.0, 0.0)
def t_apply(I, v):
    xx, yy, zz, xy, xz, yz = I
    return (xx * v[0] + xy * v[1] + xz * v[2], xy * v[0] + yy * v[1] + yz * v[2], xz * v[0] + yz * v[1] + zz * v[2])
def t_add(a, b): return tuple(a[i] + b[i] for i in range(6))
def t_point(m, d):
    d2 = dot(d, d)
    return (m * (d2 - d[0] * d[0]), m * (d2 - d[1] * d[1]), m * (d2 - d[2] * d[2]), -m * d[0] * d[1], -m * d[0] * d[2], -m * d[1] * d[2])
def t_inverse(I):
    xx, yy, zz, xy, xz, yz = I
    c00 = yy * zz - yz * yz; c01 = xz * yz - xy * zz; c02 = xy * yz - xz * yy
    c11 = xx * zz - xz * xz; c12 = xy * xz - xx * yz; c22 = xx * yy - xy * xy
    det = xx * c00 + xy * c01 + xz * c02
    if abs(det) < 1e-30:
        return (1 / max(xx, 1e-9), 1 / max(yy, 1e-9), 1 / max(zz, 1e-9), 0.0, 0.0, 0.0)
    k = 1 / det
    return (c00 * k, c11 * k, c22 * k, c01 * k, c02 * k, c12 * k)
def t_rotated(I, q):
    c0 = qact(q, (1, 0, 0)); c1 = qact(q, (0, 1, 0)); c2 = qact(q, (0, 0, 1))
    ic0 = t_apply(I, (1, 0, 0)); ic1 = t_apply(I, (0, 1, 0)); ic2 = t_apply(I, (0, 0, 1))
    def rv(v): return add(add(mul(c0, v[0]), mul(c1, v[1])), mul(c2, v[2]))
    m0, m1, m2 = rv(ic0), rv(ic1), rv(ic2)
    def e(i, j):
        rj = (c0[j], c1[j], c2[j])
        return m0[i] * rj[0] + m1[i] * rj[1] + m2[i] * rj[2]
    return (e(0, 0), e(1, 1), e(2, 2), e(0, 1), e(0, 2), e(1, 2))

def combine(items):
    """[(mass, center, tensor)] -> (mass, com, I about com)   (Swift: MassProperties.combine)"""
    m = 0.0; mc = (0.0, 0.0, 0.0)
    for pm, c, _ in items:
        m += pm; mc = add(mc, mul(c, pm))
    if m <= 0: return 1.0, (0.0, 0.0, 0.0), t_diag((1, 1, 1))
    c0 = mul(mc, 1 / m)
    I = (0.0,) * 6
    for pm, c, Ic in items:
        I = t_add(t_add(I, Ic), t_point(pm, sub(c, c0)))
    return m, c0, I

def cylinder_shell(m, r, h, base=0.0):
    ia = m * r * r; it = m * (r * r / 2 + h * h / 12)
    return m, (0.0, base + h / 2, 0.0), t_diag((it, ia, it))
def solid_cylinder(m, r, h, base=0.0):
    ia = m * r * r / 2; it = m * (r * r / 4 + h * h / 12)
    return m, (0.0, base + h / 2, 0.0), t_diag((it, ia, it))
def liquid_slug(m, r, rho, base, roll_coupling=0.2):
    h = m / max(rho, 1) / (math.pi * r * r)
    _, c, I = solid_cylinder(m, r, h, base)
    return (m, c, (I[0], I[1] * roll_coupling, I[2], 0.0, 0.0, 0.0)), h

# ----------------------------------------------------------------------------------------------------------------------
# rigid body   (Swift: RigidBody.swift)
# ----------------------------------------------------------------------------------------------------------------------

def omega_dot(w, tau, I, Iinv):
    return t_apply(Iinv, sub(tau, cross(w, t_apply(I, w))))

def rb_step(q, w, tau, I, Iinv, dt):
    """RK4 on (q, w), q' = 0.5 q (x) w, sub-stepped so |w| h <= 0.2   (Swift: RigidBody.step)"""
    n = max(1, min(32, int(math.ceil(length(w) * dt / 0.2))))
    h = dt / n
    def qdot(q, w): return tuple(0.5 * x for x in qmul(q, (w[0], w[1], w[2], 0.0)))
    def qa(q, d, s): return tuple(q[i] + d[i] * s for i in range(4))
    for _ in range(n):
        k1w = omega_dot(w, tau, I, Iinv); k1q = qdot(q, w)
        w2 = add(w, mul(k1w, h / 2)); q2 = qa(q, k1q, h / 2)
        k2w = omega_dot(w2, tau, I, Iinv); k2q = qdot(q2, w2)
        w3 = add(w, mul(k2w, h / 2)); q3 = qa(q, k2q, h / 2)
        k3w = omega_dot(w3, tau, I, Iinv); k3q = qdot(q3, w3)
        w4 = add(w, mul(k3w, h)); q4 = qa(q, k3q, h)
        k4w = omega_dot(w4, tau, I, Iinv); k4q = qdot(q4, w4)
        sw = add(add(k1w, mul(k2w, 2)), add(mul(k3w, 2), k4w))
        sq = tuple(k1q[i] + 2 * k2q[i] + 2 * k3q[i] + k4q[i] for i in range(4))
        w = add(w, mul(sw, h / 6))
        q = qnorm(qa(q, sq, h / 6))
    return q, w

def rb_step_omega(w, tau, I, Iinv, dt):
    n = max(1, min(32, int(math.ceil(length(w) * dt / 0.2))))
    h = dt / n
    for _ in range(n):
        k1 = omega_dot(w, tau, I, Iinv)
        k2 = omega_dot(add(w, mul(k1, h / 2)), tau, I, Iinv)
        k3 = omega_dot(add(w, mul(k2, h / 2)), tau, I, Iinv)
        k4 = omega_dot(add(w, mul(k3, h)), tau, I, Iinv)
        w = add(w, mul(add(add(k1, mul(k2, 2)), add(mul(k3, 2), k4)), h / 6))
    return w

# ----------------------------------------------------------------------------------------------------------------------
# aerodynamics   (Swift: Aero.swift)
# ----------------------------------------------------------------------------------------------------------------------
SKIN_CF = 0.0022; CROSS_ETA = 0.65; ROT_DAMP = 0.3; PLUME_BASE = 0.3

def cd_forebody(m, theta):
    s = math.sin(theta); s2 = s * s
    sub_ = 0.8 * s2 * s + 0.02; hyp = 1.84 * s2; peak = max(1.3 * hyp + 0.05, sub_ * 1.15)
    if m <= 0.8: return sub_
    if m <= 1.15: return sub_ + (peak - sub_) * smoothstep(0.8, 1.15, m)
    return peak + (hyp - peak) * smoothstep(1.15, 3.5, m)
def cd_base(m):
    if m <= 1.1: return 0.12 + 0.13 * smoothstep(0.6, 1.0, m)
    k = 1.1 / m
    return 0.25 * k * math.sqrt(k)
def skin_friction(m): return SKIN_CF * (1 + 0.144 * m * m) ** -0.65
def cd_crossflow(mc): return 1.2 + 0.5 * smoothstep(0.4, 1.1, mc) - 0.2 * smoothstep(1.5, 4.0, mc)
def blunt_lift(theta): return 0.1 + 0.9 * (1 - smoothstep(math.radians(25), math.radians(70), theta))
def fin_slope(m, ar):
    sub_ = 2 * math.pi * ar / (2 + math.sqrt(4 + ar * ar))
    mm = max(m, 1.25)
    sup = min(4 / math.sqrt(mm * mm - 1), sub_)
    return sub_ + (sup - sub_) * smoothstep(0.9, 1.25, m)
def grid_slope(m): return 3.0 - 1.4 * smoothstep(0.75, 1.0, m) + 0.9 * smoothstep(1.1, 1.8, m)
def grid_cd(m): return 0.6 + 1.0 * smoothstep(0.7, 1.05, m) - 0.75 * smoothstep(1.1, 2.2, m)

def shape_axisymmetric(profiles, surfaces):
    """outer-mold-line envelope -> sections dict list   (Swift: AeroShape.axisymmetric)"""
    ys = sorted(q[0] for p in profiles for q in p)
    uniq = []
    for y in ys:
        if not uniq or y - uniq[-1] > 1e-6: uniq.append(y)
    def radius(y):
        r = 0.0
        for p in profiles:
            if y < p[0][0] - 1e-9 or y > p[-1][0] + 1e-9: continue
            for i in range(1, len(p)):
                a, b = p[i - 1], p[i]
                if a[0] - 1e-9 <= y <= b[0] + 1e-9:
                    span = b[0] - a[0]
                    t = (y - a[0]) / span if span > 1e-9 else 1
                    r = max(r, a[1] + (b[1] - a[1]) * clampd(t, 0, 1))
        return r
    pts = []
    for y in uniq:
        rb, ra = radius(y - 1e-4), radius(y + 1e-4)
        pts.append((y, rb))
        if abs(ra - rb) > 1e-3: pts.append((y, ra))
    secs = []; rmax = 0.0
    for i in range(1, len(pts)):
        (y0, r0), (y1, r1) = pts[i - 1], pts[i]
        dy = y1 - y0; dr = r1 - r0
        if dy < 1e-6 and abs(dr) < 1e-6: continue
        slant = math.sqrt(dy * dy + dr * dr)
        rs = r0 + r1
        secs.append(dict(y0=y0, y1=y1, r0=r0, r1=r1, yc=y0 + (dy * (r0 + 2 * r1) / (3 * rs) if rs > 1e-9 else dy / 2),
                         rm=rs / 2, wetted=0.0 if dy < 1e-6 else math.pi * (r0 + r1) * slant, planform=rs * dy,
                         dA=math.pi * (r1 * r1 - r0 * r0), theta=math.atan2(abs(dr), dy)))
        rmax = max(rmax, r0, r1)
    rr = max(rmax, 0.05)
    return dict(sections=secs, surfaces=surfaces, refRadius=rr, refArea=math.pi * rr * rr, bottomY=pts[0][0], topY=pts[-1][0])

def surface_force(sf, defl, area, vb, w, com, rho, m):
    """fin / grid fin (dict: kind, position, normal, hinge, aspect)   (Swift: Aero.surface)"""
    r = sub(sf["position"], com)
    u = add(vb, cross(w, r)); uL = length(u)
    if uL < 1e-3: return (0.0, 0.0, 0.0), 0.0
    c, s = math.cos(defl), math.sin(defl)
    n = add(mul(sf["normal"], c), mul(cross(sf["hinge"], sf["normal"]), s))
    sinA = clampd(dot(u, n) / uL, -1, 1); cosA = math.sqrt(1 - sinA * sinA)
    q = 0.5 * rho * uL * uL
    if sf["kind"] == "gridFin":
        slope, cdx, lo, hi = grid_slope(m), grid_cd(m), 18.0, 35.0
    else:
        slope, cdx, lo, hi = fin_slope(m, sf["aspect"]), 0.02 + 0.03 * smoothstep(0.8, 1.2, m), 12.0, 25.0
    cn_lin = slope * sinA * cosA
    plate = (1.2 + 0.6 * smoothstep(0.8, 1.5, m)) * sinA * abs(sinA)
    wgt = smoothstep(math.sin(math.radians(lo)), math.sin(math.radians(hi)), abs(sinA))
    cn = cn_lin * (1 - wgt) + plate * wgt
    fn = mul(n, -q * area * cn)
    fd = mul(u, -q * area * (cdx + 0.1 * cn * cn) / uL)
    return add(fn, fd), slope * area * (1 - wgt)

def aero_evaluate(shape, vb, w, com, z, plume=False):
    """forces / moments about the CoM, body frame   (Swift: Aero.evaluate, axisymmetric branch)"""
    _, _, rho, a = atmosphere(z)
    speed = length(vb)
    res = dict(q=0.5 * rho * speed * speed, mach=speed / a if a > 1 else 0.0,
               alpha=math.acos(clampd(vb[1] / speed, -1, 1)) if speed > 1 else 0.0,
               force=(0.0, 0.0, 0.0), torque=(0.0, 0.0, 0.0), copY=com[1], staticMargin=0.0, loads=[])
    if rho <= 0 or speed < 1e-3: return res
    m = res["mach"]; cf = skin_friction(m); cdb = cd_base(m) * (PLUME_BASE if plume else 1)
    flow = 1 if vb[1] >= 0 else -1
    F = (0.0, 0.0, 0.0); T = (0.0, 0.0, 0.0); ss = 0.0; sm_ = 0.0
    sinA = math.sqrt(vb[0] ** 2 + vb[2] ** 2) / speed if speed > 1e-6 else 0.0
    cdc = cd_crossflow(m * sinA)
    for s in shape["sections"]:
        p = (0.0, s["yc"], 0.0); r = sub(p, com); wr = cross(w, r); u = add(vb, wr)
        ua = u[1]; un = (u[0], 0.0, u[2]); uL = length(u); unL = length(un)
        fs = (0.0, -0.5 * rho * uL * ua * cf * s["wetted"], 0.0)
        fwd = -s["dA"] * (1 if ua >= 0 else -1)
        qa = 0.5 * rho * ua * ua; ad = -1 if ua >= 0 else 1
        if fwd > 0:
            fs = add(fs, (0.0, ad * qa * cd_forebody(m, s["theta"]) * fwd, 0.0))
            k = blunt_lift(s["theta"])
            fs = add(fs, mul(un, -rho * fwd * k * abs(ua)))
            sl = 2 * fwd * k; ss += sl; sm_ += sl * s["yc"]
        elif fwd < 0:
            aft = -fwd
            is_base = s["theta"] > 1.2 and flow > 0 and s["y0"] <= shape["bottomY"] + 1e-3
            fs = add(fs, (0.0, ad * qa * (cdb if is_base else cd_base(m)) * aft, 0.0))
            k = 1 - smoothstep(math.radians(10), math.radians(25), s["theta"])
            if k > 0:
                fs = add(fs, mul(un, rho * aft * k * abs(ua)))
                sl = -2 * aft * k; ss += sl; sm_ += sl * s["yc"]
        if s["planform"] > 0:
            fc = mul(un, -0.5 * rho * CROSS_ETA * cdc * s["planform"] * unL)
            fd = mul((wr[0], 0.0, wr[2]), -0.5 * rho * max(uL, 1) * ROT_DAMP * s["planform"])
            fs = add(fs, add(fc, fd))
            sl = 2 * CROSS_ETA * cdc * s["planform"] * sinA; ss += sl; sm_ += sl * s["yc"]
        F = add(F, fs); T = add(T, cross(r, fs)); res["loads"].append((s["yc"], p, fs))
    rollD = 0.5 * rho * max(speed, 1) * 0.02 * shape["refArea"] * shape["refRadius"] ** 2
    T = (T[0], T[1] - rollD * w[1], T[2])
    for sf in shape["surfaces"]:
        f, sl = surface_force(sf, 0.0, sf["area"], vb, w, com, rho, m)
        F = add(F, f); T = add(T, cross(sub(sf["position"], com), f)); res["loads"].append((sf["position"][1], sf["position"], f))
        ss += sl; sm_ += sl * sf["position"][1]
    res["force"] = F; res["torque"] = T
    if abs(ss) > 1e-6:
        res["copY"] = sm_ / ss
        res["staticMargin"] = (com[1] - res["copY"]) * flow / (2 * shape["refRadius"])
    return res

# ----------------------------------------------------------------------------------------------------------------------
# structure   (Swift: Structure.swift)
# ----------------------------------------------------------------------------------------------------------------------
TANK_LINE = 390_000.0; SKIRT_LINE = 420_000.0; THRUST_LINE = 900_000.0; ADAPTER_LINE = 110_000.0
LATCH_TENSION = 0.20; SHELL_TENSION = 1.5; ULLAGE_P = 2.5e5; BENDING_FACTOR = 0.6

def joint(name, y, r, kind):
    rr = max(r, 0.2); tension = SHELL_TENSION; p = 0.0
    if kind == "tank": line = TANK_LINE * rr; p = ULLAGE_P
    elif kind in ("skirt", "interstage", "generic"): line = SKIRT_LINE * rr
    elif kind == "thrustStructure": line = THRUST_LINE * rr
    elif kind == "separation": line = SKIRT_LINE * rr; tension = LATCH_TENSION
    else: line = ADAPTER_LINE * rr; tension = 0.6
    return dict(name=name, y=y, radius=rr, kind=kind, capacity=line, tension=line * tension, pressure=p,
                bending=1.0 if kind == "thrustStructure" else BENDING_FACTOR)

def joint_utilisation(j, compression, bending):
    r = j["radius"]; circ = 2 * math.pi * r; sect = math.pi * r * r
    nb = bending / sect / j["bending"]
    nc = compression / circ + nb - j["pressure"] * r / 2
    nt = -compression / circ + nb
    return max(nc / j["capacity"], nt / j["tension"], 0.0)

# ----------------------------------------------------------------------------------------------------------------------
# checks (mirror of rigid_checks.swift)
# ----------------------------------------------------------------------------------------------------------------------

def precession_checks():
    qI = qaxis(0.7, norm((1, 2, 3)))
    I = t_rotated(t_diag((1200, 800, 300)), qI); Iinv = t_inverse(I)
    w = (0.4, 0.1, 1.5); q = (0.0, 0.0, 0.0, 1.0)
    L0 = qact(q, t_apply(I, w)); E0 = 0.5 * dot(w, t_apply(I, w))
    dL = dE = 0.0
    for _ in range(6000):
        q, w = rb_step(q, w, (0.0, 0.0, 0.0), I, Iinv, DT)
        L = qact(q, t_apply(I, w))
        dL = max(dL, length(sub(L, L0)) / length(L0)); dE = max(dE, abs(0.5 * dot(w, t_apply(I, w)) - E0) / E0)
    ok = dL < 1e-6 and dE < 1e-6
    print("  torque-free asymmetric body (non-diagonal I), 120 s @ 50 Hz: max |ΔL|/|L| %.2e, max |ΔE|/E %.2e · %s" % (dL, dE, "PASS" if ok else "FAIL"))
    It, Ia = 1.0e6, 2.0e4
    Is = t_diag((It, Ia, It)); Isi = t_inverse(Is)
    ws = (0.05, 2.0, 0.0); ph = 0.0; last = math.atan2(ws[2], ws[0])
    for _ in range(3000):
        ws = rb_step_omega(ws, (0.0, 0.0, 0.0), Is, Isi, DT)
        a = math.atan2(ws[2], ws[0]); d = a - last
        while d > math.pi: d -= 2 * math.pi
        while d < -math.pi: d += 2 * math.pi
        ph += d; last = a
    rate = ph / (3000 * DT); an = -(Ia - It) / It * 2.0
    print("  symmetric slender body (It %.0e, Ia %.0e, ωa 2 rad/s): body precession %.6f rad/s vs analytic %.6f · %s"
          % (It, Ia, rate, an, "PASS" if abs(rate - an) < 1e-6 * abs(an) + 1e-9 else "FAIL"))

def test_rocket(fins):
    prof = [(0.0, 0.5), (18.0, 0.5), (20.0, 0.02)]
    surf = []
    if fins:
        for k in range(4):
            a = k * math.pi / 2
            radial = (math.cos(a), 0.0, math.sin(a)); tangent = (-math.sin(a), 0.0, math.cos(a))
            surf.append(dict(kind="fin", position=add(mul(radial, 0.9), (0.0, 0.8, 0.0)), normal=tangent, hinge=radial, area=0.6, aspect=1.2))
    return shape_axisymmetric([prof], surf)

def stability_checks():
    V = 250.0; ok_all = True
    for name, fins, comY, expect in [("fins aft, CoM 9 m (45 %)", True, 9.0, True), ("no fins, CoM 9 m", False, 9.0, False),
                                     ("fins aft, tail-heavy CoM 4 m", True, 4.0, False), ("fins aft, nose-heavy CoM 12 m", True, 12.0, True)]:
        shape = test_rocket(fins)
        m, L = 2000.0, 20.0; dy = comY - 10
        It = m * L * L / 12 + m * dy * dy
        I = t_diag((It, m * 0.25 / 2, It)); Iinv = t_inverse(I)
        com = (0.0, comY, 0.0)
        q = qaxis(math.radians(6), (0, 0, 1)); w = (0.0, 0.0, 0.0)
        mx_late = mx_all = 0.0; sm = 0.0
        for i in range(400):
            vb = qact(qconj(q), (0.0, V, 0.0))
            r = aero_evaluate(shape, vb, w, com, 0.0)
            if i == 0: sm = r["staticMargin"]
            q, w = rb_step(q, w, r["torque"], I, Iinv, DT)
            aoa = math.degrees(r["alpha"]); mx_all = max(mx_all, aoa)
            if i >= 300: mx_late = max(mx_late, aoa)
        stable = mx_late < 6 and mx_all < 12
        ok = stable == expect; ok_all = ok_all and ok
        print("  crosswind 6° @ 250 m/s, %s: static margin %+.2f cal · max AoA %.1f° (last 2 s %.1f°) → %s · %s"
              % (name, sm, mx_all, mx_late, "stable" if stable else "UNSTABLE", "PASS" if ok else "FAIL"))
    print("  stability checks: " + ("PASS" if ok_all else "FAIL"))

def structure_check():
    """TSR LOX-tank station (r 2.9 m) at max-Q: 11.4 MN compression, 0 / 9.2 / 13.9 MN·m bending."""
    j = joint("LOX tank", 22.05, 2.9, "tank")
    out = ["%.0f MN·m → %.0f%%" % (M / 1e6, 100 * joint_utilisation(j, 11.4e6, M)) for M in (0.0, 9.2e6, 13.9e6)]
    print("  LOX tank station, 11.4 MN compression: " + ", ".join(out))

if __name__ == "__main__":
    print("== checks (python)")
    precession_checks()
    stability_checks()
    structure_check()
