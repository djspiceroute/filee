"""Finish and polish: each app on the same demo folder, at the same window size, in Light and Dark. Measured: whether the
window follows Dark mode (luminance of the 2 screenshots), whether its controls carry Accessibility labels, whether its
UI is native AppKit or a cross-platform toolkit. Judged: a fixed rubric scored by AI reviewers from the screenshots,
reported apart from the measurements."""

from __future__ import annotations

import json
import re
import shutil
import struct
import time
import zlib
from pathlib import Path

from .common import WORK, Session, ax, front, screenshot, sh, write_json

DEMO = WORK / "polish" / "Studio Projects"
FRAME = (80, 80, 1280, 800)
TOOLKITS = {"Electron": ["Electron Framework.framework"], "Qt": ["QtCore.framework", "QtWidgets.framework"],
            "Flutter": ["FlutterMacOS.framework"], "Java": ["libjvm.dylib", "jre", "JavaVM.framework"],
            "Chromium (CEF)": ["Chromium Embedded Framework.framework"]}
RUBRIC = """You are reviewing the visual finish of a Mac file manager from 2 screenshots of its main window, showing the same
demo folder: {light} in Light mode and {dark} in Dark mode. Score each item from 1 (poor) to 10 (excellent):
clarity (can you tell at a glance where you are and what is selected), hierarchy (sidebar, toolbar, list and status
read in a sensible order), consistency (alignment, spacing, icon style and sizes agree), native_feel (looks like a
well-made modern macOS app), dark_mode (Dark mode is complete and readable), density (information per screen without
clutter). Judge only what the screenshots show. Reply with one JSON object and nothing else:
{{"clarity": n, "hierarchy": n, "consistency": n, "native_feel": n, "dark_mode": n, "density": n, "overall": n,
"best": "one sentence", "worst": "one sentence"}}"""


def png(w: int, h: int, rgb: tuple) -> bytes:
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def build_demo() -> Path:
    """Made-up project files, the same for every app (no real names)."""
    if DEMO.exists():
        shutil.rmtree(DEMO)
    for folder in ["Brand refresh", "Client invoices", "Photos - offsite", "Q3 board deck", "Website"]:
        (DEMO / folder).mkdir(parents=True)
    files = {"Roadmap 2027.md": b"# Roadmap\n", "Budget.csv": b"item,cost\nlaptop,1200\n", "Contract draft.pdf": b"%PDF-1.4\n",
             "Meeting notes.txt": b"notes\n", "build.sh": b"#!/bin/sh\n", "Archive.zip": b"PK\x05\x06" + bytes(18)}
    for name, data in files.items():
        (DEMO / name).write_bytes(data)
    for i, rgb in enumerate([(230, 120, 60), (60, 140, 220), (90, 180, 120)]):
        (DEMO / f"Moodboard {i + 1}.png").write_bytes(png(320, 200, rgb))
    return DEMO


def dark_mode() -> bool:
    return sh(["osascript", "-e", 'tell application "System Events" to tell appearance preferences to get dark mode']).stdout.strip() == "true"


def set_dark(on: bool):
    sh(["osascript", "-e", f'tell application "System Events" to tell appearance preferences to set dark mode to {str(on).lower()}'])
    time.sleep(2.5)


def toolkit(app: dict) -> str:
    c = Path(app["path"]) / "Contents"
    names = set()
    for sub in ["Frameworks", "MacOS", "PlugIns", "Resources"]:
        d = c / sub
        if d.exists():
            names |= {p.name for p in d.iterdir()}
    for kit, marks in TOOLKITS.items():
        if any(m in names for m in marks):
            return kit
    return "AppKit"


def judge(name: str, light: Path, dark: Path) -> dict | None:
    prompt = RUBRIC.format(light=light, dark=dark)
    if name == "claude" and shutil.which("claude"):
        cmd = ["claude", "-p", prompt + "\nRead both image files with your Read tool.", "--allowedTools", "Read"]
    elif name == "codex" and shutil.which("codex"):
        cmd = ["codex", "exec", "--sandbox", "read-only", "--skip-git-repo-check", "-i", str(light), "-i", str(dark), prompt]
    elif name == "gemini" and shutil.which("gemini"):
        cmd = ["gemini", "-p", prompt + f"\n@{light} @{dark}"]
    else:
        return None
    r = sh(cmd, timeout=420, cwd=str(light.parent))
    found = re.findall(r"\{[^{}]*\"overall\"[^{}]*\}", r.stdout)
    if not found:
        return {"error": (r.stderr or r.stdout)[-300:]}
    try:
        return json.loads(found[-1])
    except json.JSONDecodeError:
        return {"error": found[-1][:300]}


def run(apps: list[dict], evidence: Path, judges: list[str]) -> dict:
    demo = build_demo()
    was_dark = dark_mode()
    session = Session()
    out = {}
    try:
        for app in apps:
            print(f"🎨 {app['name']}")
            ev = evidence / app["slug"]
            shots, luma = {}, {}
            session.launch(app, demo)
            front(app)
            ax("frame", app["bundle"], *[str(v) for v in FRAME])
            time.sleep(1)
            audit = ax("audit", app["bundle"], timeout=90)
            for mode in ("light", "dark"):
                set_dark(mode == "dark")
                front(app)
                time.sleep(1)
                p = ev / f"{mode}.png"
                for _ in range(3):  # a window can be redrawing right after the switch
                    if screenshot(app, p):
                        break
                    front(app)
                    time.sleep(1.5)
                if p.exists():
                    shots[mode] = p
                    luma[mode] = ax("luma", str(p)).get("luma")
            session.close(app, [demo])
            follows = None
            if luma.get("light") is not None and luma.get("dark") is not None:
                follows = luma["light"] - luma["dark"] > 0.2
            controls = audit.get("controls") or 0
            labelled = round(100 * (controls - audit.get("unlabelled", 0)) / controls) if controls else None
            kit = toolkit(app)
            reviews = {}
            if len(shots) == 2:
                for j in judges:
                    r = judge(j, shots["light"], shots["dark"])
                    if r is not None:
                        reviews[j] = r
            overall = [r["overall"] for r in reviews.values() if isinstance(r.get("overall"), (int, float))]
            measured = [v for v in [100 if follows else 0 if follows is not None else None, labelled,
                                    100 if kit == "AppKit" else 0] if v is not None]
            record = {"screenshots": {k: str(v.relative_to(evidence)) for k, v in shots.items()}, "luma": luma,
                      "follows_dark_mode": follows, "audit": audit, "labelled_pct": labelled, "toolkit": kit,
                      "reviews": reviews, "review_mean": round(sum(overall) / len(overall), 1) if overall else None,
                      "measured_score": round(sum(measured) / len(measured)) if measured else None}
            parts = [record["measured_score"]] + ([record["review_mean"] * 10] if overall else [])
            parts = [p for p in parts if p is not None]
            record["score"] = round(sum(parts) / len(parts)) if parts else None
            write_json(ev / "polish.json", record)
            out[app["name"]] = record
    finally:
        set_dark(was_dark)
        session.cleanup()
    return {"judges": judges, "frame": FRAME, "apps": out}
