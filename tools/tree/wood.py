"""Low-poly trunk (quadric half-edge collapse, UVs kept) and twigs (re-fitted tubes)."""
import heapq
import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import dijkstra


def weld(pos):
    key = np.round(pos.astype(np.float64) * 1e5).astype(np.int64)
    _, first, inv = np.unique(key, axis=0, return_index=True, return_inverse=True)
    return pos[first].astype(np.float64), inv.reshape(-1)


def simplify(pos, nrm, uv, idx, target):
    """Collapse edges onto existing vertices until about `target` triangles remain."""
    P, w = weld(pos)
    T = w[idx]
    good = (T[:, 0] != T[:, 1]) & (T[:, 1] != T[:, 2]) & (T[:, 0] != T[:, 2])
    T, idx = T[good], idx[good]
    UV, N = uv[idx].astype(np.float64), nrm[idx].astype(np.float64)
    Q = np.zeros((len(P), 4, 4))
    fn = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
    area = np.linalg.norm(fn, axis=1)
    fn /= area[:, None] + 1e-20
    plane = np.concatenate([fn, -(fn * P[T[:, 0]]).sum(1, keepdims=True)], 1)
    K = plane[:, :, None] * plane[:, None, :] * (area[:, None, None] + 1e-9)
    for k in range(3):
        np.add.at(Q, T[:, k], K)
    T = [list(map(int, t)) for t in T]
    adj = [set() for _ in range(len(P))]
    for i, t in enumerate(T):
        for v in t:
            adj[v].add(i)
    alive = [True] * len(T)
    count = len(T)
    ver = [0] * len(P)
    heap = []

    def push(a, b):
        h = np.append(P[b], 1.0)
        cost = float(h @ (Q[a] + Q[b]) @ h) + 1e-9 * float(((P[a] - P[b]) ** 2).sum())
        heapq.heappush(heap, (cost, a, b, ver[a], ver[b]))

    def neighbours(v):
        return {u for i in adj[v] for u in T[i]} - {v}

    def boundary(v):
        seen = {}
        for i in adj[v]:
            for u in T[i]:
                if u != v:
                    seen[u] = seen.get(u, 0) + 1
        return {u for u, c in seen.items() if c == 1}

    for a in range(len(P)):
        for b in neighbours(a):
            push(a, b)
    while count > target and heap:
        _, a, b, va, vb = heapq.heappop(heap)
        if va != ver[a] or vb != ver[b] or not adj[a]:
            continue
        shared = adj[a] & adj[b]
        if len(shared) not in (1, 2):
            continue
        thirds = {u for i in shared for u in T[i]} - {a, b}
        if neighbours(a) & neighbours(b) != thirds:
            continue
        edge = boundary(a)
        if edge and b not in edge:
            continue
        changes = []
        for i in adj[a] - shared:
            ka = T[i].index(a)
            match = None
            for s in shared:
                if np.abs(UV[s, T[s].index(a)] - UV[i, ka]).max() < 1e-4:
                    match = s
                    break
            if match is None:
                break
            tri = [P[v] for v in T[i]]
            old = np.cross(tri[1] - tri[0], tri[2] - tri[0])
            tri[ka] = P[b]
            new = np.cross(tri[1] - tri[0], tri[2] - tri[0])
            if old @ new <= 0.2 * np.linalg.norm(old) * np.linalg.norm(new):
                break
            changes.append((i, ka, match))
        else:
            for i, ka, s in changes:
                kb = T[s].index(b)
                UV[i, ka], N[i, ka] = UV[s, kb], N[s, kb]
                T[i][ka] = b
                adj[b].add(i)
            for s in shared:
                alive[s] = False
                count -= 1
                for v in T[s]:
                    adj[v].discard(s)
            adj[a] = set()
            Q[b] += Q[a]
            ver[a] += 1
            ver[b] += 1
            for u in neighbours(b):
                push(b, u)
                push(u, b)
    keep = np.flatnonzero(alive)
    tp = P[np.array([T[i] for i in keep])].reshape(-1, 3)
    corners = np.concatenate([tp, N[keep].reshape(-1, 3), UV[keep].reshape(-1, 2)], 1).astype(np.float32)
    verts, inv = np.unique(corners, axis=0, return_inverse=True)
    return verts[:, :3], verts[:, 3:6], verts[:, 6:], inv.reshape(-1, 3)


def fit_twigs(pos, idx, labels):
    """Centre line and radius of every twig piece."""
    out = []
    order = np.argsort(labels, kind="stable")
    for tris in np.split(order, np.flatnonzero(np.diff(labels[order])) + 1):
        used, local = np.unique(idx[tris], return_inverse=True)
        P, w = weld(pos[used])
        T = w[local.reshape(-1)].reshape(-1, 3)
        e = np.concatenate([T[:, [0, 1]], T[:, [1, 2]], T[:, [2, 0]]])
        e = np.unique(np.sort(e, 1), axis=0)
        e = e[e[:, 0] != e[:, 1]]
        length = np.linalg.norm(P[e[:, 0]] - P[e[:, 1]], axis=1)
        g = coo_matrix((length, (e[:, 0], e[:, 1])), shape=(len(P), len(P))).tocsr()
        start = int(np.argmax(((P - P.mean(0)) ** 2).sum(1)))
        d = dijkstra(g, directed=False, indices=start)
        d[~np.isfinite(d)] = 0
        L = d.max()
        if L <= 0:
            continue
        cen, rad = [], []
        for t in np.linspace(0, 1, 9):
            near = np.abs(d - t * L) <= L / 12
            if not near.any():
                near = np.abs(d - t * L) <= np.sort(np.abs(d - t * L))[min(5, len(d) - 1)]
            c = P[near].mean(0)
            cen.append(c)
            rad.append(np.linalg.norm(P[near] - c, axis=1).mean())
        cen, rad = np.array(cen), np.array(rad)
        # the window spreads along the twig; keep only the across-axis part of each radius
        step = np.linalg.norm(np.diff(cen, axis=0), axis=1).sum()
        rad = np.clip(np.sqrt(np.maximum(rad ** 2 - (L / 24) ** 2, (rad * 0.35) ** 2)), 0.0015, 0.12)
        out.append(dict(cen=cen, rad=rad, length=step, weight=step * np.median(rad)))
    return sorted(out, key=lambda t: -t["weight"])


def tubes(twigs, sides, segments):
    V, I, base = [], [], 0
    pick = np.round(np.linspace(0, 8, segments + 1)).astype(int)
    for tw in twigs:
        c, r = tw["cen"][pick], tw["rad"][pick] * 1.15
        along = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(c, axis=0), axis=1))])
        prev = None
        for j in range(len(c)):
            d = c[min(j + 1, len(c) - 1)] - c[max(j - 1, 0)]
            d /= np.linalg.norm(d) + 1e-12
            if prev is None:
                prev = np.cross(d, [0, 1, 0] if abs(d[1]) < 0.9 else [1, 0, 0])
            u = prev - d * (prev @ d)
            u /= np.linalg.norm(u) + 1e-12
            prev, w = u, np.cross(d, u)
            for s in range(sides + 1):
                a = s / sides * 2 * np.pi
                n = u * np.cos(a) + w * np.sin(a)
                V.append([*(c[j] + n * r[j]), *n, s / sides, along[j] * 2.0])
        row = sides + 1
        for j in range(segments):
            for s in range(sides):
                q = base + j * row + s
                I += [[q, q + 1, q + row], [q + 1, q + row + 1, q + row]]
        base += row * len(c)
    V = np.array(V, np.float32)
    return V[:, :3], V[:, 3:6], V[:, 6:], np.array(I)
