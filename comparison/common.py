"""Shared parts of compare.py: the apps, the Accessibility helper, the evidence folder."""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
WORK = Path(tempfile.gettempdir()) / "filee-compare"
FILEE_ID = "com.nicolasdeville.filee"

# Name, then where each app installs: direct download, Mac App Store and Setapp. The first that exists wins.
KNOWN_APPS = [
    ("Filee", ["/Applications/Filee.app"]),
    ("Finder", ["/System/Library/CoreServices/Finder.app"]),
    ("Path Finder", ["/Applications/Path Finder.app", "/Applications/Setapp/Path Finder.app"]),
    ("ForkLift", ["/Applications/ForkLift.app", "/Applications/Setapp/ForkLift.app"]),
    ("Commander One", ["/Applications/Commander One.app", "/Applications/Commander One - file manager.app",
                       "/Applications/Commander One PRO.app", "/Applications/Setapp/Commander One.app"]),
    ("DCommander", ["/Applications/DCommander.app", "/Applications/Setapp/DCommander.app"]),
    ("Marta", ["/Applications/Marta.app"]),
    ("QSpace", ["/Applications/QSpace Pro.app", "/Applications/QSpace.app", "/Applications/Setapp/QSpace Pro.app"]),
]


def sh(cmd: list[str], timeout: float = 120, **kw) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, **kw)
    except subprocess.TimeoutExpired as e:
        return subprocess.CompletedProcess(cmd, 124, e.stdout or "", e.stderr or "timeout")
    except FileNotFoundError:
        return subprocess.CompletedProcess(cmd, 127, "", f"{cmd[0]}: not found")


def slug(name: str) -> str:
    return name.lower().replace(" ", "-")


def candidates_for(name: str, known: list[str]) -> list[str]:
    """The known paths, then any app in /Applications, /Applications/Setapp or ~/Applications whose name starts with
    the app's (a Setapp or App Store install can be named "QSpace Pro" or "Commander One - file manager")."""
    found = []
    for d in [Path("/Applications"), Path("/Applications/Setapp"), Path.home() / "Applications"]:
        if d.exists():
            found += sorted(str(p) for p in d.glob("*.app") if p.name.lower().startswith(name.lower()))
    return known + [f for f in found if f not in known]


def app_info(name: str, candidates: list[str]) -> dict | None:
    for c in candidates_for(name, candidates):
        path = Path(c)
        if (path / "Contents/Info.plist").exists():
            with open(path / "Contents/Info.plist", "rb") as f:
                info = plistlib.load(f)
            size_kb = int(sh(["du", "-sk", str(path)]).stdout.split()[0] or 0)
            return {"name": name, "slug": slug(name), "path": str(path), "bundle": info["CFBundleIdentifier"],
                    "version": info.get("CFBundleShortVersionString", ""), "executable": info.get("CFBundleExecutable", ""),
                    "size_mb": round(size_kb / 1024, 1), "setapp": "/Setapp/" in str(path),
                    "app_store": (path / "Contents/_MASReceipt").exists()}
    return None


def find_apps(only: list[str] | None = None) -> tuple[list[dict], list[str]]:
    """The installed apps, and the names of the known ones that aren't installed."""
    found, missing = [], []
    for name, candidates in KNOWN_APPS:
        if only and slug(name) not in only and name not in only:
            continue
        info = app_info(name, candidates)
        (found.append(info) if info else missing.append(name))
    return found, missing


_probe: Path | None = None


def axprobe() -> Path:
    """The Accessibility helper, compiled once into WORK (again when its source changes)."""
    global _probe
    if _probe:
        return _probe
    WORK.mkdir(parents=True, exist_ok=True)
    src = HERE / "axprobe.swift"
    binary = WORK / "axprobe"
    stamp = WORK / "axprobe.src"
    if not (binary.exists() and stamp.exists() and stamp.read_text(encoding="utf-8") == src.read_text(encoding="utf-8")):
        print("🛠  compiling axprobe")
        r = sh(["swiftc", "-O", str(src), "-o", str(binary)], timeout=600)
        if r.returncode != 0:
            raise SystemExit(f"axprobe didn't compile:\n{r.stderr}")
        shutil.copy(src, stamp)
    _probe = binary
    return binary


def ax(*args: str, timeout: float = 30) -> dict:
    r = sh([str(axprobe()), *args], timeout=timeout)
    try:
        return json.loads(r.stdout.strip().splitlines()[-1])
    except (json.JSONDecodeError, IndexError):
        return {"ok": False, "error": (r.stderr or r.stdout or "no output").strip()[:300]}


def running(app: dict) -> bool:
    return sh(["pgrep", "-f", f"{app['path']}/Contents/MacOS/"]).returncode == 0


def pid_of(app: dict) -> int | None:
    r = sh(["pgrep", "-f", f"{app['path']}/Contents/MacOS/"])
    pids = [int(p) for p in r.stdout.split()]
    return min(pids) if pids else None


def quit_app(app: dict):
    if app["name"] == "Finder":
        return
    sh(["osascript", "-e", f'tell application id "{app["bundle"]}" to quit'], timeout=20)
    for _ in range(100):
        if not running(app):
            return
        time.sleep(0.1)
    sh(["pkill", "-f", f"{app['path']}/Contents/MacOS/"])
    time.sleep(1)


def ensure_setapp(apps: list[dict]):
    """Setapp's apps hang at launch until Setapp's daemon answers their license check (see benchmark.py)."""
    setapp = Path("/Applications/Setapp/Setapp.app")
    if setapp.exists() and any(a["setapp"] for a in apps):
        sh(["/usr/bin/open", "-g", "-a", str(setapp)])
        time.sleep(3)


class Session:
    """Opens each app on a folder the same way: Filee with a clean FILEE_HOME, ForkLift without its saved windows."""

    def __init__(self):
        self.homes: list[Path] = []

    def open(self, app: dict, folder: Path, fresh: bool = False) -> list[str]:
        cmd = ["/usr/bin/open", "-a", app["path"]]
        if app["bundle"] == FILEE_ID and (fresh or not running(app)):
            home = Path(tempfile.mkdtemp(prefix="filee-compare-home-"))
            self.homes.append(home)
            cmd += ["-n", "--env", f"FILEE_HOME={home}"]
        if app["bundle"].startswith("com.binarynights.forklift") and not running(app):
            sh(["defaults", "delete", app["bundle"], "Windows"])
        return cmd + [str(folder)]

    def launch(self, app: dict, folder: Path, wait: float = 4.0) -> int | None:
        sh(self.open(app, folder), timeout=30)
        for _ in range(int(wait * 10)):
            time.sleep(0.1)
            if ax("windows", app["bundle"]).get("windows"):
                break
        time.sleep(1)
        return pid_of(app)

    def close(self, app: dict, folders: list[Path]):
        """Quits the app; Finder keeps running, so only the windows of these folders close."""
        if app["name"] == "Finder":
            names = ", ".join(f'"{f.name}"' for f in folders)
            sh(["osascript", "-e", f'tell application "Finder" to close (every window whose name is in {{{names}}})'])
            return
        quit_app(app)

    def cleanup(self):
        for h in self.homes:
            shutil.rmtree(h, ignore_errors=True)


def front(app: dict):
    sh(["osascript", "-e", f'tell application id "{app["bundle"]}" to activate'], timeout=10)
    time.sleep(0.5)


def screenshot(app: dict, dest: Path) -> bool:
    """The app's frontmost window, without its shadow."""
    wins = ax("windows", app["bundle"]).get("windows") or []
    if not wins:
        return False
    dest.parent.mkdir(parents=True, exist_ok=True)
    wid = max(wins, key=lambda w: w["w"] * w["h"])["id"]
    return sh(["screencapture", "-x", "-o", "-l", str(wid), str(dest)]).returncode == 0 and dest.exists()


def write_json(path: Path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def machine() -> dict:
    return {"chip": sh(["sysctl", "-n", "machdep.cpu.brand_string"]).stdout.strip(),
            "macos": sh(["sw_vers", "-productVersion"]).stdout.strip(),
            "memory_gb": round(int(sh(["sysctl", "-n", "hw.memsize"]).stdout.strip() or 0) / 1024 ** 3)}


def env_ok() -> list[str]:
    """What's missing for a run: Accessibility access, the Swift compiler."""
    problems = []
    if not shutil.which("swiftc"):
        problems.append("swiftc isn't installed (xcode-select --install)")
    elif not ax("trusted").get("trusted"):
        problems.append("the app that runs this script needs Accessibility access (System Settings > Privacy & Security)")
    return problems


def tmpdir() -> Path:
    WORK.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(dir=WORK))


os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
