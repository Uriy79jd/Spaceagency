"""Render the three stack preview PNGs: python3 previews.py <outdir> [which...]"""
import math, os, sys, time
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import stack_geom as G
import render as Rn

OUT = sys.argv[1] if len(sys.argv) > 1 else "."
WHICH = sys.argv[2:] or ["stack", "sep", "fairing"]
os.makedirs(OUT, exist_ok=True)
cfg, pcfg = G.StackMeshConfig(), G.LaunchPadConfig()
t0 = time.time()
comps = G.build_f9(cfg)
pad = G.build_pad(pcfg)
print("geometry", round(time.time() - t0, 1), "s")

def add_vehicle(sc, world, sep=0.0, fairing_angle=0.0, skip=()):
    up = G.T((0, sep, 0))
    upper = {"s2", "rvac", "fairingA", "fairingB", "payloadAdapter", "banana"}
    for name, (parts, rest) in comps.items():
        if name in skip: continue
        M = world @ (up if name in upper else np.eye(4)) @ rest
        if name == "fairingA": M = M @ G.fairing_open(1, fairing_angle)
        if name == "fairingB": M = M @ G.fairing_open(-1, fairing_angle)
        sc.add(parts, M)

SUN = (-0.70, 0.30, 0.65)

if "stack" in WHICH:
    sc = Rn.Scene(); sc.add(pad); add_vehicle(sc, G.T((0, pcfg.mountHeight, 0))); sc.finish()
    print("tris", len(sc.I))
    top = pcfg.mountHeight + cfg.s2Top + cfg.fairingHeight
    Rn.render(sc, eye=(-58, 20, 70), target=(0, top * 0.47, 0), fov_deg=62, W=900, H=1350, sun_dir=SUN,
              out=os.path.join(OUT, "f9_stack_on_pad.png"), shadow_box=((60, 40, -60), 260))
    print("stack done", round(time.time() - t0, 1))

if "sep" in WHICH:
    sc = Rn.Scene()
    tilt = G.Rot((0, 0, 1), math.radians(-58)) @ G.Rot((0, 1, 0), math.radians(20))
    world = G.T((0, 400, 0)) @ tilt
    add_vehicle(sc, world, sep=14.0)
    sc.finish()
    axis = tilt[:3, :3] @ np.array([0, 1, 0.0])
    base = np.array([0, 400.0, 0])
    mid = base + axis * 47
    side = np.cross(axis, [0, 0, 1.0]); side /= np.linalg.norm(side)
    view_side = np.array([0, -0.35, 1.0]); view_side -= axis * (view_side @ axis); view_side /= np.linalg.norm(view_side)
    mid = base + axis * 46
    th = math.radians(30)
    eye = mid + (view_side * math.cos(th) - axis * math.sin(th)) * 118
    sun2 = (0.2, 0.55, 0.8)
    Rn.render(sc, eye=eye, target=mid, fov_deg=36, W=1400, H=900, sun_dir=sun2, out=os.path.join(OUT, "f9_separation.png"), ground=False)
    th2 = math.radians(62)
    eye2 = base + axis * 2 + (view_side * math.cos(th2) - axis * math.sin(th2)) * 17
    Rn.render(sc, eye=eye2, target=base - axis * 1.0, fov_deg=40, W=460, H=400, sun_dir=sun2, out=os.path.join(OUT, "_eng_inset.png"), ground=False)
    from PIL import Image, ImageDraw
    big = Image.open(os.path.join(OUT, "f9_separation.png")).convert("RGB"); ins = Image.open(os.path.join(OUT, "_eng_inset.png")).convert("RGB")
    d = ImageDraw.Draw(big); x0, y0 = big.width - ins.width - 24, big.height - ins.height - 24
    d.rectangle([x0 - 4, y0 - 4, x0 + ins.width + 3, y0 + ins.height + 3], fill=(240, 240, 240)); big.paste(ins, (x0, y0))
    d.text((x0 + 8, y0 + 6), "booster engine end: 1 centre + 8 ring Raptor 3", fill=(20, 20, 20))
    big.save(os.path.join(OUT, "f9_separation.png")); os.remove(os.path.join(OUT, "_eng_inset.png"))
    print("sep done", round(time.time() - t0, 1))

if "fairing" in WHICH:
    sc = Rn.Scene()
    world = G.T((0, pcfg.mountHeight, 0))
    add_vehicle(sc, world, fairing_angle=math.radians(38), skip={"booster", "interstage"} | {k for k in comps if k.startswith("engine")})
    sc.finish()
    ft = pcfg.mountHeight + cfg.s2Top
    ban = np.array([0, ft + cfg.adapterHeight + cfg.bananaRadius, 0])
    Rn.render(sc, eye=(-3.5, ft + 9.0, 21.0), target=(0, ft + 3.2, 0), fov_deg=55, W=1400, H=1000, sun_dir=(-0.4, 0.75, 0.55),
              out=os.path.join(OUT, "f9_fairing_open.png"), ground=False, near=0.02)
    Rn.render(sc, eye=ban + np.array([-0.12, 0.13, 0.30]), target=ban + np.array([0, 0.005, 0]), fov_deg=45, W=520, H=360,
              sun_dir=(-0.4, 0.75, 0.55), out=os.path.join(OUT, "_banana_inset.png"), ground=False, near=0.005)
    from PIL import Image, ImageDraw
    big = Image.open(os.path.join(OUT, "f9_fairing_open.png")).convert("RGB")
    ins = Image.open(os.path.join(OUT, "_banana_inset.png")).convert("RGB")
    d = ImageDraw.Draw(big)
    x0, y0 = big.width - ins.width - 24, big.height - ins.height - 24
    d.rectangle([x0 - 4, y0 - 4, x0 + ins.width + 3, y0 + ins.height + 3], fill=(240, 240, 240))
    big.paste(ins, (x0, y0))
    d.text((x0 + 8, y0 + 6), "payload close-up: 0.20 m banana on adapter", fill=(20, 20, 20))
    big.save(os.path.join(OUT, "f9_fairing_open.png"))
    os.remove(os.path.join(OUT, "_banana_inset.png"))
    print("fairing done", round(time.time() - t0, 1))
