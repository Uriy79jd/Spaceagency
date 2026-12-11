# Pot's suit (one smooth skinned body) and head (rigid), from signed-distance shapes → marching cubes.
# Output: little-endian binary meshes for SpaceGame/Resources/Models (loaded by Parts/PotModel.swift).
# Usage: python3 tools/pot/gen_pot.py SpaceGame/Resources/Models      (numpy + scikit-image)
# Format "POT1": u32 vertexCount, u32 indexCount, u32 skinned; per vertex 3f position, 3f normal, and when skinned
# 4×u8 bone indices + 4f weights; then u32 indices (counter-clockwise seen from outside).
# Suit bones: 0 torso, 1/2 left thigh/shin, 4/5 right thigh/shin, 7/8 left upper arm/forearm, 10/11 right.
import numpy as np, struct, sys
try:
    from skimage.measure import marching_cubes
except ImportError:          # numpy-only fallback (surface nets) for machines without scikit-image
    marching_cubes = None


def smin(a, b, k):
    h = np.clip(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
    return b * (1 - h) + a * h - k * h * (1 - h)

def ellipsoid(p, c, r):
    q = (p - c) / r
    k0 = np.linalg.norm(q, axis=-1)
    k1 = np.linalg.norm(q / r, axis=-1)
    return k0 * (k0 - 1.0) / np.maximum(k1, 1e-9)

def round_cone(p, a, b, ra, rb):
    # capsule with radius varying linearly from ra (at a) to rb (at b) — good enough for limbs (small taper)
    pa = p - a; ba = b - a
    h = np.clip((pa @ ba) / (ba @ ba), 0.0, 1.0)
    d = np.linalg.norm(pa - h[..., None] * ba, axis=-1)
    return d - (ra + (rb - ra) * h)

def rotz(a):
    c, s = np.cos(a), np.sin(a)
    return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1.0]])

# ---------------- skeleton (bind pose) — mirrors Engine/Pot.swift pose(): joints and segment lengths ----------------
ARM_OUT = 0.45     # A-pose: arms 26° out from the body (the pose rotates them in)
LEG_OUT = 0.12
def limb_pts(side):
    hip = np.array([side * 0.115, 0.58, 0.0])
    dl = rotz(side * LEG_OUT) @ np.array([0, -1.0, 0])
    knee = hip + dl * 0.24
    ankle = knee + dl * 0.24
    sh = np.array([side * 0.265, 0.90, 0.0])
    da = rotz(side * ARM_OUT) @ np.array([0, -1.0, 0])
    elbow = sh + da * 0.22
    wrist = elbow + da * 0.215
    return hip, knee, ankle, sh, elbow, wrist, dl, da

def torso_sdf(p):
    d = ellipsoid(p, np.array([0, 0.75, 0.0]), np.array([0.235, 0.27, 0.19]))
    d = smin(d, ellipsoid(p, np.array([0, 0.60, 0.02]), np.array([0.228, 0.18, 0.195])), 0.06)
    d = smin(d, ellipsoid(p, np.array([0, 0.52, -0.01]), np.array([0.205, 0.10, 0.17])), 0.06)
    # the suit's back hump: it covers his shell completely
    d = smin(d, ellipsoid(p, np.array([0, 0.77, -0.105]), np.array([0.27, 0.31, 0.175])), 0.07)
    d = smin(d, ellipsoid(p, np.array([0, 0.965, 0.0]), np.array([0.145, 0.075, 0.14])), 0.05)   # neck ring seat
    return d

def parts_sdf(p):
    """Per-bone distances: 0 torso, 1 thighL, 2 shinL, 4 thighR, 5 shinR, 7 upperL, 8 foreL, 10 upperR, 11 foreR."""
    out = {0: torso_sdf(p)}
    for side, (bt, bs, bu, bf) in ((-1, (1, 2, 7, 8)), (1, (4, 5, 10, 11))):
        hip, knee, ankle, sh, elbow, wrist, dl, da = limb_pts(side)
        out[bt] = round_cone(p, hip, knee, 0.102, 0.090)
        out[bs] = round_cone(p, knee, knee + dl * 0.215, 0.090, 0.077)
        out[bu] = round_cone(p, sh, elbow, 0.086, 0.073)
        out[bf] = round_cone(p, elbow, elbow + da * 0.19, 0.073, 0.063)
    return out

def suit_sdf(p):
    ps = parts_sdf(p)
    d = ps[0]
    for b in (1, 4):  d = smin(d, ps[b], 0.05)   # hips
    for b in (7, 10): d = smin(d, ps[b], 0.045)  # shoulders
    for t, s in ((1, 2), (4, 5), (7, 8), (10, 11)):
        pass
    for b in (2, 5, 8, 11): d = smin(d, ps[b], 0.03)   # knees, elbows
    return d

# ---------------- head (rigid; origin = Engine/Pot.swift head pivot) ----------------
EYE_X, EYE_Y, EYE_Z, EYE_R = 0.052, 0.022, 0.077, 0.041   # eyes set into the face (not bulging)
def head_sdf(p):
    d = ellipsoid(p, np.array([0, 0.035, -0.012]), np.array([0.126, 0.122, 0.128]))          # cranium
    d = smin(d, ellipsoid(p, np.array([0, -0.032, 0.028]), np.array([0.116, 0.086, 0.112])), 0.05)   # cheeks / jaw
    d = smin(d, ellipsoid(p, np.array([0, -0.040, 0.082]), np.array([0.074, 0.050, 0.058])), 0.04)   # muzzle
    d = smin(d, ellipsoid(p, np.array([0, -0.006, 0.137]), np.array([0.020, 0.016, 0.016])), 0.02)   # button nose
    for s in (-1, 1):
        d = smin(d, ellipsoid(p, np.array([s * 0.054, 0.070, 0.086]), np.array([0.036, 0.011, 0.018])), 0.03)   # soft brows
        # eye sockets: the eyeballs sit a little into the face
        sock = np.linalg.norm(p - np.array([s * EYE_X, EYE_Y, EYE_Z]), axis=-1) - (EYE_R + 0.004)
        d = np.maximum(d, -sock + 0.0) if False else -smin(-d, sock, 0.012)
    return d

def surface_nets(f, vol, lo, step):
    """One vertex per grid cell the surface crosses (mean of its edge crossings, pulled onto the surface), two
    triangles per crossed grid edge. Same open boundary as marching cubes where the shape leaves the box."""
    nx, ny, nz = vol.shape
    inside = vol < 0
    c = np.stack(np.meshgrid(np.arange(2), np.arange(2), np.arange(2), indexing='ij'), -1).reshape(-1, 3)
    corners = np.stack([vol[i:nx - 1 + i, j:ny - 1 + j, k:nz - 1 + k] for i, j, k in c], -1)   # (cx,cy,cz,8)
    sgn = corners < 0
    active = sgn.any(-1) & ~sgn.all(-1)
    cid = -np.ones(active.shape, np.int64)
    cells = np.argwhere(active)
    cid[tuple(cells.T)] = np.arange(len(cells))
    # the 12 cube edges as corner index pairs
    edges = [(a, b) for a in range(8) for b in range(a + 1, 8) if np.abs(c[a] - c[b]).sum() == 1]
    cv = corners[tuple(cells.T)]
    acc = np.zeros((len(cells), 3)); cnt = np.zeros(len(cells))
    for a, b in edges:
        da, db = cv[:, a], cv[:, b]
        m = (da < 0) != (db < 0)
        t = np.where(m, da / np.where(m, da - db, 1), 0)
        pt = c[a] + (c[b] - c[a]) * t[:, None]
        acc += pt * m[:, None]; cnt += m
    v = lo + (cells + acc / cnt[:, None]) * step
    for _ in range(3):   # pull onto the surface along the field's gradient
        e = step * 0.25
        g = np.stack([f(v + [e, 0, 0]) - f(v - [e, 0, 0]), f(v + [0, e, 0]) - f(v - [0, e, 0]), f(v + [0, 0, e]) - f(v - [0, 0, e])], -1) / (2 * e)
        gl = np.linalg.norm(g, axis=-1, keepdims=True) + 1e-12
        d = f(v)[:, None]
        v = v - np.clip(d / gl, -step * 0.5, step * 0.5) * g / gl
    faces = []
    for ax in range(3):
        o1, o2 = [a for a in range(3) if a != ax]
        sl = [slice(None)] * 3; sl[ax] = slice(0, -1)
        sr = [slice(None)] * 3; sr[ax] = slice(1, None)
        cross = inside[tuple(sl)] != inside[tuple(sr)]
        idx = np.argwhere(cross)
        # interior edges only: the four cells around it must exist
        ok = (idx[:, o1] > 0) & (idx[:, o1] < vol.shape[o1] - 1) & (idx[:, o2] > 0) & (idx[:, o2] < vol.shape[o2] - 1)
        idx = idx[ok]
        def cell(d1, d2):
            q = idx.copy(); q[:, o1] -= d1; q[:, o2] -= d2
            return cid[tuple(q.T)]
        q00, q10, q11, q01 = cell(1, 1), cell(0, 1), cell(0, 0), cell(1, 0)
        flip = inside[tuple(idx.T)]
        t1 = np.stack([q00, q10, q11], -1); t2 = np.stack([q00, q11, q01], -1)
        t1[flip] = t1[flip][:, [0, 2, 1]]; t2[flip] = t2[flip][:, [0, 2, 1]]
        faces += [t1, t2]
    faces = np.concatenate(faces)
    faces = faces[(faces >= 0).all(-1)]
    # wind every triangle counter-clockwise seen from outside (the field's gradient at its centre points out)
    a, b, cc = v[faces[:, 0]], v[faces[:, 1]], v[faces[:, 2]]
    m = (a + b + cc) / 3
    e = step * 0.25
    g = np.stack([f(m + [e, 0, 0]) - f(m - [e, 0, 0]), f(m + [0, e, 0]) - f(m - [0, e, 0]), f(m + [0, 0, e]) - f(m - [0, 0, e])], -1)
    wrong = np.sum(np.cross(b - a, cc - a) * g, -1) < 0
    faces[wrong] = faces[wrong][:, [0, 2, 1]]
    # drop slivers (all three corners pulled onto one point)
    a, b, cc = v[faces[:, 0]], v[faces[:, 1]], v[faces[:, 2]]
    faces = faces[np.linalg.norm(np.cross(b - a, cc - a), axis=-1) > 1e-10]
    return v, faces

def mesh_from_sdf(f, lo, hi, step):
    xs = np.arange(lo[0], hi[0] + step, step); ys = np.arange(lo[1], hi[1] + step, step); zs = np.arange(lo[2], hi[2] + step, step)
    X, Y, Z = np.meshgrid(xs, ys, zs, indexing='ij')
    P = np.stack([X, Y, Z], -1)
    vol = f(P.reshape(-1, 3)).reshape(X.shape)
    if marching_cubes is not None:
        v, faces, _, _ = marching_cubes(vol, 0.0, spacing=(step, step, step))
        v = v + np.array(lo)
    else:
        v, faces = surface_nets(f, vol, np.array(lo, float), step)
    # normals from the field
    e = 0.0015
    n = np.stack([f(v + [e, 0, 0]) - f(v - [e, 0, 0]), f(v + [0, e, 0]) - f(v - [0, e, 0]), f(v + [0, 0, e]) - f(v - [0, 0, e])], -1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True) + 1e-12
    # winding: counter-clockwise seen from outside
    a, b, c = v[faces[:, 0]], v[faces[:, 1]], v[faces[:, 2]]
    fn = np.cross(b - a, c - a)
    if np.mean(np.sum(fn * (n[faces[:, 0]] + n[faces[:, 1]] + n[faces[:, 2]]), -1)) < 0:
        faces = faces[:, [0, 2, 1]]
    return v.astype(np.float32), n.astype(np.float32), faces.astype(np.uint32)

def weights_for(v):
    ps = parts_sdf(v)
    bones = sorted(ps.keys())
    D = np.stack([ps[b] for b in bones], -1)
    dmin = D.min(-1, keepdims=True)
    W = np.exp(-(D - dmin) / 0.022)
    idx = np.argsort(-W, -1)[:, :4]
    w = np.take_along_axis(W, idx, -1)
    w[:, 3] = 0.0                       # three influences at most
    w[w < 0.02] = 0.0
    w /= w.sum(-1, keepdims=True)
    bi = np.array(bones)[idx].astype(np.uint8)
    return bi, w.astype(np.float32)

def write(path, v, n, faces, bones=None, w=None):
    with open(path, 'wb') as fh:
        fh.write(b'POT1')
        fh.write(struct.pack('<III', len(v), len(faces) * 3, 1 if bones is not None else 0))
        for i in range(len(v)):
            fh.write(struct.pack('<3f', *v[i])); fh.write(struct.pack('<3f', *n[i]))
            if bones is not None:
                fh.write(struct.pack('<4B', *bones[i])); fh.write(struct.pack('<4f', *w[i]))
        fh.write(faces.astype('<u4').tobytes())

# ---------------- gloves (five fingers) and boots (five toes), rigid, built for the RIGHT side then mirrored ----------
# Glove frame: origin at the wrist (Engine/Pot.swift: forearm × T(0, −0.215, 0)), the hand hanging down −y, palm toward
# the body (−x for the right hand), thumb forward (+z). Chubby cartoon fingers, relaxed and a little curled.
def capsule(p, a, b, r):
    return round_cone(p, np.array(a, float), np.array(b, float), r, r)

def glove_sdf(p):
    palm = round_cone(p, np.array([0.0, 0.01, 0.0]), np.array([0.0, -0.035, 0.0]), 0.046, 0.044)       # cuff / wrist
    palm = smin(palm, ellipsoid(p, np.array([0.0, -0.072, 0.003]), np.array([0.027, 0.046, 0.047])), 0.02)   # palm
    # four separate fingers fanning a little: knuckle → middle → tip, curling toward the palm (−x); index at the
    # front (+z). Hard union between fingers (a crease between each), smooth into the palm.
    fingers = None
    for z, sz, L, r in ((0.030, 0.012, 1.0, 0.0108), (0.0095, 0.004, 1.1, 0.0112), (-0.0105, -0.004, 1.02, 0.0108), (-0.029, -0.011, 0.82, 0.0098)):
        k = np.array([0.002, -0.108, z])
        m = k + np.array([-0.006, -0.034 * L, sz * 0.5])
        t = m + np.array([-0.015, -0.026 * L, sz * 0.5])
        f1 = np.minimum(capsule(p, k, m, r), capsule(p, m, t, r * 0.94))
        fingers = f1 if fingers is None else np.minimum(fingers, f1)
    # thumb from the side of the palm, forward and down
    a = np.array([-0.012, -0.055, 0.036]); b = np.array([-0.02, -0.078, 0.062]); c = np.array([-0.028, -0.098, 0.072])
    thumb = np.minimum(capsule(p, a, b, 0.0132), capsule(p, b, c, 0.0122))
    d = smin(palm, fingers, 0.006)
    d = smin(d, thumb, 0.01)
    return d

# Boot frame: origin at the ankle (Pot.swift foot), sole at y ≈ −0.112, toes forward (+z); big toe on the inside (−x
# for the right foot). A soft rounded overshoe whose five toes stand out at the front, and a thick flat sole.
def boot_sdf(p):
    d = ellipsoid(p, np.array([0.0, -0.045, -0.012]), np.array([0.072, 0.07, 0.078]))                  # heel / ankle
    d = smin(d, ellipsoid(p, np.array([0.0, -0.072, 0.05]), np.array([0.078, 0.042, 0.1])), 0.04)      # foot
    toes = None
    for x, z, r in ((-0.045, 0.138, 0.025), (-0.013, 0.15, 0.019), (0.012, 0.146, 0.018), (0.034, 0.136, 0.0165), (0.053, 0.12, 0.0145)):
        t = ellipsoid(p, np.array([x, -0.084, z]), np.array([r, r * 0.95, r * 1.2]))
        toes = t if toes is None else np.minimum(toes, t)
    d = smin(d, toes, 0.014)
    d = smin(d, round_cone(p, np.array([0.0, 0.0, -0.005]), np.array([0.0, -0.04, -0.005]), 0.05, 0.06), 0.02)  # shaft
    d = np.maximum(d, -(p[..., 1] + 0.112))                                                             # flat sole
    return d

def mirror_x(v, n, f):
    return v * np.array([-1, 1, 1], np.float32), n * np.array([-1, 1, 1], np.float32), f[:, [0, 2, 1]]

if __name__ == '__main__':
    OUT = sys.argv[1]
    only = sys.argv[2] if len(sys.argv) > 2 else None   # e.g. "gloves": rebuild just those
    gv, gn, gf = mesh_from_sdf(glove_sdf, (-0.06, -0.21, -0.06), (0.06, 0.03, 0.1), 0.0032)   # fingertips reach y ≈ -0.185
    print('glove', len(gv), 'verts', len(gf), 'tris')
    write(OUT + '/pot_glove_r.bin', gv, gn, gf)
    write(OUT + '/pot_glove_l.bin', *mirror_x(gv, gn, gf))
    if only == 'gloves':
        sys.exit(0)
    bv, bn, bf = mesh_from_sdf(boot_sdf, (-0.1, -0.12, -0.1), (0.1, 0.03, 0.21), 0.0042)
    print('boot', len(bv), 'verts', len(bf), 'tris')
    write(OUT + '/pot_boot_r.bin', bv, bn, bf)
    write(OUT + '/pot_boot_l.bin', *mirror_x(bv, bn, bf))

    v, n, f = mesh_from_sdf(suit_sdf, (-0.62, 0.0, -0.34), (0.62, 1.10, 0.30), 0.0115)
    bi, w = weights_for(v)
    # keep only the suit above the cuffs (the boots / gloves are separate rigid parts)
    print('suit', len(v), 'verts', len(f), 'tris', 'bounds', v.min(0), v.max(0))
    write(OUT + '/pot_suit.bin', v, n, f, bi, w)
    HS = 1.30   # a big cartoon head (body : head ≈ 3 : 1)
    hv, hn, hf = mesh_from_sdf(head_sdf, (-0.15, -0.13, -0.16), (0.15, 0.18, 0.18), 0.0055)
    hv = hv * HS
    print('head', len(hv), 'verts', len(hf), 'tris', 'bounds', hv.min(0), hv.max(0))
    write(OUT + '/pot_head.bin', hv, hn, hf)
