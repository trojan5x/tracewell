"""Tracewell engine: the local HTTP server the Mac app starts to run both models.

It holds the SVG model (Unlimited-SVG, via MLX) in memory and runs the image model
(FLUX.2 [klein] 4B, via mflux) as a separate process for each painting, so that
memory is freed after every image. The app talks to it over 127.0.0.1 only.

    GET  /health    which models are ready
    POST /image     paint an image from a prompt (and optional reference images)
    POST /convert   trace an image into SVG, streamed as server-sent events

One job runs at a time. Environment:
    TRACEWELL_PORT          port to listen on (default 8765)
    TRACEWELL_PARENT_PID    exit when this process goes away (the app sets it)
    TRACEWELL_SVG_MODEL, TRACEWELL_IMAGE_MODEL, TRACEWELL_IMAGE_CLI, TRACEWELL_OUTPUTS
                            locations; the defaults are the repo's models/ and outputs/

For debugging without the app:  .venv-mlx/bin/python engine/server.py
"""
import base64
import io
import json
import os
import queue
import random
import re
import shutil
import subprocess
import tempfile
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent  # the repo, when run from a checkout
# The Tracewell app passes its own locations; the defaults are this project's folders.
MODEL = Path(os.environ.get("TRACEWELL_SVG_MODEL", ROOT / "models" / "Unlimited-SVG-MLX-8bit"))
OUTPUTS = Path(os.environ.get("TRACEWELL_OUTPUTS", ROOT / "outputs"))
IMAGE_CLI = Path(os.environ.get("TRACEWELL_IMAGE_CLI", ROOT / ".venv-image" / "bin" / "mflux-generate-flux2"))
IMAGE_MODEL = Path(os.environ.get("TRACEWELL_IMAGE_MODEL", ROOT / "models" / "flux2-klein-4b-mflux-q4"))
# Same model, with reference images: mflux ships it next to the plain command.
EDIT_CLI = IMAGE_CLI.with_name(IMAGE_CLI.name + "-edit")
MAX_TOKENS = 100_000  # the model was trained on 32,768 positions; longer runs may drift
REF_SIDE = 768        # references are shrunk to this: full-size ones took 18 GB, 768 px 11 GB
MAX_REFS = 4
# Every image is drawn to be traced into an SVG, so the style text pushes hard for few, large,
# flat shapes: each extra element, texture or gradient becomes hundreds of SVG tokens.
SIMPLE = ("Keep it minimal: a single subject, centered, with plenty of empty space around it. "
          "Use only a few large, simple shapes and no small details. Solid flat colors only: "
          "no gradients, no shading, no textures, no patterns, no shadows, no reflections. "
          "No text, no letters, no logos, no border, no frame. "
          "The background is plain pure white with nothing else in it: no scenery, no ground, no props.")
STYLES = {  # wrapped around the user's prompt
    "flat": "Flat vector illustration of {p}. Bold, clean dark outlines and a limited palette of 3 to 5 colors. " + SIMPLE,
    "icon": "A minimal flat icon of {p}. Simple geometric shapes, 2 to 3 solid colors, no outline. "
            "It should read clearly at small sizes. " + SIMPLE,
    "line": "Black and white line art of {p}. Clean, uniform black strokes of the same thickness, "
            "no fill and no gray. Use as few lines as possible. " + SIMPLE,
    "sticker": "A cute cartoon sticker of {p}. Thick dark outline, flat colors, rounded friendly shapes, "
               "a limited palette of 3 to 5 colors. " + SIMPLE,
    "none": "{p}",
}
# Unlimited-SVG pads every image to 2048 x 2048 anyway, so bigger images only add detail, not sharpness.
# Measured on an M5 (24 GB): 512 ~8 s, 768 ~16 s, 1024 ~20-30 s per image.
QUALITY = {"quick": 512, "standard": 768, "detailed": 1024}
SHAPES = {"square": (1, 1), "landscape": (1.3125, 0.75), "portrait": (0.75, 1.3125)}


def nearest_shape(path):
    from PIL import Image
    with Image.open(path) as im:
        r = im.width / max(im.height, 1)
    return "landscape" if r > 1.2 else "portrait" if r < 0.83 else "square"


def shrink_ref(src, folder, i):
    """Copy a reference image to folder as a PNG no larger than REF_SIDE on its long side."""
    from PIL import Image, ImageOps
    with Image.open(src) as im:
        im = ImageOps.exif_transpose(im).convert("RGB")
        im.thumbnail((REF_SIDE, REF_SIDE), Image.Resampling.LANCZOS)
        out = Path(folder) / f"ref{i}.png"
        im.save(out)
    return out


def ref_prompt(prompt, roles):
    """Word the prompt so FLUX.2 knows what each reference image is for (1-based, in order)."""
    subj = [i + 1 for i, r in enumerate(roles) if r != "style"]
    sty = [i + 1 for i, r in enumerate(roles) if r == "style"]
    def which(ns):
        return f"reference image {ns[0]}" if len(ns) == 1 else \
            "reference images " + ", ".join(map(str, ns[:-1])) + f" and {ns[-1]}"
    p = prompt.rstrip(".")
    if subj:
        thing = "the subject from " + which(subj)
        p = f"{p}, using {thing}" if p else thing
    elif not p:
        p = "a new subject"
    extra = f" Match the art style, colours and line work of {which(sty)}." if sty else ""
    return p, extra


def image_size(shape, quality):
    base = QUALITY.get(quality, QUALITY["standard"])
    fx, fy = SHAPES.get(shape, SHAPES["square"])
    return round(base * fx / 16) * 16, round(base * fy / 16) * 16
PORT = int(os.environ.get("TRACEWELL_PORT", 8765))
MEM_GB = 10


def folder_bytes(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file()) if Path(path).exists() else 0
sys.path.insert(0, str(MODEL))

import mlx.core as mx  # noqa: E402
import numpy as np  # noqa: E402
import unlimited_svg_mlx as usvg  # noqa: E402  (patches SAM attention on import)

BUSY = threading.Lock()
IMAGE_TOKENS = 0  # vision tokens per image, reported on the Reading screen
JOBS = queue.Queue()
READY = threading.Event()


def worker():
    """MLX work must stay on the thread that loaded the model, so it all runs here."""
    mx.set_memory_limit(int(MEM_GB * 2**30))
    print("Loading model...", flush=True)
    model, processor = usvg.load_model(str(MODEL))
    global IMAGE_TOKENS
    try:
        from PIL import Image
        probe = processor(text=usvg.PROMPT, images=[Image.new("RGB", (usvg.SIZE, usvg.SIZE))],
                          inference_mode=False, image_size=usvg.SIZE, base_size=usvg.SIZE, cropping=False)
        IMAGE_TOKENS = int(np.asarray(probe["images_seq_mask"]).sum())
    except Exception as e:
        print(f"(could not count image tokens: {e})", flush=True)
    READY.set()
    while True:
        job = JOBS.get()
        try:
            run_job(model, processor, job)
        except Exception as e:  # e.g. the memory cap was hit
            job["events"].put(dict(type="error", msg=f"{type(e).__name__}: {e}"))
        finally:
            mx.clear_cache()
            job["events"].put(None)  # end of stream


def run_job(model, processor, job):
    tok = processor.tokenizer
    emit, cancel = job["events"].put, job["cancel"]
    mx.set_memory_limit(int(job["mem_gb"] * 2**30))
    if job["seed"] is not None:
        mx.random.seed(job["seed"])
    mx.reset_peak_memory()
    emit(dict(type="status", msg="Reading image", image_tokens=IMAGE_TOKENS))
    t0 = time.time()
    first = None
    ids = []
    prefix = read = 0  # incremental detokenizing offsets
    for token in usvg.generate(model, processor, job["image"], job["max_tokens"], job["temperature"]):
        if cancel.is_set():
            print(f"[{job['stem']}] cancelled after {len(ids)} tokens", flush=True)
            return
        now = time.time()
        if first is None:
            first = now
            emit(dict(type="status", msg="Drawing", prefill=round(now - t0, 1)))
        ids.append(token)
        before = tok.decode(ids[prefix:read])
        after = tok.decode(ids[prefix:])
        if len(after) > len(before) and not after.endswith("\ufffd"):
            rate = (len(ids) - 1) / (now - first) if len(ids) > 1 else 0
            emit(dict(type="text", delta=after[len(before):], tokens=len(ids), rate=round(rate, 1),
                      peak_gb=round(mx.get_peak_memory() / 2**30, 1)))
            prefix, read = read, len(ids)

    text = tok.decode(ids)
    end = time.time()
    stats = dict(tokens=len(ids), seconds=round(end - t0, 1),
                 rate=round((len(ids) - 1) / (end - first), 1) if first and len(ids) > 1 else 0,
                 peak_gb=round(mx.get_peak_memory() / 2**30, 1))
    m = re.search(r"<svg\b.*?</svg>", text, re.DOTALL)
    valid = False
    if m:
        try:
            ElementTree.fromstring(m.group())
            valid = True
        except ElementTree.ParseError:
            pass
    saved = None
    if job["save"]:
        OUTPUTS.mkdir(exist_ok=True)
        out = OUTPUTS / f"{job['stem']}-{time.strftime('%H%M%S')}.svg"
        out.with_suffix(".txt").write_text(text, encoding="utf-8")
        if valid:
            out.write_text(m.group(), encoding="utf-8")
        saved = str(out if valid else out.with_suffix(".txt"))
    print(f"[{job['stem']}] {stats} valid={valid} -> {saved}", flush=True)
    emit(dict(type="done", valid=valid, saved=saved, **stats))


class Disconnected(Exception):
    pass


def data_url(path):
    return "data:image/png;base64," + base64.b64encode(Path(path).read_bytes()).decode()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if urlparse(self.path).path == "/health":
            return self.send_json(dict(
                ready=READY.is_set(), busy=BUSY.locked(),
                models=dict(
                    svg=dict(name="Unlimited-SVG (MLX 8-bit)", bytes=folder_bytes(MODEL), ready=READY.is_set()),
                    image=dict(name="FLUX.2 klein 4B (mflux 4-bit)", bytes=folder_bytes(IMAGE_MODEL),
                               ready=IMAGE_MODEL.exists() and IMAGE_CLI.exists(),
                               references=EDIT_CLI.exists())),
                max_tokens=MAX_TOKENS, max_refs=MAX_REFS, image_tokens=IMAGE_TOKENS))
        self.send_error(404)

    def do_POST(self):
        url = urlparse(self.path)
        if url.path == "/image":
            return self.paint()
        if url.path != "/convert":
            return self.send_error(404)
        q = parse_qs(url.query)
        temperature = min(max(float(q.get("temperature", ["0"])[0]), 0.0), 2.0)
        max_tokens = min(max(int(q.get("max_tokens", ["8000"])[0]), 1), MAX_TOKENS)
        stem = re.sub(r"[^\w.-]+", "_", Path(q.get("name", ["image"])[0]).stem)[:60] or "image"
        seed = int(q["seed"][0]) if q.get("seed", [""])[0] else None
        mem_gb = min(max(float(q.get("mem_gb", [MEM_GB])[0]), 4.0), 64.0)
        save = q.get("save", ["1"])[0] != "0"
        size = int(self.headers.get("Content-Length", 0))
        if not 0 < size <= 50 * 2**20:
            return self.send_error(400, "Send one image up to 50 MB")
        data = self.rfile.read(size)
        try:
            image = usvg.prepare_image(io.BytesIO(data))
        except Exception as e:
            return self.send_error(400, f"Not an image: {e}")
        if not BUSY.acquire(blocking=False):
            return self.send_error(409, "Already converting an image")
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            job = dict(image=image, temperature=temperature, max_tokens=max_tokens, stem=stem,
                       seed=seed, mem_gb=mem_gb, save=save, events=queue.Queue(), cancel=threading.Event())
            JOBS.put(job)
            while (event := job["events"].get()) is not None:
                try:
                    self.send_event(**event)
                except Disconnected:
                    job["cancel"].set()
            # drained: the worker has finished this job
        finally:
            BUSY.release()

    def paint(self):
        """Words (and optional reference images) -> PNG with FLUX.2 klein, streaming step progress.

        JSON body: prompt, style, quality, shape ("auto" follows the first reference), seed, save,
        refs: [{"path": local file, "role": "subject" | "style"}] (up to MAX_REFS).
        No per-step preview images: decoding each step doubled the time and added ~3 GB.
        """
        if not IMAGE_MODEL.exists():
            return self.send_error(503, "Image model not downloaded yet")
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            prompt = str(body.get("prompt") or "").strip()[:2000]
            refs = [r for r in (body.get("refs") or [])[:MAX_REFS] if Path(str(r.get("path", ""))).is_file()]
            assert prompt or refs
        except Exception:
            return self.send_error(400, "Send JSON with a prompt, reference images, or both")
        if refs and not EDIT_CLI.exists():
            return self.send_error(503, "This mflux has no reference-image command")
        style = STYLES.get(body.get("style"), STYLES["flat"])
        shape = body.get("shape")
        if refs and shape in (None, "", "auto"):
            subjects = [r for r in refs if r.get("role") != "style"] or refs
            shape = nearest_shape(subjects[0]["path"])
        width, height = image_size(shape, body.get("quality"))
        seed = int(body.get("seed") or random.randint(1, 2**31 - 1))
        if refs:
            subject, extra = ref_prompt(prompt, [str(r.get("role", "subject")) for r in refs])
            full_prompt = style.format(p=subject) + extra
        else:
            full_prompt = style.format(p=prompt.rstrip("."))
        save = body.get("save", True) is not False
        if not BUSY.acquire(blocking=False):
            return self.send_error(409, "Busy with another image")
        proc = None
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.send_event(type="status", msg=f"Loading image model ({width}x{height})", seed=seed)
            slug = re.sub(r"[^a-z0-9]+", "-", (prompt or Path(refs[0]["path"]).stem).lower()).strip("-")[:40] or "image"
            folder = OUTPUTS / "images" if save else Path(tempfile.mkdtemp(prefix="tracewell-"))
            out = folder / f"{slug}-{time.strftime('%H%M%S')}-s{seed}.png"
            out.parent.mkdir(parents=True, exist_ok=True)
            t0 = time.time()
            cmd = [str(EDIT_CLI if refs else IMAGE_CLI), "--model", str(IMAGE_MODEL),
                   "--base-model", "flux2-klein-4b",
                   "--prompt", full_prompt, "--width", str(width), "--height", str(height),
                   "--seed", str(seed), "--output", str(out),
                   # Without this cap MLX keeps up to 14-18 GB of cache with references.
                   "--mlx-cache-limit-gb", "2",
                   "--battery-percentage-stop-limit", "10"]
            if refs:
                scratch = Path(tempfile.mkdtemp(prefix="tracewell-refs-"))
                cmd += ["--image-paths"] + [str(shrink_ref(r["path"], scratch, i)) for i, r in enumerate(refs)]
            print(f"[image] {'edit with %d refs' % len(refs) if refs else 'text'}: {full_prompt[:120]}", flush=True)
            proc = subprocess.Popen(cmd,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=folder)
            log = []
            reader = threading.Thread(target=lambda: log.extend(
                iter(lambda: proc.stdout.read1(4096).decode(errors="replace"), "")), daemon=True)
            reader.start()
            last_step = None
            while proc.poll() is None or reader.is_alive():
                time.sleep(0.25)
                m = re.findall(r"(\d+)/(\d+) \[", "".join(log)[-400:])
                if m and m[-1] != last_step:
                    last_step = m[-1]
                    self.send_event(type="progress", step=int(m[-1][0]), total=int(m[-1][1]))
            if proc.returncode != 0 or not out.exists():
                tail = "".join(log).strip().splitlines()[-3:]
                self.send_event(type="error", msg="Image generation failed: " + " | ".join(tail))
                return
            seconds = round(time.time() - t0, 1)
            print(f"[image] {seconds}s seed={seed} {width}x{height}", flush=True)
            self.send_event(type="done", image=data_url(out), seed=seed, seconds=seconds, width=width,
                            height=height, saved=str(out) if save else None, name=out.stem)
        except Disconnected:
            print("[image] cancelled", flush=True)
        finally:
            if proc and proc.poll() is None:
                proc.kill()
                proc.wait()
            if not save and "folder" in locals():
                shutil.rmtree(folder, ignore_errors=True)
            if "scratch" in locals():
                shutil.rmtree(scratch, ignore_errors=True)
            BUSY.release()

    def send_event(self, **event):
        try:
            self.wfile.write(f"data: {json.dumps(event)}\n\n".encode())
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            raise Disconnected


def watch_parent(pid):
    while True:
        time.sleep(2)
        try:
            os.kill(pid, 0)
        except OSError:
            os._exit(0)


if __name__ == "__main__":
    if os.environ.get("TRACEWELL_PARENT_PID"):
        threading.Thread(target=watch_parent, args=(int(os.environ["TRACEWELL_PARENT_PID"]),), daemon=True).start()
    threading.Thread(target=worker, daemon=True).start()
    READY.wait()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"Ready: http://127.0.0.1:{PORT}", flush=True)
    server.serve_forever()
