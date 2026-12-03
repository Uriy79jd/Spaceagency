"""glTF loading and software rendering shared by the tree tools."""
import ctypes, json, pathlib, subprocess, tempfile
import numpy as np
from PIL import Image
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

DTYPE = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
NCOMP = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


def load_gltf(path):
    path = pathlib.Path(path)
    root = path.parent.resolve()
    g = json.loads(path.read_text())

    def local(uri):
        p = (root / uri).resolve()
        if root not in p.parents:
            raise ValueError(f"uri escapes asset folder: {uri}")
        return p

    buffers = [local(b["uri"]).read_bytes() for b in g["buffers"]]

    def accessor(i):
        a = g["accessors"][i]
        assert "sparse" not in a, "sparse accessors are not supported"
        bv = g["bufferViews"][a["bufferView"]]
        dt, n, count = np.dtype(DTYPE[a["componentType"]]), NCOMP[a["type"]], a["count"]
        off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
        size = dt.itemsize * n
        stride = bv.get("byteStride", size)
        raw = np.frombuffer(buffers[bv.get("buffer", 0)], np.uint8, stride * (count - 1) + size, off)
        if stride != size:
            raw = np.lib.stride_tricks.as_strided(raw, (count, size), (stride, 1)).copy()
        arr = np.frombuffer(raw.tobytes(), dt).reshape(count, n)
        if a.get("normalized"):
            arr = arr.astype(np.float32) / np.iinfo(dt).max
        return arr

    def node_matrix(node):
        if "matrix" in node:
            return np.array(node["matrix"], float).reshape(4, 4).T
        m = np.eye(4)
        x, y, z, w = node.get("rotation", [0, 0, 0, 1])
        r = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                      [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                      [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
        m[:3, :3] = r * np.array(node.get("scale", [1, 1, 1]), float)
        m[:3, 3] = node.get("translation", [0, 0, 0])
        return m

    prims = []

    def visit(i, parent):
        node = g["nodes"][i]
        m = parent @ node_matrix(node)
        if "mesh" in node:
            mesh = g["meshes"][node["mesh"]]
            for p in mesh["primitives"]:
                assert p.get("mode", 4) == 4, "only triangle lists are supported"
                at = p["attributes"]
                pos = accessor(at["POSITION"]).astype(np.float64)
                pos = (pos @ m[:3, :3].T + m[:3, 3]).astype(np.float32)
                nm = np.linalg.inv(m[:3, :3]).T
                nrm = (accessor(at["NORMAL"]) @ nm.T).astype(np.float32)
                nrm /= np.linalg.norm(nrm, axis=1, keepdims=True) + 1e-9
                uv = accessor(at["TEXCOORD_0"]).astype(np.float32)
                idx = accessor(p["indices"]).astype(np.int64).reshape(-1, 3) if "indices" in p \
                    else np.arange(len(pos)).reshape(-1, 3)
                mat = g["materials"][p["material"]]
                prims.append(dict(node=node.get("name", ""), mesh=mesh.get("name", ""), material=mat.get("name", ""),
                                  mat=mat, pos=pos, nrm=nrm, uv=uv, idx=idx))
        for c in node.get("children", []):
            visit(c, m)

    scene = g.get("scenes", [{}])[g.get("scene", 0)]
    for i in scene.get("nodes", range(len(g["nodes"]))):
        visit(i, np.eye(4))

    for p in prims:
        info = p["mat"].get("pbrMetallicRoughness", {}).get("baseColorTexture")
        if info is None:
            rgba = np.full((4, 4, 4), 200, np.uint8)
            rgba[..., 3] = 255
            p["image"] = ""
        else:
            xf = info.get("extensions", {}).get("KHR_texture_transform")
            if xf:
                p["uv"] = p["uv"] * np.array(xf.get("scale", [1, 1]), np.float32) + np.array(xf.get("offset", [0, 0]), np.float32)
            img = g["images"][g["textures"][info["index"]]["source"]]
            p["image"] = img["uri"]
            rgba = np.array(Image.open(local(img["uri"])).convert("RGBA"))
        # merge a separate leaf opacity map when the base colour has none
        if rgba[..., 3].min() == 255 and "lea" in (p["material"] + p["image"]).lower():
            extra = [e for e in (root / "extra").glob("*") if "lea" in e.name.lower()]
            if extra:
                a = Image.open(extra[0]).convert("L").resize((rgba.shape[1], rgba.shape[0]))
                rgba[..., 3] = np.array(a)
                p["alpha_source"] = extra[0].name
        p["rgba"] = rgba
    return g, prims


def components(pos, idx):
    """Label per triangle: connected pieces after welding coincident positions."""
    key = np.round(pos.astype(np.float64) * 1e4).astype(np.int64)
    _, weld = np.unique(key, axis=0, return_inverse=True)
    weld = weld.reshape(-1)
    t = weld[idx]
    n = int(weld.max()) + 1
    a = np.concatenate([t[:, 0], t[:, 1]])
    b = np.concatenate([t[:, 1], t[:, 2]])
    graph = coo_matrix((np.ones(len(a), np.int8), (a, b)), shape=(n, n))
    _, lab = connected_components(graph, directed=False)
    tri = lab[t[:, 0]]
    _, tri = np.unique(tri, return_inverse=True)
    return tri.reshape(-1)


_lib = None


def _raster_lib():
    global _lib
    if _lib is None:
        src = pathlib.Path(__file__).resolve().parent / "raster.c"
        so = pathlib.Path(tempfile.mkdtemp()) / "raster.so"
        subprocess.check_call(["gcc", "-O3", "-shared", "-fPIC", str(src), "-o", str(so), "-lm"])
        _lib = ctypes.CDLL(str(so))
    return _lib


class Canvas:
    def __init__(self, W, H):
        self.W, self.H = W, H
        self.z = np.full((H, W), 1e30, np.float32)
        self.albedo = np.zeros((H, W, 3), np.float32)
        self.normal = np.zeros((H, W, 3), np.float32)

    def draw(self, screen, uv, nrm, rgba, cut=0.5):
        """screen / nrm: (T,3,3), uv: (T,3,2). screen = (x px, y px, depth)."""
        c = lambda a: np.ascontiguousarray(a, np.float32)
        screen, uv, nrm, rgba = c(screen), c(uv), c(nrm), np.ascontiguousarray(rgba, np.uint8)
        ptr = lambda a: a.ctypes.data_as(ctypes.c_void_p)
        _raster_lib().raster(ctypes.c_int64(len(screen)), ptr(screen), ptr(uv), ptr(nrm), ptr(rgba),
                             rgba.shape[1], rgba.shape[0], self.W, self.H,
                             ptr(self.z), ptr(self.albedo), ptr(self.normal), ctypes.c_float(cut))

    @property
    def mask(self):
        return self.z < 1e29


def basis(azimuth, elevation=0.0):
    """Right, up, forward (away from the viewer) for a y-up world."""
    ca, sa, ce, se = np.cos(azimuth), np.sin(azimuth), np.cos(elevation), np.sin(elevation)
    f = -np.array([sa * ce, se, ca * ce])
    r = np.cross(f, [0, 1, 0])
    r /= np.linalg.norm(r)
    return r, np.cross(r, f), f


def render(meshes, azimuth, bounds, height=900, elevation=0.08, ss=2):
    """meshes: dicts with pos, nrm, uv, idx, rgba and optional ao (per vertex). Returns an RGB image."""
    r, u, f = basis(azimuth, elevation)
    lo, hi = bounds
    centre = (lo + hi) / 2
    half_h = (hi[1] - lo[1]) * 0.56
    half_w = max(hi[0] - lo[0], hi[2] - lo[2]) * 0.58
    H = height * ss
    scale = H / (2 * half_h)
    W = int(2 * half_w * scale)
    cv, aocv = Canvas(W, H), Canvas(W, H)
    white = np.full((1, 1, 4), 255, np.uint8)
    for m in meshes:
        q = m["pos"] - centre
        scr = np.stack([q @ r * scale + W / 2, H / 2 - q @ u * scale, q @ f], -1)
        for s in range(0, len(m["idx"]), 500000):
            i = m["idx"][s:s + 500000]
            cv.draw(scr[i], m["uv"][i], m["nrm"][i], m["rgba"])
        if "ao" in m:
            ao3 = np.repeat(m["ao"][:, None], 3, 1)
            for s in range(0, len(m["idx"]), 500000):
                i = m["idx"][s:s + 500000]
                aocv.draw(scr[i], m["uv"][i], ao3[i], m["rgba"])
    ao = np.where(aocv.mask, aocv.normal[..., 0], 1.0)
    return shade(cv, ao, f).resize((W // ss, height), Image.LANCZOS)


def shade(cv, ao, f):
    L = np.array([0.5, 0.65, 0.55])
    L /= np.linalg.norm(L)
    n = cv.normal / (np.linalg.norm(cv.normal, axis=2, keepdims=True) + 1e-9)
    n = np.where(((n @ f) > 0)[..., None], -n, n)
    ndl = np.clip((n @ L + 0.4) / 1.4, 0, 1)[..., None]
    alb = cv.albedo ** 2.2
    col = alb * (ndl * 3.2 / np.pi * np.array([1.0, 0.95, 0.86]) + np.array([0.30, 0.36, 0.45]) * (0.8 + 0.2 * n[..., 1:2]))
    col *= ao[..., None] * 1.35
    yy = np.linspace(0, 1, cv.H)[:, None, None]
    sky = np.array([0.33, 0.50, 0.80]) * (1 - yy) + np.array([0.66, 0.74, 0.86]) * yy
    col = np.where(cv.mask[..., None], col, sky)
    col = np.clip((col * (2.51 * col + 0.03)) / (col * (2.43 * col + 0.59) + 0.14), 0, 1) ** (1 / 2.2)
    return Image.fromarray((col * 255).astype(np.uint8))
