"""Download the 1K glTF of a Poly Haven model (CC0). Usage: fetch.py <dest dir> [asset] [res]"""
import hashlib, json, pathlib, sys, urllib.parse, urllib.request

UA = "SpaceAgencyTreeFetch/1.0 (+https://github.com/Uriy79jd/Spaceagency)"


def get(url):
    host = urllib.parse.urlparse(url).hostname or ""
    if not (url.startswith("https://") and (host.endswith(".polyhaven.org") or host.endswith(".polyhaven.com"))):
        raise SystemExit(f"unexpected download host: {url}")
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=600) as r:
        return r.read()


def save(dest, rel, info):
    path = (dest / rel).resolve()
    if dest not in path.parents:
        raise SystemExit(f"path escapes destination: {rel}")
    path.parent.mkdir(parents=True, exist_ok=True)
    data = get(info["url"])
    if info.get("md5") and hashlib.md5(data).hexdigest() != info["md5"]:
        raise SystemExit(f"checksum mismatch: {rel}")
    path.write_bytes(data)
    print(f"{rel}  {len(data) / 1e6:.1f} MB")


def main():
    dest = pathlib.Path(sys.argv[1]).resolve()
    asset = sys.argv[2] if len(sys.argv) > 2 else "tree_small_02"
    res = sys.argv[3] if len(sys.argv) > 3 else "1k"
    dest.mkdir(parents=True, exist_ok=True)
    files = json.loads(get(f"https://api.polyhaven.com/files/{asset}"))
    print("available:", sorted(files))
    entry = files["gltf"][res]["gltf"]
    save(dest, f"{asset}.gltf", entry)
    for rel, info in entry.get("include", {}).items():
        save(dest, rel, info)
    # separate opacity maps, in case the glTF material does not carry the leaf cutout
    for key, value in files.items():
        if "alpha" in key.lower() and res in value:
            fmt = "png" if "png" in value[res] else sorted(value[res])[0]
            save(dest, f"extra/{key}.{fmt}", value[res][fmt])
    (dest / "available.json").write_text(json.dumps(sorted(files)))


if __name__ == "__main__":
    main()
