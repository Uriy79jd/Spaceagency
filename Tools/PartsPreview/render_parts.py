"""Studio variant of Tools/StackPreview/render.py for the parts previews: grey studio backdrop and softbox
environment instead of the outdoor sky, emissive materials (cabin lights, screens), optional fill light and
orthographic camera. Same rasteriser, shading and ACES tonemap."""
import math, os, sys
import numpy as np
from PIL import Image
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "StackPreview"))
import stack_geom as G
from render import raster, project, look_at, perspective, ortho, Scene, vnoise2, sky as outdoor

def studio(d, sun):
    d = d / np.linalg.norm(d, axis=-1, keepdims=True)
    y = d[..., 1:2]
    top = np.array([0.55, 0.57, 0.62]); mid = np.array([0.20, 0.21, 0.24]); low = np.array([0.06, 0.06, 0.07])
    c = np.where(y > 0, mid + (top - mid) * np.clip(y, 0, 1) ** 0.7, mid + (low - mid) * np.clip(-y * 3, 0, 1))
    # two soft boxes (key from upper front-left, rim from back-right) give metals something to reflect
    k1 = np.clip((d * G.norm(np.array([-0.5, 0.55, 0.65]))).sum(-1, keepdims=True), 0, 1)
    k2 = np.clip((d * G.norm(np.array([0.7, 0.3, -0.6]))).sum(-1, keepdims=True), 0, 1)
    c = c + np.array([1.0, 0.98, 0.95]) * (k1 ** 18 * 2.2) + np.array([0.8, 0.85, 1.0]) * (k2 ** 24 * 1.6)
    sd = np.clip((d * sun).sum(-1, keepdims=True), 0, 1)
    return c + np.array([1.0, 0.9, 0.75]) * sd ** 64 * 0.5

def render(scene, eye, target, fov_deg, W, H, sun_dir, out, ss=2, ground=True, shadow_box=None, near=0.05, far=6000.0, exposure=0.62, fill=0.0, env=None, ortho_h=None, post=None):
    sky = env or studio
    sun = G.norm(np.asarray(sun_dir, float))
    Wi, Hi = W * ss, H * ss
    view = look_at(eye, target)
    proj = perspective(math.radians(fov_deg), W / H, near, far) if ortho_h is None else ortho(-ortho_h * W / H, ortho_h * W / H, -ortho_h, ortho_h, near, far)
    P, I = scene.P, scene.I
    sx, sy, sz, iw = project(P, view, proj, Wi, Hi)
    depth = np.full((Hi, Wi), np.inf); tid = np.full((Hi, Wi), -1, np.int64)
    raster(sx, sy, sz, iw if ortho_h is None else np.ones_like(iw), I, Wi, Hi, depth, tid)
    # shadow map
    if shadow_box is not None:
        c, ext = np.asarray(shadow_box[0], float), shadow_box[1]
        sview = look_at(c + sun * 400, c, (0, 0, 1) if abs(sun[1]) > 0.99 else (0, 1, 0))
        sproj = ortho(-ext, ext, -ext, ext, 1, 900)
        SM = 4096
        ssx, ssy, ssz, siw = project(P, sview, sproj, SM, SM)
        sdepth = np.full((SM, SM), np.inf); stid = np.full((SM, SM), -1, np.int64)
        raster(ssx, ssy, ssz, np.ones_like(siw), I, SM, SM, sdepth, stid)
    # reconstruct per-pixel position via ray / triangle plane (exact), normals by barycentrics
    ys, xs = np.nonzero(tid >= 0)
    t = tid[ys, xs]
    invVP = np.linalg.inv(proj @ view)
    ndc = np.stack([(xs + 0.5) / Wi * 2 - 1, 1 - (ys + 0.5) / Hi * 2, np.zeros_like(xs, float), np.ones_like(xs, float)], 1)
    far_p = ndc.copy(); far_p[:, 2] = 1
    a = ndc @ invVP.T; a = a[:, :3] / a[:, 3:]
    b = far_p @ invVP.T; b = b[:, :3] / b[:, 3:]
    rd = b - a; rd /= np.linalg.norm(rd, axis=1, keepdims=True)
    tri = I[t]; p0, p1, p2 = P[tri[:, 0]], P[tri[:, 1]], P[tri[:, 2]]
    e1, e2 = p1 - p0, p2 - p0
    pv = np.cross(rd, e2); det = (e1 * pv).sum(1); det = np.where(np.abs(det) < 1e-12, 1e-12, det)
    tv = a - p0; u = (tv * pv).sum(1) / det; q = np.cross(tv, e1); v = (rd * q).sum(1) / det
    dist = (e2 * q).sum(1) / det
    pos = a + rd * dist[:, None]
    u = np.clip(u, 0, 1); v = np.clip(v, 0, 1)
    N = scene.N[tri[:, 0]] * (1 - u - v)[:, None] + scene.N[tri[:, 1]] * u[:, None] + scene.N[tri[:, 2]] * v[:, None]
    N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    mid = scene.mid[t]
    if ground:
        gy, gx = np.nonzero(tid < 0)
        gn = np.stack([(gx + 0.5) / Wi * 2 - 1, 1 - (gy + 0.5) / Hi * 2, np.zeros(len(gx)), np.ones(len(gx))], 1)
        gf = gn.copy(); gf[:, 2] = 1
        ga = gn @ invVP.T; ga = ga[:, :3] / ga[:, 3:]
        gb = gf @ invVP.T; gb = gb[:, :3] / gb[:, 3:]
        grd = gb - ga; grd /= np.linalg.norm(grd, axis=1, keepdims=True)
        hit = grd[:, 1] < -1e-4
        gy, gx, ga, grd = gy[hit], gx[hit], ga[hit], grd[hit]
        gd = (-0.02 - ga[:, 1]) / grd[:, 1]
        ok = gd > 0
        gy, gx, ga, grd, gd = gy[ok], gx[ok], ga[ok], grd[ok], gd[ok]
        if not any(m.get("kind") == "floor" for m in scene.mats):
            scene.mats.append(G.MAT((0.07, 0.07, 0.075), 0, 0.55, "floor"))
        gid = [i for i, m in enumerate(scene.mats) if m["kind"] == "floor"][0]
        ys = np.concatenate([ys, gy]); xs = np.concatenate([xs, gx]); rd = np.vstack([rd, grd])
        pos = np.vstack([pos, ga + grd * gd[:, None]]); dist = np.concatenate([dist, gd])
        N = np.vstack([N, np.tile([0.0, 1.0, 0.0], (len(gd), 1))]); mid = np.concatenate([mid, np.full(len(gd), gid)])
        t = np.concatenate([t, np.full(len(gd), -1)])
    Vd = -rd
    flip = (N * Vd).sum(1) < 0
    N[flip] *= -1
    base = np.array([m["color"] for m in scene.mats])[mid]
    metal = np.array([m["metal"] for m in scene.mats])[mid]
    rough = np.array([m["rough"] for m in scene.mats])[mid]
    kinds = np.array([m["kind"] for m in scene.mats])[mid]
    # material detail
    ang = np.arctan2(pos[:, 0], pos[:, 2])
    brushed = kinds == "brushed"
    streak = vnoise2(ang * 260, pos[:, 1] * 0.35) * 0.6 + vnoise2(ang * 900, pos[:, 1] * 1.3) * 0.4
    patch = vnoise2(ang * 6, pos[:, 1] * 0.25)
    base = base * np.where(brushed[:, None], (0.86 + 0.16 * streak + 0.08 * patch)[:, None], 1.0)
    rough = np.where(brushed, rough * (0.8 + 0.5 * streak), rough)
    conc = kinds == "concrete"
    cn = vnoise2(pos[:, 0] * 0.8, pos[:, 2] * 0.8) * 0.6 + vnoise2(pos[:, 0] * 6, pos[:, 2] * 6) * 0.4
    joints = ((np.abs((pos[:, 0] + 0.0) % 6.5 - 3.25) > 3.2) | (np.abs((pos[:, 2] + 0.0) % 6.5 - 3.25) > 3.2)) & (np.abs(N[:, 1]) > 0.9)
    base = np.where(conc[:, None], base[:] * (0.8 + 0.35 * cn)[:, None] * np.where(joints, 0.6, 1.0)[:, None], base)
    gr = kinds == "ground"
    gn = vnoise2(pos[:, 0] * 0.08, pos[:, 2] * 0.08) * 0.6 + vnoise2(pos[:, 0] * 0.6, pos[:, 2] * 0.6) * 0.4
    scrub = np.array([0.13, 0.15, 0.07]); dirt = np.array([0.42, 0.36, 0.26])
    base = np.where(gr[:, None], scrub * (1 - gn[:, None] ** 3) + dirt * gn[:, None] ** 3, base)
    ban = kinds == "banana"
    bn = vnoise2(pos[:, 0] * 400, pos[:, 1] * 400)
    base = np.where(ban[:, None], base * (0.9 + 0.1 * bn)[:, None] - np.array([0.0, 0.05, 0.0]) * (bn[:, None] > 0.93), base)
    # shadow
    shadow = np.ones(len(t))
    if shadow_box is not None:
        ph = np.c_[pos + N * 0.03, np.ones(len(pos))] @ (sproj @ sview).T
        px = ((ph[:, 0] * 0.5 + 0.5) * SM).astype(int); py = ((1 - (ph[:, 1] * 0.5 + 0.5)) * SM).astype(int)
        inside = (px >= 0) & (px < SM) & (py >= 0) & (py < SM)
        acc = np.zeros(len(t)); cnt = 0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                qx = np.clip(px + dx, 0, SM - 1); qy = np.clip(py + dy, 0, SM - 1)
                acc += (ph[:, 2] - 0.0015 <= sdepth[qy, qx]); cnt += 1
        shadow = np.where(inside, acc / cnt, 1.0)
    NdL = np.clip((N * sun).sum(1), 0, 1) * shadow
    sunc = np.array([1.0, 0.92, 0.80]) * 3.0
    diff = base * (1 - metal)[:, None] * (NdL[:, None] * sunc + sky(N, sun) * 0.55 * (0.6 + 0.4 * N[:, 1:2].clip(0, 1)))
    R = rd - 2 * (rd * N).sum(1, keepdims=True) * N
    env_sharp = sky(R, sun * 0) ; env_blur = sky(N * 0.6 + R * 0.4, sun * 0)
    rr = np.clip(rough, 0.05, 1)[:, None]
    env = env_sharp * (1 - rr) + env_blur * rr
    env = np.where(R[:, 1:2] < 0, env * (0.5 + 0.5 * shadow[:, None]), env)
    F0 = base * metal[:, None] + 0.04 * (1 - metal)[:, None]
    fres = F0 + (1 - F0) * (1 - np.clip((N * Vd).sum(1, keepdims=True), 0, 1)) ** 5 * (1 - rr) * 0.6
    Hh = sun + Vd; Hh /= np.linalg.norm(Hh, axis=1, keepdims=True)
    shin = 2 / np.clip(rough, 0.05, 1) ** 4
    spec = ((np.clip((N * Hh).sum(1), 0, 1) ** shin) * (shin + 8) / (8 * math.pi))[:, None] * sunc * NdL[:, None] * fres
    col = diff + env * fres * 0.9 + np.minimum(spec, 40)
    col = col + base * (1 - metal * 0.5)[:, None] * fill
    em = np.array([np.asarray(m.get("emissive", (0, 0, 0)), float) for m in scene.mats])[mid]
    col = col + em
    # nozzle / dark interior AO hint: darken surfaces looking up into bells
    img = np.zeros((Hi, Wi, 3))
    yy = (np.arange(Hi) + 0.5) / Hi; xx = (np.arange(Wi) + 0.5) / Wi
    X, Y = np.meshgrid(xx, yy)
    nd = np.stack([X * 2 - 1, 1 - Y * 2, np.ones_like(X), np.ones_like(X)], -1).reshape(-1, 4) @ invVP.T
    nd = nd[:, :3] / nd[:, 3:]
    bg = sky((nd - np.asarray(eye, float)).reshape(Hi, Wi, 3), sun)
    img[:] = bg
    # simple aerial perspective
    fog = 1 - np.exp(-dist / 2500.0) if env is not None else np.zeros_like(dist)
    col = col * (1 - fog[:, None]) + sky(-rd, sun) * fog[:, None]
    img[ys, xs] = col
    if post is not None:
        # translucent layer (e.g. vapour sprites) composited in linear light against the scene's distance per pixel
        zmap = np.full((Hi, Wi), np.inf); zmap[ys, xs] = dist
        img = post(img, zmap, view, proj, Wi, Hi, sun)
    img = img * exposure
    img = (img * (2.51 * img + 0.03)) / (img * (2.43 * img + 0.59) + 0.14)
    img = np.clip(img, 0, 1) ** (1 / 2.2)
    im = Image.fromarray((img * 255).astype(np.uint8))
    if ss > 1: im = im.resize((W, H), Image.LANCZOS)
    im.save(out)
    return im

