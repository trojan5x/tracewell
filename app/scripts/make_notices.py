"""Writes Resources/ThirdPartyNotices.txt: every model, tool and Python package Tracewell installs, with its licence.

Run with each runtime's Python so the package list matches the lock files:
    python3 scripts/make_notices.py ../.venv-mlx/bin/python ../.venv-image/bin/python
"""
import json, subprocess, sys
from pathlib import Path

PROBE = r'''
import json, importlib.metadata as m
out = {}
for d in m.distributions():
    md = d.metadata
    lic = (md.get("License-Expression") or "").strip()
    if not lic:
        raw = (md.get("License") or "").strip()
        if raw and len(raw) < 80 and "\n" not in raw: lic = raw
    if not lic:
        cls = [c.split(" :: ")[-1] for c in (md.get_all("Classifier") or []) if c.startswith("License ::")]
        lic = ", ".join(c for c in cls if c not in ("OSI Approved",)) or "see project"
    out[md["Name"].lower()] = {"name": md["Name"], "version": d.version, "license": lic, "home": md.get("Home-page") or ""}
print(json.dumps(out))
'''

pkgs = {}
for py in sys.argv[1:]:
    pkgs.update(json.loads(subprocess.check_output([py, "-c", PROBE])))
pkgs.pop("pip", None)
# Packages whose metadata leaves the licence out, checked by hand against their LICENSE files.
KNOWN = {"mflux": "MIT", "hf_transfer": "Apache-2.0", "hf-transfer": "Apache-2.0"}
for k, lic in KNOWN.items():
    if k in pkgs and pkgs[k]["license"] == "see project": pkgs[k]["license"] = lic

lines = [
    "Tracewell — third-party notices",
    "",
    "Tracewell downloads the models and tools below from their publishers when you set it up.",
    "They run on your Mac under their own licences, which are listed here.",
    "",
    "MODELS",
    "  Unlimited-SVG, by Baidu — MIT License",
    "    https://huggingface.co/baidu/Unlimited-SVG",
    "  Unlimited-SVG MLX 8-bit conversion, by Xylolabs — MIT License",
    "    https://huggingface.co/Xylolabs/Unlimited-SVG-MLX-8bit",
    "  FLUX.2 [klein] 4B, by Black Forest Labs — Apache License 2.0",
    "    https://huggingface.co/black-forest-labs/FLUX.2-klein-4B",
    "  FLUX.2 [klein] 4B mflux 4-bit conversion, by the mflux community — Apache License 2.0",
    "    https://huggingface.co/mflux-community/flux2-klein-4b-mflux-q4",
    "",
    "TOOLS",
    "  uv, by Astral — MIT License or Apache License 2.0",
    "    https://github.com/astral-sh/uv",
    "  Python, by the Python Software Foundation — PSF License Agreement",
    "    https://www.python.org/psf/license/",
    "",
    "PYTHON PACKAGES",
]
for k in sorted(pkgs):
    p = pkgs[k]
    lines.append(f"  {p['name']} {p['version']} — {p['license']}")
lines += ["", "Full licence texts are included with each package inside Tracewell's runtime folder",
          "(~/Library/Application Support/Tracewell/Runtime), and at each project's address above.", ""]
out = Path(__file__).resolve().parent.parent / "Resources" / "ThirdPartyNotices.txt"
out.write_text("\n".join(lines))
print(f"{out} — {len(pkgs)} packages")
