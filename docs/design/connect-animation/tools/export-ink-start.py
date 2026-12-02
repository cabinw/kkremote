"""Rebuild the small time-zero color sample from the live renderer on a Mac.
uv run --with playwright playwright install chromium
uv run --with playwright --with pillow python docs/design/connect-animation/tools/export-ink-start.py
Pass a Chromium executable as the optional argument to use an existing browser.
"""
import base64
from pathlib import Path
import sys

from PIL import Image
from playwright.sync_api import sync_playwright

design = Path(__file__).resolve().parents[1]
project = design.parents[2]
target = project / "Apps/TransportLab/Resources/Assets.xcassets/MiniPadInkStart.imageset/ink-start.png"

with sync_playwright() as playwright:
    browser = playwright.chromium.launch(executable_path=sys.argv[1] if len(sys.argv) > 1 else None)
    # This viewport yields the full original 96 × 60 field at a 12-point pitch.
    page = browser.new_page(viewport={"width": 1190, "height": 760}, device_scale_factor=1)
    page.add_init_script("window.KKRemoteEmbedded = true; window.KKRemoteStandby = true;")
    page.goto((design / "connect-demo.html").as_uri())
    page.evaluate("new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
    colors = page.locator("#c").evaluate("""canvas => {
        const g = canvas.getContext('2d'), p = g.getImageData(0, 0, canvas.width, canvas.height).data;
        const rgb = [];
        for (let r = 0; r < 60; r++) for (let c = 0; c < 96; c++) {
            const i = ((20 + r * 12 + 6) * canvas.width + 19 + c * 12 + 6) * 4;
            rgb.push(...p.subarray(i, i + 3));
        }
        return btoa(String.fromCharCode(...rgb));
    }""")
    browser.close()

pixels = base64.b64decode(colors)
assert min(pixels) < 150 and len(pixels) == 96 * 60 * 3
Image.frombytes("RGB", (96, 60), pixels).save(target, optimize=True)
