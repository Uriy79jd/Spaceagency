"""Turn the downloaded tree into phone-sized levels of detail. Usage: shrink_tree.py <asset dir | sample.npz dir> <out dir>"""
import json, pathlib, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import treelib as tl
import wood
import leaves

LODS = [  # name, trunk triangles, twigs, sides, segments, leaf pieces per cluster, atlas grid, tile px
    ("lod0", 3600, 220, 3, 3, 19, 8, 256),
    ("lod1", 650, 45, 3, 2, 100, 4, 256),
]
VIEWS = [0.3, 1.9, 3.5, 5.1]


def mesh(name, pos, nrm, uv, idx, rgba):
    return dict(name=name, pos=pos, nrm=nrm, uv=uv, idx=idx, rgba=rgba)


def coverage(meshes, bounds):
    """Silhouette pixels over several views (orthographic)."""
    lo, hi = bounds
    total = 0
    for az in VIEWS:
        r, u, f = tl.basis(az, 0.08)
        scale = 420 / ((hi[1] - lo[1]) * 1.15)
        cv = tl.Canvas(480, 480)
        for m in meshes:
            q = m["pos"] - (lo + hi) / 2
            scr = np.stack([q @ r * scale + 240, 240 - q @ u * scale, q @ f], -1)
            for s in range(0, len(m["idx"]), 500000):
                i = m["idx"][s:s + 500000]
                cv.draw(scr[i], m["uv"][i], m["nrm"][i], m["rgba"])
        total += int(cv.mask.sum())
    return total


def match_scale(cards, trunk_parts, target, bounds):
    lo_s, hi_s = 0.45, 1.8
    for _ in range(9):
        s = (lo_s + hi_s) / 2
        if coverage(trunk_parts + [cards.mesh(s)], bounds) > target:
            hi_s = s
        else:
            lo_s = s
    return (lo_s + hi_s) / 2


def write_lod(out, name, parts):
    vb, ib, info, nv, ni = [], [], [], 0, 0
    for m in parts:
        v = np.concatenate([m["pos"], m["nrm"], m["uv"]], 1).astype("<f4")
        i = (m["idx"] + nv).astype("<u4").reshape(-1)
        info.append(dict(part=m["name"], texture=m["texture"], first_index=ni, index_count=len(i)))
        vb.append(v)
        ib.append(i)
        nv += len(v)
        ni += len(i)
    (out / f"tree_{name}.vtx").write_bytes(np.concatenate(vb).tobytes())
    (out / f"tree_{name}.idx").write_bytes(np.concatenate(ib).tobytes())
    return dict(vertices=nv, triangles=ni // 3, vertex_layout="float32 position3 normal3 uv2", index="uint32", parts=info)


def impostor(out, original, bounds, tile=512):
    """Eight views of the full tree for the far distance."""
    lo, hi = bounds
    atlas = np.zeros((tile * 2, tile * 4, 4), np.uint8)
    half = max(hi[1] - lo[1], hi[0] - lo[0], hi[2] - lo[2]) * 0.54
    for v in range(8):
        r, u, f = tl.basis(v / 8 * 2 * np.pi)
        big = tile * 2
        cv = tl.Canvas(big, big)
        for m in original:
            q = m["pos"] - (lo + hi) / 2
            scr = np.stack([q @ r / half * big / 2 + big / 2, big / 2 - q @ u / half * big / 2, q @ f], -1)
            for s in range(0, len(m["idx"]), 500000):
                i = m["idx"][s:s + 500000]
                cv.draw(scr[i], m["uv"][i], m["nrm"][i], m["rgba"])
        mk = cv.mask.reshape(tile, 2, tile, 2).astype(np.float32)
        col = (cv.albedo.reshape(tile, 2, tile, 2, 3) * mk[..., None]).sum((1, 3))
        c = mk.sum((1, 3))
        rgb = (col / np.maximum(c, 1)[..., None] * 255).astype(np.uint8)
        a = (c / 4 * 255).astype(np.uint8)
        y, x = divmod(v, 4)
        atlas[y * tile:(y + 1) * tile, x * tile:(x + 1) * tile] = np.dstack([leaves.dilate(rgb, a), a])
    Image.fromarray(atlas).save(out / "tree_far.png", optimize=True)
    return dict(texture="tree_far.png", views=8, grid=[4, 2], half_size_m=float(half), centre=((lo + hi) / 2).tolist())


def preview(out, columns, bounds):
    lo, hi = bounds
    h = hi[1] - lo[1]
    crop = (np.array([lo[0] + (hi[0] - lo[0]) * 0.2, lo[1] + h * 0.52, lo[2]]),
            np.array([hi[0] - (hi[0] - lo[0]) * 0.2, lo[1] + h * 0.86, hi[2]]))
    rows = [[tl.render(m, 0.3, bounds, height=760) for _, m in columns],
            [tl.render(m, 0.3, crop, height=520) for _, m in columns]]
    widths = [max(r[i].width for r in rows) for i in range(len(columns))]
    sheet = Image.new("RGB", (sum(widths) + 10 * (len(columns) - 1), 54 + 760 + 10 + 520 + 34), (24, 24, 26))
    d = ImageDraw.Draw(sheet)
    x = 0
    for i, (title, _) in enumerate(columns):
        d.text((x + 8, 14), title, font=ImageFont.load_default(size=22), fill="white")
        sheet.paste(rows[0][i], (x + (widths[i] - rows[0][i].width) // 2, 54))
        sheet.paste(rows[1][i], (x + (widths[i] - rows[1][i].width) // 2, 824))
        x += widths[i] + 10
    d.text((8, sheet.height - 26), "Software preview made outside the game (bottom row is a close-up). Not a Metal screenshot.",
           font=ImageFont.load_default(size=16), fill=(190, 190, 190))
    sheet.save(out / "preview.png", optimize=True)


def main():
    src, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    if (src / "sample.npz").exists():             # development run on the committed sample
        d = np.load(src / "sample.npz")
        prims = [dict(material=m, pos=d[f"p{k}_pos"], nrm=d[f"p{k}_nrm"].astype(np.float32), uv=d[f"p{k}_uv"].astype(np.float32),
                      idx=d[f"p{k}_idx"].astype(np.int64), rgba=np.array(Image.open(src / f"tex{k}.png").convert("RGBA")))
                 for k, m in enumerate(["branches", "leaves", "trunk"])]
    else:
        _, prims = tl.load_gltf(next(src.glob("*.gltf")))
    part = {k: next(p for p in prims if p["material"].endswith(k)) for k in ("branches", "leaves", "trunk")}
    # put the origin at the foot of the trunk
    tp = part["trunk"]["pos"]
    foot = tp[tp[:, 1] < tp[:, 1].min() + 0.15].mean(0)
    foot[1] = max(tp[:, 1].min(), 0.0)
    for p in prims:
        p["pos"] = (p["pos"] - foot).astype(np.float32)
    allpos = np.concatenate([p["pos"] for p in prims])
    bounds = (allpos.min(0), allpos.max(0))
    target = coverage(prims, bounds)
    twigs = wood.fit_twigs(part["branches"]["pos"], part["branches"]["idx"], tl.components(part["branches"]["pos"], part["branches"]["idx"]))
    pieces = tl.components(part["leaves"]["pos"], part["leaves"]["idx"])
    textures = {}
    for key, fname in (("trunk", "bark_trunk.jpg"), ("branches", "bark_branches.jpg")):
        Image.fromarray(part[key]["rgba"][..., :3]).resize((512, 512), Image.LANCZOS).save(out / fname, quality=90)
        textures[key] = (fname, np.array(Image.open(out / fname).convert("RGBA")))
    manifest = dict(source="Poly Haven tree_small_02 (CC0, Rico Cilliers)",
                    original_triangles=int(sum(len(p["idx"]) for p in prims)),
                    bounds=[bounds[0].tolist(), bounds[1].tolist()], lods={})
    built = []
    for k, (name, trunk_tris, ntwig, sides, segs, per, grid, tile) in enumerate(LODS):
        t = part["trunk"]
        trunk = mesh("trunk", *wood.simplify(t["pos"], t["nrm"], t["uv"], t["idx"], trunk_tris), textures["trunk"][1])
        br = mesh("branches", *wood.tubes(twigs[:ntwig], sides, segs), textures["branches"][1])
        cards = leaves.CardSet(part["leaves"], pieces, per, grid, tile, seed=7 + k)
        scale = match_scale(cards, [trunk, br], target, bounds)
        lv = cards.mesh(scale)
        lv["name"] = "leaves"
        atlas_name = f"leaves_{name}.png"
        Image.fromarray(cards.atlas).save(out / atlas_name, optimize=True)
        trunk["texture"], br["texture"], lv["texture"] = textures["trunk"][0], textures["branches"][0], atlas_name
        info = write_lod(out, name, [trunk, br, lv])
        got = coverage([trunk, br, lv], bounds)
        info.update(leaf_cards=len(lv["idx"]) // 2, card_scale=round(scale, 3), silhouette_vs_original=round(got / target, 3),
                    triangles_by_part={m["name"]: len(m["idx"]) for m in (trunk, br, lv)})
        manifest["lods"][name] = info
        built.append([trunk, br, lv])
        print(name, json.dumps({k: v for k, v in info.items() if k != "parts"}))
    manifest["far"] = impostor(out, prims, bounds)
    (out / "tree.json").write_text(json.dumps(manifest, indent=1))
    preview(out, [(f"Original: {manifest['original_triangles']:,} triangles", prims),
                  (f"Close version: {manifest['lods']['lod0']['triangles']:,}", built[0]),
                  (f"Mid version: {manifest['lods']['lod1']['triangles']:,}", built[1])], bounds)


if __name__ == "__main__":
    main()
