#!/usr/bin/env python3
"""Copies the interface icons Filee uses into FileeMac/Resources/Icons/ (SPEC 3, Icons).

FileeMac/Resources/Icons/icons.json maps each symbol name the code asks for (SF Symbols' names, so the "SF Symbols"
icon set in Settings still works) to a Phosphor icon (MIT, phosphoricons.com) or a Filee symbol (filee-*). This script
writes, for every icon in it, <icon>-regular.svg and <icon>-bold.svg, <icon>-fill.svg where an entry asks for the fill
weight, and <icon>-duotone.svg plus <icon>-duofill.svg (the soft layer alone) where an entry is duotone or a feature.
Only the icons in icons.json ship: no package, no font.

    python3 icons.py                          # Phosphor from npm (@phosphor-icons/core, the version below)
    python3 icons.py --phosphor DIR           # an unpacked @phosphor-icons/core (DIR/assets/regular/...)
    python3 icons.py --symbols DIR            # also the Filee symbols: DIR/<name>-regular.svg, -bold.svg, -duotone.svg

Every SVG is cleaned the same way: black fills (template images: only alpha counts), no metadata, 16x16 points.
Python standard library, runs on Python 3.9.
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

PHOSPHOR = "2.1.1"
ROOT = Path(__file__).resolve().parent
OUT = ROOT / "FileeMac" / "Resources" / "Icons"


def clean(svg: str) -> str:
    """Black on clear, 16 points, nothing but the drawing."""
    svg = re.sub(r"<metadata>.*?</metadata>", "", svg, flags=re.S)
    svg = re.sub(r"<!--.*?-->", "", svg, flags=re.S)
    svg = svg.replace('fill="currentColor"', 'fill="#000"').replace('stroke="currentColor"', 'stroke="#000"')
    head = re.match(r"<svg[^>]*>", svg)
    if not head:
        raise ValueError("not an SVG")
    box = re.search(r'viewBox="([^"]*)"', head.group(0))
    fill = ' fill="#000"' if 'fill="currentColor"' in head.group(0) or 'fill="#000"' in head.group(0) else ""
    new = f'<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="{box.group(1) if box else "0 0 256 256"}"{fill}>'
    return (new + svg[head.end():]).strip() + "\n"


def soft_layer(duotone: str) -> str:
    """The duotone icon's soft layer alone, at full opacity: Filee paints it in the accent colour. The soft layer is the
    shapes outside the line groups that are filled or faded (Phosphor's opacity 0.2 shapes, a Filee symbol's fill), else
    the faded line groups (the Filee mark's 2 faint chevrons)."""
    head = re.match(r"<svg[^>]*>", duotone)
    body = duotone[head.end():] if head else ""
    outside = re.sub(r"<g\b.*?</g>", "", body, flags=re.S)
    parts = [p for p in re.findall(r"<(?:path|rect|circle|ellipse|polygon|polyline|line)\b[^>]*/>", outside)
             if "opacity=" in p or 'fill="#000"' in p]
    if not parts:
        parts = [g for g in re.findall(r"<g\b.*?</g>", body, flags=re.S) if re.search(r'opacity="0?\.\d+"', g)]
    if not head or not parts:
        raise ValueError("no soft layer")
    parts = [re.sub(r'\s*\bopacity="[^"]*"', "", p) for p in parts]
    return head.group(0) + "".join(parts) + "</svg>\n"


def fetch_phosphor(tmp: Path) -> Path:
    subprocess.run(["npm", "pack", f"@phosphor-icons/core@{PHOSPHOR}", "--silent"], cwd=tmp, check=True, stdout=subprocess.DEVNULL)
    tgz = next(tmp.glob("phosphor-icons-core-*.tgz"))
    with tarfile.open(tgz) as t:
        t.extractall(tmp)
    return tmp / "package"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--phosphor", type=Path, help="an unpacked @phosphor-icons/core")
    ap.add_argument("--symbols", type=Path, help="the Filee symbols' SVGs")
    args = ap.parse_args()
    table = json.loads((OUT / "icons.json").read_text(encoding="utf-8"))
    with tempfile.TemporaryDirectory() as t:
        package = args.phosphor or fetch_phosphor(Path(t))
        written = 0
        for icon in sorted({e["icon"] for e in table.values()}):
            entries = [e for e in table.values() if e["icon"] == icon]
            weights = ["regular", "bold"]
            if any(e.get("weight") == "fill" for e in entries):
                weights.append("fill")
            soft = any(e.get("duotone") or e.get("feature") for e in entries)
            if soft:
                weights.append("duotone")
            for w in weights:
                if icon.startswith("filee-"):
                    if not args.symbols:
                        continue
                    src = args.symbols / f"{icon[len('filee-'):]}-{w}.svg"
                    if not src.exists():
                        src = args.symbols / f"{icon}-{w}.svg"  # filee-mark keeps its prefix
                else:
                    src = package / "assets" / w / (f"{icon}.svg" if w == "regular" else f"{icon}-{w}.svg")
                if not src.exists():
                    sys.exit(f"❌ {src} is missing")
                svg = clean(src.read_text(encoding="utf-8"))
                (OUT / f"{icon}-{w}.svg").write_text(svg, encoding="utf-8")
                written += 1
                if w == "duotone":
                    (OUT / f"{icon}-duofill.svg").write_text(soft_layer(svg), encoding="utf-8")
                    written += 1
        # MIT: the notice travels with the icons, in the repo and inside the app (About Filee names it).
        if (package / "LICENSE").exists():
            shutil.copy(package / "LICENSE", ROOT / "LICENSES" / "Phosphor-MIT.txt")
            shutil.copy(package / "LICENSE", OUT / "LICENSE.txt")
    print(f"✅ {written} SVGs in {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
