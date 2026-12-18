"""Draws the Tracewell app icon (Noir: black squircle, white spline with two nodes) and builds AppIcon.icns."""
import subprocess, sys, tempfile
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

S = 1024

def bezier(p0, p1, p2, p3, n=3000):
    pts = []
    for i in range(n + 1):
        t = i / n; u = 1 - t
        pts.append((u**3*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t**3*p3[0],
                    u**3*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t**3*p3[1]))
    return pts

def draw(size=S):
    k = 4  # supersample
    W = size * k
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    # macOS icon grid: 824/1024 body with ~185 radius
    m = int(W * 100 / 1024); r = int(W * 185 / 1024)
    body = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    grad = Image.new("RGBA", (W, W))
    gd = ImageDraw.Draw(grad)
    for y in range(W):
        c = int(30 - 22 * (y / W))
        gd.line([(0, y), (W, y)], fill=(c, c, c + 2, 255))
    mask = Image.new("L", (W, W), 0)
    ImageDraw.Draw(mask).rounded_rectangle([m, m, W - m, W - m], r, fill=255)
    body.paste(grad, (0, 0), mask)
    # soft shadow
    sh = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([m, m + W * 0.012, W - m, W - m + W * 0.012], r, fill=(0, 0, 0, 140))
    img = Image.alpha_composite(img, sh.filter(ImageFilter.GaussianBlur(W * 0.012)))
    img = Image.alpha_composite(img, body)
    d = ImageDraw.Draw(img)
    # hairline edge
    d.rounded_rectangle([m, m, W - m, W - m], r, outline=(255, 255, 255, 40), width=max(2, W // 400))
    # spline
    a = (W * 0.32, W * 0.68); b = (W * 0.68, W * 0.32)
    pts = bezier(a, (W * 0.32, W * 0.38), (W * 0.68, W * 0.62), b)
    lw = W * 0.045
    for x, y in pts:  # stamp round dots along the curve for a clean, even stroke
        d.ellipse([x - lw / 2, y - lw / 2, x + lw / 2, y + lw / 2], fill=(242, 242, 242, 255))
    for p in (a, b):
        R = W * 0.062
        d.ellipse([p[0] - R, p[1] - R, p[0] + R, p[1] + R], fill=(16, 16, 18, 255), outline=(242, 242, 242, 255), width=int(W * 0.026))
    # handle lines
    for p, h in ((a, (W * 0.32, W * 0.45)), (b, (W * 0.68, W * 0.55))):
        pass
    return img.resize((size, size), Image.LANCZOS)

out = Path(sys.argv[1])
with tempfile.TemporaryDirectory() as t:
    iconset = Path(t) / "AppIcon.iconset"
    iconset.mkdir()
    base = draw(1024)
    for s in (16, 32, 128, 256, 512):
        base.resize((s, s), Image.LANCZOS).save(iconset / f"icon_{s}x{s}.png")
        base.resize((s * 2, s * 2), Image.LANCZOS).save(iconset / f"icon_{s}x{s}@2x.png")
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out)], check=True)
    base.save(out.with_suffix(".png"))
print("icon ->", out)
