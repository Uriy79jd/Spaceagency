"""Replace millions of leaf triangles with textured cards baked from the original leaves."""
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt
from scipy.spatial import cKDTree
import treelib as tl

PLANES = [(0, 1, 2), (0, 2, 1), (1, 2, 0)]      # (card axis a, card axis b, depth axis)


def kmeans(x, k, rng, iters=12, weight=None):
    weight = np.ones(len(x)) if weight is None else weight
    c = x[rng.choice(len(x), k, replace=False, p=weight / weight.sum())].copy()
    for _ in range(iters):
        lab = cKDTree(c).query(x)[1]
        tot = np.bincount(lab, weight, k)
        for d in range(x.shape[1]):
            s = np.bincount(lab, weight * x[:, d], k)
            c[:, d] = np.where(tot > 0, s / np.maximum(tot, 1e-20), c[:, d])
    return cKDTree(c).query(x)[1], c


def dilate(rgb, alpha):
    """Bleed leaf colour into transparent texels so mipmaps get no dark fringes."""
    empty = alpha < 8
    if empty.all():
        return rgb
    i = distance_transform_edt(empty, return_distances=False, return_indices=True)
    return rgb[i[0], i[1]]


def make_clusters(p, pieces, per_cluster, rng):
    pos, idx = p["pos"].astype(np.float64), p["idx"]
    tp = pos[idx]
    area = np.linalg.norm(np.cross(tp[:, 1] - tp[:, 0], tp[:, 2] - tp[:, 0]), axis=1) / 2 + 1e-12
    tc = tp.mean(1)
    n = pieces.max() + 1
    pa = np.bincount(pieces, area, n)
    pc = np.stack([np.bincount(pieces, area * tc[:, d], n) / pa for d in range(3)], 1)
    k = max(8, int(round(n / per_cluster)))
    lab, _ = kmeans(pc, k, rng, weight=pa)
    tl_ = lab[pieces]
    order = np.argsort(tl_, kind="stable")
    crown = (tc * area[:, None]).sum(0) / area.sum()
    out = []
    for tris in np.split(order, np.flatnonzero(np.diff(tl_[order])) + 1):
        a = area[tris]
        c = (tc[tris] * a[:, None]).sum(0) / a.sum()
        d = tp[tris].reshape(-1, 3) - c
        wv = np.repeat(a, 3)
        vals, vecs = np.linalg.eigh((d * wv[:, None]).T @ d / wv.sum())
        nn = vecs[:, 0] * (1 if vecs[1, 0] >= 0 else -1)
        u = c - crown
        u[1] = 0
        u -= nn * (u @ nn)
        if np.linalg.norm(u) < 1e-4:
            u = vecs[:, 2] - nn * (vecs[:, 2] @ nn)
        u /= np.linalg.norm(u)
        axes = np.stack([u, np.cross(nn, u), nn])
        q = d @ axes.T
        lo, hi = np.percentile(q, 0.5, axis=0), np.percentile(q, 99.5, axis=0)
        hi = np.maximum(hi, lo + 0.015)
        ext = hi - lo
        fill = min(a.sum() / 2 / (ext[0] * ext[1]), 2.0)
        out.append(dict(tris=tris, c=c, axes=axes, lo=lo, hi=hi, feat=[*np.log(ext), fill]))
    return out, crown


def bake_tile(p, cl, plane, size):
    ia, ib, ic = plane
    big = size * 2
    q = (p["pos"].astype(np.float64) - cl["c"]) @ cl["axes"].T
    lo, hi = cl["lo"], cl["hi"]
    scr = np.stack([(q[:, ia] - lo[ia]) / (hi[ia] - lo[ia]) * big, (q[:, ib] - lo[ib]) / (hi[ib] - lo[ib]) * big, -q[:, ic]], 1)
    cv = tl.Canvas(big, big)
    i = p["idx"][cl["tris"]]
    cv.draw(scr[i], p["uv"][i], p["nrm"][i], p["rgba"])
    m = cv.mask.reshape(size, 2, size, 2).astype(np.float32)
    col = cv.albedo.reshape(size, 2, size, 2, 3) * m[..., None]
    cover = m.sum((1, 3))
    rgb = (col.sum((1, 3)) / np.maximum(cover, 1)[..., None] * 255).astype(np.uint8)
    alpha = (cover / 4 * 255).astype(np.uint8)
    alpha[[0, -1], :] = 0
    alpha[:, [0, -1]] = 0
    return np.dstack([dilate(rgb, alpha), alpha])


class CardSet:
    """One level of detail: clusters, the tile atlas, and the card geometry for any size factor."""

    def __init__(self, p, pieces, per_cluster, grid, tile, seed):
        rng = np.random.default_rng(seed)
        self.clusters, self.crown = make_clusters(p, pieces, per_cluster, rng)
        reps = min(grid * grid // 3, len(self.clusters))
        feat = np.array([c["feat"] for c in self.clusters])
        z = (feat - feat.mean(0)) / (feat.std(0) + 1e-6)
        _, centres = kmeans(z, reps, rng)
        sizes = np.array([len(c["tris"]) for c in self.clusters])
        usable = np.flatnonzero(sizes >= np.percentile(sizes, 25))
        medoid = usable[cKDTree(z[usable]).query(centres)[1]]
        self.rep = cKDTree(z[medoid]).query(z)[1]
        self.grid = grid
        self.atlas = np.zeros((grid * tile, grid * tile, 4), np.uint8)
        for r, m in enumerate(medoid):
            for k, plane in enumerate(PLANES):
                y, x = divmod(r * 3 + k, grid)
                self.atlas[y * tile:(y + 1) * tile, x * tile:(x + 1) * tile] = bake_tile(p, self.clusters[m], plane, tile)
        empty = self.atlas[..., 3] == 0
        mean = self.atlas[..., :3][~empty].mean(0)
        self.atlas[..., :3][(self.atlas[..., :3].sum(2) == 0) & empty] = mean.astype(np.uint8)

    def mesh(self, scale):
        V, I = [], []
        inset = 0.5 / (self.atlas.shape[0] / self.grid)
        for cl, r in zip(self.clusters, self.rep):
            lo, hi, axes = cl["lo"], cl["hi"], cl["axes"]
            mid = (lo + hi) / 2
            for k, (ia, ib, ic) in enumerate(PLANES):
                y, x = divmod(int(r) * 3 + k, self.grid)
                face = axes[ic] * (1 if axes[ic] @ (cl["c"] - self.crown + [0, 0.3, 0]) >= 0 else -1)
                base = len(V)
                for a, b in ((0, 0), (1, 0), (1, 1), (0, 1)):
                    q = mid.copy()
                    q[ia] += ((hi if a else lo)[ia] - mid[ia]) * scale
                    q[ib] += ((hi if b else lo)[ib] - mid[ib]) * scale
                    p = cl["c"] + q @ axes
                    dome = p - self.crown
                    n = 0.55 * face + 0.45 * dome / (np.linalg.norm(dome) + 1e-9)
                    n /= np.linalg.norm(n)
                    V.append([*p, *n, (x + (a * (1 - 2 * inset) + inset)) / self.grid,
                              (y + (b * (1 - 2 * inset) + inset)) / self.grid])
                I += [[base, base + 1, base + 2], [base, base + 2, base + 3]]
        V = np.array(V, np.float32)
        return dict(pos=V[:, :3], nrm=V[:, 3:6], uv=V[:, 6:], idx=np.array(I), rgba=self.atlas)
