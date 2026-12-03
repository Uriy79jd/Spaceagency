#!/usr/bin/env python3
"""Python mirror of the Swift harness checks (tools/tsr_harness/main.swift runChecks): entry heating + water.
Usage: python3 entry_checks.py [name ...]   names: ae apollo leo thin steep orbit_upper orbit_booster float hard soft
(pure Python is slow: run one or two per call). Prints the same PASS/FAIL lines as `th checks`."""
import sys, math, time
sys.path.insert(0, '.')
import tsr_model as tm, tsr_ground as tg, tsr_heating as th, tsr_water as tw

fails = 0


def check(ok, label, detail):
    global fails
    if not ok: fails += 1
    print("  [%s] %s: %s" % ("PASS" if ok else "FAIL", label, detail)); sys.stdout.flush()


def quat_from_to(a, b):
    d = tm.dot(a, b)
    if d < -0.999999:
        ax = tm.cross((1.0, 0.0, 0.0), a)
        if tm.length(ax) < 1e-6: ax = tm.cross((0.0, 0.0, 1.0), a)
        return tm.qaxis(math.pi, tm.norm(ax))
    c = tm.cross(a, b)
    return tm.qnorm((c[0], c[1], c[2], 1 + d))


def solo(spec, name):
    s = tm.Sim("solo"); s.phase = "solo"; s.fairing = "separated"
    seg = tm.Segment(spec, tm.ZERO); seg.lox = seg.ch4 = seg.n2 = 0.0
    b = tm.Body(name, [seg]); s.bodies = [b]
    return s, b, seg


def place(s, b, d, alt, vlocal, q):
    n = tm.norm(d)
    b.update_mass()
    b.q = tm.qmul(tm.qmul(tm.qaxis(tm.WE * s.t, (0.0, 0.0, 1.0)), tm.Q_PAD0), q)
    pt = tm.mul(n, tm.RE + alt)
    target = tm.add(tg.eci_vector(tm.sub(pt, (0.0, tm.RE, 0.0)), s.t), tm.mul(tm.rotz(tm.WE * s.t, tm.UP0), tm.RE))
    b.pos = tm.sub(target, tm.qact(b.q, b.mp[1]))
    b.vel = tm.add(tm.cross(tg.EW, b.com_world()), tg.eci_vector(vlocal, s.t))
    b.w = tm.qact(tm.qconj(b.q), tg.EW)
    b.alt = tm.length(b.com_world()) - tm.RE


def spec(name, mass, com, L, r, hull):
    ii = (mass * (r * r / 4 + L * L / 12), mass * r * r / 2, mass * (r * r / 4 + L * L / 12))
    return dict(name=name, dry=(mass, com, ii), engines=[], rcs=[], length=L, radius=r, hull=hull)


def capsule_hull(abl):
    return [th.section("capsule.heatShield", "shield", 0, 0.3, 1.95, 1.95, th.ABLATOR, abl * 270 + 10, ablator=abl, nose_b=4.69, sealed=1),
            th.section("capsule.backshell", "body", 0.3, 3.4, 1.95, 0.7, th.ABLATOR, 0.015 * 270 + 8, ablator=0.015, nose_t=0.7, sealed=1)]


def capsule_entry(v0, gdeg, mass=5500.0, abl=0.045):
    cs = spec("payload", mass, (0.0, 1.0, 0.0), 3.4, 1.95, capsule_hull(abl))
    s, b, seg = solo(cs, "payload")
    g = math.radians(gdeg); vl = (v0 * math.cos(g), v0 * math.sin(g), 0.0)
    place(s, b, (0.0, 1.0, 0.0), 120000.0, vl, quat_from_to((0.0, 1.0, 0.0), tm.mul(tm.norm(vl), -1)))
    r = dict(conv=0.0, rad=0.0, rho=0.0, v=0.0, g=0.0)
    env = th.seg_env(s, seg)
    while s.t < 2000:
        s.step()
        p, T, rho, a = tm.atmosphere(b.alt); v = tm.length(b.vrelBody)
        conv = th.convective(rho, v, 4.69)
        if conv > r["conv"]: r.update(conv=conv, rho=rho, v=v)
        r["rad"] = max(r["rad"], th.radiative(rho, v, 4.69))
        r["g"] = max(r["g"], tm.length(b.nonGravAccelBody) / 9.80665)
        if v < 300 or b.alt < 3000: break
    r["ablated"] = env.ablated; r["left"] = env.skins[0]["abl"]
    r["failed"] = any(k["failed"] for k in env.skins) or env.destroyed
    return r


def stage_entry(which, v0, gdeg, tumble):
    sp = tm.build_booster() if which == "booster" else tm.build_upper()
    s, b, seg = solo(sp, which)
    g = math.radians(gdeg); vl = (v0 * math.cos(g), v0 * math.sin(g), 0.0)
    place(s, b, (0.0, 1.0, 0.0), 120000.0, vl, quat_from_to((0.0, 1.0, 0.0), tm.mul(tm.norm(vl), -1)))
    if tumble: b.w = tm.add(b.w, (0.25, 0.0, 0.1))
    while True:
        s.step()
        if not (s.t < 1500 and not b.landed and tm.length(b.vrelBody) > 150): break
    return s, th.seg_env(s, seg)


def first_failure(s):
    f = getattr(s, "failures", [])
    return "%s %s at t+%.0f s" % (f[0]["section"], th.cause_label(f[0]["cause"]), f[0]["t"]) if f else "none"


def run(name):
    if name == "ae":
        v0, gam, m = 7500.0, -30.0, 5500.0
        r = capsule_entry(v0, gam, m)
        beta = m / (math.pi * 1.95 ** 2); H = 7200.0
        rho_s = beta * math.sin(math.radians(-gam)) / (3 * H)
        q_ae = th.SG_K * math.sqrt(rho_s / 4.69) * v0 ** 3 * math.exp(-0.5)
        check(abs(r["conv"] / q_ae - 1) < 0.2, "capsule 7.5 km/s γ −30° peak stagnation flux vs Allen–Eggers",
              "sim %.2f MW/m² at ρ %.2e, v %.0f · analytic %.2f MW/m² · ratio %.2f" % (r["conv"] / 1e6, r["rho"], r["v"], q_ae / 1e6, r["conv"] / q_ae))
    elif name == "apollo":
        r = capsule_entry(11000.0, -6.5)
        check(1.5e6 < r["conv"] < 6e6 and 5e5 < r["rad"] < 5e6 and not r["failed"] and r["ablated"] > 0,
              "Apollo-class 11 km/s γ −6.5° ballistic", "conv %.2f MW/m² · rad %.2f MW/m² · ablated %.1f kg · shield left %.1f of 45 mm · %.1f g"
              % (r["conv"] / 1e6, r["rad"] / 1e6, r["ablated"], r["left"] * 1000, r["g"]))
    elif name == "leo":
        r = capsule_entry(7600.0, -1.6, 3000.0)
        check(3e5 < r["conv"] < 1.6e6 and r["rad"] == 0 and not r["failed"], "LEO capsule 7.6 km/s γ −1.6°",
              "conv %.2f MW/m² · ablated %.1f kg · %.1f g" % (r["conv"] / 1e6, r["ablated"], r["g"]))
    elif name == "thin":
        r = capsule_entry(11000.0, -6.5, abl=0.002)
        check(r["failed"], "thin-shield capsule (2 mm) lunar return burns through", "shield failed" if r["failed"] else "survived (wrong)")
    elif name == "steep":
        s, env = stage_entry("upper", 7600.0, -20.0, False)
        check(env.destroyed, "steep entry (7.6 km/s, γ −20°): bare upper stage breaks up",
              "first failure: %s · %.0f%% of the dry mass lost" % (first_failure(s), 100 * env.mass_loss / env.dry))
    elif name in ("orbit_upper", "orbit_booster"):
        which = name.split("_")[1]
        s, env = stage_entry(which, 7300.0, -2.0, True)
        check(env.destroyed and env.burned, "uncontrolled return from orbit (γ −2°, tumbling): %s breaks up and burns up" % which,
              "first failure: %s · %.1f of %.1f t (%.0f%%) burnt" % (first_failure(s), env.mass_loss / 1000, env.dry / 1000, 100 * env.mass_loss / env.dry))
    elif name == "float":
        m, r, L = 200000.0, 2.9, 20.0
        ts = spec("booster", m, (0.0, 2.0, 0.0), L, r, [th.section("tank.barrel", "tank", 0, L, r, r, th.STAINLESS, 31.6, sealed=1)])
        s, b, seg = solo(ts, "booster")
        d = (30000.0, tm.RE, 0.0); n = tm.norm(d)
        place(s, b, d, 0.5, (0.0, 0.0, 0.0), quat_from_to((0.0, 1.0, 0.0), n))
        tot = cnt = 0.0; minup = 1.0
        while s.t < 160:
            s.step()
            if s.t > 60:
                bot = tg.earth_fixed(b.to_world((0.0, 0.0, 0.0)), s.t)
                rs, _ = tw.surface_radius(bot, (0.0, 0.0, 0.0), s.t)
                if rs is not None: tot += rs - tm.length(bot); cnt += 1
                minup = min(minup, tm.dot(tm.qact(b.q, (0.0, 1.0, 0.0)), tm.norm(b.com_world())))
        draft = tot / max(cnt, 1); exp_ = m / (tw.RHO * math.pi * r * r)
        check(abs(draft - exp_) / exp_ < 0.04 and minup > 0.95, "sealed tank (200 t, Ø5.8 m) floats upright at its draft",
              "mean draft %.2f m vs %.2f m (%+.1f%%) · tilt ≤ %.1f°" % (draft, exp_, 100 * (draft - exp_) / exp_, math.degrees(math.acos(min(minup, 1.0)))))
    elif name == "hard":
        s, b, seg = solo(tm.build_booster(), "booster")
        seg.lox = 3000.0; seg.ch4 = 1000.0
        d = (30000.0, tm.RE, 0.0); n = tm.norm(d)
        place(s, b, d, 30.0, tm.mul(n, -100.0), quat_from_to((0.0, 1.0, 0.0), n))
        while s.t < 20: s.step()
        env = th.seg_env(s, seg)
        check(env.destroyed, "hard splash: TSR booster engines-first at 100 m/s breaks up",
              "peak slam %.1f MPa · %d/%d sections broken" % (max(w["peakSlam"] for w in env.water) / 1e6, sum(w["broken"] for w in env.water), len(env.water)))
    elif name == "soft":
        cs = spec("payload", 5500.0, (0.0, 1.0, 0.0), 3.4, 1.95, capsule_hull(0.03))
        s, b, seg = solo(cs, "payload")
        d = (30000.0, tm.RE, 0.0); n = tm.norm(d)
        tilt = tm.qaxis(math.radians(20), (0.0, 0.0, 1.0))
        place(s, b, d, 1.5, tm.mul(n, -8.0), tm.qmul(tilt, quat_from_to((0.0, 1.0, 0.0), n)))
        while s.t < 60: s.step()
        env = th.seg_env(s, seg)
        check(not env.destroyed and not any(w["breached"] for w in env.water) and b.wet < 0.9, "soft splash: capsule at 8 m/s, 20° heel holds and floats",
              "peak slam %.2f MPa · wet %.2f" % (max(w["peakSlam"] for w in env.water) / 1e6, b.wet))


if __name__ == "__main__":
    names = sys.argv[1:] or ["ae", "apollo", "leo", "thin", "steep", "orbit_upper", "orbit_booster", "float", "hard", "soft"]
    for nm in names:
        t0 = time.time(); run(nm); print("    (%s: %.0f s wall)" % (nm, time.time() - t0)); sys.stdout.flush()
    print("  ALL CHECKS PASS" if fails == 0 else "  %d CHECK(S) FAILED" % fails)
