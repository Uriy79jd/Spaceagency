"""Describe a downloaded glTF tree and save a small development sample. Usage: inspect_tree.py <asset dir> <out dir>"""
import json, pathlib, sys
import numpy as np
from PIL import Image

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import treelib as tl

SAMPLE_TRIS = 120_000


def pct(a):
    return [round(float(v), 4) for v in np.percentile(a, [1, 25, 50, 75, 99])]


def main():
    asset, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    g, prims = tl.load_gltf(next(asset.glob("*.gltf")))
    rng = np.random.default_rng(1)
    report = dict(extensions=g.get("extensionsUsed", []), nodes=len(g["nodes"]), primitives=[])
    sample, saved = {}, {}
    for k, p in enumerate(prims):
        pos, idx = p["pos"], p["idx"]
        lab = tl.components(pos, idx)
        n = int(lab.max()) + 1
        count = np.bincount(lab, minlength=n)
        tp = pos[idx]
        lo = np.full((n, 3), np.inf)
        hi = np.full((n, 3), -np.inf)
        np.minimum.at(lo, lab, tp.min(1))
        np.maximum.at(hi, lab, tp.max(1))
        ext = np.linalg.norm(hi - lo, axis=1)
        a = p["rgba"][..., 3]
        info = dict(node=p["node"], mesh=p["mesh"], material=p["material"], image=p["image"],
                    alpha_mode=p["mat"].get("alphaMode", "OPAQUE"), alpha_source=p.get("alpha_source"),
                    texture=list(p["rgba"].shape[:2]), cutout_fraction=round(float((a < 128).mean()), 3),
                    triangles=len(idx), vertices=len(pos), bbox=[pos.min(0).tolist(), pos.max(0).tolist()],
                    uv_range=[p["uv"].min(0).tolist(), p["uv"].max(0).tolist()],
                    pieces=n, tris_per_piece=pct(count), piece_size_m=pct(ext),
                    largest_pieces=sorted(count.tolist(), reverse=True)[:10])
        report["primitives"].append(info)
        if p["image"] not in saved:
            saved[p["image"]] = f"tex{len(saved)}.png"
            Image.fromarray(p["rgba"]).resize((512, 512), Image.LANCZOS).save(out / saved[p["image"]], optimize=True)
        info["preview_texture"] = saved[p["image"]]
        # sample: every piece around a few random spots, so local clusters stay realistic
        cen = (lo + hi) / 2
        if len(idx) <= SAMPLE_TRIS:
            keep = np.ones(len(idx), bool)
        else:
            seeds = cen[rng.choice(n, 8)]
            chosen = np.zeros(n, bool)
            for s in seeds:
                order = np.argsort(((cen - s) ** 2).sum(1))
                fit = order[np.cumsum(count[order]) <= SAMPLE_TRIS // 8]
                chosen[fit] = True
            keep = chosen[lab]
            if not keep.any():
                keep = np.zeros(len(idx), bool)
                keep[rng.choice(len(idx), SAMPLE_TRIS, replace=False)] = True
        used, inv = np.unique(idx[keep], return_inverse=True)
        pick = rng.choice(n, min(n, 20000), replace=False)
        sample.update({f"p{k}_pos": pos[used], f"p{k}_nrm": p["nrm"][used].astype(np.float16),
                       f"p{k}_uv": p["uv"][used].astype(np.float16), f"p{k}_idx": inv.reshape(-1, 3).astype(np.int32),
                       f"p{k}_cen": cen[pick].astype(np.float32), f"p{k}_ext": ext[pick].astype(np.float32),
                       f"p{k}_cnt": count[pick].astype(np.int32)})
    (out / "report.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))
    np.savez_compressed(out / "sample.npz", **sample)
    allpos = np.concatenate([p["pos"] for p in prims])
    bounds = (allpos.min(0), allpos.max(0))
    tl.render(prims, 0.3, bounds).save(out / "original.png", optimize=True)


if __name__ == "__main__":
    main()
