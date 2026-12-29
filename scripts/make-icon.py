#!/usr/bin/env python3
"""Writes the app icon, Glimt/AppIcon.icon (an Icon Composer document), and the README's picture of it.

Four photographs with an off-centre gap between them, and a glint of low light across all four.
The light is cut into the photographs as real shapes, so the system can light, tint and clear
each layer; shadows and highlights are the system's own. Needs Xcode 26 or later.

    scripts/make-icon.py
"""
import json, math, pathlib, shutil, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
ICON = ROOT / "Glimt/AppIcon.icon"

GAP_X, GAP_Y, GAP, RADIUS = 372, 628, 44, 34
SLOPE = 0.7  # how far the light's left edge moves sideways per point down
CORNER = (GAP_X + GAP / 2, GAP_Y - GAP / 2)  # that edge meets the upper right photograph here
LEFT = ((CORNER[0] + SLOPE * CORNER[1], 0), (CORNER[0] - SLOPE * (1024 - CORNER[1]), 1024))
RIGHT = ((930, 0), (610, 1024))


def photograph(x0, y0, x1, y1):
    r, points = RADIUS, []
    for cx, cy, start in ((x1 - r, y0 + r, -90), (x1 - r, y1 - r, 0), (x0 + r, y1 - r, 90), (x0 + r, y0 + r, 180)):
        for step in range(13):
            angle = math.radians(start + step * 7.5)
            points.append((cx + r * math.cos(angle), cy + r * math.sin(angle)))
    return points


def cut(polygon, edge, keep_right):
    """The part of a convex polygon on one side of a line drawn from top to bottom."""
    (x0, y0), (x1, y1) = edge
    side = lambda p: ((p[0] - x0) * (y1 - y0) - (p[1] - y0) * (x1 - x0)) * (1 if keep_right else -1)
    result = []
    for p, q in zip(polygon, polygon[1:] + polygon[:1]):
        a, b = side(p), side(q)
        if a >= 0:
            result.append(p)
        if a * b < 0:
            t = a / (a - b)
            result.append((p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])))
    return result


def path(polygon):
    area = abs(sum(p[0] * q[1] - q[0] * p[1] for p, q in zip(polygon, polygon[1:] + polygon[:1]))) / 2
    return "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in polygon) + "Z" if area > 300 else ""


def svg(paths):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
            f'<path d="{"".join(paths)}" fill="#fff"/></svg>\n')


def gradient(top, bottom):
    color = lambda h: "extended-srgb:" + ",".join(f"{int(h[i:i + 2], 16) / 255:.5f}" for i in (1, 3, 5)) + ",1.00000"
    return {"linear-gradient": [color(top), color(bottom)],
            "orientation": {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}}


def fills(light, dark, tinted=None):
    values = [{"value": gradient(*light)}, {"appearance": "dark", "value": gradient(*dark)}]
    return values + ([{"appearance": "tinted", "value": gradient(*tinted)}] if tinted else [])


def group(name, fill, shadow, translucency=None):
    return {
        "layers": [{"image-name": f"{name}.svg", "name": name, "glass": True, "fill-specializations": fill}],
        "shadow": {"kind": "neutral", "opacity": shadow},
        "specular": True,
        "translucency": {"enabled": translucency is not None, "value": translucency or 0.5},
    }


low, high = -80, 1104  # past the canvas, so the system's mask cuts the outer edges
photographs = [photograph(*box) for box in (
    (low, low, GAP_X - GAP / 2, GAP_Y - GAP / 2), (GAP_X + GAP / 2, low, high, GAP_Y - GAP / 2),
    (low, GAP_Y + GAP / 2, GAP_X - GAP / 2, high), (GAP_X + GAP / 2, GAP_Y + GAP / 2, high, high))]

shutil.rmtree(ICON, ignore_errors=True)
(ICON / "Assets").mkdir(parents=True)
(ICON / "Assets/light.svg").write_text(svg(path(cut(cut(p, LEFT, True), RIGHT, False)) for p in photographs))
(ICON / "Assets/photographs.svg").write_text(
    svg(path(cut(p, LEFT, False)) + path(cut(p, RIGHT, True)) for p in photographs))
document = {
    "fill-specializations": fills(("#242426", "#121213"), ("#161617", "#050506")),
    "groups": [
        group("light", fills(("#FFE45C", "#FFBF00"), ("#FFDE45", "#FFB300"), ("#FFFFFF", "#EDEDED")), 0.35),
        group("photographs", fills(("#5C5C5F", "#3F3F42"), ("#454548", "#2B2B2D"), ("#58585A", "#3C3C3E")), 0.15, 0.25),
    ],
    "supported-platforms": {"squares": ["macOS"]},
}
(ICON / "icon.json").write_text(json.dumps(document, indent=2) + "\n")

xcode = pathlib.Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip()).parent
subprocess.run([xcode / "Applications/Icon Composer.app/Contents/Executables/ictool", ICON, "--export-image",
                "--output-file", ROOT / "docs/images/icon.png", "--platform", "macOS", "--rendition", "Default",
                "--width", "256", "--height", "256", "--scale", "1"], check=True, stdout=subprocess.DEVNULL)
