"""Writes Resources/models.lock.json: each model's files at a fixed Hugging Face commit, with size and SHA-256.

Large (LFS) files take their SHA-256 from Hugging Face's own records. Small files are hashed from the bytes
at the pinned commit: a local copy is used only if its git blob id matches the commit's, otherwise the file
is fetched. Usage:  python3 scripts/make_models_lock.py  (run from app/, with the models in ../models)
"""
import hashlib, json, urllib.request
from pathlib import Path

MODELS = {"Xylolabs/Unlimited-SVG-MLX-8bit": "Unlimited-SVG-MLX-8bit",
          "mflux-community/flux2-klein-4b-mflux-q4": "flux2-klein-4b-mflux-q4"}
root = Path(__file__).resolve().parent.parent
local_models = root.parent / "models"

def get(url): return urllib.request.urlopen(url, timeout=60).read()
def git_oid(b): return hashlib.sha1(b"blob %d\0" % len(b) + b).hexdigest()

out = {}
for repo, folder in MODELS.items():
    sha = json.loads(get(f"https://huggingface.co/api/models/{repo}"))["sha"]
    tree = json.loads(get(f"https://huggingface.co/api/models/{repo}/tree/{sha}?recursive=true"))
    files, fetched = [], []
    for f in tree:
        if f["type"] != "file": continue
        if f.get("lfs"):
            digest = f["lfs"]["oid"]
        else:
            p = local_models / folder / f["path"]
            data = p.read_bytes() if p.exists() else b""
            if git_oid(data) != f["oid"]:
                data = get(f"https://huggingface.co/{repo}/resolve/{sha}/{f['path']}")
                fetched.append(f["path"])
                assert git_oid(data) == f["oid"], f["path"]
            digest = hashlib.sha256(data).hexdigest()
        files.append({"path": f["path"], "size": f["size"], "sha256": digest})
    out[repo] = {"revision": sha, "files": files}
    print(repo, sha[:10], len(files), "files;", "fetched (local copy differs):" if fetched else "all local copies match", fetched or "")
(root / "Resources" / "models.lock.json").write_text(json.dumps(out, indent=1))
