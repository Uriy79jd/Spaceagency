"""Mirror of SpaceGame/Physics/FlightWater.swift + Hydro.swift + FlightSim+Water.swift: per hull SECTION (tsr_heating
sections), sliced <= 3 m, against the Gerstner swell: buoyancy of what is still air-filled, drag relative to the moving
water (Earth rotation + wave particle velocity + Stokes drift), added mass (returned for the implicit integration),
slamming pressure + the v dm_a/dt impulse on entry, flooding over time. Same constants, same order."""
import math
import numpy as np
import planet_surface as ps
import tsr_ground as tg
import tsr_heating as th
from tsr_model import add, sub, mul, dot, cross, length, norm, qact, qconj, MU, RE

RHO = 1025.0; CD_N = 1.0; CD_A = 0.8; LINEAR = 200.0; ADDED = 0.25; SLICE = 3.0; DT = 0.02; AXIAL_ADDED = 0.1
SOUND = 1480.0; CUSHION = 0.25; CYL_SLAM = math.pi; SLAM_MIN = 2.0
OPEN_TAU = 8.0; DRAIN_TAU = 4.0; BREACH_A = 0.35; BREACH_CD = 0.6; BROKEN_TAU = 1.5; FLOOD_OUT = 0.2


def smoothstep(e0, e1, x):
    t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
    return t * t * (3 - 2 * t)


_hcache = {}


def _height(n):
    """PlanetSurface.height at n, cached on a ~0.5 m lattice (the harness is slow in pure numpy)."""
    k = tuple(np.round(n * 1.3e7).astype(np.int64))
    h = _hcache.get(k)
    if h is None:
        h = float(ps.height(np.array([n], np.float32))[0][0]); _hcache[k] = h
    return h


def surface_radius(q, pad_origin, tw):
    q = np.asarray(q, np.float64); r = np.linalg.norm(q); n = q / r
    hg = _height(n)
    if hg >= -0.1: return None, hg
    w = q - np.array([0.0, RE, 0.0]) + np.asarray(pad_origin)
    eta = ps.wave_height_world(w[0], w[2], ps.wave_time(tw))
    return RE + eta * smoothstep(0.1, 4.0, -hg), hg


def wave_velocity(x, z, depth, t):
    vx = vy = vz = 0.0; d = max(depth, 0.0)
    for k, amp, q, om in ps.WAVES:
        th_ = k[0] * x + k[1] * z - om * t
        kl = math.hypot(k[0], k[1])
        aw = amp * om * math.exp(-kl * d)
        horiz = aw * math.sin(th_) / kl
        vx += horiz * k[0]; vz += horiz * k[1]; vy -= aw * math.cos(th_)
    return (vx, vy, vz)


def stokes_drift(depth):
    vx = vz = 0.0; d = max(depth, 0.0)
    for k, amp, q, om in ps.WAVES:
        kl = math.hypot(k[0], k[1])
        mag = amp * amp * om * math.exp(-2 * kl * d)
        vx += mag * k[0]; vz += mag * k[1]
    return (vx, 0.0, vz)


def water_velocity(pW, depth, t, tw, pad_origin):
    q = tg.earth_fixed(pW, t)
    wx = q[0] + pad_origin[0]; wz = q[2] + pad_origin[2]
    o = wave_velocity(wx, wz, depth, ps.wave_time(tw)); s = stokes_drift(depth)
    return add(cross(tg.EW, pW), tg.eci_vector(add(o, s), t))


def submersion(p, r, t, tw, pad_origin):
    q = tg.earth_fixed(p, t)
    if length(q) - RE > 30: return 0.0
    rs, _ = surface_radius(q, pad_origin, tw)
    if rs is None: return 0.0
    return min(max((rs - length(q) + r) / (2 * max(r, 0.05)), 0.0), 1.0)


def slam_pressure(v, face_angle):
    if v <= SLAM_MIN: return 0.0
    dyn = 0.5 * RHO * v * v; ac = CUSHION * RHO * SOUND * v
    if face_angle is None: return min(dyn * CYL_SLAM, ac)
    b = max(face_angle, 2 * math.pi / 180)
    cp = math.pi * math.pi / (4 * math.tan(b) ** 2)
    return min(dyn * max(cp, CYL_SLAM), ac)


def air(w, sealed):
    s = 0.0 if w["broken"] else sealed
    return s * w["airS"] + (1 - s) * w["airO"]


def flood(w, sealed, sub_, depth, V, dt):
    under = sub_ > 0.02
    tau = BROKEN_TAU if w["broken"] else OPEN_TAU
    if under:
        k = 1 - math.exp(-dt * sub_ / tau)
        w["airO"] -= w["airO"] * k
        if w["broken"]: w["airS"] -= w["airS"] * k
    elif not w["broken"]:
        k = 1 - math.exp(-dt / DRAIN_TAU)
        w["airO"] += (1 - w["airO"]) * k
    vs = sealed * V
    if w["breached"] and not w["broken"] and under and vs > 1e-6:
        q = BREACH_CD * BREACH_A * math.sqrt(2 * 9.81 * max(depth, 0.1))
        w["airS"] = max(0.0, w["airS"] - q * dt / vs)
    w["airO"] = min(max(w["airO"], 0.0), 1.0); w["airS"] = min(max(w["airS"], 0.0), 1.0)


def forces(sim, b, t, tw, pad_origin=(0.0, 0.0, 0.0)):
    """-> dict(F ECI, T body, wet, entry, buoy, ma body, ia body)"""
    res = dict(F=(0.0, 0.0, 0.0), T=(0.0, 0.0, 0.0), wet=0.0, entry=None, buoy=0.0, ma=(0.0, 0.0, 0.0), ia=(0.0, 0.0, 0.0))
    L = th.body_layout(sim, b)
    if b.alt - b.length() > 50:
        for it in L["items"]:
            w = it["env"].water[it["sec"]]; w["wet"] = 0.0; w["slamNow"] = 0.0
        return res
    m, com, _ = b.mp
    wW = qact(b.q, b.w); comW = b.com_world(); qi = qconj(b.q)
    vtot = vwet = 0.0; deepest_all = -1e30
    nsl = sum(max(1, math.ceil(th.sec_len(it["env"].sections[it["sec"]]) / SLICE)) for it in L["items"])
    mshare = m / max(nsl, 1)
    F = res["F"]; T = res["T"]; MA = res["ma"]; IA = res["ia"]
    for it in L["items"]:
        env = it["env"]; k = it["sec"]; sec = env.sections[k]; seg = b.segments[it["seg"]]
        Ls = th.sec_len(sec); n = max(1, math.ceil(Ls / SLICE)); ds = Ls / n
        ar = air(env.water[k], sec["sealed"]); solid = sec["solid"] / n
        aB = seg.vec_to_body((0.0, 1.0, 0.0)); a = qact(b.q, aB)
        wet_len = 0.0; deepest = -1e30; slam = 0.0; wp = (0.0, 0.0, 0.0); wpb = (0.0, 0.0, 0.0); ww = 0.0; vdown_max = 0.0
        prev = env.water[k]["wet"]
        for i in range(n):
            y = sec["y0"] + (i + 0.5) * ds
            r = max(sec["r0"] + (sec["r1"] - sec["r0"]) * (y - sec["y0"]) / Ls, 0.01)
            area = math.pi * r * r; venc = area * ds; vb = venc * ar + solid
            vtot += venc + solid
            pb = seg.to_body((0.0, y, 0.0)); pW = b.to_world(pb)
            q = tg.earth_fixed(pW, t)
            rs, _ = surface_radius(q, pad_origin, tw)
            if rs is None: continue
            depth = rs - length(q)
            up = norm(pW); c = min(abs(dot(a, up)), 1.0); sc = math.sqrt(max(0.0, 1 - c * c))
            e = max(r * sc + 0.5 * ds * c, 1e-3)
            f = min(max((depth + e) / (2 * e), 0.0), 1.0)
            if f <= 0: continue
            wet_len += f * ds; deepest = max(deepest, depth)
            vsub = f * vb; vwet += f * (venc + solid)
            if depth > deepest_all: deepest_all = depth; res["entry"] = pW
            g = MU / dot(pW, pW)
            fw = mul(up, RHO * g * vsub); res["buoy"] += RHO * g * vsub
            vwat = water_velocity(pW, max(depth, 0.0), t, tw, pad_origin)
            vrel = sub(add(b.vel, cross(wW, sub(pW, comW))), vwat)
            va = mul(a, dot(vrel, a)); vn = sub(vrel, va)
            an = 2 * r * ds * f; aa = area / n * f
            fd = mul(vn, -(0.5 * RHO * CD_N * an * length(vn) + LINEAR * an))
            fd = add(fd, mul(va, -(0.5 * RHO * CD_A * aa * length(va) + LINEAR * aa)))
            fd = add(fd, mul(vrel, -(ADDED * RHO * f * venc)))
            lim = mshare * length(vrel) / DT; fdl = length(fd)
            if fdl > lim and fdl > 0: fd = mul(fd, lim / fdl)
            fw = add(fw, fd)
            F = add(F, fw)
            d = sub(pb, com)
            T = add(T, cross(d, qact(qi, fw)))
            maN = RHO * f * venc; maA = AXIAL_ADDED * maN
            ab2 = (aB[0] * aB[0], aB[1] * aB[1], aB[2] * aB[2])
            MA = add(MA, add(mul(sub((1.0, 1.0, 1.0), ab2), maN), mul(ab2, maA)))
            IA = add(IA, mul((d[1] * d[1] + d[2] * d[2], 0.05 * r * r, d[0] * d[0] + d[1] * d[1]), maN))
            vdown = -dot(vrel, up)
            if f < 1 and vdown > SLAM_MIN:
                down_end = (i == 0) if dot(a, up) > 0 else (i == n - 1)
                face = sec["nose_b"] if dot(a, up) > 0 else sec["nose_t"]
                if c > 0.7 and down_end and face > 0:
                    p = slam_pressure(vdown, math.acos(min(c, 1.0)))
                else:
                    p = slam_pressure(max(vdown * sc, vdown * 0.3), None)
                slam = max(slam, p); vdown_max = max(vdown_max, vdown)
                wp = add(wp, mul(pW, f)); wpb = add(wpb, mul(pb, f)); ww += f
        wet_now = wet_len / Ls
        if wet_now > prev + 1e-6 and vdown_max > SLAM_MIN and ww > 0:
            dma = RHO * th.sec_volume(sec) * (wet_now - prev)
            upv = norm(mul(wp, 1 / ww))
            mag = min(vdown_max * dma / DT, mshare * n * vdown_max / DT)
            fs = mul(upv, mag)
            F = add(F, fs)
            T = add(T, cross(sub(mul(wpb, 1 / ww), com), qact(qi, fs)))
        w = env.water[k]
        w["slamNow"] = slam if wet_now > prev else 0.0
        w["peakSlam"] = max(w["peakSlam"], w["slamNow"])
        flood(w, sec["sealed"], wet_now, max(deepest, 0.0), th.sec_volume(sec), DT)
        w["wet"] = wet_now
    res.update(F=F, T=T, ma=MA, ia=IA)
    res["wet"] = min(vwet / vtot, 1.0) if vtot > 0 else 0.0
    if vwet <= 0: res["entry"] = None
    return res


def water_damage(sim, b):
    L = th.body_layout(sim, b)
    for it in L["items"]:
        w = it["env"].water[it["sec"]]
        if w["slamNow"] <= 0 or w["broken"]: continue
        sec = it["env"].sections[it["sec"]]; seg = b.segments[it["seg"]]
        lim = sec["mat"]["slam"]
        if w["slamNow"] > 2 * lim: th.part_failed(sim, seg, it["sec"], ("slam", w["slamNow"]))
        elif w["slamNow"] > lim and not w["breached"]: th.part_failed(sim, seg, it["sec"], ("breach", w["slamNow"]))


def update_engine_water(sim, dt):
    ew = sim.__dict__.setdefault("engine_water", {}); ef = sim.__dict__.setdefault("engine_flooded", {})
    for eid, e in sim.engines.items():
        b = sim.body_of(e["seg"])
        if b is None or b.alt - b.length() > 50:
            ew[eid] = 0.0; ef[eid] = 0.0; continue
        p = b.to_world(e["seg"].to_body(e["spec"]["exit"]))          # gimbal swing ignored (cm-level at the exit)
        r = e["sim"].d["exitDiameterM"] / 2
        s = submersion(p, r, sim.t, sim.t, getattr(sim, "wave_origin", (0.0, 0.0, 0.0)))
        ew[eid] = s
        if s >= 0.999:
            ef[eid] = ef.get(eid, 0.0) + dt
            if ef[eid] >= FLOOD_OUT and e["sim"].thrust > 0:
                e["sim"].request_shutdown(); sim.event("engineOut", "%s flooded: flame-out under water" % eid)
        else:
            ef[eid] = 0.0
