"""Software preview renderer for the stack meshes (StackMesh) (numba z-buffer rasteriser + deferred brushed-metal shading, sun shadow map,
sky-gradient environment). Usage: python3 render.py <outdir>"""
import math, sys, os
import numpy as np
from numba import njit
from PIL import Image
sys.path.insert(0, os.path.dirname(__file__))
import stack_geom as G

# ---------------------------------------------------------------- raster core

@njit(cache=True)
def raster(sx, sy, sz, w, tri, W, H, depth, triid):
    # sx, sy pixel coords; sz depth (smaller = nearer); w = 1/clip_w (for perspective-correct barycentrics)
    for t in range(tri.shape[0]):
        i0, i1, i2 = tri[t, 0], tri[t, 1], tri[t, 2]
        if w[i0] <= 0 or w[i1] <= 0 or w[i2] <= 0:
            continue
        x0, y0, x1, y1, x2, y2 = sx[i0], sy[i0], sx[i1], sy[i1], sx[i2], sy[i2]
        area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
        if abs(area) < 1e-12:
            continue
        minx = max(int(math.floor(min(x0, x1, x2))), 0); maxx = min(int(math.ceil(max(x0, x1, x2))), W - 1)
        miny = max(int(math.floor(min(y0, y1, y2))), 0); maxy = min(int(math.ceil(max(y0, y1, y2))), H - 1)
        if minx > maxx or miny > maxy:
            continue
        inv = 1.0 / area
        for py in range(miny, maxy + 1):
            fy = py + 0.5
            for px in range(minx, maxx + 1):
                fx = px + 0.5
                b0 = ((x1 - fx) * (y2 - fy) - (x2 - fx) * (y1 - fy)) * inv
                b1 = ((x2 - fx) * (y0 - fy) - (x0 - fx) * (y2 - fy)) * inv
                b2 = 1.0 - b0 - b1
                if b0 < 0 or b1 < 0 or b2 < 0:
                    continue
                z = b0 * sz[i0] + b1 * sz[i1] + b2 * sz[i2]
                if z < depth[py, px]:
                    depth[py, px] = z
                    triid[py, px] = t

def project(P, view, proj, W, H):
    Ph = np.c_[P, np.ones(len(P))]
    c = Ph @ (proj @ view).T
    w = c[:, 3]
    ok = w > 1e-6
    iw = np.where(ok, 1.0 / np.where(ok, w, 1), -1.0)
    sx = (c[:, 0] * iw * 0.5 + 0.5) * W
    sy = (1 - (c[:, 1] * iw * 0.5 + 0.5)) * H
    sz = c[:, 2] * iw
    return sx, sy, sz, iw

def look_at(eye, center, up=(0, 1, 0)):
    eye, center, up = map(lambda v: np.asarray(v, float), (eye, center, up))
    f = G.norm(center - eye); s = G.norm(np.cross(f, up)); u = np.cross(s, f)
    m = np.eye(4); m[0, :3] = s; m[1, :3] = u; m[2, :3] = -f
    m[:3, 3] = [-s @ eye, -u @ eye, f @ eye]
    return m

def perspective(fovy, aspect, near, far):
    ys = 1 / math.tan(fovy / 2); xs = ys / aspect
    m = np.zeros((4, 4)); m[0, 0] = xs; m[1, 1] = ys; m[2, 2] = far / (near - far); m[2, 3] = far * near / (near - far); m[3, 2] = -1
    return m

def ortho(l, r, b, t, n, f):
    m = np.eye(4); m[0, 0] = 2 / (r - l); m[1, 1] = 2 / (t - b); m[2, 2] = 1 / (n - f)
    m[0, 3] = (l + r) / (l - r); m[1, 3] = (t + b) / (b - t); m[2, 3] = n / (n - f)
    return m

# ---------------------------------------------------------------- scene

class Scene:
    def __init__(self):
        self.P, self.N, self.I, self.mid = [], [], [], []
        self.mats = []
        self.n = 0

    def add(self, parts, M=np.eye(4)):
        for name, mesh, mat in parts:
            m = G.xform(mesh, M)
            if len(m["I"]) == 0: continue
            self.mats.append(mat)
            self.P.append(m["P"]); self.N.append(m["N"]); self.I.append(m["I"] + self.n)
            self.mid.append(np.full(len(m["I"]), len(self.mats) - 1))
            self.n += len(m["P"])

    def finish(self):
        self.P = np.vstack(self.P); self.N = np.vstack(self.N); self.I = np.vstack(self.I).astype(np.int64)
        self.mid = np.concatenate(self.mid)

def sky(d, sun):
    d = d / np.linalg.norm(d, axis=-1, keepdims=True)
    y = d[..., 1:2]
    zen = np.array([0.22, 0.40, 0.78]); hor = np.array([0.95, 0.80, 0.62]); gnd = np.array([0.30, 0.27, 0.21])
    t = np.clip(y, 0, 1) ** 0.45
    c = hor * (1 - t) + zen * t
    c = np.where(y < 0, gnd * 0.9 + (hor - gnd * 0.9) * np.exp(y * 12), c)
    sd = np.clip((d * sun).sum(-1, keepdims=True), 0, 1)
    c = c + np.array([1.0, 0.85, 0.6]) * (sd ** 64 * 3 + sd ** 6 * 0.25)
    return c

def hash_noise(x):
    return (np.sin(x * 12.9898) * 43758.5453) % 1.0

def vnoise2(u, v):
    iu, iv = np.floor(u), np.floor(v); fu, fv = u - iu, v - iv
    fu = fu * fu * (3 - 2 * fu); fv = fv * fv * (3 - 2 * fv)
    h = lambda a, b: hash_noise(a * 127.1 + b * 311.7)
    return (h(iu, iv) * (1 - fu) + h(iu + 1, iv) * fu) * (1 - fv) + (h(iu, iv + 1) * (1 - fu) + h(iu + 1, iv + 1) * fu) * fv

def render(scene, eye, target, fov_deg, W, H, sun_dir, out, ss=2, ground=True, shadow_box=None, near=0.05, far=6000.0):
    sun = G.norm(np.asarray(sun_dir, float))
    Wi, Hi = W * ss, H * ss
    view = look_at(eye, target); proj = perspective(math.radians(fov_deg), W / H, near, far)
    P, I = scene.P, scene.I
    sx, sy, sz, iw = project(P, view, proj, Wi, Hi)
    depth = np.full((Hi, Wi), np.inf); tid = np.full((Hi, Wi), -1, np.int64)
    raster(sx, sy, sz, iw, I, Wi, Hi, depth, tid)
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
        if not any(m.get("kind") == "ground" for m in scene.mats):
            scene.mats.append(G.MAT((0.3, 0.3, 0.2), 0, 0.95, "ground"))
        gid = [i for i, m in enumerate(scene.mats) if m["kind"] == "ground"][0]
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
    # nozzle / dark interior AO hint: darken surfaces looking up into bells
    img = np.zeros((Hi, Wi, 3))
    yy = (np.arange(Hi) + 0.5) / Hi; xx = (np.arange(Wi) + 0.5) / Wi
    X, Y = np.meshgrid(xx, yy)
    nd = np.stack([X * 2 - 1, 1 - Y * 2, np.ones_like(X), np.ones_like(X)], -1).reshape(-1, 4) @ invVP.T
    nd = nd[:, :3] / nd[:, 3:]
    bg = sky((nd - np.asarray(eye, float)).reshape(Hi, Wi, 3), sun)
    img[:] = bg
    # simple aerial perspective
    fog = 1 - np.exp(-dist / 2500.0)
    col = col * (1 - fog[:, None]) + sky(-rd, sun) * fog[:, None]
    img[ys, xs] = col
    img = img * 0.62
    img = (img * (2.51 * img + 0.03)) / (img * (2.43 * img + 0.59) + 0.14)
    img = np.clip(img, 0, 1) ** (1 / 2.2)
    im = Image.fromarray((img * 255).astype(np.uint8))
    if ss > 1: im = im.resize((W, H), Image.LANCZOS)
    im.save(out)
    return im

