#!/usr/bin/env python3
"""Inline shared sources into each src/<name>.html template and write the
self-contained prototypes next to this script.
Markers: /*@@SIM@@*/ (src/sim.js), /*@@APPLE_CSS@@*/ (src/apple.css), /*@@APPLE_JS@@*/ (src/apple.js)."""
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent
src = root / "src"
parts = {
    "/*@@SIM@@*/": (src / "sim.js").read_text(),
    "/*@@APPLE_CSS@@*/": (src / "apple.css").read_text(),
    "/*@@APPLE_JS@@*/": (src / "apple.js").read_text(),
}
outputs = {
    "a": "splash-A-calm.html", "b": "splash-B-console.html", "c": "splash-C-poster.html",
    "d": "splash-D-workspace.html", "e": "splash-E-menubar.html", "f": "splash-F-iphone.html",
    "d1": "splash-D1-studio.html", "d2": "splash-D2-focus.html", "d3": "splash-D3-library.html",
}
for key, name in outputs.items():
    template = src / f"{key}.html"
    if not template.exists():
        print(f"skip {key}: no template", file=sys.stderr)
        continue
    html = template.read_text()
    if "/*@@SIM@@*/" not in html:
        sys.exit(f"{template} lacks the /*@@SIM@@*/ marker")
    for marker, text in parts.items():
        html = html.replace(marker, text)
    (root / name).write_text(html)
    print("built", name)
