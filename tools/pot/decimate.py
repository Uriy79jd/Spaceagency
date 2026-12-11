# Quadric-error edge-collapse decimation (Garland & Heckbert 1997) for closed marching-cubes meshes, plus a final
# projection back onto the signed-distance surface and normals from its gradient. Pure numpy / Python; fine for
# meshes of a few hundred thousand triangles offline.
import heapq
import numpy as np

def _plane_quadrics(V, F):
    a, b, c = V[F[:, 0]], V[F[:, 1]], V[F[:, 2]]
    n = np.cross(b - a, c - a)
    area = np.linalg.norm(n, axis=1, keepdims=True)
    n = n / np.maximum(area, 1e-20)
    d = -np.sum(n * a, axis=1, keepdims=True)
    p = np.hstack([n, d])                                     # (m, 4)
    K = p[:, :, None] * p[:, None, :] * area[:, :, None]      # area-weighted
    Q = np.zeros((len(V), 4, 4))
    for k in range(3):
        np.add.at(Q, F[:, k], K)
    return Q

def decimate(V, F, target_faces, sdf=None):
    V = V.astype(np.float64).copy()
    F = F.astype(np.int64).copy()
    Q = _plane_quadrics(V, F)
    alive_f = np.ones(len(F), bool)
    vf = [set() for _ in range(len(V))]
    for i, f in enumerate(F):
        for v in f: vf[v].add(i)
    ver = np.zeros(len(V), np.int64)
    alive_v = np.ones(len(V), bool)

    def neighbours(v):
        s = set()
        for fi in vf[v]: s.update(F[fi])
        s.discard(v)
        return s

    def opt(a, b):
        q = Q[a] + Q[b]
        A = q[:3, :3]; bb = -q[:3, 3]
        try:
            if abs(np.linalg.det(A)) > 1e-14:
                x = np.linalg.solve(A, bb)
                # stay near the edge (avoid wild solutions on flat regions)
                mid = 0.5 * (V[a] + V[b])
                if np.linalg.norm(x - mid) < 2.0 * np.linalg.norm(V[a] - V[b]) + 1e-6:
                    h = np.append(x, 1.0)
                    return float(h @ q @ h), x
        except np.linalg.LinAlgError:
            pass
        best = None
        for x in (V[a], V[b], 0.5 * (V[a] + V[b])):
            h = np.append(x, 1.0); c = float(h @ q @ h)
            if best is None or c < best[0]: best = (c, x.copy())
        return best

    heap = []
    def push(a, b):
        if a > b: a, b = b, a
        c, x = opt(a, b)
        heapq.heappush(heap, (c, a, b, ver[a], ver[b]))

    edges = set()
    for f in F:
        for i in range(3):
            a, b = int(f[i]), int(f[(i + 1) % 3])
            edges.add((min(a, b), max(a, b)))
    for a, b in edges: push(a, b)

    nf = len(F)
    while nf > target_faces and heap:
        c, a, b, va, vb = heapq.heappop(heap)
        if not (alive_v[a] and alive_v[b]) or ver[a] != va or ver[b] != vb: continue
        shared = vf[a] & vf[b]
        if len(shared) != 2: continue
        # link condition: the two vertices share exactly the two opposite vertices
        if len(neighbours(a) & neighbours(b)) != 2: continue
        _, x = opt(a, b)
        # reject collapses that flip or squash a triangle
        bad = False
        for v in (a, b):
            for fi in vf[v]:
                if fi in shared: continue
                f = F[fi]
                p = [V[u] for u in f]
                n0 = np.cross(p[1] - p[0], p[2] - p[0])
                q = [x if (u == a or u == b) else V[u] for u in f]
                n1 = np.cross(q[1] - q[0], q[2] - q[0])
                l0 = np.linalg.norm(n0); l1 = np.linalg.norm(n1)
                if l1 < 1e-14 or np.dot(n0, n1) < 0.3 * l0 * l1:
                    bad = True; break
            if bad: break
        if bad: continue
        # collapse b into a
        for fi in shared:
            alive_f[fi] = False
            for u in F[fi]: vf[u].discard(fi)
            nf -= 1
        for fi in list(vf[b]):
            f = F[fi]
            f[f == b] = a
            vf[a].add(fi)
        vf[b].clear()
        alive_v[b] = False
        V[a] = x
        Q[a] = Q[a] + Q[b]
        ver[a] += 1
        for u in neighbours(a): push(a, u)

    # compact
    F = F[alive_f]
    used = np.unique(F)
    remap = -np.ones(len(V), np.int64); remap[used] = np.arange(len(used))
    V = V[used]; F = remap[F]
    N = None
    if sdf is not None:
        e = 0.0008
        for _ in range(2):                                   # back onto the surface
            g = np.stack([sdf(V + [e, 0, 0]) - sdf(V - [e, 0, 0]), sdf(V + [0, e, 0]) - sdf(V - [0, e, 0]),
                          sdf(V + [0, 0, e]) - sdf(V - [0, 0, e])], -1) / (2 * e)
            gl = np.linalg.norm(g, axis=1, keepdims=True) + 1e-12
            V = V - (sdf(V)[:, None] * g / gl ** 2) * 0.9
        N = g / gl
    return V.astype(np.float32), (N.astype(np.float32) if N is not None else None), F.astype(np.uint32)
