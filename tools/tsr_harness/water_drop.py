#!/usr/bin/env python3
"""Piece E harness case: drop a spent booster or the banana into the Gulf (pad-frame x metres east, 20 m up, 60 deg
tilt, 25 m/s down) and log float/sink/seafloor behaviour. Usage: python3 water_drop.py 30000 120 booster|payload"""
import sys, time, math, json
sys.path.insert(0, '.')
import numpy as np
import tsr_model as tm, tsr_ground as tg, planet_surface as ps
X = float(sys.argv[1]); T_END = float(sys.argv[2]); which = sys.argv[3]
sim = tm.Sim()
spec = sim.specs["booster"] if which == "booster" else tm.build_payload()
b = tm.Body(which, [tm.Segment(spec, tm.ZERO)])
if which == "booster": b.segments[0].lox = 3000; b.segments[0].ch4 = 1000   # spent: residuals only
b.update_mass()
sim.bodies = [b]
padp = (X, 20.0, 0.0)
q0 = np.array([X, tm.RE + 20.0, 0.0]); n0 = q0 / np.linalg.norm(q0)
print("seafloor h at drop point: %.1f m" % ps.height(np.array([n0], np.float32))[0][0])
tilt = tm.qaxis(math.radians(60), (0, 0, 1))          # 60 deg off vertical, about pad z
b.q = tm.qmul(tm.Q_PAD0, tilt)
b.pos = tm.add(tg.eci_vector(padp, 0), tm.mul(tm.UP0, tm.RE))
b.vel = tm.add(tm.cross(tg.EW, b.com_world()), tg.eci_vector((0, -25.0, 0), 0))   # 25 m/s down
b.w = tm.qact(tm.qconj(b.q), tg.EW)
print("mass %.0f kg" % b.mp[0])
t0 = time.time(); log = []
n = int(T_END / 0.02)
for i in range(n):
    sim.t += 0.02
    sim.integrate(b, 0.02)
    if i % 250 == 249 or i == n - 1:
        ef = tg.earth_fixed(b.com_world(), sim.t)
        axis = tg.pad_vector(tm.qact(b.q, (0, 1, 0)), sim.t)
        vr, wr = tg.relative_motion(b)
        line = "t=%6.1f com h=%8.2f m  x=%.1f z=%.1f  axis.y=%+.2f  wet=%.3f touch=%s rest=%s vrel=%.3f" % (
            sim.t, length := (np.linalg.norm(ef) - tm.RE), ef[0], ef[2], axis[1], b.wet, b.touching, b.resting, vr)
        print(line)
print([e["text"] for e in sim.events]); print("splashes", [(round(s["t"],2), "%.2e J" % s["energy"]) for s in getattr(sim, "splashes", [])])
print("%.1fs wall" % (time.time() - t0))
