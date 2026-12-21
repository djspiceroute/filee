#!/usr/bin/env python3
"""Write the layered app icon, FileeMac/Resources/AppIcon.icon (Icon Composer format), from the final chevron art.

The art is not redrawn: the plate's gradient and the 3 chevrons (points, stroke width, colours) are read from
assets/AppIcon.svg (light) and assets/app-icon-variants/AppIcon-dark.svg (dark). Each chevron becomes its own
Liquid Glass layer, so macOS 26 draws the icon in Default, Dark, Tinted and Clear. The old plate's highlight, rim and
drop shadow are left out: Liquid Glass draws its own specular edge and shadow.

    python3 app_icon.py           # (re)write AppIcon.icon
    python3 app_icon.py --check   # exit 1 if AppIcon.icon is out of date with the SVGs (build.sh, CI)

Python standard library only (runs on Python 3.9). build.sh runs it when an SVG is newer than the bundle.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
LIGHT = ROOT / "assets/AppIcon.svg"
DARK = ROOT / "assets/app-icon-variants/AppIcon-dark.svg"
OUT = ROOT / "FileeMac/Resources/AppIcon.icon"
CANVAS = 1024
PLATE = 100  # the SVGs draw the plate in a 100-unit box
NAMES = ["chevron-back", "chevron-middle", "chevron-front"]


def read_art(path):
    """The plate's 2 gradient stops and the chevrons [(points, width, colour)] of one of the final SVGs."""
    svg = path.read_text()
    gradient = re.search(r'<linearGradient[^>]*>(.*?)</linearGradient>', svg).group(1)
    stops = re.findall(r'stop-color="(#[0-9A-Fa-f]{6})"', gradient)
    chevrons = []
    for attrs in re.findall(r'<polyline ([^>]*)/>', svg):
        points = [tuple(float(v) for v in p.split(",")) for p in re.search(r'points="([^"]+)"', attrs).group(1).split()]
        width = float(re.search(r'stroke-width="([\d.]+)"', attrs).group(1))
        colour = re.search(r'stroke="(#[0-9A-Fa-f]{6})"', attrs).group(1)
        chevrons.append((points, width, colour))
    if len(stops) != 2 or len(chevrons) != 3:
        sys.exit(f"{path.name}: expected 2 gradient stops and 3 chevrons, found {len(stops)} and {len(chevrons)}")
    return stops, chevrons


def colour(hex_colour):
    """Icon Composer's colour string: sRGB components 0-1."""
    r, g, b = (int(hex_colour[i:i + 2], 16) / 255 for i in (1, 3, 5))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"


def gradient(stops):
    # Top to bottom, as in the SVG (x1=0 y1=0 x2=0 y2=1).
    return {"linear-gradient": [colour(stops[0]), colour(stops[1])],
            "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


def outline(points, width):
    """The filled outline of a 2-segment polyline stroked with round caps and a round join: [(command, args)].

    A filled path, not a stroke: actool's flattened AppIcon.icns drew the stroked SVGs with broken shapes.
    """
    (ax, ay), (bx, by), (cx, cy) = points
    r = width / 2

    def unit(x, y):
        n = (x * x + y * y) ** 0.5
        return x / n, y / n

    d1, d2 = unit(bx - ax, by - ay), unit(cx - bx, cy - by)
    # The outer side is the one away from the other end: normals that point away from the chevron's inside.
    n1, n2 = (-d1[1], d1[0]), (-d2[1], d2[0])
    if n1[0] * (cx - ax) + n1[1] * (cy - ay) > 0:
        n1, n2 = (-n1[0], -n1[1]), (-n2[0], -n2[1])

    def at(px, py, n, k=1):
        return px + k * r * n[0], py + k * r * n[1]

    def sweep(u, v):  # SVG arc sweep-flag: 1 if turning from u towards v is clockwise on screen (y down)
        return 1 if u[0] * v[1] - u[1] * v[0] > 0 else 0

    # Inner corner: where the 2 inner offset lines meet.
    p1, p2 = at(ax, ay, n1, -1), at(bx, by, n2, -1)
    denom = d1[0] * d2[1] - d1[1] * d2[0]
    t = ((p2[0] - p1[0]) * d2[1] - (p2[1] - p1[1]) * d2[0]) / denom
    inner = (p1[0] + t * d1[0], p1[1] + t * d1[1])
    return [
        ("M", [at(ax, ay, n1)]),
        ("L", [at(bx, by, n1)]),
        ("A", [r, sweep(n1, n2), at(bx, by, n2)]),
        ("L", [at(cx, cy, n2)]),
        ("A", [r, sweep(n2, d2), at(cx, cy, n2, -1)]),
        ("L", [inner]),
        ("L", [at(ax, ay, n1, -1)]),
        ("A", [r, sweep((-n1[0], -n1[1]), (-d1[0], -d1[1])), at(ax, ay, n1)]),
    ]


def path_data(parts):
    def pt(p):
        return f"{p[0]:.2f},{p[1]:.2f}"
    out = []
    for cmd, args in parts:
        if cmd == "A":
            r, flag, end = args
            out.append(f"A{r:.2f},{r:.2f} 0 0 {flag} {pt(end)}")
        else:
            out.append(cmd + pt(args[0]))
    return " ".join(out) + " Z"


def layer_svg(points, width, hex_colour):
    """One chevron on the full 1024 canvas. The plate now fills the canvas, so plate units scale by 10.24."""
    k = CANVAS / PLATE
    d = path_data(outline([(x * k, y * k) for x, y in points], width * k))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" viewBox="0 0 {CANVAS} {CANVAS}">'
            f'<path d="{d}" fill="{hex_colour}"/></svg>\n')


def build():
    """{relative path: text} of the whole bundle."""
    light_stops, light = read_art(LIGHT)
    dark_stops, dark = read_art(DARK)
    if [c[:2] for c in light] != [c[:2] for c in dark]:
        sys.exit("the light and dark SVGs draw different chevrons: the layers can't be shared")
    files, layers = {}, []
    # Icon Composer lists layers front first.
    for name, (points, width, light_colour), (_, _, dark_colour) in reversed(list(zip(NAMES, light, dark))):
        files[f"Assets/{name}.svg"] = layer_svg(points, width, light_colour)
        layers.append({
            "name": name,
            "image-name": f"{name}.svg",
            "glass": True,
            "fill-specializations": [
                {"value": {"solid": colour(light_colour)}},
                {"appearance": "dark", "value": {"solid": colour(dark_colour)}},
            ],
            "position": {"scale": 1, "translation-in-points": [0, 0]},
        })
    manifest = {
        "fill-specializations": [
            {"value": gradient(light_stops)},
            {"appearance": "dark", "value": gradient(dark_stops)},
        ],
        "groups": [{
            "name": "Chevrons",
            "layers": layers,
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "specular": True,
            "translucency": {"enabled": False, "value": 0.5},
        }],
        "supported-platforms": {"squares": "shared"},
    }
    files["icon.json"] = json.dumps(manifest, indent=2) + "\n"
    return files


def main():
    files = build()
    stale = [p for p, text in files.items() if not (OUT / p).is_file() or (OUT / p).read_text() != text]
    extra = [str(p.relative_to(OUT)) for p in OUT.rglob("*") if p.is_file() and str(p.relative_to(OUT)) not in files] \
        if OUT.is_dir() else []
    if "--check" in sys.argv:
        if stale or extra:
            sys.exit(f"AppIcon.icon is out of date ({', '.join(stale + extra)}): run python3 app_icon.py")
        print("AppIcon.icon is up to date")
        return
    for p in extra:
        (OUT / p).unlink()
    for p, text in files.items():
        (OUT / p).parent.mkdir(parents=True, exist_ok=True)
        (OUT / p).write_text(text)
    print(f"wrote {OUT.relative_to(ROOT)} ({len(files)} files)")


if __name__ == "__main__":
    main()
