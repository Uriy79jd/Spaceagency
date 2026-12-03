#!/usr/bin/env python3
"""Numpy mirror of the round-Earth sky pass (ShaderCommon.h: earthHit / earthLand / earthSkyRadiance) and the orbit
line (Earth.metal), for preview PNGs without a device. Camera = OrbitCamera (Camera.swift) with the local-vertical
frame GameEngine sets in TSR. Input: flight.json from flight_dump.swift (pad-frame trajectory + orbit line).
Usage: earth_preview.py flight.json outdir"""
import json, sys, math
import numpy as np
from PIL import Image, ImageDraw

R = 6_371_000.0
SUN = np.array([0.45, 0.62, 0.65]); SUN /= np.linalg.norm(SUN)
EC = np.array([0.0, -R, 0.0])           # Earth centre in the pad frame (renderer world = pad frame + LaunchPadSite.center)

def fract(x): return x - np.floor(x)
def hash31(p):
    p = fract(p * np.float32(0.1031)).astype(np.float32)
    d = (p * (p[..., [2, 1, 0]] + np.float32(31.32))).sum(-1, keepdims=True)
    p = p + d
    return fract((p[..., 0] + p[..., 1]) * p[..., 2])
def vnoise3(p):
    i = np.floor(p); f = p - i; u = f * f * (3 - 2 * f)
    def h(o): return hash31(i + np.array(o, dtype=np.float32))
    n000, n100, n010, n110 = h([0,0,0]), h([1,0,0]), h([0,1,0]), h([1,1,0])
    n001, n101, n011, n111 = h([0,0,1]), h([1,0,1]), h([0,1,1]), h([1,1,1])
    ux, uy, uz = u[..., 0], u[..., 1], u[..., 2]
    a = n000 + (n100 - n000) * ux; b = n010 + (n110 - n010) * ux
    c = n001 + (n101 - n001) * ux; d = n011 + (n111 - n011) * ux
    e = a + (b - a) * uy; g = c + (d - c) * uy
    return e + (g - e) * uz
def fbm3(p, octs):
    a, s = 0.5, 0.0
    for _ in range(octs):
        s = s + a * vnoise3(p); p = p * 2.03 + np.array([1.7, 9.2, 3.1], dtype=np.float32); a *= 0.5
    return s
def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1); return t * t * (3 - 2 * t)
def mix(a, b, t): return a + (b - a) * t

def earth_land(n):
    c = fbm3(n * 2.6 + np.array([11.3, 4.7, 2.9], dtype=np.float32), 5)
    det = fbm3(n * 11.0 + 3.1, 3)
    v = c + 0.18 * (det - 0.5)
    ang = np.arccos(np.clip(n[..., 1], -1, 1))
    near = np.exp(-(ang / 0.10) ** 2)
    wob = fbm3(n * 60.0 + 7.7, 4) - 0.5
    v = v + near * np.clip((-n[..., 0] + 0.03 * wob) * 14.0, -0.35, 0.35)
    return smoothstep(0.555, 0.575, v)

def sky_radiance(d, up, h, stars):
    altKm = h * 0.001; thin = min(altKm / 60.0, 1.0)
    mu = d @ up; Rh = R + h
    muH = -math.sqrt(max(h * (2 * R + h), 0)) / Rh
    sunC = np.array([1.0, 0.94, 0.86]) * 4.6; atm = np.array([0.30, 0.52, 1.0])
    zen = mix(np.array([0.34, 0.45, 0.62]), np.array([0.002, 0.003, 0.010]), thin ** 0.6)
    hor = mix(np.array([0.70, 0.74, 0.78]), np.array([0.05, 0.10, 0.25]), thin ** 0.8)
    hor = mix(hor, np.zeros(3), smoothstep(0.7, 1.0, thin) * 0.85)
    above = np.clip((mu - muH) / max(1 - muH, 1e-3), 0, 1)
    sky = mix(zen, hor, ((1 - above) ** 4)[..., None]) * 2.2
    sky = sky * math.exp(-max(altKm - 60.0, 0.0) / 25.0)
    sd = np.maximum(d @ SUN, 0)
    sky = sky + np.array([1.0, 0.93, 0.85]) * (sd ** 8 * 0.6 * (1 - thin * 0.8))[..., None]
    sky = sky + np.array([1.0, 0.97, 0.92]) * (smoothstep(0.9995, 0.99975, sd) * 400)[..., None]
    if stars > 0.01:
        sp = (d * 420.0).astype(np.float32); cell = np.floor(sp); s = hash31(cell); off = fract(sp) - 0.5
        st = (s >= 0.9965) * smoothstep(0.25, 0.0, np.linalg.norm(off, axis=-1)) * (0.6 + 2.0 * hash31(cell + 3.1))
        sky = sky + (st * stars * 1.5)[..., None]
    # earth hit
    b = Rh * mu; cc = h * (2 * R + h); disc = b * b - cc
    hit = (b < 0) & (disc > 0)
    t = np.where(hit, cc / (-b + np.sqrt(np.maximum(disc, 0))), -1.0)
    out = np.zeros(d.shape)
    # limb
    dmin = Rh * np.sqrt(np.maximum(1 - mu * mu, 0)); hm = np.where(mu < 0, dmin - R, h)
    cp = up * Rh + d * np.maximum(-Rh * mu, 0)[..., None]
    lit = smoothstep(-0.25, 0.35, (cp / np.linalg.norm(cp, axis=-1, keepdims=True)) @ SUN)
    shell = np.exp(-np.maximum(hm, 0) / 9000.0)
    limb = shell * lit * smoothstep(5.0, 40.0, altKm)
    miss = sky * (1 - 0.6 * limb)[..., None] + atm * (limb * 3.2)[..., None] + np.array([0.55, 0.75, 1.0]) * ((shell ** 6) * lit * 2.0 * thin)[..., None]
    out[~hit] = miss[~hit]
    if hit.any():
        dh = d[hit]; th = t[hit]
        n = up * Rh + dh * th[:, None]; n /= np.linalg.norm(n, axis=-1, keepdims=True)
        nf = n.astype(np.float32)
        land = earth_land(nf)
        axisN = np.array([0.0, 0.4384, -0.8988])
        lat = np.abs(n @ axisN)
        ice = smoothstep(0.945, 0.965, lat + 0.02 * (fbm3(nf * 9.0, 2) - 0.5))
        tex = fbm3(nf * 40.0 + 1.7, 3)
        ocean = mix(np.array([0.010, 0.035, 0.095]), np.array([0.020, 0.070, 0.150]), tex[:, None])
        dry = mix(np.array([0.19, 0.16, 0.10]), np.array([0.09, 0.12, 0.05]), smoothstep(0.35, 0.65, tex)[:, None])
        alb = mix(ocean, dry, land[:, None]); alb = mix(alb, np.array([0.80, 0.83, 0.86]), ice[:, None])
        ndl = np.maximum(n @ SUN, 0)
        col = alb * sunC * ndl[:, None] + alb * 0.06
        rl = dh - 2 * (dh * n).sum(-1, keepdims=True) * n
        col = col + sunC * ((np.maximum(rl @ SUN, 0) ** 180) * 0.35 * (1 - land) * (1 - ice) * ndl)[:, None]
        cosS = np.maximum(-(dh * n).sum(-1), 0.035)
        column = 8000.0 * (1 - math.exp(-min(h, 200000.0) / 8000.0)) / cosS
        haze = 1 - np.exp(-column / 70000.0)
        hazeC = mix(hor * 2.2, atm * 0.55, thin) * (0.25 + 0.75 * smoothstep(-0.15, 0.3, n @ SUN))[:, None]
        out[hit] = mix(col, hazeC, np.clip(haze, 0, 1)[:, None])
    return out, hit, t

def up_frame(up):
    y = np.array([0.0, 1, 0]); c = y @ up; ax = np.cross(y, up)
    q = np.array([ax[0], ax[1], ax[2], 1 + c]); return q / np.linalg.norm(q)
def qrot(q, v):
    u = q[:3]; s = q[3]
    return 2 * (u @ v) * u + (s * s - u @ u) * v + 2 * s * np.cross(u, v)

def render(target, yaw, pitch, dist, fname, orbit=None, vehicle=None, W=960, H=540, fov=0.92, label=""):
    rel = target - EC; up_t = rel / np.linalg.norm(rel); q = up_frame(up_t)
    cp = math.cos(pitch); local = np.array([cp * math.sin(yaw), math.sin(pitch), cp * math.cos(yaw)])
    eye = target + qrot(q, local) * dist
    rr = np.linalg.norm(eye - EC)
    if rr < R + 0.25: eye = EC + (eye - EC) * ((R + 0.25) / rr)
    fwd = target - eye; fwd /= np.linalg.norm(fwd); upv = qrot(q, np.array([0.0, 1, 0]))
    right = np.cross(fwd, upv); right /= np.linalg.norm(right); camup = np.cross(right, fwd)
    ys = math.tan(fov / 2); xs = ys * W / H
    px = (np.arange(W) + 0.5) / W * 2 - 1; py = 1 - (np.arange(H) + 0.5) / H * 2
    X, Y = np.meshgrid(px, py)
    d = fwd + right * (X * xs)[..., None] + camup * (Y * ys)[..., None]
    d /= np.linalg.norm(d, axis=-1, keepdims=True)
    h = np.linalg.norm(eye - EC) - R
    cup = (eye - EC) / np.linalg.norm(eye - EC)
    stars = float(smoothstep(60000, 90000, h))
    img, hit, t = sky_radiance(d.reshape(-1, 3), cup, h, stars)
    img = img.reshape(H, W, 3); t = t.reshape(H, W)
    def project(p):
        v = p - eye; z = v @ fwd
        if z <= 0: return None
        x = (v @ right) / z / xs; y = (v @ camup) / z / ys
        return ((x + 1) / 2 * W, (1 - y) / 2 * H, np.linalg.norm(v), v / np.linalg.norm(v))
    # auto exposure (mean luminance → 0.19), ACES-ish
    lum = (img * np.array([0.2126, 0.7152, 0.0722])).sum(-1)
    expo = float(np.clip(0.19 / max(lum.mean(), 1e-4), 0.04, 2.2))
    x = img * expo
    a, b2, c, d2, e = 2.51, 0.03, 2.43, 0.59, 0.14
    x = np.clip((x * (a * x + b2)) / (x * (c * x + d2) + e), 0, 1) ** (1 / 2.2)
    im = Image.fromarray((x * 255).astype(np.uint8)); dr = ImageDraw.Draw(im)
    if orbit is not None:
        pts = []
        for i, p in enumerate(orbit):
            pr = project(np.array(p))
            if pr is None: pts.append(None); continue
            sx, sy, L, dv = pr
            # hidden behind the planet (same test as orbitLineFragment)
            _, hh, tt = sky_radiance(dv[None, :], cup, h, 0) if False else (None, None, None)
            mu = dv @ cup; Rh = R + h; bb = Rh * mu; cc = h * (2 * R + h); disc = bb * bb - cc
            occl = bb < 0 and disc > 0 and cc / (-bb + math.sqrt(disc)) < L
            pts.append(None if occl else (sx, sy, i / max(len(orbit) - 1, 1)))
        for p0, p1 in zip(pts[:-1], pts[1:]):
            if p0 and p1:
                k = 1.0 - 0.55 * p0[2]
                dr.line([p0[:2], p1[:2]], fill=(int(110 * k + 40), int(215 * k + 30), 255), width=2)
    if vehicle is not None:
        pr = project(np.array(vehicle))
        if pr: dr.ellipse([pr[0] - 4, pr[1] - 4, pr[0] + 4, pr[1] + 4], outline=(255, 255, 255), width=2)
    if label: dr.text((10, 8), label, fill=(255, 255, 255))
    im.save(fname)
    return h

if __name__ == "__main__":
    data = json.load(open(sys.argv[1])); out = sys.argv[2]
    veh = np.array(data["vehicle"]); orbit = data["orbit"]
    traj = data["traj"]
    # 1) ascent at ~80 km: chase camera 400 m behind, looking along the trajectory, Earth curving below
    p80 = min(traj, key=lambda r: abs(r[4] - 80_000))
    h1 = render(np.array(p80[1:4]), 0.62, 0.05, 400, f"{out}/earth_ascent_80km.png", vehicle=np.array(p80[1:4]),
                label=f"TSR ascent T+{p80[0]:.0f}s  alt {p80[4]/1000:.0f} km  (chase cam 400 m)")
    # 2) in orbit at 275 km: camera 1,500 km out, limb + stars + orbit line
    render(veh, 2.4, 0.35, 1.5e6, f"{out}/earth_orbit_1500km.png", orbit=orbit, vehicle=veh,
           label="TSR in 275 km orbit, camera zoomed out 1,500 km: limb, stars, orbit line")
    # 3) zoomed all the way out (20,000 km): whole planet + orbit
    render(veh, 2.4, 0.55, 2.0e7, f"{out}/earth_orbit_20000km.png", orbit=orbit, vehicle=veh,
           label="Zoomed out 20,000 km: R = 6,371 km sphere, 275 km orbit line (circle = TSR)")
    # 4) pad area from 30 km up (site faded out, sphere surface + haze)
    render(np.array([0.0, 0.0, 0.0]), 0.62, 0.45, 120_000, f"{out}/earth_pad_region_30km.png",
           label="Launch site seen from ~55 km up, 120 km out (flat site faded out: sphere + haze)")
    print("ok", h1)
