"""Python mirror of the propulsion slice (SpaceGame/Physics/Propulsion/*.swift, FlightSim+Propulsion.swift):
published-figure engine calibration and the separated-flow nozzle (EngineSpec), lateral slosh + axial settling
(Slosh.swift), and the feed / interlock inputs FlightSim+Propulsion sets each step. Same constants, same order of
operations; imported by tsr_model.py. Pure Python 3.
"""
import math

G0 = 9.80665
P0 = 101325.0

# ------------------------------------------------------------------------------------------------ EngineSpec
# published figures (EngineSpec.published): reference, thrust (N), vacuum Isp (s)
PUBLISHED = {
    "raptor3": ("sl", 280 * 9806.65, 350.0),       # SpaceX Aug 2024: 280 tf SL, 350 s
    "raptor3vac": ("vac", 306 * 9806.65, 380.0),   # SpaceX Apr 2024: 306 tf vac, ~380 s
}
def separation_ratio(pc_over_pa):
    """Kalt-Badal p_sep / pa (EngineSpec.separationRatio)."""
    return 0.667 * max(pc_over_pa, 1.0) ** -0.2


def area_ratio(m, g):
    t = (2 / (g + 1)) * (1 + (g - 1) / 2 * m * m)
    return (1 / m) * t ** ((g + 1) / (2 * (g - 1)))


def mach_from_pressure_ratio(r, g):
    if r <= 1: return 0.0
    return math.sqrt(2 / (g - 1) * (r ** ((g - 1) / g) - 1))


def vandenkerckhove(g): return math.sqrt(g) * (2 / (g + 1)) ** ((g + 1) / (2 * (g - 1)))
def cfm_of(r, g): return vandenkerckhove(g) * math.sqrt(2 * g / (g - 1) * (1 - r ** ((g - 1) / g)))


def thrust_coefficient(pc, pa, g, eps, pe_over_pc, cfm, combustion):
    """EngineSpec.thrustCoefficient -> (cf, separation)."""
    if pc <= 0: return 0.0, 0.0
    c = max(combustion, 0.35)
    pe = pc * pe_over_pc
    ps = separation_ratio(pc / pa) * pa if pa > 0 else 0.0
    if pe < ps:
        r = max(pc / ps, 2.0)
        ms = mach_from_pressure_ratio(r, g)
        eps_s = min(area_ratio(ms, g), eps)
        cfs = cfm_of(1 / r, g)
        p_term = (1 / r - pa / pc) * eps_s
        return cfs * c + p_term, 1 - eps_s / eps
    p_term = (pe_over_pc - pa / pc) * eps
    return cfm * c + p_term, 0.0


def calibrate(eng, d):
    """EngineSpec.init: throat + c* from the published figures (else the def's SL rating and c*)."""
    pc = eng.pc100
    cf_sl = eng.cfm + (eng.peOverPc - P0 / pc) * eng.eps
    cf_vac = eng.cfm + eng.peOverPc * eng.eps
    f = PUBLISHED.get(d.get("id"))
    if f is not None:
        ref, thrust, isp_vac = f
        cf_ref = thrust_coefficient(pc, P0, eng.g, eng.eps, eng.peOverPc, eng.cfm, 1.0)[0]
        cf = cf_ref if ref == "sl" else cf_vac
        eng.throatArea = thrust / (cf * pc)
        eng.cStar = isp_vac * 9.80665 / cf_vac
    else:
        eng.throatArea = d["thrustSL"] / (cf_sl * pc)
        eng.cStar = d["cStar"]
    eng.exitArea = eng.throatArea * eng.eps


def point(eng, pcFrac, combustion, pa):
    """EngineSpec.point -> (thrust, massFlow, exitPressure, separation)."""
    pc = pcFrac * eng.pc100
    pe = pc * eng.peOverPc
    flowing = pcFrac > 0.005
    mdot = pc * eng.throatArea / eng.cStar if flowing else 0.0
    ve = eng.cfm * eng.cStar * max(combustion, 0.35) if flowing else 0.0
    thrust = 0.0; sep = 0.0
    if flowing:
        cf, sep = thrust_coefficient(pc, pa, eng.g, eng.eps, eng.peOverPc, eng.cfm, combustion)
        thrust = max(0.0, cf * pc * eng.throatArea)
    return thrust, mdot, pe, sep


# ------------------------------------------------------------------------------------------------ Slosh
XI = 1.841
SMOOTH_ZETA = 0.005
FREE_DRAG = 0.05
AXIAL_DRAG = 0.4
REBOUND = 0.0015
WALL_FRACTION = 0.7
BAFFLE_SPACING = 1.2
BAFFLE_WIDTH = 0.15


class SloshState:
    def __init__(self):
        self.q = (0.0, 0.0); self.qd = (0.0, 0.0)
        self.u = 0.0; self.ud = 0.0
        self.recent = 9.8; self.rebounded = False
        self.force = (0.0, 0.0, 0.0)
        self.omegaN = 0.0; self.zeta = 0.0; self.frac = 0.0; self.hs = 0.0; self.axial = 9.8

    def settled(self):
        return min(max(1 - (self.u - 0.05) / 0.10, 0.0), 1.0)


def slosh_parameters(R, h, a):
    if h <= 1e-3 or R <= 1e-3: return 0.0, 0.0, SMOOTH_ZETA, 0.0
    x = XI * h / R
    th = math.tanh(x)
    denom = XI * (XI * XI - 1) * h / R
    frac = min(0.8, 2 * th / denom)
    w2 = XI * abs(a) / R * th
    w = math.sqrt(w2)
    z = SMOOTH_ZETA
    if BAFFLE_SPACING > 0.05 and h >= BAFFLE_SPACING:
        k = math.floor(h / BAFFLE_SPACING)
        d = h - k * BAFFLE_SPACING
        wr = max(BAFFLE_WIDTH, 0.0) ** 1.5
        z += 2.83 * math.exp(-4.6 * d / R) * wr
    hs = h - R / XI * math.tanh(x / 2)
    return frac, w, min(z, 0.35), max(hs, h * 0.5)


def slosh_step(s, axial, lateral, lin_lateral, rate, m, R, h, travel, dt):
    """SloshModel.step (tank frame: lateral = (x, z))."""
    s.axial = axial
    a = axial
    s.recent = max(a, s.recent * math.exp(-dt / 0.5))
    if a > 3: s.rebounded = False
    if s.u <= 0 and a < 0.3 and s.recent > 3 and not s.rebounded:
        s.rebounded = True
        s.ud = max(s.ud, min(0.25, REBOUND * s.recent))
    u_max = max(travel, 0.0)
    if s.u <= 0 and s.ud <= 0 and a >= 0:
        s.u = 0.0; s.ud = 0.0
    else:
        u_acc = -a - AXIAL_DRAG * s.ud
        s.ud += u_acc * dt
        s.u += s.ud * dt
        if s.u <= 0:
            s.u = 0.0
            if s.ud < 0: s.ud = 0.0
        if s.u >= u_max:
            s.u = u_max
            if s.ud > 0: s.ud = 0.0
    frac, w, zeta, hs = slosh_parameters(R, h, min(abs(a), 100.0))
    s.omegaN = w; s.zeta = zeta; s.frac = frac; s.hs = hs
    ms = m * frac
    c = 2 * zeta * w + FREE_DRAG
    nf = min(8.0, max(1.0, math.ceil(w * dt / 0.3)))
    n = int(nf)
    hdt = dt / n
    q_max = WALL_FRACTION * R
    wy = rate[1]
    qx, qz = s.q; vx, vz = s.qd
    for _ in range(n):
        corx = 2 * wy * vz; corz = -2 * wy * vx
        ax = qx * (-w * w) + vx * (-c) - lateral[0] - corx
        az = qz * (-w * w) + vz * (-c) - lateral[1] - corz
        vx += ax * hdt; vz += az * hdt
        qx += vx * hdt; qz += vz * hdt
        r = math.sqrt(qx * qx + qz * qz)
        if r > q_max:
            nx, nz = qx / r, qz / r
            qx, qz = nx * q_max, nz * q_max
            vr = vx * nx + vz * nz
            if vr > 0: vx -= nx * vr; vz -= nz * vr
    s.q = (qx, qz); s.qd = (vx, vz)
    px = (qx * (w * w) + vx * c) * ms
    pz = (qz * (w * w) + vz * c) * ms
    fx = px + lin_lateral[0] * ms
    fz = pz + lin_lateral[1] * ms
    s.force = (fx, 0.0, fz)
