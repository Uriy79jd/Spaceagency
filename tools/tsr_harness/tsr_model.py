#!/usr/bin/env python3
"""Python mirror of the TSR ("The Stainless Rocket") launch-to-orbit simulation (SpaceGame/Physics/FlightSim.swift,
SpaceGame/Parts/StackAssembly.swift).

Same equations, same constants, same order of operations as the Swift code, so the numbers this prints are the numbers
the Swift harness (tools/tsr_harness/main.swift) is expected to print. Pure Python 3, no numpy.

    python3 tsr_model.py            # all cases
    python3 tsr_model.py nominal    # one case

Known, deliberate differences from Swift (negligible):
  * RCS thruster/pod self-inertia is added unrotated (tenths of kg*m^2 against ~1e9).
  * Propulsion (tsr_propulsion.py) mirrors the TSR's one-tank-per-role layout only (no crossfeed / header / solid).
    Last-ulp differences grow in the spent booster's RCS flip with sloshing residuals (rcs_out: booster N2 left
    11.5 vs 10 kg); every ascent / orbit number agrees to the printed digits.
"""
import json
import math
import sys
import tsr_propulsion as tp

import orbit_model as om     # Physics/Orbit mirror: gravity (J2), SOI, elements, planner

# ----------------------------------------------------------------------------------------------------------------------
# small vector / quaternion helpers  (Swift: simd)
# ----------------------------------------------------------------------------------------------------------------------

def add(a, b): return (a[0] + b[0], a[1] + b[1], a[2] + b[2])
def sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def mul(a, s): return (a[0] * s, a[1] * s, a[2] * s)
def hmul(a, b): return (a[0] * b[0], a[1] * b[1], a[2] * b[2])
def hdiv(a, b): return (a[0] / b[0], a[1] / b[1], a[2] / b[2])
def dot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
def cross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def length(a): return math.sqrt(dot(a, a))
def norm(a):
    l = length(a)
    return (a[0] / l, a[1] / l, a[2] / l) if l > 0 else (0.0, 0.0, 0.0)
ZERO = (0.0, 0.0, 0.0)

def clampd(x, a, b): return min(max(x, a), b)
def smoothstep(e0, e1, x):
    t = clampd((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)

# quaternion (ix, iy, iz, r)
QID = (0.0, 0.0, 0.0, 1.0)
def qmul(a, b):
    ax, ay, az, aw = a; bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz)
def qconj(q): return (-q[0], -q[1], -q[2], q[3])
def qnorm(q):
    l = math.sqrt(q[0] ** 2 + q[1] ** 2 + q[2] ** 2 + q[3] ** 2)
    return (q[0] / l, q[1] / l, q[2] / l, q[3] / l)
def qact(q, v):
    # v' = q v q*
    x, y, z, w = q
    t = (2 * (y * v[2] - z * v[1]), 2 * (z * v[0] - x * v[2]), 2 * (x * v[1] - y * v[0]))
    return (v[0] + w * t[0] + (y * t[2] - z * t[1]),
            v[1] + w * t[1] + (z * t[0] - x * t[2]),
            v[2] + w * t[2] + (x * t[1] - y * t[0]))
def qaxis(angle, axis):
    s = math.sin(angle / 2)
    return (axis[0] * s, axis[1] * s, axis[2] * s, math.cos(angle / 2))
def quat_from_basis(xa, ya, za):
    """Rotation whose columns are the images of body x, y, z (Swift: OrbitFrames.quatFromBasis)."""
    m00, m10, m20 = xa; m01, m11, m21 = ya; m02, m12, m22 = za
    tr = m00 + m11 + m22
    if tr > 0:
        s = math.sqrt(tr + 1.0) * 2
        return qnorm(((m21 - m12) / s, (m02 - m20) / s, (m10 - m01) / s, 0.25 * s))
    if m00 > m11 and m00 > m22:
        s = math.sqrt(1.0 + m00 - m11 - m22) * 2
        return qnorm((0.25 * s, (m01 + m10) / s, (m02 + m20) / s, (m21 - m12) / s))
    if m11 > m22:
        s = math.sqrt(1.0 + m11 - m00 - m22) * 2
        return qnorm(((m01 + m10) / s, 0.25 * s, (m12 + m21) / s, (m02 - m20) / s))
    s = math.sqrt(1.0 + m22 - m00 - m11) * 2
    return qnorm(((m02 + m20) / s, (m12 + m21) / s, 0.25 * s, (m10 - m01) / s))

# ----------------------------------------------------------------------------------------------------------------------
# Atmosphere (mirror of Atmosphere.swift) + humidity profile (telemetry only)
# ----------------------------------------------------------------------------------------------------------------------
P0 = 101325.0; G0 = 9.80665; RAIR = 287.053; R0GP = 6356766.0
LAYERS = [(0, 288.15, -0.0065, 101325.0), (11000, 216.65, 0.0, 22632.06), (20000, 216.65, 0.001, 5474.889),
          (32000, 228.65, 0.0028, 868.0187), (47000, 270.65, 0.0, 110.9063), (51000, 270.65, -0.0028, 66.93887),
          (71000, 214.65, -0.002, 3.956420), (84852, 186.946, 0.0, 0.3734)]
UPPER = [(86, 0.3734, 186.87), (90, 0.18359, 186.87), (95, 0.07597, 188.42), (100, 0.032011, 195.08),
         (105, 0.014510, 208.84), (110, 0.0071042, 240.0), (115, 0.0040096, 300.0), (120, 0.0025382, 360.0)]

def atmosphere(z):
    zc = max(0.0, z)
    if zc <= 86000:
        h = R0GP * zc / (R0GP + zc)
        i = len(LAYERS) - 1
        while i > 0 and h < LAYERS[i][0]: i -= 1
        hb, tb, lb, pb = LAYERS[i]
        t = tb + lb * (h - hb)
        if abs(lb) < 1e-12: p = pb * math.exp(-G0 * (h - hb) / (RAIR * tb))
        else: p = pb * (tb / t) ** (G0 / (RAIR * lb))
    else:
        km = min(zc / 1000, 120)
        i = 0
        while i < len(UPPER) - 2 and km > UPPER[i + 1][0]: i += 1
        a = UPPER[i]; b = UPPER[i + 1]
        f = (km - a[0]) / (b[0] - a[0])
        p = math.exp(math.log(a[1]) + (math.log(b[1]) - math.log(a[1])) * f)
        t = a[2] + (b[2] - a[2]) * f
        if zc > 120000: p *= math.exp(-(zc - 120000) / 7000)
    rho = p / (RAIR * t)
    return p, t, rho, math.sqrt(1.4 * RAIR * t)

def relative_humidity(z):
    """Gulf-coast profile: ~75 % at the surface, drying with height, ~0 above the tropopause (visual effects only)."""
    if z <= 0: return 0.75
    return 0.75 * math.exp(-z / 4000.0) * (1 - smoothstep(11000, 15000, z))

# ----------------------------------------------------------------------------------------------------------------------
# Nozzle flow + Raptor engine (mirror of NozzleFlow.swift / RaptorSim.swift, the parts that set thrust & mass flow)
# ----------------------------------------------------------------------------------------------------------------------

def area_ratio(m, g):
    t = (2 / (g + 1)) * (1 + (g - 1) / 2 * m * m)
    return (1 / m) * t ** ((g + 1) / (2 * (g - 1)))
def supersonic_mach(eps, g):
    lo, hi = 1.0001, 50.0
    for _ in range(80):
        mid = 0.5 * (lo + hi)
        if area_ratio(mid, g) > eps: hi = mid
        else: lo = mid
    return 0.5 * (lo + hi)
def pressure_ratio(m, g): return (1 + (g - 1) / 2 * m * m) ** (-g / (g - 1))
def vandenkerckhove(g): return math.sqrt(g) * (2 / (g + 1)) ** ((g + 1) / (2 * (g - 1)))
def cfm_of(r, g): return vandenkerckhove(g) * math.sqrt(2 * g / (g - 1) * (1 - r ** ((g - 1) / g)))

RAPTOR3 = dict(id="raptor3", massKg=1525, heightM=3.10, exitDiameterM=1.33, pc=350.0, thrustSL=2745000.0, eps=34.34,
               gamma=1.2, cStar=1830.0, mr=3.6, minThrottle=0.40, maxGimbalDeg=15.0, gimbalRate=25.0)

def raptor_vac_def():
    """RVac-style engine: same throat as the sea-level Raptor 3 (sized below), 2.5 m exit -> eps ~ 111. The higher c*
    (1904 m/s) stands in for vacuum-bell efficiency so vacuum Isp ~ 380 s. thrustSeaLevelN is only the rating the
    RaptorSim throat sizing needs (it reproduces the sea-level engine's throat)."""
    g = 1.2; pc = 350e5
    me = supersonic_mach(34.34, g); r = pressure_ratio(me, g)
    cf_sl = cfm_of(r, g) + (r - P0 / pc) * 34.34
    at = 2745000.0 / (cf_sl * pc)
    de = 2.5
    eps = (de * de * math.pi / 4) / at
    me2 = supersonic_mach(eps, g); r2 = pressure_ratio(me2, g)
    cf_sl2 = cfm_of(r2, g) + (r2 - P0 / pc) * eps
    return dict(id="raptor3vac", massKg=2100, heightM=4.4, exitDiameterM=2.5, pc=350.0, thrustSL=cf_sl2 * pc * at,
                eps=eps, gamma=1.2, cStar=1904.0, mr=3.6, minThrottle=0.40, maxGimbalDeg=6.0, gimbalRate=20.0)

class Gimbal:
    def __init__(self, max_deg, rate_deg):
        self.pitch = 0.0; self.yaw = 0.0; self.pr = 0.0; self.yr = 0.0
        self.cmdPitch = 0.0; self.cmdYaw = 0.0
        self.maxAngle = max_deg * math.pi / 180; self.maxRate = rate_deg * math.pi / 180
        self.wn = 11.0; self.zeta = 0.55
    def step(self, dt):
        def axis(x, v, cmd):
            c = clampd(cmd, -self.maxAngle, self.maxAngle)
            a = self.wn * self.wn * (c - x) - 2 * self.zeta * self.wn * v
            v = clampd(v + a * dt, -self.maxRate, self.maxRate)
            x = clampd(x + v * dt, -self.maxAngle * 1.02, self.maxAngle * 1.02)
            return x, v
        self.pitch, self.pr = axis(self.pitch, self.pr, self.cmdPitch)
        self.yaw, self.yr = axis(self.yaw, self.yr, self.cmdYaw)
    def exhaust(self):
        cp = math.cos(self.pitch)
        return (cp * math.sin(self.yaw), -cp * math.cos(self.yaw), -math.sin(self.pitch))

def approach(x, target, tau, dt): return x + (target - x) * (1 - math.exp(-dt / tau))

class Raptor:
    """Mirror of RaptorSim (fastStart = true, externalFeed = true, no starvation) on the shared EngineSpec
    (published-figure calibration, separated-flow nozzle: tsr_propulsion), with the feed inputs (start interlock,
    gas ingestion, depletion cutoff)."""
    def __init__(self, d):
        self.d = d
        g = d["gamma"]; self.g = g; self.eps = d["eps"]
        self.exitMach = supersonic_mach(self.eps, g)
        self.peOverPc = pressure_ratio(self.exitMach, g)
        self.pc100 = d["pc"] * 1e5
        self.cfm = cfm_of(self.peOverPc, g)
        tp.calibrate(self, d)                 # throatArea, exitArea, cStar (EngineSpec)
        self.gimbal = Gimbal(d["maxGimbalDeg"], d["gimbalRate"])
        self.phase = "safed"; self.phaseTime = 0.0
        self.pcFrac = 0.0; self.combustion = 0.0
        self.throttleCmd = 1.0; self.throttleSlew = 0.5; self.throttleActual = 1.0
        self.chill = 1.2
        self.pa = P0
        self.thrust = 0.0; self.massFlow = 0.0; self.mr = d["mr"]; self.sep = 0.0
        # feed inputs (FlightSim+Propulsion) + start interlock
        self.feedReady = True; self.feedDepleted = False; self.feedGas = 0.0
        self.pending = None; self.holdTime = 0.0; self.holds = 0; self.aborts = 0
        self.cutoffs = 0; self.gasFailures = 0; self.gasTime = 0.0
    def request_start(self):
        if self.phase in ("safed", "purge"):
            if not self.feedReady: self.hold("chilldown"); return
            self.enter("chilldown")
    def request_relight(self):
        if self.phase in ("shutdown", "purge", "safed"):
            if not self.feedReady: self.hold("spinStart"); return
            self.enter("spinStart")
    def hold(self, p):
        if self.pending is None: self.holds += 1; self.holdTime = 0.0
        self.pending = p
    def request_shutdown(self):
        self.pending = None
        if self.phase in ("safed", "shutdown", "purge"): return
        if self.phase in ("chilldown", "spinStart"): self.enter("purge"); return
        self.enter("shutdown")
    def enter(self, p): self.phase = p; self.phaseTime = 0.0
    def running(self): return self.phase in ("mainIgnition", "ramp", "mainstage")
    def step(self, dt):
        self.phaseTime += dt
        if self.pending is not None:
            if self.feedReady: p = self.pending; self.pending = None; self.enter(p)
            else:
                self.holdTime += dt
                if self.holdTime > 30: self.pending = None; self.aborts += 1
        self.gimbal.step(dt)
        tgt = clampd(self.throttleCmd, self.d["minThrottle"], 1)
        self.throttleActual += clampd(tgt - self.throttleActual, -self.throttleSlew * dt, self.throttleSlew * dt)
        p = self.phase
        if p == "safed":
            self.pcFrac = approach(self.pcFrac, 0, 0.1, dt); self.combustion = 0.0
        elif p == "chilldown":
            if self.phaseTime > self.chill: self.enter("spinStart")
        elif p == "spinStart":
            self.pcFrac = approach(self.pcFrac, 0.02, 0.3, dt)
            if self.phaseTime > 0.9: self.enter("preburnerIgnition")
        elif p == "preburnerIgnition":
            self.pcFrac = approach(self.pcFrac, 0.10, 0.25, dt)
            if self.phaseTime > 0.6: self.enter("mainIgnition")
        elif p == "mainIgnition":
            self.pcFrac = approach(self.pcFrac, 0.28, 0.08, dt)
            self.combustion = approach(self.combustion, 1, 0.05, dt)
            if self.phaseTime > 0.25: self.enter("ramp")
        elif p == "ramp":
            t = clampd(self.phaseTime / 1.4, 0, 1); s = t * t * (3 - 2 * t)
            target = 0.28 + (self.throttleActual - 0.28) * s
            self.pcFrac = approach(self.pcFrac, target, 0.06, dt)
            self.combustion = approach(self.combustion, 1, 0.05, dt)
            if self.phaseTime > 1.45: self.enter("mainstage")
        elif p == "mainstage":
            target = self.throttleActual
            if self.feedGas > 0: target *= 1 - 0.6 * self.feedGas
            self.pcFrac = approach(self.pcFrac, target, 0.12, dt)
            self.combustion = 1.0
            self.gasTime = self.gasTime + dt if self.feedGas > 0.5 else 0.0
            if self.gasTime > 0.3: self.gasFailures += 1; self.enter("failure")
            elif self.feedDepleted: self.cutoffs += 1; self.enter("shutdown")
        elif p == "failure":
            self.pcFrac *= math.exp(-dt / 0.05)
            self.combustion = max(0.0, self.combustion - dt * 6)
            if self.phaseTime > 5.0: self.enter("safed")
        elif p == "shutdown":
            self.pcFrac *= math.exp(-dt / 0.12)
            if self.pcFrac < 0.03: self.combustion = approach(self.combustion, 0, 0.05, dt)
            if self.phaseTime > 0.9: self.enter("purge")
        elif p == "purge":
            self.pcFrac *= math.exp(-dt / 0.1)
            self.combustion = max(0.0, self.combustion - dt * 4)
            if self.phaseTime > 4.0: self.enter("safed")
        # performance (EngineSpec.point)
        self.thrust, self.massFlow, _pe, self.sep = tp.point(self, self.pcFrac, self.combustion, self.pa)
    def ox_flow(self): return self.massFlow * self.mr / (1 + self.mr)
    def fuel_flow(self): return self.massFlow / (1 + self.mr)
    def full_thrust_estimate(self):
        """Thrust this engine would make at 100 % in the current ambient (for throttle planning)."""
        if self.pcFrac > 0.2 and self.thrust > 0: return self.thrust / self.pcFrac
        return tp.point(self, 1.0, 1.0, self.pa)[0]
    def vacuum_ve(self): return self.cStar * (self.cfm + self.peOverPc * self.eps)

# ----------------------------------------------------------------------------------------------------------------------
# Vehicle geometry / parts (mirror of StackAssembly.swift + the PartLibrary templates it uses)
# ----------------------------------------------------------------------------------------------------------------------
STEEL = 7900.0
R = 2.9                      # stage radius (5.8 m diameter)
R_IN = R - 0.02              # tank liquid radius
LOX_RHO = 1200.0             # subcooled LOX, kg/m^3
CH4_RHO = 440.0              # subcooled CH4
MR = 3.6
B_PROP = 1_400_000.0
U_PROP = 300_000.0
ULLAGE = 1.03
RING_R = 2.0                 # booster outer-engine ring radius (pivot centres)
B_SKIRT = 4.0
U_SKIRT = 1.6
INTERSTAGE_H = 6.5
FWD_SKIRT_H = 1.4
FAIRING_CYL = 5.0
FAIRING_NOSE = 8.0
ADAPTER_H = 0.8
BANANA_L = 0.2
PAYLOAD_MASS = 5000.0
B_ENGINE_PIVOT_Y = -0.25     # booster engine gimbal pivot (engine mount face at y = 0)
U_ENGINE_MOUNT_Y = 0.7
U_ENGINE_PIVOT_Y = 0.4
B_RCS_FORCE = 2000.0
U_RCS_FORCE = 1500.0
N2_B = 300.0
N2_U = 300.0
RCS_ISP = 70.0

def tank_height(mass, rho): return mass / rho / (math.pi * R_IN * R_IN) * ULLAGE
B_LOX_H = tank_height(B_PROP * MR / (1 + MR), LOX_RHO)
B_CH4_H = tank_height(B_PROP / (1 + MR), CH4_RHO)
U_LOX_H = tank_height(U_PROP * MR / (1 + MR), LOX_RHO)
U_CH4_H = tank_height(U_PROP / (1 + MR), CH4_RHO)
B_TANK_TOP = B_SKIRT + B_LOX_H + B_CH4_H
B_TOP = B_TANK_TOP + INTERSTAGE_H
U_TANK_TOP = U_SKIRT + U_LOX_H + U_CH4_H
U_TOP = U_TANK_TOP + FWD_SKIRT_H
FAIRING_L = FAIRING_CYL + FAIRING_NOSE
STACK_H = B_TOP + U_TOP + FAIRING_L

# part templates: return (mass, com(local), Idiag about own com)
def t_barrel(r, h, wall, stringers=0):
    m = 2 * math.pi * r * h * wall * STEEL * 1.15 + stringers * h * 9
    return m, (0, h / 2, 0), (m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12))
def t_dome(r, h, wall=0.0045):
    pe = 1.6075
    area = 2 * math.pi * ((r ** (2 * pe) + 2 * (r * h) ** pe) / 3) ** (1 / pe)
    m = area * wall * STEEL * 1.1
    return m, (0, h * 0.42, 0), (m * (r * r / 3 + h * h / 10), m * r * r * 0.6, m * (r * r / 3 + h * h / 10))
def t_skirt(rb, rt, h, wall):
    slant = math.sqrt(h * h + (rt - rb) ** 2)
    m = math.pi * (rb + rt) * slant * wall * STEEL * 1.2
    ra = (rb + rt) / 2
    return m, (0, h * (rb + 2 * rt) / (3 * (rb + rt)), 0), (m * (ra * ra / 2 + h * h / 12), m * ra * ra, m * (ra * ra / 2 + h * h / 12))
def t_raptor(h=3.10): return 1600.0, (0, -h * 0.38, 0), (1300.0, 450.0, 1300.0)
def t_raptor_vac(m, h): return m, (0, -h * 0.42, 0), (m * (h * h / 12 + 0.4), m * 0.8, m * (h * h / 12 + 0.4))
def t_thrust_structure(m, r, h): return m, (0, h / 2, 0), (m * (r * r / 4 + h * h / 12), m * r * r / 2, m * (r * r / 4 + h * h / 12))
def t_interstage(r, h, wall):
    m = 2 * math.pi * r * h * wall * STEEL * 1.25
    return m, (0, h / 2, 0), (m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12))
def t_equipment(m, r): return m, (0, 0, 0), (m * r * r / 3, m * r * r / 2, m * r * r / 3)
def t_adapter(m, r, h): return m, (0, h / 2, 0), (m * (r * r / 2 + h * h / 12), m * r * r, m * (r * r / 2 + h * h / 12))
def t_banana(m, l):
    rr = 0.018
    return m, (0, l / 2, 0), (m * (l * l / 12 + rr * rr / 4), m * rr * rr / 2, m * (l * l / 12 + rr * rr / 4))
def fairing_half_props(r, lc, ln, wall):
    a_cyl = math.pi * r * lc
    a_nose = math.pi * r * math.sqrt(r * r + ln * ln) / 2 * 1.1
    m = (a_cyl + a_nose) * wall * STEEL * 1.25
    cy = (a_cyl * lc / 2 + a_nose * (lc + ln / 3)) / (a_cyl + a_nose)
    cx = 2 * r / math.pi * 0.9
    lt = lc + ln
    return m, (cx, cy, 0), (m * (r * r * 0.5 + lt * lt / 12), m * r * r * 0.67, m * (r * r * 0.5 + lt * lt / 12))
def t_rcs_pod(): return 48.0, (0, 0, 0.34), (4.0, 4.0, 4.0)
def t_rcs_thruster(): return 7.5, (0, 0.56 * 0.35, 0), (7.5 * 0.56 * 0.56 / 12, 7.5 * 0.17 * 0.17 / 2, 7.5 * 0.56 * 0.56 / 12)

def mass_properties(items):
    """items: (mass, com(body), Idiag about own com)  -> (mass, com, Idiag about com). Mirror of massProperties()."""
    m = 0.0; mc = ZERO
    for pm, c, _ in items: m += pm; mc = add(mc, mul(c, pm))
    com = mul(mc, 1 / m)
    ixx = iyy = izz = 0.0
    for pm, c, ic in items:
        d = sub(c, com)
        ixx += ic[0] + pm * (d[1] ** 2 + d[2] ** 2)
        iyy += ic[1] + pm * (d[0] ** 2 + d[2] ** 2)
        izz += ic[2] + pm * (d[0] ** 2 + d[1] ** 2)
    return m, com, (ixx, iyy, izz)

def place(items, tmpl, at, name=None, ids=None):
    m, c, i = tmpl
    items.append((m, add(at, c), i))

def rcs_layout(items, y, angles, force, prefix):
    """4 pods; each pod: t+x, t-x (tangential), t+y, t-y (axial). Mirror of the rcsPod/rcsThruster attach geometry."""
    thr = []
    w, hgt, off = 0.62, 0.74, 0.34
    L = 0.56
    for k, a in enumerate(angles):
        rad = (math.cos(a), 0.0, math.sin(a))
        tan = (math.sin(a), 0.0, -math.cos(a))        # pod +X in body
        base = add(mul(rad, R), (0, y, 0))
        c = add(base, mul(rad, off))
        place(items, t_rcs_pod(), base)  # (pod com offset along +Z = radial: handled below)
        items[-1] = (48.0, c, (4.0, 4.0, 4.0))
        nodes = [("t+x", add(c, mul(tan, w / 2 + 0.07)), tan), ("t-x", add(c, mul(tan, -(w / 2 + 0.07))), mul(tan, -1)),
                 ("t+y", add(c, (0, hgt / 2 + 0.07, 0)), (0, 1.0, 0)), ("t-y", add(c, (0, -(hgt / 2 + 0.07), 0)), (0, -1.0, 0))]
        for j, (nid, pos, d) in enumerate(nodes):
            items.append((7.5, add(pos, mul(d, L * 0.35)), t_rcs_thruster()[2]))
            ppos, pex = rcs_port(a, j, y)
            thr.append(dict(id="%s.rcs.%d" % (prefix, k * 4 + j), pos=ppos, exhaust=pex, force=force))
    return thr

RCS_PORT_TANGENT = 0.30
RCS_PORT_AXIAL = 0.36

def rcs_port(a, j, y, r=R):
    """Mirror of StackAssembly.rcsPort: flush port j (0 +t, 1 -t, 2 +y, 3 -y) of the pod at angle a (skin position, exhaust)."""
    rad = (math.cos(a), 0.0, math.sin(a)); tan = (math.sin(a), 0.0, -math.cos(a))
    if j in (0, 1):
        s = 1.0 if j == 0 else -1.0
        th = s * RCS_PORT_TANGENT / r
        dir_out = add(mul(rad, math.cos(th)), mul(tan, math.sin(th)))
        dir_tan = mul(norm(cross((0.0, 1.0, 0.0), dir_out)), s)
        pos = add(mul(dir_out, r), (0.0, y, 0.0))
        return pos, norm(add(dir_tan, mul(dir_out, 0.25)))
    s = 1.0 if j == 2 else -1.0
    pos = add(mul(rad, r), (0.0, y + s * RCS_PORT_AXIAL, 0.0))
    return pos, norm(add((0.0, s, 0.0), mul(rad, 0.25)))

def build_booster():
    items = []
    place(items, t_skirt(R, R, B_SKIRT, 0.006), (0, 0, 0))
    place(items, t_thrust_structure(9000.0, 2.6, 1.2), (0, 0.4, 0))
    engines = []
    for k in range(9):
        if k == 0: x, z = 0.0, 0.0
        else:
            a = (k - 1) * math.pi / 4
            x, z = RING_R * math.sin(a), RING_R * math.cos(a)     # same layout as StackMesh (ring starts on +Z)
        place(items, t_raptor(), (x, 0, z))
        engines.append(dict(id="booster.engine.%d" % k, pivot=(x, B_ENGINE_PIVOT_Y, z), exit=(x, -3.10, z),
                            ring=k > 0, maxDeg=8.0 if k == 0 else 6.0))
    place(items, t_barrel(R, B_LOX_H, 0.004), (0, B_SKIRT, 0))
    place(items, t_dome(R_IN, 1.2), (0, B_SKIRT, 0))
    place(items, t_dome(R_IN, 1.2), (0, B_SKIRT + B_LOX_H, 0))
    place(items, t_barrel(R, B_CH4_H, 0.004), (0, B_SKIRT + B_LOX_H, 0))
    place(items, t_dome(R_IN, 1.2), (0, B_TANK_TOP, 0))
    place(items, t_interstage(R, INTERSTAGE_H, 0.005), (0, B_TANK_TOP, 0))
    place(items, t_equipment(4000.0, 2.5), (0, B_TANK_TOP + 1.0, 0))
    rcs = rcs_layout(items, B_TANK_TOP + 4.5, [math.pi / 4 + k * math.pi / 2 for k in range(4)], B_RCS_FORCE, "booster")
    m, com, I = mass_properties(items)
    return dict(name="booster", dry=(m, com, I), engines=engines, rcs=rcs, length=B_TOP,
                lox=dict(cap=B_PROP * MR / (1 + MR), base=B_SKIRT, rho=LOX_RHO),
                ch4=dict(cap=B_PROP / (1 + MR), base=B_SKIRT + B_LOX_H, rho=CH4_RHO),
                n2=dict(cap=N2_B, y=B_TANK_TOP + 3.0))

def build_upper():
    items = []
    place(items, t_skirt(R, R, U_SKIRT, 0.005), (0, 0, 0))
    place(items, t_thrust_structure(2500.0, 1.2, 0.6), (0, U_ENGINE_MOUNT_Y, 0))
    place(items, t_raptor_vac(2100.0, 4.4), (0, U_ENGINE_MOUNT_Y, 0))
    engines = [dict(id="upper.engine.0", pivot=(0, U_ENGINE_PIVOT_Y, 0), exit=(0, U_ENGINE_MOUNT_Y - 4.4, 0), ring=False, maxDeg=6.0)]
    place(items, t_barrel(R, U_LOX_H, 0.004), (0, U_SKIRT, 0))
    place(items, t_dome(R_IN, 1.2), (0, U_SKIRT, 0))
    place(items, t_dome(R_IN, 1.2), (0, U_SKIRT + U_LOX_H, 0))
    place(items, t_barrel(R, U_CH4_H, 0.004), (0, U_SKIRT + U_LOX_H, 0))
    place(items, t_dome(R_IN, 1.2), (0, U_TANK_TOP, 0))
    place(items, t_skirt(R, R, FWD_SKIRT_H, 0.005), (0, U_TANK_TOP, 0))
    place(items, t_equipment(2500.0, 2.4), (0, U_TANK_TOP + 0.6, 0))
    place(items, t_adapter(400.0, 1.0, ADAPTER_H), (0, U_TOP, 0))
    rcs = rcs_layout(items, U_TANK_TOP + 0.9, [math.pi / 4 + k * math.pi / 2 for k in range(4)], U_RCS_FORCE, "upper")
    m, com, I = mass_properties(items)
    return dict(name="upper", dry=(m, com, I), engines=engines, rcs=rcs, length=U_TOP + ADAPTER_H,
                lox=dict(cap=U_PROP * MR / (1 + MR), base=U_SKIRT, rho=LOX_RHO),
                ch4=dict(cap=U_PROP / (1 + MR), base=U_SKIRT + U_LOX_H, rho=CH4_RHO),
                n2=dict(cap=N2_U, y=U_TANK_TOP + 0.6))

def build_fairing_half(side):
    m, c, I = fairing_half_props(R, FAIRING_CYL, FAIRING_NOSE, 0.0025)
    c = (c[0] * side, c[1], c[2])
    return dict(name="fairing.%s" % ("plusX" if side > 0 else "minusX"), dry=(m, c, I), engines=[], rcs=[], length=FAIRING_L,
                side=side)

def build_payload():
    m, c, I = t_banana(PAYLOAD_MASS, BANANA_L)
    return dict(name="payload", dry=(m, c, I), engines=[], rcs=[], length=BANANA_L)

# ----------------------------------------------------------------------------------------------------------------------
# Earth / frames (mirror of OrbitFrames)
# ----------------------------------------------------------------------------------------------------------------------
MU = 398600.4418e9
RE = 6_371_000.0
WE = 7.2921159e-5
PAD_LAT = 25.9970 * math.pi / 180
PAD_LON = -97.1570 * math.pi / 180
MOUNT_HEIGHT = 16.6 + 1.4    # booster aft plane on the hold-down clamps (LaunchMount.seatHeight: deckTop + clampHeight)
UP0 = (math.cos(PAD_LAT), 0.0, math.sin(PAD_LAT))
EAST0 = (0.0, 1.0, 0.0)
NORTH0 = (-math.sin(PAD_LAT), 0.0, math.cos(PAD_LAT))
SOUTH0 = mul(NORTH0, -1)
Q_PAD0 = quat_from_basis(EAST0, UP0, SOUTH0)   # body (x = east, y = up, z = south) -> ECI at t = 0

def rotz(theta, v):
    c, s = math.cos(theta), math.sin(theta)
    return (c * v[0] - s * v[1], s * v[0] + c * v[1], v[2])

def time_to_apoapsis(r, v):
    """Kepler time (s) from the current state to the next apoapsis (elliptic orbits; 1e9 otherwise)."""
    rr = length(r); vv = dot(v, v)
    eps = vv / 2 - MU / rr
    if eps >= 0: return 1e9
    a = -MU / (2 * eps)
    ev = mul(sub(mul(r, vv - MU / rr), mul(v, dot(r, v))), 1 / MU)
    e = length(ev)
    if e < 1e-6: return 0.0
    cnu = clampd(dot(ev, r) / (e * rr), -1.0, 1.0)
    nu = math.acos(cnu)
    if dot(r, v) < 0: nu = 2 * math.pi - nu
    E = 2 * math.atan2(math.sqrt(1 - e) * math.sin(nu / 2), math.sqrt(1 + e) * math.cos(nu / 2))
    if E < 0: E += 2 * math.pi
    M = E - e * math.sin(E)
    n = math.sqrt(MU / a ** 3)
    dM = math.pi - M
    if dM < 0: dM += 2 * math.pi
    return dM / n

def orbit_apsides(r, v):
    rr = length(r); vv = dot(v, v)
    eps = vv / 2 - MU / rr
    h = cross(r, v); hh = length(h)
    if eps >= 0: return float("inf"), None, 0.0, eps, h
    a = -MU / (2 * eps)
    e = math.sqrt(max(0.0, 1 + 2 * eps * hh * hh / (MU * MU)))
    return a * (1 + e) - RE, a * (1 - e) - RE, e, eps, h

# ----------------------------------------------------------------------------------------------------------------------
# Rigid bodies
# ----------------------------------------------------------------------------------------------------------------------

class Segment:
    def __init__(self, spec, offset, rot=QID):
        self.spec = spec; self.offset = offset; self.rot = rot  # segment frame -> body frame
        self.lox = spec["lox"]["cap"] if "lox" in spec else 0.0
        self.ch4 = spec["ch4"]["cap"] if "ch4" in spec else 0.0
        self.n2 = spec["n2"]["cap"] if "n2" in spec else 0.0
        self.slosh = dict(lox=tp.SloshState(), ch4=tp.SloshState())     # FlightTank slosh / settling state
        self.mass_loss = 0.0          # dry mass lost in flight (ablation / burn-up; tsr_heating sets it)
    def to_body(self, p): return add(self.offset, qact(self.rot, p))
    def vec_to_body(self, v): return qact(self.rot, v)
    def items(self):
        s = self.spec
        m0, c, I0 = s["dry"]
        m = max(m0 - self.mass_loss, 0.05 * m0); keep = m / m0
        I = (I0[0] * keep, I0[1] * keep, I0[2] * keep)
        out = [(m, self.to_body(c), I)]
        if "lox" in s:
            a = math.pi * R_IN * R_IN
            for mass, t, sl in ((self.lox, s["lox"], self.slosh["lox"]), (self.ch4, s["ch4"], self.slosh["ch4"])):
                if mass > 1:
                    h = mass / t["rho"] / a
                    f = sl.frac
                    com = (0 + sl.q[0] * f, (t["base"] + h / 2) + sl.u, 0 + sl.q[1] * f)   # + slosh / ullage offset
                    out.append((mass, self.to_body(com),
                                (mass * (R_IN * R_IN / 4 + h * h / 12), mass * R_IN * R_IN / 2, mass * (R_IN * R_IN / 4 + h * h / 12))))
            if self.n2 > 0.1:
                out.append((self.n2, self.to_body((0, s["n2"]["y"], 0)), (0.0, 0.0, 0.0)))
        return out

class Body:
    def __init__(self, name, segments):
        self.name = name; self.segments = segments
        self.pos = ZERO; self.vel = ZERO; self.q = QID; self.w = ZERO     # origin pos (ECI), CoM vel, body->ECI, body rates
        self.mp = None
        self.held = False; self.landed = False
        self.touching = False; self.resting = False; self.rest_pos = ZERO; self.rest_q = QID; self.still = 0.0
        self.wet = 0.0; self.dry_time = 1e9; self.sink_reported = False
        self.aeroTorque = ZERO; self.q_dyn = 0.0; self.mach = 0.0; self.alpha = 0.0; self.vrelBody = ZERO
        self.nonGravAccelBody = ZERO
        self.alt = 0.0
        self.ref = "earth"; self.ref_assigned = False; self.surface_contact = False   # OrbitTrack (FlightSim+Orbit)
        self.update_mass()
    def update_mass(self):
        items = []
        for s in self.segments: items += s.items()
        self.mp = mass_properties(items)
    def com_world(self): return add(self.pos, qact(self.q, self.mp[1]))
    def to_world(self, p): return add(self.pos, qact(self.q, p))
    def length(self):
        top = 0.0
        for s in self.segments: top = max(top, s.offset[1] + s.spec["length"])
        return top

def aero_config(body, fairing_on, payload_exposed):
    names = [s.spec["name"] for s in body.segments]
    L = body.length()
    if "fairing.plusX" in names or "fairing.minusX" in names:
        if len(names) <= 2 and names[0].startswith("fairing"):  # a lone half
            return dict(aref=R * FAIRING_L, cd=1.3, cna=0.0, cp=FAIRING_L * 0.45, L=FAIRING_L)
    if names[0] == "payload":
        ps_ = body.segments[0].spec
        if ps_.get("radius", 0.0) >= 0.05:      # a real payload body (entry checks): drag on its own frontal area
            pl = max(ps_["length"], 0.05)
            return dict(aref=math.pi * ps_["radius"] ** 2, cd=1.0, cna=0.0, cp=pl / 2, L=pl)
        return dict(aref=BANANA_L * 0.04, cd=1.0, cna=0.0, cp=BANANA_L / 2, L=BANANA_L)
    aref = math.pi * R * R
    if names[0] == "booster" and "upper" in names:
        return dict(aref=aref, cd=0.30 if fairing_on else 0.80, cna=2.6, cp=0.62 * L, L=L)
    if names[0] == "booster":
        return dict(aref=aref, cd=1.00, cna=2.2, cp=0.50 * L, L=L)
    # upper stage
    return dict(aref=aref, cd=0.30 if fairing_on else 0.80, cna=2.4, cp=0.65 * L, L=L)

def solve3(M, v, roll=True):
    """3x3 linear solve (Cramer). Without roll authority (single engine on the axis) the roll unknown is dropped."""
    if not roll:
        sy = M[0][0]
        if abs(sy) < 1: return 0.0, 0.0, 0.0
        return v[0] / sy, v[2] / M[2][1], 0.0
    def det(a):
        return (a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]))
    d = det(M)
    if abs(d) < 1e-9: return 0.0, 0.0, 0.0
    out = []
    for c in range(3):
        a = [list(r) for r in M]
        for r in range(3): a[r][c] = v[r]
        out.append(det(a) / d)
    return out[0], out[1], out[2]

def interp(table, x):
    if x <= table[0][0]: return table[0][1]
    for i in range(1, len(table)):
        if x <= table[i][0]:
            x0, y0 = table[i - 1]; x1, y1 = table[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
    return table[-1][1]

def mach_factor(m):
    return 1 + 0.9 * smoothstep(0.75, 1.1, m) - 0.95 * smoothstep(1.2, 4.0, m)

# ----------------------------------------------------------------------------------------------------------------------
# Vehicle + autopilot
# ----------------------------------------------------------------------------------------------------------------------

class Sim:
    DT = 0.02

    def __init__(self, case="nominal", log=False):
        self.case = case
        self.t = 0.0
        self.tLiftoff = None
        self.events = []
        self.log = log
        bspec = build_booster(); uspec = build_upper()
        fp, fm = build_fairing_half(+1), build_fairing_half(-1)
        pspec = build_payload()
        self.specs = dict(booster=bspec, upper=uspec)
        self.segB = Segment(bspec, ZERO)
        self.segU = Segment(uspec, (0, B_TOP, 0))
        self.segFp = Segment(fp, (0, B_TOP + U_TOP, 0))
        self.segFm = Segment(fm, (0, B_TOP + U_TOP, 0))
        self.segP = Segment(pspec, (0, B_TOP + U_TOP + ADAPTER_H, 0))
        stack = Body("stack", [self.segB, self.segU, self.segFp, self.segFm, self.segP])
        self.bodies = [stack]
        self.engines = {}   # id -> dict(sim, seg, spec, enabled)
        rv = raptor_vac_def()
        for e in bspec["engines"]:
            sim = Raptor(RAPTOR3); sim.gimbal.maxAngle = e["maxDeg"] * math.pi / 180
            self.engines[e["id"]] = dict(sim=sim, seg=self.segB, spec=e, enabled=True, diff=0.0)
        for e in uspec["engines"]:
            sim = Raptor(rv); sim.gimbal.maxAngle = e["maxDeg"] * math.pi / 180
            self.engines[e["id"]] = dict(sim=sim, seg=self.segU, spec=e, enabled=True, diff=0.0)
        self.rcs = {}
        for seg, spec in ((self.segB, bspec), (self.segU, uspec)):
            for t in spec["rcs"]:
                self.rcs[t["id"]] = dict(seg=seg, spec=t, enabled=True, duty=0.0)
        self.rcs_order = list(self.rcs.keys())
        self.rcs_warm = {}
        # pad
        self.place_on_pad(stack, 0.0)
        stack.held = True
        # flight state
        self.phase = "prelaunch"; self.phaseT = 0.0
        self.fairing = "attached"   # attached, opening, separated
        self.fairingTheta = 0.0; self.fairingRate = 0.0; self.fairingQ = 0.0; self.fairingT = None
        self.fairingBy = None
        self.payloadSep = False
        self.n_hat = NORTH0
        self.rT = RE + 275_000.0
        self.rTnominal = self.rT
        # orbital mechanics (FlightSim+Orbit): J2 toggle, elliptic insertion target, inclination target, PEG yaw limit
        self.j2 = om.J2_ENABLED
        self.rApoT = None
        self.incTarget = None
        self.pegYawMax = PEG_YAW_MAX
        self.peg = None
        self.thetaCmd = None
        self.kickT0 = None
        self.maxQ = 0.0; self.maxQT = 0.0; self.maxQAlt = 0.0
        self.bucketState = 0
        self.meco = None; self.sep = None; self.ses = None; self.seco = None; self.paySepT = None
        self.sepClearance = None; self.minClearance = 1e9
        self.engineOutHandled = set()
        self.cmd = dict(dir=None)
        self.boosterCmd = None; self.boosterMode = "none"
        self.sched = []
        self.heat = dict(peakFlux=0.0, load=0.0, skinT=290.0, peakSkinT=290.0, exposedQ=None, flags=[])
        self.n2Used = 0.0
        self.trimInfo = []
        self.shortfall = 0.0
        self.mecoInfo = None; self.sesInfo = None; self.secoInfo = None
        self.ignited = False
        self.secoChecked = True
        self.bodyB = None; self.bodyU = None; self.bodyF = []; self.bodyP = None
        self.diag = []

    # --------------------------------------------------------------------------------------------- helpers
    def tplus(self): return self.t - self.tLiftoff if self.tLiftoff is not None else self.t - 1e9
    def event(self, kind, text):
        self.events.append(dict(t=round(self.t, 2), tplus=round(self.tplus(), 2) if self.tLiftoff is not None else None,
                                kind=kind, text=text))
        if self.log: print("  [%7.2f] %-14s %s" % (self.tplus() if self.tLiftoff is not None else self.t, kind, text))

    def place_on_pad(self, body, t):
        th = WE * t
        up = rotz(th, UP0)
        base = mul(up, RE + MOUNT_HEIGHT)
        body.q = qmul(qaxis(th, (0, 0, 1)), Q_PAD0)
        body.pos = base
        com = body.com_world()
        body.vel = cross((0, 0, WE), com)
        body.w = qact(qconj(body.q), (0, 0, WE))

    def body_of(self, seg):
        for b in self.bodies:
            if seg in b.segments: return b
        return None

    def engines_on(self, seg):
        return [k for k, e in self.engines.items() if e["seg"] is seg]

    # --------------------------------------------------------------------------------------------- player API
    def set_enabled(self, pid, on):
        if pid in self.engines:
            e = self.engines[pid]
            if e["enabled"] == on: return
            e["enabled"] = on
            if not on:
                e["sim"].request_shutdown()
                self.event("partOff", "%s disabled" % pid)
            else:
                self.event("partOn", "%s enabled" % pid)
        elif pid in self.rcs:
            if self.rcs[pid]["enabled"] != on:
                self.rcs[pid]["enabled"] = on
                self.rcs[pid]["duty"] = 0.0
                self.event("partOff" if not on else "partOn", "%s %s" % (pid, "disabled" if not on else "enabled"))

    def separate_fairing(self, by="player"):
        if self.fairing != "attached": return
        self.fairing = "opening"; self.fairingTheta = 0.0; self.fairingRate = 0.0
        self.fairingBy = by
        ub = self.body_of(self.segU)
        self.fairingQ = ub.q_dyn
        self.fairingT = self.t
        self.event("fairingSep", "Fairing separation (%s) at %.1f km, q = %.0f Pa" % (by, ub.alt / 1000, ub.q_dyn))
        if ub.q_dyn > 50:
            self.heat["exposedQ"] = ub.q_dyn
            self.heat["flags"].append("EARLY_FAIRING_SEP_HIGH_Q")

    # --------------------------------------------------------------------------------------------- frames
    def plane_frame(self, r):
        rhat = norm(r)
        theta_hat = norm(cross(self.n_hat, rhat))
        return rhat, theta_hat

    # --------------------------------------------------------------------------------------------- main step
    def step(self):
        dt = Sim.DT
        self.t += dt
        self.phaseT += dt
        for (tt, fn) in list(self.sched):
            if self.tLiftoff is not None and self.tplus() >= tt:
                fn(self); self.sched.remove((tt, fn))
        for k in self.rcs_order: self.rcs[k]["duty"] = 0.0
        self.autopilot(dt)
        self.booster_attitude()
        # engines
        for k, e in self.engines.items():
            b = self.body_of(e["seg"])
            if b is not None: e["sim"].pa = atmosphere(b.alt)[0]
            e["sim"].step(dt)
        # propellant draw
        for seg in (self.segB, self.segU):
            ox = fu = 0.0
            for k in self.engines_on(seg):
                s = self.engines[k]["sim"]; ox += s.ox_flow(); fu += s.fuel_flow()
            seg.lox = max(0.0, seg.lox - ox * dt)
            seg.ch4 = max(0.0, seg.ch4 - fu * dt)
        # bodies (engines at / under the water first: tsr_water.update_engine_water)
        import tsr_water as tw
        tw.update_engine_water(self, dt)
        for b in list(self.bodies):
            self.integrate(b, dt)
        self.propulsion_post_step(dt)                                # PROPULSION HOOK
        self.fairing_step(dt)
        self.post_step()

    # --------------------------------------------------------------------------------------------- propulsion
    def tank_specs(self, seg):
        s = seg.spec
        out = []
        for role in ("lox", "ch4"):
            t = s[role]
            area = math.pi * R_IN * R_IN
            out.append((role, t, t["cap"] / t["rho"] / area * ULLAGE))
        return out

    def propulsion_post_step(self, dt):
        """FlightSim.propulsionPostStep: slosh / settling from the measured tank accelerations, then feed inputs."""
        if not hasattr(self, "kin"): self.kin = {}; self.held = set(); self.cutoffs = {}
        for b in self.bodies:
            for seg in b.segments:
                if "lox" in seg.spec: self.update_liquid(b, seg, dt)
        for k, e in self.engines.items():
            seg = e["seg"]; s = e["sim"]
            ox = seg.lox > 0; fu = seg.ch4 > 0
            depleted = not ox or not fu
            s.feedDepleted = depleted
            so = seg.slosh["lox"].settled() if ox else 0.0
            sf = seg.slosh["ch4"].settled() if fu else 0.0
            st = min(so, sf)
            s.feedReady = st >= 0.999 and not depleted
            s.feedGas = 0.0 if depleted else 1 - st
            if s.pending is not None and k not in self.held:
                self.held.add(k)
                self.event("ullage", k + (" start held: no propellant at the feed" if depleted else
                                          " start held: propellant unsettled, waiting for an ullage settle"))
            elif s.pending is None and k in self.held:
                self.held.discard(k)
                self.event("ullage", k + (" start abandoned: propellant never settled" if s.phase == "safed" else
                                          " propellant settled: start proceeds"))
            n = s.cutoffs + s.gasFailures
            if n > self.cutoffs.get(k, 0):
                self.cutoffs[k] = n
                self.event("feed", k + (" failed: gas ingested at the pump inlet (unsettled propellant)" if s.phase == "failure"
                                        else " shut down: propellant depleted"))

    def update_liquid(self, b, seg, dt):
        key = id(seg)
        comW = b.com_world()
        now = (b.vel, comW, b.w)
        k = self.kin.get(key)
        self.kin[key] = now
        if k is None: return
        kv, kc, kw = k
        rp = length(kc)
        g = mul(kc, -MU / (rp * rp * rp))
        dv = sub(b.vel, kv)
        aW = sub((dv[0] / dt, dv[1] / dt, dv[2] / dt), g)
        aB = qact(qconj(b.q), aW)
        w = b.w
        alpha = ((b.w[0] - kw[0]) / dt, (b.w[1] - kw[1]) / dt, (b.w[2] - kw[2]) / dt)
        qi = qconj(seg.rot)
        wT = qact(qi, w)
        com = b.mp[1]
        for role, t, height in self.tank_specs(seg):
            mass = seg.lox if role == "lox" else seg.ch4
            sl = seg.slosh[role]
            if mass <= 1: seg.slosh[role] = tp.SloshState(); continue
            area = math.pi * R_IN * R_IN
            h = mass / t["rho"] / area
            y = t["base"] + sl.u + max(sl.hs, h * 0.5)
            r = sub(seg.to_body((0.0, y, 0.0)), com)
            tang = cross(alpha, r)
            cent = cross(w, cross(w, r))
            aPt = add(add(aB, tang), cent)
            aT = qact(qi, aPt)
            aL = qact(qi, aB)
            travel = max(height - h, 0.0)
            tp.slosh_step(sl, aT[1], (aT[0], aT[2]), (aL[0], aL[2]), wT, mass, R_IN, h, travel, dt)

    def slosh_adjusted_torque(self, b, torque, I, com):
        """FlightSim.sloshAdjustedTorque: slosh-mass moments + the structure's inertia (I - sum m1 r^2) in pitch/yaw."""
        tq = ZERO; dx = 0.0; dz = 0.0; anyt = False
        for seg in b.segments:
            if "lox" not in seg.spec: continue
            for role in ("lox", "ch4"):
                mass = seg.lox if role == "lox" else seg.ch4
                sl = seg.slosh[role]
                if not (mass > 1 and sl.frac > 0): continue
                anyt = True
                ms = mass * sl.frac
                t = seg.spec[role]
                p = seg.to_body((sl.q[0], t["base"] + sl.u + sl.hs, sl.q[1]))
                r = sub(p, com)
                f = seg.vec_to_body(sl.force)
                tq = add(tq, cross(r, f))
                ry2 = r[1] * r[1]
                dx += ms * ry2
                dz += ms * ry2
        if not anyt: return torque
        sm = add(torque, tq)
        kx = I[0] / max(I[0] - dx, 0.2 * I[0])
        kz = I[2] / max(I[2] - dz, 0.2 * I[2])
        return (sm[0] * kx, sm[1], sm[2] * kz)

    # --------------------------------------------------------------------------------------------- dynamics
    def integrate(self, b, dt):
        b.update_mass()
        m, com, I = b.mp
        comW = b.com_world()
        r = comW; rr = length(r)
        b.alt = rr - RE
        if b.held:
            self.place_on_pad(b, self.t)
            b.alt = length(b.com_world()) - RE
            self.aero(b, comW, m, com)       # telemetry only
            import tsr_heating as th
            th.update_thermal(self, b, dt)
            return
        import tsr_ground as tg
        thrusting = any(e["seg"] in b.segments and e["sim"].thrust > 0 for e in self.engines.values())
        if b.resting:
            if not thrusting:
                tg.carry(b, self.t); return
            b.resting = False; b.still = 0.0
        # patched-conic gravity + J2 (FlightSim.gravityForce): Earth-referenced above the surface it is the original
        # point-mass expression plus J2; in the Moon's SOI the Moon's pull + the Moon's own acceleration
        if b.ref == "earth" and rr >= RE:
            F = mul(r, -MU * m / rr ** 3)
            if self.j2: F = add(F, mul(om.j2_accel(r, om.MU_E, om.J2_E, om.J2_RE), m))
        else:
            F = mul(om.soi_accel(r, b.ref, self.t, self.j2), m)
        Tb = ZERO
        Fng_b = ZERO
        # engines
        for k, e in self.engines.items():
            if e["seg"] not in b.segments: continue
            s = e["sim"]
            if s.thrust <= 0: continue
            seg = e["seg"]
            thrust = s.thrust * (1 - getattr(self, "engine_water", {}).get(k, 0.0))   # no thrust from a submerged nozzle
            fb = seg.vec_to_body(mul(s.gimbal.exhaust(), -thrust))
            pb = seg.to_body(e["spec"]["pivot"])
            Fng_b = add(Fng_b, fb)
            Tb = add(Tb, cross(sub(pb, com), fb))
        # RCS
        for k in self.rcs_order:
            th = self.rcs[k]
            if th["seg"] not in b.segments or th["duty"] <= 0: continue
            seg = th["seg"]; sp = th["spec"]
            fb = seg.vec_to_body(mul(sp["exhaust"], -sp["force"] * th["duty"]))
            pb = seg.to_body(sp["pos"])
            Fng_b = add(Fng_b, fb)
            Tb = add(Tb, cross(sub(pb, com), fb))
            seg.n2 = max(0.0, seg.n2 - sp["force"] * th["duty"] / (RCS_ISP * G0) * dt)
            self.n2Used += sp["force"] * th["duty"] / (RCS_ISP * G0) * dt
        fa, ta = self.aero(b, comW, m, com)
        import tsr_heating as th
        th.update_thermal(self, b, dt)
        Fng_b = add(Fng_b, fa)
        Tb = add(Tb, ta)
        import tsr_water as tw
        wr = tw.forces(self, b, self.t, self.t, getattr(self, "wave_origin", ZERO))
        tw.water_damage(self, b)
        wF, wT, wet, entry, buoy = wr["F"], wr["T"], wr["wet"], wr["entry"], wr["buoy"]
        # everything but the contact, as an ECI acceleration: friction / rolling resistance stop against it (static hold)
        acc = mul(add(add(F, qact(b.q, Fng_b)), wF), 1.0 / m)
        gF, gT, touching, vimp = tg.contact(b, self.t, acc)
        if touching:
            if not b.landed: self.event("impact", "%s touched down at %.1f m/s" % (b.name, vimp))
            b.landed = True
            Tb = add(Tb, gT)
            Fng_b = add(Fng_b, qact(qconj(b.q), gF))
        b.touching = touching
        if wet > 0:
            if b.wet == 0 and b.dry_time > 0.5 and entry is not None:
                vrel = sub(b.vel, cross(tg.EW, comW))
                if length(vrel) > 1:
                    if not hasattr(self, "splashes"): self.splashes = []
                    self.splashes.append(dict(t=self.t, pos=tg.earth_fixed(entry, self.t), energy=0.5 * m * dot(vrel, vrel)))
                if not b.landed: self.event("splashdown", "%s hit the water at %.1f m/s" % (b.name, length(vrel)))
            b.landed = True; b.dry_time = 0.0
            Tb = add(Tb, wT)
            Fng_b = add(Fng_b, qact(qconj(b.q), wF))
            if wet > 0.999 and buoy < m * MU / (rr * rr) and not b.sink_reported:
                b.sink_reported = True
                self.event("sinking", "%s is sinking to the seafloor" % b.name)
        else:
            b.dry_time += dt
        b.wet = wet
        b.nonGravAccelBody = mul(Fng_b, 1 / m)
        F = add(F, qact(b.q, Fng_b))
        # integrate (semi-implicit Euler about the CoM); in the water the added mass is implicit, per body axis
        wetb = wr["ma"][0] > 0 or wr["ma"][1] > 0 or wr["ma"][2] > 0
        if wetb:
            fbd = qact(qconj(b.q), F)
            meff = add((m, m, m), wr["ma"])
            b.vel = add(b.vel, qact(b.q, mul(hdiv(fbd, meff), dt)))
        else:
            b.vel = add(b.vel, mul(F, dt / m))
        comNew = add(comW, mul(b.vel, dt))
        Iw = hmul(I, b.w)
        gyro = cross(b.w, Iw)
        Tb = self.slosh_adjusted_torque(b, Tb, I, com)              # PROPULSION HOOK
        if wetb:
            b.w = add(b.w, mul(hdiv(sub(Tb, gyro), add(I, wr["ia"])), dt))
        else:
            b.w = add(b.w, mul(hdiv(sub(Tb, gyro), I), dt))
        if b.landed:
            wE = qact(qconj(b.q), tg.EW); wr = sub(b.w, wE); wl = length(wr)
            if wl > tg.MAX_SPIN: b.w = add(wE, mul(wr, tg.MAX_SPIN / wl))
        wq = (b.w[0], b.w[1], b.w[2], 0.0)
        dq = qmul(b.q, wq)
        b.q = qnorm((b.q[0] + dq[0] * 0.5 * dt, b.q[1] + dq[1] * 0.5 * dt, b.q[2] + dq[2] * 0.5 * dt, b.q[3] + dq[3] * 0.5 * dt))
        b.pos = sub(comNew, qact(b.q, com))
        vrel, wrel = tg.relative_motion(b)
        afloat = 0 < b.wet < 0.999
        if b.touching and not thrusting and not afloat and vrel < tg.SLEEP_SPEED and wrel < tg.SLEEP_RATE:
            b.still += dt
            if b.still >= tg.SLEEP_TIME: tg.sleep(b, self.t)
        else:
            b.still = 0.0

    def aero(self, b, comW, m, com):
        p, T, rho, a = atmosphere(b.alt)
        vrel = sub(b.vel, cross((0, 0, WE), comW))
        vb = qact(qconj(b.q), vrel)
        b.vrelBody = vb
        speed = length(vb)
        b.q_dyn = 0.5 * rho * speed * speed
        b.mach = speed / a if a > 1 else 0.0
        b.alpha = math.acos(clampd(vb[1] / speed, -1, 1)) if speed > 1 else 0.0
        if rho <= 0 or speed < 1e-3:
            b.aeroTorque = ZERO
            return ZERO, ZERO
        cfg = aero_config(b, self.fairing == "attached" or self.fairing == "opening",
                          self.fairing == "separated" and not self.payloadSep)
        mf = mach_factor(b.mach)
        if cfg["cna"] == 0.0:
            f = mul(vb, -0.5 * rho * speed * cfg["cd"] * cfg["aref"])
            L = cfg["L"]
            damp = 0.5 * rho * max(speed, 1) * 1.2 * L * L ** 3 / 48 * 0.2
            t = mul(b.w, -damp)
            b.aeroTorque = t
            return f, t
        fax = -0.5 * rho * abs(vb[1]) * vb[1] * cfg["cd"] * mf * cfg["aref"]
        vn = (vb[0], 0.0, vb[2])
        fn = mul(vn, -0.5 * rho * speed * cfg["cna"] * cfg["aref"])
        f = add((0, fax, 0), fn)
        t = cross(sub((0, cfg["cp"], 0), com), fn)
        L = cfg["L"]
        damp = 0.5 * rho * max(speed, 1) * 1.2 * 2 * R * L ** 3 / 48
        t = add(t, (-damp * b.w[0], -damp * 0.02 * b.w[1], -damp * b.w[2]))
        b.aeroTorque = t
        # payload heating while exposed and still attached to the upper stage
        return f, t

    # --------------------------------------------------------------------------------------------- fairing hinge phase
    def fairing_step(self, dt):
        if self.fairing != "opening": return
        ub = self.body_of(self.segU)
        m, c, I = self.segFp.spec["dry"]
        # hinge at (R, 0, 0) of the +X half (fairing frame); com relative to hinge
        dx = abs(c[0]) - R; dy = c[1]
        ih = I[2] + m * (dx * dx + dy * dy)
        th = self.fairingTheta
        # opening torque (positive opens): springs over the first 8 deg, aero wedge, thrust-acceleration closes it
        spring = 120_000.0 if th < 8 * math.pi / 180 else 0.0
        aeroT = ub.q_dyn * (2 * R * FAIRING_L * 0.8) * 1.2 * math.sin(th + 0.02) * 0.45 * FAIRING_L
        ay = ub.nonGravAccelBody[1]
        # rotating the half open about the hinge: CoM at (dx, dy) from the hinge; axial accel ay (inertial force -m*ay)
        # torque (opening sense) = -m*ay*(-dx*cos(th) - dy*sin(th))... use the exact lever of the current pose
        cx = dx * math.cos(th) + dy * math.sin(th)    # outward lever of the CoM about the hinge in the opened pose
        torque = spring + aeroT + m * ay * cx
        self.fairingRate += torque / ih * dt
        self.fairingRate = max(self.fairingRate, 0.0)
        self.fairingTheta += self.fairingRate * dt
        if self.fairingTheta >= 25 * math.pi / 180:
            self.release_fairing(ub)

    def half_pose_rel(self, side, th):
        """Rotation and translation of a fairing half (segment frame -> upper-body frame offset at the fairing base)."""
        rot = qaxis(-side * th, (0, 0, 1))
        hinge = (side * R, 0.0, 0.0)
        trans = sub(hinge, qact(rot, hinge))     # rotate about the hinge line
        return rot, trans

    def release_fairing(self, ub):
        th = self.fairingTheta; wrel = self.fairingRate
        self.fairing = "separated"
        self.bodyF = []
        for seg in (self.segFp, self.segFm):
            side = seg.spec["side"]
            rot, trans = self.half_pose_rel(side, th)
            ub.segments.remove(seg)
            base = add(seg.offset, trans)
            nb = Body(seg.spec["name"], [Segment(seg.spec, ZERO)])
            nb.q = qmul(ub.q, rot)
            nb.pos = ub.to_world(base)
            # velocity of the half's CoM: upper-body point velocity + hinge rotation
            comB = add(base, qact(rot, seg.spec["dry"][1]))
            hingeB = add(seg.offset, (side * R, 0, 0))
            wrelB = (0.0, 0.0, -side * wrel)
            vpt = add(ub.vel, qact(ub.q, cross(ub.w, sub(comB, ub.mp[1]))))
            vrot = qact(ub.q, cross(wrelB, sub(comB, hingeB)))
            kick = qact(ub.q, (side * 1.0, 0.3, 0.0))        # small separation impulse: ~1 m/s outward
            nb.vel = add(add(vpt, vrot), kick)
            nb.w = qact(qconj(rot), add(ub.w, wrelB))
            nb.update_mass()
            self.bodies.append(nb)
            self.bodyF.append(nb)
        ub.update_mass()
        self.event("fairingFree", "Fairing halves free (opened %.0f deg)" % (th * 180 / math.pi))

    # --------------------------------------------------------------------------------------------- staging
    def stage_separation(self):
        stack = self.bodies[0]
        ub = Body("upper", [s for s in stack.segments if s is not self.segB])
        for s in ub.segments: s.offset = sub(s.offset, (0, B_TOP, 0))
        ub.q = stack.q; ub.pos = stack.to_world((0, B_TOP, 0)); ub.w = stack.w
        ub.update_mass()
        stack.segments = [self.segB]; stack.name = "booster"
        comS = stack.com_world()
        stack.update_mass()
        vS = stack.vel
        wW = qact(stack.q, stack.w)
        ub.vel = add(vS, cross(wW, sub(ub.com_world(), comS)))
        stack.vel = add(vS, cross(wW, sub(stack.com_world(), comS)))
        # pneumatic pushers: 160 kN*s along the axis
        J = 160_000.0
        ax = qact(stack.q, (0, 1, 0))
        ub.vel = add(ub.vel, mul(ax, J / ub.mp[0]))
        stack.vel = add(stack.vel, mul(ax, -J / stack.mp[0]))
        self.bodies.append(ub)
        self.bodyB = stack; self.bodyU = ub

    def payload_separation(self):
        ub = self.body_of(self.segU)
        ub.segments.remove(self.segP)
        pb = Body("payload", [Segment(self.segP.spec, ZERO)])
        pb.q = ub.q; pb.pos = ub.to_world(self.segP.offset); pb.w = ub.w
        comU = ub.com_world()
        ub.update_mass(); pb.update_mass()
        wW = qact(ub.q, ub.w)
        v0 = ub.vel
        pb.vel = add(v0, cross(wW, sub(pb.com_world(), comU)))
        ub.vel = add(v0, cross(wW, sub(ub.com_world(), comU)))
        ax = qact(ub.q, (0, 1, 0))
        J = 0.3 * pb.mp[0] * ub.mp[0] / (pb.mp[0] + ub.mp[0])   # 0.3 m/s relative
        pb.vel = add(pb.vel, mul(ax, J / pb.mp[0]))
        ub.vel = add(ub.vel, mul(ax, -J / ub.mp[0]))
        self.bodies.append(pb); self.bodyP = pb
        self.payloadSep = True

    # --------------------------------------------------------------------------------------------- autopilot
    def usable(self, seg, reserve):
        """Usable propellant (kg) above a reserve fraction of the full load, limited by the scarcer tank at MR."""
        lox_cap = seg.spec["lox"]["cap"]; ch4_cap = seg.spec["ch4"]["cap"]
        lox = seg.lox - reserve * lox_cap; ch4 = seg.ch4 - reserve * ch4_cap
        return max(0.0, min(lox * (1 + MR) / MR, ch4 * (1 + MR)))

    def autopilot(self, dt):
        ph = self.phase
        stack = self.bodies[0]
        if ph == "prelaunch":
            if not self.ignited:
                for k in self.engines_on(self.segB):
                    if self.engines[k]["enabled"]: self.engines[k]["sim"].request_start()
                self.ignited = True
                self.event("ignition", "Ignition sequence start: %d engines" % sum(1 for k in self.engines_on(self.segB) if self.engines[k]["enabled"]))
            run = [self.engines[k] for k in self.engines_on(self.segB) if self.engines[k]["enabled"]]
            ok = all(e["sim"].phase == "mainstage" for e in run)
            thrust = sum(e["sim"].thrust for e in run)
            if ok and run and thrust > 1.2 * stack.mp[0] * G0:
                stack.held = False
                self.tLiftoff = self.t
                self.enter_phase("vertical")
                self.event("liftoff", "Liftoff, T/W %.2f" % (thrust / (stack.mp[0] * G0)))
            self.control_none()
            return
        if ph in ("vertical", "pitchKick", "gravityTurn", "guidedAscent"):
            self.booster_guidance(dt)
            return
        if ph == "mecoCoast":
            self.hold_attitude(self.bodies[0])
            if self.phaseT >= 2.0:
                self.stage_separation()
                self.sep = self.t
                self.event("stageSep", "Stage separation (pneumatic pushers)")
                self.enter_phase("s2Coast")
            return
        if ph == "s2Coast":
            ub = self.bodyU
            self.hold_attitude(ub, ullage=True)
            self.track_clearance()
            if self.phaseT >= 4.5 and self.engines["upper.engine.0"]["sim"].phase in ("safed", "purge", "shutdown"):
                if self.engines["upper.engine.0"]["enabled"]:
                    self.engines["upper.engine.0"]["sim"].throttleCmd = 1.0
                    self.engines["upper.engine.0"]["sim"].request_relight()
            if self.engines["upper.engine.0"]["sim"].phase == "mainIgnition" and self.ses is None:
                self.ses = self.t
                self.sesInfo = self.snapshot(ub)
                self.event("SES", "Second-stage engine start")
                self.peg_init()
                self.enter_phase("s2Burn")
            return
        if ph == "s2Burn":
            self.s2_guidance(dt)
            return
        if ph in ("circCoast", "circBurn"):
            self.circularize(dt)
            return
        if ph == "secoCoast":
            ub = self.bodyU
            self.hold_attitude(ub)
            if not self.secoChecked and self.phaseT >= 2.0:
                # after the shutdown tail-off: is the orbit good, or is a circularization burn needed?
                self.secoChecked = True
                self.after_seco()
                if self.phase != "secoCoast": return
            if self.phaseT >= 10.0 and not self.payloadSep and self.secoChecked:
                if self.fairing == "attached": self.separate_fairing("autopilot")
                if self.fairing == "separated":
                    self.payload_separation()
                    self.paySepT = self.t
                    self.event("payloadSep", "Payload separation (banana deployed)")
                    self.enter_phase("done")
            return
        if ph == "done":
            self.hold_attitude(self.bodyU)
            return

    def enter_phase(self, p): self.phase = p; self.phaseT = 0.0

    def control_none(self):
        for k, e in self.engines.items(): e["sim"].gimbal.cmdPitch = 0.0; e["sim"].gimbal.cmdYaw = 0.0
        for k in self.rcs_order: self.rcs[k]["duty"] = 0.0

    # ---------------------------------------------------------------- booster
    def booster_guidance(self, dt):
        b = self.bodies[0]
        comW = b.com_world()
        rhat, th_hat = self.plane_frame(comW)
        vrel = sub(b.vel, cross((0, 0, WE), comW))
        vin = sub(vrel, mul(self.n_hat, dot(vrel, self.n_hat)))
        vup = dot(b.vel, rhat)
        ph = self.phase
        # engine-out bookkeeping and re-planning; relight an engine the player switched back on
        self.engine_out_manager(b)
        for k in self.engines_on(self.segB):
            e = self.engines[k]
            if k in self.engineOutHandled and e["enabled"] and e["sim"].phase in ("safed", "purge"):
                e["sim"].request_relight(); self.engineOutHandled.discard(k)
                self.event("replan", "%s relit" % k)
        if ph == "vertical":
            d = rhat
            if vup > 40.0:
                self.enter_phase("pitchKick"); self.kickT0 = self.t
                self.event("pitchKick", "Pitch kick")
        elif ph == "pitchKick":
            kick = min(KICK_ANGLE, KICK_RATE * (self.t - self.kickT0))
            d = add(mul(rhat, math.cos(kick)), mul(th_hat, math.sin(kick)))
            vpitch = math.atan2(dot(vin, th_hat), dot(vin, rhat))     # from vertical
            if kick >= KICK_ANGLE and vpitch >= KICK_ANGLE:
                self.enter_phase("gravityTurn"); self.event("gravityTurn", "Gravity turn (zero angle of attack)")
        elif ph == "gravityTurn":
            # zero-alpha gravity turn, held to the nominal flight-path profile gamma(v) by a q-alpha-limited
            # correction: with an engine out the turn would flatten, the correction lofts it back
            vmag = length(vin)
            grel = math.atan2(dot(vin, rhat), dot(vin, th_hat))
            gref = interp(GT_PROFILE, vmag) * math.pi / 180
            amax = min(ALPHA_CAP_GT, QALPHA_MAX / max(b.q_dyn, 1.0)) * math.pi / 180
            delta = clampd(K_GT * (gref - grel), -amax, amax) if vmag > GT_PROFILE[0][0] else 0.0
            th = grel + delta
            d = add(mul(th_hat, math.cos(th)), mul(rhat, math.sin(th)))
            if b.alt > GUIDED_ALT and self.maxQ > 0 and b.q_dyn < GUIDED_Q:
                self.enter_phase("guidedAscent")
                self.gammaRef = math.atan2(dot(b.vel, rhat), dot(b.vel, th_hat))
                self.event("guidedAscent", "Closed-loop ascent: flight-path angle to MECO target")
        else:
            # re-planned every step: time to MECO from the usable propellant and the live mass flow (an engine out
            # stretches it), flight-path-angle reference ramps to the MECO target over that time, thrust pitched
            # above the velocity vector within a q-alpha limit to track it
            usable = self.usable(self.segB, MECO_RESERVE)
            mdot = sum(self.engines[k]["sim"].massFlow for k in self.engines_on(self.segB))
            trem = usable / max(mdot, 1.0)
            frac = self.thrust_fraction()
            g_end = (GAMMA_MECO + LOFT_PER_LOST_THRUST * (1 - frac)) * math.pi / 180
            self.gammaRef += (g_end - self.gammaRef) * dt / max(trem, 1.0)
            gam = math.atan2(dot(b.vel, rhat), dot(b.vel, th_hat))
            amax = min(ALPHA_CAP, QALPHA_MAX / max(b.q_dyn, 1.0)) * math.pi / 180
            delta = clampd(K_GAMMA * (self.gammaRef - gam), -amax, amax)
            th = gam + delta
            d = add(mul(th_hat, math.cos(th)), mul(rhat, math.sin(th)))
        # throttle
        self.booster_throttle(b)
        self.attitude_control(b, d, dt)
        # MECO
        if ph != "vertical" and self.usable(self.segB, MECO_RESERVE) <= 0 or not any(
                self.engines[k]["sim"].running() for k in self.engines_on(self.segB)):
            for k in self.engines_on(self.segB): self.engines[k]["sim"].request_shutdown()
            self.meco = self.t
            self.mecoInfo = self.snapshot(b)
            self.event("MECO", "MECO: all engines shut down together")
            self.enter_phase("mecoCoast")

    def thrust_fraction(self):
        n = sum(1 for k in self.engines_on(self.segB) if self.engines[k]["enabled"] and self.engines[k]["sim"].phase in ("mainstage", "ramp", "mainIgnition"))
        return n / 9.0

    def engine_out_manager(self, b):
        for k in self.engines_on(self.segB):
            e = self.engines[k]
            if k in self.engineOutHandled: continue
            if not e["enabled"] or e["sim"].phase in ("shutdown", "purge", "safed"):
                self.engineOutHandled.add(k)
                # static torque needed by the remaining thrust centroid
                run = [self.engines[j] for j in self.engines_on(self.segB) if j not in self.engineOutHandled and self.engines[j]["enabled"]]
                n = len(run)
                if n == 0: return
                cx = sum(e2["spec"]["pivot"][0] for e2 in run) / n
                cz = sum(e2["spec"]["pivot"][2] for e2 in run) / n
                off = math.hypot(cx, cz)
                arm = max(b.mp[1][1] - B_ENGINE_PIVOT_Y, 1.0)
                trim = math.atan2(off, arm) * 180 / math.pi
                self.event("engineOut", "%s out: %d engines left; thrust centroid offset %.2f m -> %.2f deg trim" % (k, n, off, trim))
                if trim > 0.5 * 6.0 and e["spec"]["ring"]:
                    px, pz = e["spec"]["pivot"][0], e["spec"]["pivot"][2]
                    best = None
                    for j in self.engines_on(self.segB):
                        e2 = self.engines[j]
                        if j in self.engineOutHandled or not e2["spec"]["ring"]: continue
                        dd = e2["spec"]["pivot"][0] * px + e2["spec"]["pivot"][2] * pz
                        if best is None or dd < best[0]: best = (dd, j)
                    if best:
                        self.engines[best[1]]["sim"].request_shutdown()
                        self.event("replan", "Opposite engine %s shut down to balance thrust" % best[1])
                self.event("replan", "Re-plan: throttle up remaining engines, longer burn (MECO re-predicted), MECO flight-path target +%.1f deg"
                           % (LOFT_PER_LOST_THRUST * (1 - self.thrust_fraction())))
                self.trimInfo.append((k, round(off, 3), round(trim, 3)))

    def booster_throttle(self, b):
        run = [self.engines[k] for k in self.engines_on(self.segB) if self.engines[k]["enabled"] and self.engines[k]["sim"].running()]
        if not run: return
        m = b.mach
        bucket = 1 - (1 - BUCKET_MIN) * smoothstep(0.70, 0.90, m) * (1 - smoothstep(1.25, 1.55, m))
        if bucket < 0.99 and self.bucketState == 0:
            self.bucketState = 1; self.event("throttleBucket", "Max-Q throttle bucket")
        if self.bucketState == 1 and bucket >= 0.999 and m > 1.55:
            self.bucketState = 2; self.event("throttleUp", "Throttle up after max-Q")
        base = min(1.0, bucket * 9.0 / len(run))
        f100 = sum(e["sim"].full_thrust_estimate() for e in run)
        lim = A_MAX_B * G0 * b.mp[0] / max(f100, 1.0)
        thr = clampd(min(base, lim), 0.4, 1.0)
        for e in run: e["sim"].throttleCmd = clampd(thr + e["diff"], 0.4, 1.0)

    # ---------------------------------------------------------------- second stage (PEG)
    def peg_state(self, b):
        comW = b.com_world()
        r = length(comW)
        rhat, th_hat = self.plane_frame(comW)
        vr = dot(b.vel, rhat); vt = dot(b.vel, th_hat); vn = dot(b.vel, self.n_hat)
        e = self.engines["upper.engine.0"]["sim"]
        ve = e.vacuum_ve()                                    # vacuum exhaust velocity of the RVac
        thr = e.full_thrust_estimate() * clampd(e.throttleCmd, e.d["minThrottle"], 1.0)
        a = max(thr / b.mp[0], 0.5)
        return r, vr, vt, vn, ve, a, rhat, th_hat

    # ---------------------------------------------------------------- launch target (FlightSim+Orbit)
    def set_orbit_target(self, periapsis_alt, apoapsis_alt=None, inclination_deg=None):
        pe = max(periapsis_alt, MIN_TARGET_ALT)
        self.rT = RE + pe; self.rTnominal = self.rT
        self.rApoT = RE + apoapsis_alt if (apoapsis_alt is not None and apoapsis_alt > pe + 1) else None
        if inclination_deg is not None:
            i = min(max(math.radians(inclination_deg), PAD_LAT), math.pi - PAD_LAT)
            self.n_hat = ascent_plane(i); self.incTarget = i; self.pegYawMax = PEG_YAW_MAX_TARGETED
        else:
            self.n_hat = NORTH0; self.incTarget = None; self.pegYawMax = PEG_YAW_MAX

    def target_plane(self, inc, b):
        r = b.com_world(); up = norm(r)
        vh = sub(b.vel, mul(up, dot(b.vel, up)))
        d = om.horizontal_direction(r, inc, vh)
        return norm(cross(up, d))

    def peg_target_vt(self):
        if self.rApoT is None: return math.sqrt(MU / self.rT)
        return math.sqrt(MU * (2 / self.rT - 2 / (self.rT + self.rApoT)))

    def peg_target_energy(self):
        if self.rApoT is None: return -MU / (2 * self.rT)
        return -MU / (self.rT + self.rApoT)

    def peg_init(self):
        b = self.bodyU
        if self.incTarget is not None: self.n_hat = self.target_plane(self.incTarget, b)
        r, vr, vt, vn, ve, a, rhat, th_hat = self.peg_state(b)
        rT = self.rT; vtT = self.peg_target_vt()
        dv0 = (rT * vtT - r * vt) / ((r + rT) / 2) + 0.6 * abs(vr)
        tau = ve / a
        self.peg = dict(A=0.0, B=0.0, T=tau * (1 - math.exp(-dv0 / ve)), t0=self.t, last=-1e9, frozen=False, good=0, short=0, dv=dv0, bad=0, ok=0, fallback=False)
        for _ in range(PEG_INIT_ITERS): self.peg_update(init=True)

    def peg_solve(self, T):
        """One PEG major cycle at time-to-go T. Returns (A, B, Tnew, dv) or None when the solution is not usable."""
        b = self.bodyU
        r, vr, vt, vn, ve, a, rhat, th_hat = self.peg_state(b)
        tau = ve / a
        T = clampd(T, 1.0, tau * 0.98)
        rT = self.rT; vtT = self.peg_target_vt()
        b0 = -ve * math.log(1 - T / tau)
        b1 = b0 * tau - ve * T
        c0 = b0 * T - b1
        c1 = c0 * tau - ve * T * T / 2
        mb0 = 0.0 - vr
        mb1 = rT - r - vr * T
        det = b0 * c1 - b1 * c0
        if abs(det) < 1e-9: return None
        A = (c1 * mb0 - b1 * mb1) / det
        B = (-c0 * mb0 + b0 * mb1) / det
        h = r * vt; hT = rT * vtT; dh = hT - h
        rbar = (r + rT) / 2
        C = (MU / (r * r) - vt * vt / r) / a
        fr = A + C
        aT = a / (1 - T / tau)
        CT = (MU / (rT * rT) - vtT * vtT / rT) / aT
        frT = A + B * T + CT
        frdot = (frT - fr) / T
        fth = 1 - fr * fr / 2
        fthd = -fr * frdot
        fthdd = -frdot * frdot / 2
        den = fth + fthd * tau + fthdd * tau * tau
        if abs(den) < 1e-6: return None
        dv = (dh / rbar + ve * T * (fthd + fthdd * tau) + fthdd * ve * T * T / 2) / den
        if not (dv > 0) or abs(fr) > PEG_FR_MAX or abs(frT) > PEG_FR_MAX: return None
        Tn = tau * (1 - math.exp(-dv / ve))
        return A, B, Tn, dv

    def peg_update(self, init=False):
        P = self.peg
        tgo = P["T"] if init else P["T"] - (self.t - P["t0"])
        sol = self.peg_solve(tgo)
        if sol is None:
            if init: P["T"] = P["T"] * 1.1
            P["last"] = self.t
            if not init:
                P["bad"] += 1; P["ok"] = 0
                if P["bad"] >= PEG_BAD_LIMIT and not P["fallback"]:
                    P["fallback"] = True
                    self.event("replan", "PEG has no solution from this state: best-effort climb-and-accelerate steering")
            return
        A, B, Tn, dv = sol
        if not init:
            P["bad"] = 0; P["ok"] += 1
            if P["fallback"] and P["ok"] >= 4:
                P["fallback"] = False
                self.event("replan", "PEG re-converged: closed-loop insertion resumed")
        Tn = tgo + PEG_RELAX * (Tn - tgo)
        P.update(A=A, B=B, T=Tn, t0=self.t, last=self.t, dv=dv)
        if init: return
        P["good"] += 1
        # best achievable orbit: propellant to go vs what is left (needs a converged solution, three cycles running)
        b = self.bodyU
        e = self.engines["upper.engine.0"]["sim"]
        r, vr, vt, vn, ve, a, rhat, th_hat = self.peg_state(b)
        need = b.mp[0] * (1 - math.exp(-dv / ve))
        have = self.usable(self.segU, S2_RESERVE)
        P["short"] = P["short"] + 1 if (P["good"] > 5 and need > have) else 0
        if P["short"] >= 3 and self.rApoT is not None:
            ra = self.rApoT; raN = ra - RETARGET_STEP
            self.rApoT = raN if raN > self.rT + 1 else None
            P["short"] = 0
            self.event("replan", "S2 propellant short by %.1f t: target apoapsis %.0f -> %.0f km" % ((need - have) / 1000, (ra - RE) / 1000, ((self.rApoT or self.rT) - RE) / 1000))
        elif P["short"] >= 3 and self.rT > RE + MIN_TARGET_ALT:
            old = self.rT
            self.rT = max(self.rT - RETARGET_STEP, RE + MIN_TARGET_ALT)
            self.shortfall = self.rTnominal - self.rT
            P["short"] = 0
            self.event("replan", "S2 propellant short by %.1f t: re-target %.0f -> %.0f km circular" % ((need - have) / 1000, (old - RE) / 1000, (self.rT - RE) / 1000))

    def s2_guidance(self, dt):
        b = self.bodyU
        e = self.engines["upper.engine.0"]
        s = e["sim"]
        P = self.peg
        tgo = P["T"] - (self.t - P["t0"])
        if not P["frozen"] and self.t - P["last"] >= PEG_CYCLE:
            if tgo > PEG_FREEZE: self.peg_update()
            else: P["frozen"] = True
        if P["frozen"] and tgo < -PEG_FREEZE and not P["fallback"]:
            # overdue without reaching the cutoff energy (an engine-out or a bad estimate): re-converge from here
            self.event("replan", "PEG re-converge (cutoff overdue)")
            self.peg_init()
        r, vr, vt, vn, ve, a, rhat, th_hat = self.peg_state(b)
        C = (MU / (r * r) - vt * vt / r) / a
        if P["fallback"]:
            vr_cmd = clampd((self.rT - r) / 40.0, -100.0, 250.0)
            fr = clampd(C + (vr_cmd - vr) / (a * 15.0), -0.3, 0.95)
        else:
            fr = clampd(P["A"] + P["B"] * (self.t - P["t0"]) + C, -0.95, 0.95)
        tg = max(P["T"] - (self.t - P["t0"]), 5.0)
        fn = clampd(-vn / (a * max(tg, 20.0)), -self.pegYawMax, self.pegYawMax)
        if self.incTarget is not None:
            Tg = max(tg, 20.0)
            z = dot(b.com_world(), self.n_hat)
            fn = clampd((-4 * vn / Tg - 6 * z / (Tg * Tg)) / a, -self.pegYawMax, self.pegYawMax)
        ft = math.sqrt(max(1 - fr * fr - fn * fn, 0.0))
        d = add(add(mul(rhat, fr), mul(th_hat, ft)), mul(self.n_hat, fn))
        # throttle: acceleration limit
        f100 = s.full_thrust_estimate()
        s.throttleCmd = clampd(A_MAX_U * G0 * b.mp[0] / max(f100, 1.0), 0.4, 1.0)
        self.attitude_control(b, d, dt)
        # fairing: autopilot jettison when free-molecular heating is low enough
        if self.fairing == "attached":
            comW = b.com_world()
            vrel = sub(b.vel, cross((0, 0, WE), comW))
            fmh = 0.5 * atmosphere(b.alt)[2] * length(vrel) ** 3
            if (b.alt >= 110_000 and fmh < 1135.0) or b.alt >= 125_000:
                self.separate_fairing("autopilot")
        # cutoff
        energy = dot(b.vel, b.vel) / 2 - MU / length(b.com_world())
        eT = self.peg_target_energy()
        # predict the shutdown tail-off (chamber pressure decays with tau = 0.12 s): cut early by that impulse
        energy += length(b.vel) * (s.thrust / b.mp[0]) * SECO_TAIL
        out = self.usable(self.segU, 0.0) <= 0 or not e["enabled"] or not s.running()
        cut = energy >= eT
        if P["fallback"]:
            # best effort: stop once the apoapsis reaches the target; the circularization burn there does the rest
            apo_, peri_, _, _, _ = orbit_apsides(b.com_world(), b.vel)
            cut = apo_ >= self.rT - RE
        if cut or out:
            s.request_shutdown()
            self.seco = self.t
            self.secoInfo = self.snapshot(b)
            self.event("SECO", "SECO" + (" (propellant depleted / engine out)" if out and not cut else ""))
            self.enter_phase("secoCoast")
            self.secoChecked = False

    def after_seco(self):
        b = self.bodyU
        apo, peri, _, _, _ = orbit_apsides(b.com_world(), b.vel)
        e = self.engines["upper.engine.0"]
        if (peri is not None and peri < self.rT - RE - CIRC_TOL and self.usable(self.segU, 0.0) > 0 and e["enabled"]
                and apo != float("inf")):
            self.event("replan", "Periapsis %.0f km below target: coast to apoapsis (%.0f km) and circularize" % (peri / 1000, apo / 1000))
            self.enter_phase("circCoast")
        else:
            self.enter_phase("secoCoast")

    def circ_dir(self, b):
        comW = b.com_world()
        rhat, th_hat = self.plane_frame(comW)
        r, vr, vt, vn, ve, a, _, _ = self.peg_state(b)
        fr = clampd(-vr / (a * 20.0), -0.2, 0.2)
        fn = clampd(-vn / (a * 20.0), -0.05, 0.05)
        ft = math.sqrt(max(1 - fr * fr - fn * fn, 0.0))
        return add(add(mul(rhat, fr), mul(th_hat, ft)), mul(self.n_hat, fn))

    def circularize(self, dt):
        b = self.bodyU
        e = self.engines["upper.engine.0"]; s = e["sim"]
        r, vr, vt, vn, ve, a, rhat, th_hat = self.peg_state(b)
        apo, peri, _, _, h = orbit_apsides(b.com_world(), b.vel)
        if self.phase == "circCoast":
            ra = apo + RE
            dv = math.sqrt(MU / ra) - length(h) / ra
            # burn centred on apoapsis: half-Δv time by the rocket equation at the planned throttle (BurnVehicle)
            f_full = s.full_thrust_estimate()
            thr = clampd(A_MAX_U * G0 * b.mp[0] / max(f_full, 1.0), 0.4, 1.0)
            veh = dict(thrust=f_full * thr, ve=ve, mass=b.mp[0])
            t_half = om.burn_time(veh, max(dv, 0.0) / 2)
            if t_half is None: t_half = max(dv, 0.0) / a / 2
            t_apo = time_to_apoapsis(b.com_world(), b.vel)
            lead = t_half + IGNITION_LEAD
            self.attitude_control(b, self.circ_dir(b), dt, ullage=t_apo < lead + 8.0)
            if t_apo <= lead and s.phase in ("safed", "purge", "shutdown"):
                s.throttleCmd = 1.0
                s.request_relight()
                self.event("circBurn", "Circularization burn: second-stage relight")
                self.enter_phase("circBurn")
            return
        s.throttleCmd = clampd(A_MAX_U * G0 * b.mp[0] / max(s.full_thrust_estimate(), 1.0), 0.4, 1.0)
        self.attitude_control(b, self.circ_dir(b), dt, ullage=not s.running())
        # circular at the current apoapsis (or the target, if lower): cut on orbital energy, tail-off predicted
        ra = min(self.rT, apo + RE) if peri is not None else self.rT
        energy = dot(b.vel, b.vel) / 2 - MU / length(b.com_world()) + length(b.vel) * (s.thrust / b.mp[0]) * SECO_TAIL
        e_cut = -MU / (2 * ra)
        if self.rApoT is not None and peri is not None:
            ra_now = apo + RE
            e_cut = -MU / (ra_now + min(self.rT, ra_now))
        out = self.usable(self.segU, 0.0) <= 0 or not e["enabled"] or (self.phaseT > 5.0 and not s.running())
        if (s.running() and energy >= e_cut) or out:
            s.request_shutdown()
            self.seco = self.t
            self.secoInfo = self.snapshot(b)
            self.event("SECO", "SECO-2 (circularization complete)" if not out else "SECO-2 (propellant depleted)")
            self.enter_phase("secoCoast")
            self.secoChecked = True

    # ---------------------------------------------------------------- attitude control & allocation
    def hold_attitude(self, b, ullage=False):
        if self.cmd.get("dir") is None: self.cmd["dir"] = qact(b.q, (0, 1, 0))
        self.attitude_control(b, self.cmd["dir"], Sim.DT, ullage=ullage)

    def attitude_control(self, b, d, dt, ullage=False):
        self.cmd["dir"] = d
        m, com, I = b.mp
        yw = qact(b.q, (0, 1, 0)); zw = qact(b.q, (0, 0, 1))
        e = cross(yw, d)
        s = length(e); c = dot(yw, d)
        ang = math.atan2(s, c)
        ew = mul(e, ang / s) if s > 1e-9 else ZERO
        eb = qact(qconj(b.q), ew)
        zref = mul(self.n_hat, -1)
        zt = sub(zref, mul(yw, dot(zref, yw)))
        roll = 0.0
        if length(zt) > 1e-6:
            zt = norm(zt)
            roll = math.atan2(dot(cross(zw, zt), yw), dot(zw, zt))
        E = (clampd(eb[0], -0.2, 0.2), clampd(roll, -0.3, 0.3), clampd(eb[2], -0.2, 0.2))
        wn = WN_ATT; z = 0.9
        wr = WN_ROLL
        alpha = (wn * wn * E[0] - 2 * z * wn * b.w[0], wr * wr * E[1] - 2 * z * wr * b.w[1], wn * wn * E[2] - 2 * z * wn * b.w[2])
        tau = hmul(I, alpha)
        tau = sub(tau, b.aeroTorque)
        rem = self.allocate_gimbal(b, tau)
        self.allocate_rcs(b, rem, ullage)

    def allocate_gimbal(self, b, tau):
        m, com, I = b.mp
        eng = [self.engines[k] for k in self.engines if self.engines[k]["seg"] in b.segments]
        run = [e for e in eng if e["sim"].thrust > 0.05 * e["sim"].d["thrustSL"] and e["sim"].running()]
        for e in eng:
            if e not in run: e["sim"].gimbal.cmdPitch = 0.0; e["sim"].gimbal.cmdYaw = 0.0
        if not run: return tau
        Sy = 0.0; t0x = 0.0; t0z = 0.0; Sr2 = 0.0; Srx = 0.0; Srz = 0.0; Syx = 0.0; Syz = 0.0
        rel = []
        for e in run:
            p = sub(e["seg"].to_body(e["spec"]["pivot"]), com)
            T = e["sim"].thrust
            rel.append(p)
            Sy += T * p[1]; t0x += -p[2] * T; t0z += p[0] * T; Sr2 += T * (p[0] ** 2 + p[2] ** 2)
            Srx += T * p[0]; Srz += T * p[2]; Syx += T * p[1] * p[0]; Syz += T * p[1] * p[2]
        # small-angle torque model (common pitch pc / yaw yc on every engine + roll twist k: p_i -= k*x_i, y_i -= k*z_i):
        #   tau_x = Sy*pc - Syx*k + t0x ;  tau_y = -Srx*pc - Srz*yc + Sr2*k ;  tau_z = Sy*yc - Syz*k + t0z
        pc, yc, k = solve3(((Sy, 0.0, -Syx), (-Srx, -Srz, Sr2), (0.0, Sy, -Syz)),
                           (tau[0] - t0x, tau[1], tau[2] - t0z), roll=len(run) > 1 and Sr2 > 1)
        ach = [0.0, 0.0, 0.0]
        maxsat = 0.0
        for e, p in zip(run, rel):
            g = e["sim"].gimbal
            pi = clampd(pc - k * p[0], -g.maxAngle, g.maxAngle)
            yi = clampd(yc - k * p[2], -g.maxAngle, g.maxAngle)
            g.cmdPitch = pi; g.cmdYaw = yi
            T = e["sim"].thrust
            ach[0] += p[1] * T * pi - p[2] * T
            ach[1] += T * (-p[2] * yi - p[0] * pi)
            ach[2] += p[0] * T + p[1] * T * yi
            maxsat = max(maxsat, abs(pc) / g.maxAngle, abs(yc) / g.maxAngle)
        rem = (tau[0] - ach[0], tau[1] - ach[1], tau[2] - ach[2])
        # differential throttle trim (booster, >1 engine): slow trim toward cancelling the leftover pitch/yaw torque
        if len(run) > 1:
            den = sum(p[0] ** 2 + p[2] ** 2 for p in rel)
            nom = run[0]["sim"].d["thrustSL"]
            dts = [(-p[2] * rem[0] + p[0] * rem[2]) / den if (maxsat > 0.7 and den > 1e-6) else 0.0 for p in rel]
            top = max(dts)
            for e, dT in zip(run, dts):
                want = clampd((dT - top) / nom, -0.10, 0.0)
                e["diff"] += (want - e["diff"]) * min(1.0, Sim.DT / 1.0)
        return rem

    def rcs_alpha(self, b):
        """Angular acceleration (body x, y, z) the RCS of body b can give in either direction (0.35 x the one-sided
        torque capacity: a request on the pitch/yaw diagonal still fits without saturating every port). Mirror of FlightSim.rcsAngularAuthority."""
        m, com, I = b.mp
        pos = [0.0, 0.0, 0.0]; neg = [0.0, 0.0, 0.0]
        for k in self.rcs_order:
            th = self.rcs[k]; seg = th["seg"]
            if seg not in b.segments or not th["enabled"] or seg.n2 <= 0.1: continue
            sp = th["spec"]
            f = seg.vec_to_body(mul(sp["exhaust"], -1.0))
            tq = mul(cross(sub(seg.to_body(sp["pos"]), com), f), sp["force"])
            for i in range(3):
                pos[i] += max(tq[i], 0.0); neg[i] += max(-tq[i], 0.0)
        return tuple(0.35 * min(pos[i], neg[i]) / max(I[i], 1.0) for i in range(3))

    def booster_attitude(self):
        """Spent booster after staging: cold-gas RCS attitude control (no aero surfaces). Holds the separation
        attitude for BOOSTER_FLIP_DELAY s (clears the upper stage), then flips engines-first into the airflow
        (body +Y against the air-relative velocity) and holds that for entry, rate-limited by the RCS authority.
        Hands over to the aerodynamics (engine-first is the stable attitude) above BOOSTER_RCS_QMAX."""
        b = self.bodyB
        if b is None or self.sep is None or b.landed or b.held: return
        if self.segB.n2 <= 0.1 or b.q_dyn > BOOSTER_RCS_QMAX: return
        m, com, I = b.mp
        comW = b.com_world()
        vair = sub(b.vel, cross((0.0, 0.0, WE), comW))
        yw = qact(b.q, (0.0, 1.0, 0.0))
        if self.boosterCmd is None: self.boosterCmd = yw
        if self.t - self.sep < BOOSTER_FLIP_DELAY:
            return                                   # coast clear of the upper stage first (no RCS)
        if length(vair) < 50.0:
            d = self.boosterCmd
        else:
            d = mul(norm(vair), -1.0)
            if self.boosterMode == "none":
                self.boosterMode = "flip"; self.event("boosterFlip", "Booster flip (RCS): engines first into the airflow")
        e = cross(yw, d); sn = length(e); c = dot(yw, d)
        if sn < 1e-6:
            ew = ZERO if c > 0 else mul(qact(b.q, (1.0, 0.0, 0.0)), math.pi)
        else:
            ew = mul(e, math.atan2(sn, c) / sn)
        eb = qact(qconj(b.q), ew)
        ang = math.atan2(sn, c)
        if self.boosterMode == "flip" and ang < 10.0 * math.pi / 180:
            self.boosterMode = "entry"; self.event("boosterEntryAttitude", "Booster engines-first, holding for entry")
        aA = self.rcs_alpha(b)
        wc = [0.0, 0.0, 0.0]
        for i in (0, 2):
            ei = eb[i]
            mag = min(BOOSTER_WMAX, math.sqrt(2.0 * 0.6 * aA[i] * abs(ei)), 0.8 * abs(ei))
            wc[i] = math.copysign(mag, ei)
        wl = math.hypot(wc[0], wc[2])
        if wl > BOOSTER_WMAX: wc = [wc[0] * BOOSTER_WMAX / wl, 0.0, wc[2] * BOOSTER_WMAX / wl]
        # ask only for what the thrusters can give (a saturated request fires every port and wastes the N2)
        alpha = (clampd((wc[0] - b.w[0]) / 0.8, -aA[0], aA[0]), clampd((0.0 - b.w[1]) / 1.5, -aA[1], aA[1]),
                 clampd((wc[2] - b.w[2]) / 0.8, -aA[2], aA[2]))
        tau = sub(hmul(I, alpha), b.aeroTorque)
        self.allocate_rcs_direct(b, tau)

    def allocate_rcs_direct(self, b, tau):
        """Fuel-lean RCS allocation (spent booster): fire the ports whose torque points along the wanted torque
        (>= BOOSTER_RCS_SELECT of the best one), all at one duty that gives |tau|; the small net side force and
        cross-axis leakage are left to the next step. Mirror of FlightSim.allocateRCSDirect."""
        m, com, I = b.mp
        act = [k for k in self.rcs_order if self.rcs[k]["seg"] in b.segments]
        for k in act: self.rcs[k]["duty"] = 0.0
        act = [k for k in act if self.rcs[k]["enabled"] and self.rcs[k]["seg"].n2 > 0.1]
        tn = length(tau)
        if not act or tn < 1.0: return
        that = mul(tau, 1.0 / tn)
        proj = {}
        for k in act:
            th = self.rcs[k]; seg = th["seg"]; sp = th["spec"]
            f = seg.vec_to_body(mul(sp["exhaust"], -1.0))
            proj[k] = dot(cross(sub(seg.to_body(sp["pos"]), com), f), that) * sp["force"]
        best = max(proj.values())
        if best <= 0.0: return
        sel = [k for k in act if proj[k] >= BOOSTER_RCS_SELECT * best]
        u = min(1.0, tn / sum(proj[k] for k in sel))
        if u < BOOSTER_RCS_MIN_DUTY: return
        for k in sel:
            self.rcs[k]["duty"] = u
            self.rcs_warm[k] = 0.0

    def allocate_rcs(self, b, tau, ullage, fw=None):
        if fw is None: fw = RCS_FORCE_WEIGHT
        ths = [k for k in self.rcs_order if self.rcs[k]["seg"] in b.segments]
        act = [k for k in ths if self.rcs[k]["enabled"] and self.rcs[k]["seg"].n2 > 0.1]
        for k in ths:
            if k not in act: self.rcs[k]["duty"] = 0.0
        if not act: return
        m, com, I = b.mp
        cols = []
        for k in act:
            th = self.rcs[k]; seg = th["seg"]; sp = th["spec"]
            f = seg.vec_to_body(mul(sp["exhaust"], -1.0))
            p = seg.to_body(sp["pos"])
            cols.append((k, cross(sub(p, com), f), sp["force"], f))
        auth = sum(length(c[1]) * c[2] for c in cols)
        u = {}
        tn = length(tau)
        if tn > RCS_DEADBAND * auth / len(cols):
            # projected-gradient NNLS:  min |sum u_j F_j t_j - tau|^2 + w^2 |sum u_j F_j f_j|^2,  0 <= u_j <= 1
            # (the force term keeps the firing pattern balanced: rotation without a net push)
            w2 = fw * fw
            Lc = sum(c[2] * c[2] * (dot(c[1], c[1]) + w2 * dot(c[3], c[3])) for c in cols)
            step = 1.0 / max(Lc, 1e-9)
            uu = [self.rcs_warm.get(c[0], 0.0) for c in cols]
            for it in range(RCS_ITERS):
                res = (-tau[0], -tau[1], -tau[2])
                resf = ZERO
                for j, c in enumerate(cols):
                    res = add(res, mul(c[1], uu[j] * c[2]))
                    resf = add(resf, mul(c[3], uu[j] * c[2]))
                for j, c in enumerate(cols):
                    gj = c[2] * (dot(c[1], res) + w2 * dot(c[3], resf))
                    uu[j] = clampd(uu[j] - step * gj * 1.8, 0.0, 1.0)
            for j, c in enumerate(cols): u[c[0]] = uu[j]
        for c in cols:
            v = u.get(c[0], 0.0)
            self.rcs_warm[c[0]] = v
            if v < 0.02: v = 0.0
            if ullage and c[3][1] > 0.9: v = 1.0
            self.rcs[c[0]]["duty"] = v

    # ---------------------------------------------------------------- telemetry / bookkeeping
    def snapshot(self, b):
        comW = b.com_world()
        apo, peri, e, eps, h = orbit_apsides(comW, b.vel)
        return dict(tplus=round(self.tplus(), 2), alt_km=round(b.alt / 1000, 2), v_inertial=round(length(b.vel), 1),
                    v_rel=round(length(sub(b.vel, cross((0, 0, WE), comW))), 1),
                    gamma_deg=round(math.degrees(math.asin(clampd(dot(norm(b.vel), norm(comW)), -1, 1))), 2),
                    apo_km=round(apo / 1000, 2) if apo != float("inf") else None,
                    peri_km=round(peri / 1000, 2) if peri is not None else None,
                    mass_t=round(b.mp[0] / 1000, 2))

    def track_clearance(self):
        if self.bodyB is None or self.bodyU is None: return
        # axial distance from the interstage top (booster) to the RVac nozzle exit (upper), along the upper axis
        top = self.bodyB.to_world((0, B_TOP, 0))
        exitp = self.bodyU.to_world(self.specs["upper"]["engines"][0]["exit"])
        ax = qact(self.bodyU.q, (0, 1, 0))
        gap = dot(sub(exitp, top), ax)
        self.minClearance = min(self.minClearance, gap)
        self.sepClearance = gap

    def post_step(self):
        b = self.body_of(self.segU)
        if b is None: return
        if self.tLiftoff is not None and b.q_dyn > self.maxQ and self.phase in ("vertical", "pitchKick", "gravityTurn"):
            self.maxQ = b.q_dyn; self.maxQT = self.tplus(); self.maxQAlt = b.alt
        if self.maxQ > 0 and b.q_dyn < 0.8 * self.maxQ and not getattr(self, "_maxQev", False) and self.phase != "prelaunch":
            self._maxQev = True
            self.events.append(dict(t=round(self.t, 2), tplus=round(self.maxQT, 2), kind="maxQ",
                                    text="Max-Q %.1f kPa at %.1f km" % (self.maxQ / 1000, self.maxQAlt / 1000)))
        # payload heating while it rides the upper stage uncovered (or in the hinge gap)
        if self.fairing in ("separated", "opening") and not self.payloadSep:
            p, T, rho, a = atmosphere(b.alt)
            comW = b.com_world()
            v = length(sub(b.vel, cross((0, 0, WE), comW)))
            sg = 1.7415e-4 * math.sqrt(rho / 0.02) * v ** 3
            fmh = 0.5 * rho * v ** 3
            flux = min(sg, fmh)
            if self.fairing == "opening": flux *= 0.3
            H = self.heat
            H["peakFlux"] = max(H["peakFlux"], flux)
            H["load"] += flux * Sim.DT
            # banana peel thin-skin: 3 mm, 950 kg/m^3, cp 3600 J/kgK, emissivity 0.9
            H["skinT"] += (flux - 0.9 * 5.670374e-8 * H["skinT"] ** 4 + 0.9 * 5.670374e-8 * 250.0 ** 4) / (950 * 3600 * 0.003) * Sim.DT
            H["peakSkinT"] = max(H["peakSkinT"], H["skinT"])
            if flux > 1135 and "FMH_LIMIT_EXCEEDED" not in H["flags"]: H["flags"].append("FMH_LIMIT_EXCEEDED")
            if H["skinT"] > 373 and "PEEL_SCORCHED" not in H["flags"]: H["flags"].append("PEEL_SCORCHED"); self.event("payloadHeat", "Payload skin > 100 C")
            if H["skinT"] > 600 and "PAYLOAD_CHARRED" not in H["flags"]: H["flags"].append("PAYLOAD_CHARRED"); self.event("payloadHeat", "Payload skin > 600 K")

    # ---------------------------------------------------------------- run
    def run(self, tmax=4000.0):
        while self.t < tmax:
            self.step()
            if self.phase == "done" and self.t - self.paySepT > 20.0: break
            if self.body_of(self.segU).landed: break
        return self.report()

    def report(self):
        out = dict(case=self.case)
        out["meco"] = self.mecoInfo
        out["stageSepTplus"] = round(self.sep - self.tLiftoff, 2) if self.sep else None
        out["sesTplus"] = round(self.ses - self.tLiftoff, 2) if self.ses else None
        out["ses"] = self.sesInfo
        out["clearanceAtSES_m"] = round(self.sepClearance, 2) if self.sepClearance is not None else None
        out["seco"] = self.secoInfo
        out["maxQ_kPa"] = round(self.maxQ / 1000, 2); out["maxQ_tplus"] = round(self.maxQT, 1); out["maxQ_alt_km"] = round(self.maxQAlt / 1000, 2)
        ub = self.body_of(self.segU)
        comW = ub.com_world()
        apo, peri, e, eps, h = orbit_apsides(comW, ub.vel)
        out["final_upper"] = dict(apo_km=round(apo / 1000, 2) if apo != float("inf") else None,
                                  peri_km=round(peri / 1000, 2) if peri is not None else None,
                                  incl_deg=round(math.degrees(math.acos(h[2] / length(h))), 3),
                                  period_min=round(2 * math.pi * math.sqrt(((apo + peri) / 2 + RE) ** 3 / MU) / 60, 2) if peri is not None else None)
        if self.bodyP:
            pc = self.bodyP.com_world()
            apo2, peri2, e2, _, h2 = orbit_apsides(pc, self.bodyP.vel)
            out["final_payload"] = dict(apo_km=round(apo2 / 1000, 2) if peri2 is not None else None,
                                        peri_km=round(peri2 / 1000, 2) if peri2 is not None else None, ecc=round(e2, 5),
                                        v=round(length(self.bodyP.vel), 1))
        out["target_km"] = round((self.rT - RE) / 1000, 1)
        out["shortfall_km"] = round(self.shortfall / 1000, 1)
        orbit = peri is not None and peri > 140_000
        out["orbit"] = "ACHIEVED" if orbit else "MISSED"
        out["s2_prop_left_t"] = round((self.segU.lox + self.segU.ch4) / 1000, 2)
        out["booster_prop_left_t"] = round((self.segB.lox + self.segB.ch4) / 1000, 2)
        out["n2_used_kg"] = round(self.n2Used, 1)
        out["n2_left_kg"] = dict(booster=round(self.segB.n2, 1), upper=round(self.segU.n2, 1))
        out["fairing"] = dict(by=self.fairingBy, tplus=round(self.fairingT - self.tLiftoff, 2) if self.fairingT else None, q_Pa=round(self.fairingQ, 1))
        out["payload_heating"] = dict(peakFlux_Wm2=round(self.heat["peakFlux"], 1), load_kJm2=round(self.heat["load"] / 1000, 2),
                                      peakSkin_K=round(self.heat["peakSkinT"], 1), flags=self.heat["flags"])
        out["events"] = self.events
        out["trims"] = self.trimInfo
        return out

# guidance constants (Swift: GuidanceTuning)
KICK_ANGLE = 5.0 * math.pi / 180
KICK_RATE = 0.6 * math.pi / 180
GAMMA_MECO = 13.0
LOFT_PER_LOST_THRUST = 20.0   # deg added to the MECO target per unit fraction of booster thrust lost
GUIDED_ALT = 30_000.0
GUIDED_Q = 8_000.0
ALPHA_CAP = 10.0
QALPHA_MAX = 60_000.0         # Pa*deg
K_GAMMA = 3.0
K_GT = 2.0
ALPHA_CAP_GT = 5.0
# nominal gravity-turn flight-path angle (deg, air-relative) vs air-relative speed (m/s), from the nominal run
GT_PROFILE = [(150.0, 82.0), (200.0, 78.6), (250.0, 75.2), (300.0, 68.3), (350.0, 60.8), (400.0, 54.8), (500.0, 48.7),
              (600.0, 44.4), (700.0, 40.8), (800.0, 37.7), (1000.0, 32.9), (1200.0, 28.5)]
MECO_RESERVE = 0.006          # fraction of the booster load left at MECO
S2_RESERVE = 0.01
BUCKET_MIN = 0.72
A_MAX_B = 4.5
A_MAX_U = 4.0
WN_ATT = 0.9
WN_ROLL = 0.6
PEG_CYCLE = 0.5
PEG_FREEZE = 4.0
SECO_TAIL = 0.12
PEG_INIT_ITERS = 30
PEG_RELAX = 0.5
PEG_FR_MAX = 1.5
PEG_BAD_LIMIT = 10
MIN_TARGET_ALT = 150_000.0
RETARGET_STEP = 5_000.0
# orbital mechanics (Swift: OrbitTuning)
PEG_YAW_MAX = 0.05
PEG_YAW_MAX_TARGETED = 0.25
AZIMUTH_REFERENCE_SPEED = 4_000.0
IGNITION_LEAD = 1.5

def ascent_plane(inc):
    """FlightSim.ascentPlane: booster plane normal for an inclination target (Earth-relative azimuth)."""
    s_az = clampd(math.cos(inc) / math.cos(PAD_LAT), -1.0, 1.0)
    az = math.asin(s_az)
    v_pad = WE * RE * math.cos(PAD_LAT)
    az_rel = math.atan2(AZIMUTH_REFERENCE_SPEED * math.sin(az) - v_pad, AZIMUTH_REFERENCE_SPEED * math.cos(az))
    d = add(mul(NORTH0, math.cos(az_rel)), mul(EAST0, math.sin(az_rel)))
    return norm(cross(UP0, d))
CIRC_TOL = 5_000.0
RCS_DEADBAND = 0.02
RCS_ITERS = 16
RCS_FORCE_WEIGHT = 6.0      # m: weight of the net-force residual against torque
BOOSTER_FLIP_DELAY = 3.0    # s after separation before the booster flips (upper stage clears)
BOOSTER_WMAX = 0.025        # rad/s flip rate cap (~1.4 deg/s: the 2 kN cold-gas budget turns a 63e6 kg m^2 booster slowly)
BOOSTER_RCS_SELECT = 0.6   # fire only ports giving >= 60 % of the best torque per newton along the wanted torque
BOOSTER_RCS_MIN_DUTY = 0.08
BOOSTER_RCS_QMAX = 3000.0   # Pa: above this the air holds the booster engine-first, RCS stands down

# ----------------------------------------------------------------------------------------------------------------------
CASES = {
    "nominal": [],
    "outer_out_T30": [(30.0, lambda s: s.set_enabled("booster.engine.3", False))],
    "centre_out_T60": [(60.0, lambda s: s.set_enabled("booster.engine.0", False))],
    "two_out_T90": [(90.0, lambda s: (s.set_enabled("booster.engine.1", False), s.set_enabled("booster.engine.2", False)))],
    "rcs_out": [(10.0, lambda s: (s.set_enabled("upper.rcs.0", False), s.set_enabled("booster.rcs.5", False)))],
    "early_fairing_T75": [(75.0, lambda s: s.separate_fairing("player"))],
    # stress case (not in Ren's list): four ring engines out at T+100 -> exercises the best-achievable-orbit re-target
    "four_out_T100": [(100.0, lambda s: [s.set_enabled("booster.engine.%d" % k, False) for k in (1, 2, 5, 6)])],
    # orbital mechanics: elliptic insertion + inclination target (not in the default list)
    "insertion_200x400_i51.6": [],
}

# pre-launch setup per case (orbital mechanics: launch target); Swift: orbit_tests.swift runOrbitMissions
CASE_SETUP = {
    "insertion_200x400_i51.6": lambda s: s.set_orbit_target(200_000.0, 400_000.0, 51.6),
}

def run_case(name, log=False):
    s = Sim(name, log=log)
    s.sched = list(CASES[name])
    if name in CASE_SETUP: CASE_SETUP[name](s)
    return s.run()

def vehicle_summary():
    b = build_booster(); u = build_upper(); f = build_fairing_half(1); p = build_payload(); rv = raptor_vac_def()
    r3 = Raptor(RAPTOR3); rvs = Raptor(rv)
    def vac_isp(e): return e.cStar * (e.cfm + e.peOverPc * e.eps) / G0
    def sl_isp(e): return tp.point(e, 1.0, 1.0, P0)[0] / (e.pc100 * e.throatArea / e.cStar) / G0
    return dict(
        diameter_m=2 * R, ring_radius_m=RING_R, booster_length_m=round(B_TOP, 2), upper_length_m=round(U_TOP, 2),
        fairing_length_m=FAIRING_L, stack_height_m=round(STACK_H, 2), engines_below_base_m=3.10,
        booster_dry_t=round(b["dry"][0] / 1000, 2), booster_prop_t=B_PROP / 1000,
        upper_dry_t=round(u["dry"][0] / 1000, 2), upper_prop_t=U_PROP / 1000,
        fairing_t=round(2 * f["dry"][0] / 1000, 3), payload_t=PAYLOAD_MASS / 1000,
        n2_t=(N2_B + N2_U) / 1000,
        liftoff_t=round((b["dry"][0] + B_PROP + u["dry"][0] + U_PROP + 2 * f["dry"][0] + PAYLOAD_MASS + N2_B + N2_U) / 1000, 2),
        tanks_m=dict(b_lox=round(B_LOX_H, 2), b_ch4=round(B_CH4_H, 2), u_lox=round(U_LOX_H, 2), u_ch4=round(U_CH4_H, 2)),
        raptor3=dict(thrust_sl_kN=round(tp.point(r3, 1.0, 1.0, P0)[0] / 1000, 1), isp_sl=round(sl_isp(r3), 1), isp_vac=round(vac_isp(r3), 1),
                     exit_d_m=round(2 * math.sqrt(r3.exitArea / math.pi), 3), mdot=round(r3.pc100 * r3.throatArea / r3.cStar, 1)),
        rvac=dict(eps=round(rv["eps"], 1), exit_d_m=round(2 * math.sqrt(rvs.exitArea / math.pi), 3), isp_vac=round(vac_isp(rvs), 1),
                  thrust_vac_kN=round(rvs.cStar * (rvs.cfm + rvs.peOverPc * rvs.eps) * rvs.pc100 * rvs.throatArea / rvs.cStar / 1000, 1),
                  rating_sl_kN=round(rv["thrustSL"] / 1000, 1)),
    )

if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")] or [k for k in CASES if k not in ("four_out_T100", "insertion_200x400_i51.6")]
    if names == ["vehicle"]:
        print(json.dumps(vehicle_summary(), indent=1)); sys.exit()
    results = []
    for n in names:
        r = run_case(n, log=("-v" in sys.argv))
        results.append(r)
        print(json.dumps({k: v for k, v in r.items() if k != "events"}, indent=None))
        sys.stdout.flush()
    with open("tsr_python_results.json", "w") as f:
        json.dump(results, f, indent=1)
