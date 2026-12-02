"""Rebuild the bundled time-zero crop from the live renderer on a Mac.
uv run --with playwright playwright install chromium
uv run --with playwright --with pillow python docs/design/connect-animation/tools/export-ink-start.py
Pass a Chromium executable as the optional argument to use an existing browser.
"""
import base64
import io
from pathlib import Path
import sys

from PIL import Image
from playwright.sync_api import sync_playwright

design = Path(__file__).resolve().parents[1]
project = design.parents[2]
target = project / "Apps/TransportLab/Resources/Assets.xcassets/MiniPadInkStart.imageset/ink-start.png"

with sync_playwright() as playwright:
    browser = playwright.chromium.launch(executable_path=sys.argv[1] if len(sys.argv) > 1 else None)
    page = browser.new_page(viewport={"width": 1400, "height": 1000}, device_scale_factor=1)
    # Only the subtle paper grain uses a random seed.
    page.add_init_script("""let seed = 947;
        Math.random = () => ((seed = (Math.imul(1664525, seed) + 1013904223) >>> 0) / 4294967296);""")
    page.goto((design / "connect-demo.html").as_uri() + "?t=0&still=1")
    page.evaluate("new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
    raster = page.locator("#c").evaluate("canvas => canvas.toDataURL('image/png').split(',')[1]")
    browser.close()

frame = Image.open(io.BytesIO(base64.b64decode(raster))).convert("RGB")
assert frame.size == (1400, 1000)
# fitRect(.74, .62, -.03) at this viewport produces integral crop boundaries.
width, height = frame.size
columns, rows = 96, 60
w = round(min(.74 * width, .62 * height * columns / rows))
h = round(w * rows / columns)
x = (width - w) // 2
y = round((height - h) / 2 - .03 * height)
crop = frame.crop((x, y, x + w, y + h))
crop.quantize(colors=128, dither=Image.Dither.NONE).save(target, optimize=True)
