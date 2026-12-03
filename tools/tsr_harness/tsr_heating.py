"""Mirror of the entry-heating system: Parts/HullSections.swift (materials, TSR hull), Physics/Heating.swift
(HeatingModel), Physics/FlightEnvironment.swift (SegmentEnv, BodyLayout), Physics/FlightSim+Heating.swift
(update_thermal, readouts) and Physics/FlightSim+Failure.swift (part_failed). Same constants, same order of operations.
Imported lazily by tsr_model.Sim.integrate (no import cycle)."""
import math
import tsr_model as tm

SIGMA = 5.670374e-8
SG_K = 1.7415e-4
CP_AIR = 1004.5
SINK_K = 250.0
CYL = 0.707
ATTACHED = 0.04
WAKE = 0.03
BACK_H = 300.0
WATER_H = 800.0
FAIL_HOLD = 0.3
BURN_UP_H = 0.5e6
BURN_UP_SHARE = 0.5
FRAG_RN = 0.5


def smoothstep(e0, e1, x):
    t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
    return t * t * (3 - 2 * t)


# ---------------------------------------------------------------- materials (HullMaterial)
def material(name, eps, cp, k, warn, fail, ablate=0.0, qstar=0.0, rho=0.0, slam=0.0):
    return dict(name=name, eps=eps, cp=cp, k=k, warn=warn, fail=fail, ablate=ablate, qstar=qstar, rho=rho, slam=slam)


STAINLESS = material("stainless", 0.85, 500, 16, 1100, 1450, slam=900e3)
ALUMINIUM = material("aluminium", 0.8, 900, 120, 450, 700, slam=500e3)
CARBON = material("carbon composite", 0.85, 1100, 5, 450, 620, slam=220e3)
TILE = material("ceramic tile", 0.88, 1100, 0.1, 1750, 1950, rho=300, slam=600e3)
ABLATOR = material("ablator", 0.9, 1300, 0.4, 2600, 3200, ablate=1900, qstar=30e6, rho=270, slam=1.5e6)
CORK = material("cork TPS", 0.85, 1800, 0.05, 700, 1400, ablate=750, qstar=8e6, rho=480, slam=220e3)
NOZZLE = material("nozzle alloy", 0.8, 550, 20, 1300, 1650, slam=2e6)
BANANA = material("banana peel", 0.9, 3600, 0.5, 373, 1e9, slam=300e3)


def section(name, kind, y0, y1, r0, r1, mat, areal, ablator=0.0, nose_b=0.0, nose_t=0.0, sealed=0.0, solid=0.0,
            structural=True, part=-1, off=(0.0, 0.0)):
    return dict(name=name, kind=kind, y0=y0, y1=y1, r0=r0, r1=r1, mat=mat, areal=areal, ablator=ablator, nose_b=nose_b,
                nose_t=nose_t, sealed=sealed, solid=solid, structural=structural, part=part, off=off)


def sec_len(s): return max(s["y1"] - s["y0"], 1e-3)
def sec_cone(s): return math.atan2(s["r0"] - s["r1"], sec_len(s))
def sec_side_area(s):
    dr = s["r1"] - s["r0"]; L = sec_len(s)
    return math.pi * (s["r0"] + s["r1"]) * math.sqrt(L * L + dr * dr)
def sec_volume(s):
    L = sec_len(s); a, b = s["r0"], s["r1"]
    return math.pi * L * (a * a + a * b + b * b) / 3


def tsr_hull(name):
    r = tm.R
    if name == "booster":
        lo = tm.B_SKIRT + tm.B_LOX_H
        return [section("booster.engines", "engine", -3.10, 0, 2.7, 2.7, NOZZLE, 46, nose_b=2.5 * 2.7, structural=False),
                section("booster.aftSkirt", "shield", 0, tm.B_SKIRT, r, r, TILE, 47 + 15, nose_b=2.5 * r),
                section("booster.loxTank", "tank", tm.B_SKIRT, lo, r, r, STAINLESS, 31.6, sealed=1),
                section("booster.ch4Tank", "tank", lo, tm.B_TANK_TOP, r, r, STAINLESS, 31.6, sealed=1),
                section("booster.interstage", "interstage", tm.B_TANK_TOP, tm.B_TOP, r, r, STAINLESS, 39.5, nose_t=2.0 * r)]
    if name == "upper":
        lo = tm.U_SKIRT + tm.U_LOX_H
        exit_y = tm.U_ENGINE_MOUNT_Y - 4.4; re_ = 2.5 / 2
        return [section("upper.rvac", "engine", exit_y, 0, re_, re_, NOZZLE, 22, nose_b=2.5 * re_, structural=False),
                section("upper.aftSkirt", "skirt", 0, tm.U_SKIRT, r, r, STAINLESS, 39.5, nose_b=2.5 * r),
                section("upper.loxTank", "tank", tm.U_SKIRT, lo, r, r, STAINLESS, 31.6, sealed=1),
                section("upper.ch4Tank", "tank", lo, tm.U_TANK_TOP, r, r, STAINLESS, 31.6, sealed=1),
                section("upper.forwardSkirt", "skirt", tm.U_TANK_TOP, tm.U_TOP, r, r, STAINLESS, 39.5, nose_t=2.0 * r),
                section("upper.adapter", "adapter", tm.U_TOP, tm.U_TOP + tm.ADAPTER_H, 1.0, 1.0, STAINLESS, 25, nose_t=1.0)]
    if name.startswith("fairing"):
        cyl = section(name + ".cylinder", "fairing", 0, tm.FAIRING_CYL, r, r, CARBON, 9.5, nose_b=2.0 * r)
        nose = section(name + ".nose", "nose", tm.FAIRING_CYL, tm.FAIRING_L, r, 0.45, CORK, 11 + 2.9, ablator=0.006, nose_t=0.45)
        for s in (cyl, nose): s["solid"] = sec_side_area(s) * 0.5 * s["areal"] / 450
        return [cyl, nose]
    if name == "payload":
        rb = tm.BANANA_L * 0.1
        return [section("payload.banana", "payload", 0, tm.BANANA_L, rb, rb, BANANA, 2.85, nose_b=rb, nose_t=rb, sealed=1, structural=False)]
    return []


# ---------------------------------------------------------------- HeatingModel
def convective(rho, v, rn):
    if rho <= 0 or v <= 0: return 0.0
    return SG_K * math.sqrt(rho / max(rn, 0.01)) * v * v * v


def hot_wall(v, amb, tw):
    h0 = CP_AIR * amb + 0.5 * v * v
    return max(0.0, (h0 - CP_AIR * tw) / max(h0, 1.0))


RAD_TABLE = [(9000, 1.5), (9250, 4.3), (9500, 9.7), (9750, 19.5), (10000, 35), (10250, 55), (10500, 81), (10750, 115),
             (11000, 151), (11500, 238), (12000, 359), (12500, 495), (13000, 660), (13500, 850), (14000, 1065),
             (14500, 1313), (15000, 1550), (15500, 1780), (16000, 2040)]


def radiative(rho, v, rn):
    if rho <= 0 or v <= 9000: return 0.0
    tab = RAD_TABLE
    f = tab[-1][1]
    if v < tab[-1][0]:
        i = 0
        while i < len(tab) - 2 and v > tab[i + 1][0]: i += 1
        a, b = tab[i], tab[i + 1]
        f = a[1] + (b[1] - a[1]) * (v - a[0]) / (b[0] - a[0])
    a = 1.072e6 * v ** -1.88 * rho ** -0.325
    cap = 1.0 if rn <= 1 else (0.6 if rn <= 2 else 0.5)
    a = min(a, cap)
    return 4.736e4 * min(max(rn, 0.3), 3.0) ** a * rho ** 1.22 * f * 1e4


def distribute(st, order, rho, v, amb, dirb):
    """st: list of stations (dict y0 y1 r0 r1 nb nt cone) -> list of loads dict(conv, rad, leading, trailing)."""
    out = [dict(conv=0.0, rad=0.0, leading=False, trailing=False) for _ in st]
    if v <= 1 or rho <= 0 or not order: return out
    c = dirb[1]; base = c < 0
    cosA = min(abs(c), 1.0); sinA = math.sqrt(max(0.0, 1 - cosA * cosA)); alpha = math.acos(cosA)
    tanA = sinA / max(cosA, 1e-3); lean = 0.35 + 0.65 * cosA
    lead = math.inf if base else -math.inf; trail = -math.inf if base else math.inf
    for i in order:
        s = st[i]
        if base: lead = min(lead, s["y0"]); trail = max(trail, s["y1"])
        else: lead = max(lead, s["y1"]); trail = min(trail, s["y0"])
    lead_rn = 0.0
    for i in order:
        s = st[i]
        edge = s["y0"] if base else s["y1"]
        if abs(edge - lead) > 0.02: continue
        rn = s["nb"] if base else s["nt"]
        if rn <= 0: rn = 2.0 * max(s["r0"] if base else s["r1"], 0.1)
        lead_rn = max(lead_rn, rn)
    if lead_rn <= 0: lead_rn = 1.0
    for i in order:
        s = st[i]
        near_edge = s["y0"] if base else s["y1"]
        near = s["r0"] if base else s["r1"]
        rm = 0.5 * (s["r0"] + s["r1"])
        sn = abs(near_edge - lead)
        is_lead = sn <= 0.02
        ld = dict(conv=0.0, rad=0.0, leading=False, trailing=False)
        if is_lead:
            rn = s["nb"] if base else s["nt"]
            if rn <= 0: rn = 2.0 * max(near, 0.1)
            ld["conv"] = convective(rho, v, rn) * lean
            ld["rad"] = radiative(rho, v, rn) * lean
            ld["leading"] = True
        r_up = 0.0
        for j in order:
            if j == i: continue
            o = st[j]
            up = (o["y1"] <= s["y0"] + 0.02) if base else (o["y0"] >= s["y1"] - 0.02)
            if up: r_up = max(r_up, max(o["r0"], o["r1"]))
        smid = sn + 0.5 * (s["y1"] - s["y0"])
        cone = -s["cone"] if base else s["cone"]
        delta = min(max(alpha + cone, 0.0), math.pi / 2)
        qr = convective(rho, v, max(rm, 0.05))
        side = qr * (CYL * math.sin(delta) ** 1.2 + ATTACHED)
        if not is_lead:
            if r_up > rm:
                reach = smid * tanA - (r_up - rm)
                expo = smoothstep(0, 1, reach / max(rm, 0.5))
                floor = qr * ATTACHED * 0.5
                side = floor + (side - floor) * expo
            side *= 1 - 0.5 * math.exp(-sn / (3 * lead_rn))
            if near > r_up + 0.05:
                step_h = near - r_up
                rel = min(1.0, step_h / (0.25 * near))
                side = max(side, convective(rho, v, max(2 * step_h, 0.3)) * 0.5 * lean * rel)
        ld["conv"] = max(ld["conv"], side)
        far = s["y1"] if base else s["y0"]
        if abs(far - trail) <= 0.02 and not is_lead:
            rnt = s["nt"] if base else s["nb"]
            if rnt <= 0: rnt = 2.0 * max(s["r1"] if base else s["r0"], 0.1)
            ld["conv"] = max(ld["conv"], convective(rho, v, rnt) * WAKE)
            ld["trailing"] = True
        out[i] = ld
    return out


def step_skin(sk, mat, areal, load, amb, v, rho, back_frac, back_k, water, cond, dt, water_k=295.0):
    C = max(areal * mat["cp"], 50.0)
    q_in = load["conv"] * hot_wall(v, amb, sk["T"]) + load["rad"]
    sk["flux"] = q_in; sk["peakFlux"] = max(sk["peakFlux"], q_in)
    q_rad = mat["eps"] * SIGMA * (sk["T"] ** 4 - SINK_K ** 4)
    q_back = back_frac * BACK_H * (sk["T"] - back_k)
    h_air = 12 * max(rho * v, 0.0) ** 0.8 * (1 - smoothstep(1500, 2500, v))
    q_air = h_air * (sk["T"] - amb)
    q_water = water * WATER_H * (sk["T"] - water_k)
    net = q_in - q_rad - q_back - q_air - q_water + cond
    t_new = sk["T"] + net / C * dt
    ablated = 0.0
    if mat["ablate"] > 0 and sk["abl"] > 0 and t_new > mat["ablate"]:
        ablated = (t_new - mat["ablate"]) * C / max(mat["qstar"], 1)
        sk["abl"] = max(0.0, sk["abl"] - ablated / max(mat["rho"], 1))
        t_new = mat["ablate"]
    sk["T"] = min(max(t_new, 4.0), 4000.0)
    sk["peakT"] = max(sk["peakT"], sk["T"])
    return ablated


def fail_limit(mat, left, had):
    if mat["ablate"] > 0 and had and left <= 0:
        return CARBON["fail"] if mat["ablate"] < 1000 else ALUMINIUM["fail"]
    return mat["fail"]


# ---------------------------------------------------------------- SegmentEnv / BodyLayout
class SegEnv:
    def __init__(self, name, sections, dry):
        self.name = name; self.sections = sections; self.dry = dry
        self.skins = [dict(T=290.0, abl=s["ablator"], peakT=290.0, peakFlux=0.0, flux=0.0, over=0.0, failed=False) for s in sections]
        self.water = [dict(airS=1.0, airO=1.0, breached=False, broken=False, wet=0.0, peakSlam=0.0, slamNow=0.0) for _ in sections]
        self.mass_loss = 0.0; self.ablated = 0.0; self.destroyed = False; self.burned = False


def seg_env(sim, seg):
    envs = sim.__dict__.setdefault("seg_env", {})
    n = seg.spec["name"]
    if n not in envs:
        hull = seg.spec["hull"] if "hull" in seg.spec else tsr_hull(n)
        envs[n] = SegEnv(n, hull, seg.spec["dry"][0])
    return envs[n]


def build_layout(sim, b):
    items = []; st = []
    for si, seg in enumerate(b.segments):
        env = seg_env(sim, seg)
        for k, s in enumerate(env.sections):
            p0 = seg.to_body((0.0, s["y0"], 0.0)); p1 = seg.to_body((0.0, s["y1"], 0.0))
            flip = p1[1] < p0[1]
            items.append(dict(env=env, seg=si, sec=k, enclosed=False))
            st.append(dict(y0=min(p0[1], p1[1]), y1=max(p0[1], p1[1]), r0=s["r1"] if flip else s["r0"], r1=s["r0"] if flip else s["r1"],
                           nb=s["nose_t"] if flip else s["nose_b"], nt=s["nose_b"] if flip else s["nose_t"],
                           cone=-sec_cone(s) if flip else sec_cone(s)))
    for i, a in enumerate(st):
        ra = max(a["r0"], a["r1"]); la = max(a["y1"] - a["y0"], 1e-3)
        for j, o in enumerate(st):
            if j == i: continue
            ov = min(a["y1"], o["y1"]) - max(a["y0"], o["y0"])
            if ov > 0.5 * la and min(o["r0"], o["r1"]) > ra + 0.1: items[i]["enclosed"] = True; break
    L = dict(key=[id(s) for s in b.segments], items=items, st=st)
    refresh_order(L)
    return L


def gone_count(L):
    return sum(1 for it in L["items"] if it["env"].sections[it["sec"]]["kind"] == "engine" and it["env"].skins[it["sec"]]["failed"])


def refresh_order(L):
    L["gone"] = gone_count(L)
    srt = sorted(range(len(L["st"])), key=lambda i: L["st"][i]["y0"] + L["st"][i]["y1"])
    L["order"] = [i for i in srt if not L["items"][i]["enclosed"] and not (
        L["items"][i]["env"].sections[L["items"][i]["sec"]]["kind"] == "engine" and L["items"][i]["env"].skins[L["items"][i]["sec"]]["failed"])]


def body_layout(sim, b):
    lays = sim.__dict__.setdefault("layouts", {})
    L = lays.get(id(b))
    if L is not None and L["key"] == [id(s) for s in b.segments]:
        if gone_count(L) != L["gone"]: refresh_order(L)
        return L
    L = build_layout(sim, b); lays[id(b)] = L
    return L


def prop_k(t, ox):
    if ox: return 90.0
    if t["rho"] > 700: return 290.0
    if t["rho"] > 300: return 112.0
    return 20.0


def liquid_overlap(mass, t, s):
    if t is None or mass <= 1: return 0.0
    rr = t.get("r", tm.R_IN)
    h = mass / t["rho"] / (math.pi * rr * rr)
    ov = min(t["base"] + h, s["y1"]) - max(t["base"], s["y0"])
    return ov / sec_len(s) if ov > 0 else 0.0


def wetted(seg, s):
    if s["kind"] not in ("tank", "body"): return 0.0, 290.0
    a = liquid_overlap(seg.lox, seg.spec.get("lox"), s)
    c = liquid_overlap(seg.ch4, seg.spec.get("ch4"), s)
    if a + c <= 0: return 0.0, 290.0
    tk = 90.0 if a >= c else prop_k(seg.spec["ch4"], False)
    return min(a + c, 1.0), tk


def update_thermal(sim, b, dt):
    p, T, rho, a = tm.atmosphere(b.alt)
    vb = b.vrelBody; v = tm.length(vb)
    # plasma glow (visual): mirrors the Swift formula, kept on the body for completeness
    flux1 = SG_K * math.sqrt(rho) * v ** 3 if rho > 0 else 0.0
    lf = math.log10(max(flux1, 1)); target = smoothstep(1500, 2500, v) * smoothstep(4.3, 5.5, lf) * (0.35 + 0.65 * smoothstep(15000, 35000, b.alt))
    b.plasma = getattr(b, "plasma", 0.0); b.plasma += (target - b.plasma) * (1 - math.exp(-dt / 0.6))
    L = body_layout(sim, b)
    if not L["items"]: return
    dirb = tm.mul(vb, 1 / v) if v > 1e-6 else (0.0, 1.0, 0.0)
    loads = distribute(L["st"], L["order"], rho, v, T, dirb)
    cond = [0.0] * len(L["items"])
    o = L["order"]
    for n in range(1, len(o)):
        i, j = o[n - 1], o[n]
        A, Cc = L["items"][i], L["items"][j]
        if A["env"] is not Cc["env"]: continue
        sa = A["env"].sections[A["sec"]]; sc = Cc["env"].sections[Cc["sec"]]
        k = 0.5 * (sa["mat"]["k"] + sc["mat"]["k"]); dx = 0.5 * (sec_len(sa) + sec_len(sc))
        g = k * 0.004 / dx
        dT = Cc["env"].skins[Cc["sec"]]["T"] - A["env"].skins[A["sec"]]["T"]
        cond[i] += g * dT / sec_len(sa); cond[j] -= g * dT / sec_len(sc)
    lead_t = 0.0
    for i, it in enumerate(L["items"]):
        env = it["env"]; k = it["sec"]; sec = env.sections[k]; seg = b.segments[it["seg"]]
        load = dict(conv=0.0, rad=0.0, leading=False, trailing=False) if it["enclosed"] else dict(loads[i])
        if env.destroyed and not env.burned and v > 1:
            load["conv"] = max(load["conv"], convective(rho, v, FRAG_RN) * 0.5)
        wf, wk = wetted(seg, sec)
        sk = env.skins[k]
        had = sec["ablator"] > 0
        abl = step_skin(sk, sec["mat"], sec["areal"], load, T, v, rho, wf, wk, env.water[k]["wet"], cond[i], dt)
        if abl > 0:
            rm = 0.5 * (sec["r0"] + sec["r1"])
            area = math.pi * rm * rm if load["leading"] else 0.5 * sec_side_area(sec)
            env.ablated += abl * area; env.mass_loss += abl * area
        if env.destroyed and not env.burned and sk["T"] > sec["mat"]["fail"] and sec["mat"]["fail"] < 5000:
            ex = (sk["T"] - sec["mat"]["fail"]) * sec["areal"] * sec["mat"]["cp"]
            rm = 0.5 * (sec["r0"] + sec["r1"])
            area = math.pi * rm * rm if load["leading"] else 0.5 * sec_side_area(sec)
            env.mass_loss += ex * area / BURN_UP_H
            sk["T"] = sec["mat"]["fail"]
        lim = fail_limit(sec["mat"], sk["abl"], had)
        sk["over"] = sk["over"] + dt if (not sk["failed"] and sk["T"] > lim) else 0.0
        if not sk["failed"] and sk["over"] >= FAIL_HOLD:
            part_failed(sim, seg, k, "burnThrough" if (had and sk["abl"] <= 0) else ("overheat", sk["T"]))
        if load["leading"]: lead_t = max(lead_t, sk["T"])
    if lead_t > 0: b.leadingTemp = lead_t
    for s in b.segments:
        env = sim.seg_env.get(s.spec["name"])
        if env is None: continue
        s.mass_loss = env.mass_loss
        if env.destroyed and not env.burned and env.mass_loss >= BURN_UP_SHARE * env.dry:
            env.burned = True
            sim.event("burnUp", "%s burnt up in the atmosphere" % s.spec["name"])


def cause_label(cause):
    if cause == "burnThrough": return "heat shield burnt through"
    kind, val = cause
    if kind == "overheat": return "overheated (%.0f K)" % val
    if kind == "slam": return "broke up on water impact (%.1f MPa)" % (val / 1e6)
    if kind == "breach": return "holed on water impact (%.1f MPa)" % (val / 1e6)
    return str(val)


def part_failed(sim, seg, k, cause):
    env = seg_env(sim, seg); sec = env.sections[k]
    sim.__dict__.setdefault("failures", []).append(dict(t=sim.t, segment=seg.spec["name"], section=sec["name"], cause=cause))
    if isinstance(cause, tuple) and cause[0] == "breach":
        if not env.water[k]["breached"]:
            env.water[k]["breached"] = True
            sim.event("partFailed", "%s %s: flooding" % (sec["name"], cause_label(cause)))
        return
    env.water[k]["broken"] = True; env.skins[k]["failed"] = True
    if sec["kind"] == "engine":
        lost = 0; burnt = 0.0
        for eid, e in sim.engines.items():
            if e["seg"].spec["name"] != seg.spec["name"]: continue
            y = e["spec"]["exit"][1]
            if not (sec["y0"] - 0.5 <= y <= sec["y1"] + 0.5): continue
            px, pz = e["spec"]["pivot"][0] - sec["off"][0], e["spec"]["pivot"][2] - sec["off"][1]
            if math.hypot(px, pz) > max(sec["r0"], sec["r1"]) + 0.1: continue
            if e["enabled"] or e["sim"].running(): lost += 1
            e["enabled"] = False; e["sim"].request_shutdown()
            burnt += 0.5 * e["sim"].d["massKg"]
        if isinstance(cause, tuple) and cause[0] == "overheat": env.mass_loss += burnt
        sim.event("partFailed", "%s %s" % (sec["name"], cause_label(cause)) + (": %d engine%s lost" % (lost, "" if lost == 1 else "s") if lost else ""))
        return
    if not sec["structural"]:
        sim.event("partFailed", "%s %s" % (sec["name"], cause_label(cause))); return
    first = not env.destroyed
    env.destroyed = True
    sim.event("partFailed", "%s %s" % (sec["name"], cause_label(cause)) + (": %s breaks up" % seg.spec["name"] if first else ""))
    if not first: return
    name = seg.spec["name"]
    if name.startswith("fairing") and sim.fairing == "attached" and sim.body_of(sim.segU) is not None:
        sim.separate_fairing("breakup")
    elif seg is sim.segP and not sim.payloadSep and sim.segP in sim.body_of(sim.segU).segments:
        sim.payload_separation()
        sim.event("payloadSep", "Payload torn loose (breakup)")
