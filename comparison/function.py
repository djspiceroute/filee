"""Functionality: the same copy jobs in every app, checked on disk afterwards.

Each job puts files on the general pasteboard (as Finder's Copy does), opens the app on an empty folder of a disk
image, presses the app's own Edit > Paste menu item through Accessibility, then waits for the files. The disk image
makes every copy cross-volume, so no app gets an APFS clone for free. Nothing outside WORK is written, and the
pasteboard is put back at the end.

Jobs: odd names, symlinks, permissions, dates and extended attributes; a name clash (does the app ask, or replace?);
5,000 small files; a 1 GB file; Undo of a paste."""

from __future__ import annotations

import hashlib
import os
import plistlib
import stat
import time
import unicodedata
from pathlib import Path

from .common import WORK, Session, ax, front, screenshot, sh, write_json

FUNC = WORK / "func"
SRC = FUNC / "src"
VOL = FUNC / "dest-volume"
IMAGE = FUNC / "dest.sparseimage"
SMALL = 5_000
BIG_MB = 1024
DISMISS = ["Stop", "Cancel", "Skip", "Abort", "Don't Replace", "Keep Both"]

CHECKS = [
    ("paste_works", "Pastes files copied in another app"),
    ("names", "Unusual names arrive unchanged (emoji, right to left, NFD, line break, 255 bytes)"),
    ("contents", "Contents arrive byte for byte"),
    ("symlinks", "Symbolic links stay links, broken ones too"),
    ("permissions", "Permissions are kept (an executable stays executable)"),
    ("dates", "Modification dates are kept (1970 and 2040)"),
    ("xattrs", "Tags and extended attributes are kept"),
    ("hidden", "Hidden files are copied"),
    ("clash_safe", "A name clash asks first or keeps both: nothing is replaced silently"),
    ("small_files", f"{SMALL:,} small files all arrive"),
    ("big_file", f"A {BIG_MB:,} MB file arrives intact"),
    ("undo", "Undo removes a paste"),
]


def odd_names() -> dict[str, bytes]:
    long = "Quarterly business review for the regional sales leadership team, with the pipeline forecast and hiring plan " * 3
    long_name = ""
    for ch in long:
        if len((long_name + ch + ".pdf").encode()) > 255:
            break
        long_name += ch
    return {
        long_name.rstrip() + ".pdf": b"%PDF-1.4\nlong name",
        "🦊 Fox - 👩🏽‍💻 pairing notes.md": "# notes ✓".encode(),
        "تقرير الربع الثالث.pdf": b"%PDF-1.4\nrtl",
        unicodedata.normalize("NFD", "Café résumé.txt"): b"NFD name",
        "first line\nsecond line.txt": b"newline in the name",
        "10:30 meeting.txt": b"colon",
        " leading and trailing space .txt": b"spaces",
        "empty.txt": b"",
        ".hidden-file": b"hidden",
        "notes.md": b"# original notes\n",
    }


def build_sources() -> dict:
    odd = SRC / "odd"
    if odd.exists():
        sh(["rm", "-rf", str(odd)])
    odd.mkdir(parents=True)
    for name, data in odd_names().items():
        (odd / name).write_bytes(data)
    tool = odd / "run-me.sh"
    tool.write_text("#!/bin/sh\necho hi\n", encoding="utf-8")
    os.chmod(tool, 0o755)
    os.utime(odd / "empty.txt", (1, 1))
    os.utime(odd / "notes.md", (2_222_222_222, 2_222_222_222))
    os.symlink("notes.md", odd / "link to notes")
    os.symlink("does-not-exist.txt", odd / "broken link")
    (odd / "sub folder").mkdir()
    (odd / "sub folder" / "inside.txt").write_bytes(b"inside")
    tags = plistlib.dumps(["Red\n6", "Project"], fmt=plistlib.FMT_BINARY)
    sh(["xattr", "-wx", "com.apple.metadata:_kMDItemUserTags", tags.hex(), str(odd / "notes.md")])
    sh(["xattr", "-w", "com.example.note", "kept?", str(odd / "notes.md")])
    small = SRC / "small-files"
    if not small.exists() or sum(1 for _ in small.iterdir()) != SMALL:
        sh(["rm", "-rf", str(small)])
        small.mkdir(parents=True)
        for i in range(SMALL):
            (small / f"small-{i:05d}.txt").write_bytes(os.urandom(1024))
    big = SRC / "big.bin"
    if not big.exists() or big.stat().st_size != BIG_MB * 1024 * 1024:
        with open(big, "wb") as f:
            for _ in range(BIG_MB):
                f.write(os.urandom(1024 * 1024))
    undo = SRC / "undo-me"
    undo.mkdir(exist_ok=True)
    for i in range(3):
        (undo / f"undo-{i}.txt").write_text(str(i), encoding="utf-8")
    return {"odd": odd, "small": small, "big": big, "undo": undo, "big_sha": sha(big)}


def sha(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def mount() -> Path:
    if not VOL.exists() or not os.path.ismount(VOL):
        if IMAGE.exists():
            IMAGE.unlink()
        VOL.mkdir(parents=True, exist_ok=True)
        sh(["hdiutil", "create", "-size", "4g", "-fs", "APFS", "-volname", "FileeCompare", "-type", "SPARSE", str(IMAGE)], timeout=120)
        r = sh(["hdiutil", "attach", str(IMAGE), "-mountpoint", str(VOL)], timeout=120)
        if r.returncode != 0:
            raise SystemExit(f"couldn't attach the disk image: {r.stderr}")
    return VOL


def unmount():
    sh(["hdiutil", "detach", str(VOL), "-force"], timeout=60)
    if IMAGE.exists():
        IMAGE.unlink()


def entries(root: Path) -> dict[bytes, os.stat_result]:
    out = {}
    for d, dirs, files in os.walk(os.fsencode(root)):
        for n in dirs + files:
            p = os.path.join(d, n)
            out[os.path.relpath(p, os.fsencode(root))] = os.lstat(p)
    return out


def wait_for(dest: Path, count: int, size: int | None, timeout: float) -> float | None:
    """Seconds until dest holds `count` entries (and `size` bytes, if given) and stops changing."""
    t0 = time.time()
    last = None
    while time.time() - t0 < timeout:
        e = entries(dest)
        total = sum(s.st_size for s in e.values() if stat.S_ISREG(s.st_mode))
        state = (len(e), total)
        if len(e) >= count and (size is None or total >= size):
            if state == last:
                return round(time.time() - t0 - 0.5, 2)
            last = state
            time.sleep(0.5)
            continue
        last = state
        time.sleep(0.2)
    return None


class Job:
    def __init__(self, app: dict, session: Session, dest_root: Path, evidence: Path):
        self.app, self.session, self.root, self.ev = app, session, dest_root, evidence

    def folder(self, name: str) -> Path:
        d = self.root / name
        sh(["rm", "-rf", str(d)])
        d.mkdir(parents=True)
        return d

    def paste(self, sources: list[Path], dest: Path) -> dict:
        ax("pbfiles", *[str(s) for s in sources])
        self.session.launch(self.app, dest)  # a running app shows the folder at the front
        time.sleep(1)
        front(self.app)
        time.sleep(0.5)
        r = ax("press", self.app["bundle"], "Edit", "Paste")
        return r

    def dialog(self, seconds: float = 6) -> dict | None:
        end = time.time() + seconds
        while time.time() < end:
            d = ax("dialog", self.app["bundle"]).get("dialogs") or []
            if d and any(x["buttons"] for x in d):
                return d[0]
            time.sleep(0.3)
        return None

    def dismiss(self, d: dict | None) -> str:
        if d:
            for b in DISMISS:
                if b.lower() in [x.lower() for x in d["buttons"]]:
                    ax("click", self.app["bundle"], b)
                    return b
        ax("key", self.app["bundle"], "escape")
        return "escape"


def compare_trees(src: Path, dst: Path) -> dict:
    s, d = entries(src), entries(dst)
    missing = [k for k in s if k not in d]
    def files(pred):
        return [k for k, st in s.items() if pred(st, k)]
    regular = files(lambda st, k: stat.S_ISREG(st.st_mode))
    links = files(lambda st, k: stat.S_ISLNK(st.st_mode))
    bad_content = [k for k in regular if k in d and (not stat.S_ISREG(d[k].st_mode)
                   or Path(os.fsdecode(os.path.join(os.fsencode(dst), k))).read_bytes()
                   != Path(os.fsdecode(os.path.join(os.fsencode(src), k))).read_bytes())]
    bad_links = [k for k in links if k not in d or not stat.S_ISLNK(d[k].st_mode)
                 or os.readlink(os.path.join(os.fsencode(dst), k)) != os.readlink(os.path.join(os.fsencode(src), k))]
    bad_mode = [k for k in regular if k in d and (s[k].st_mode & 0o777) != (d[k].st_mode & 0o777)]
    bad_dates = [k for k in regular if k in d and abs(s[k].st_mtime - d[k].st_mtime) > 2]
    def xattrs(p: Path) -> set[str]:
        return set(sh(["xattr", str(p)]).stdout.split("\n")) - {""}
    want = xattrs(src / "notes.md") - {"com.apple.provenance", "com.apple.quarantine"}
    got = xattrs(dst / "notes.md") if (dst / "notes.md").exists() else set()
    hidden = [k for k in s if os.path.basename(k).startswith(b".")]
    named = lambda ks: [os.fsdecode(k) for k in ks][:10]
    return {
        "names": (not missing, f"{len(s) - len(missing)} of {len(s)} entries arrived" + (f"; missing: {named(missing)}" if missing else "")),
        "contents": (bool(regular) and not bad_content and not missing, f"{sum(1 for k in regular if k in d) - len(bad_content)} of {len(regular)} files arrived identical"),
        "symlinks": (not bad_links, "links kept as links" if not bad_links else f"not kept as links: {named(bad_links)}"),
        "permissions": (not bad_mode, "modes identical" if not bad_mode else f"changed: {named(bad_mode)}"),
        "dates": (not bad_dates, "dates identical" if not bad_dates else f"changed: {named(bad_dates)}"),
        "xattrs": (want <= got, f"kept {sorted(want & got)}" + (f", lost {sorted(want - got)}" if want - got else "")),
        "hidden": (all(k in d for k in hidden), f"{sum(k in d for k in hidden)} of {len(hidden)} hidden files"),
    }


def run_app(app: dict, src: dict, session: Session, vol: Path, evidence: Path) -> dict:
    ev = evidence / app["slug"] / "function"
    ev.mkdir(parents=True, exist_ok=True)
    job = Job(app, session, vol / app["slug"], ev)
    res: dict[str, dict] = {}
    timings: dict[str, float | None] = {}

    def record(check: str, ok: bool | None, detail: str):
        res[check] = {"ok": ok, "detail": detail}

    # 1. Odd names and metadata.
    dest = job.folder("odd")
    r = job.paste([src["odd"]], dest)
    if not r.get("ok"):
        for k, _ in CHECKS:
            record(k, None, f"Edit > Paste couldn't be pressed: {r.get('error') or r}")
        session.close(app, [dest])
        return {"checks": res, "timings": timings}
    expected = len(entries(src["odd"])) + 1
    timings["odd_s"] = wait_for(dest, expected, None, 60)
    landed = dest / "odd"
    screenshot(app, ev / "after-paste.png")
    record("paste_works", landed.exists(), f"Edit > Paste pressed ({r.get('title')}); " +
           ("the folder arrived" if landed.exists() else "nothing arrived in 60 s"))
    if landed.exists():
        for k, (ok, detail) in compare_trees(src["odd"], landed).items():
            record(k, ok, detail)

    # 2. Name clash: the same folder again, into the same place. The destination's notes.md is changed first, so a
    # silent replace shows.
    if landed.exists():
        marker = b"# destination copy, must survive\n"
        (landed / "notes.md").write_bytes(marker)
        before = set(os.listdir(dest))
        job.paste([src["odd"]], dest)
        d = job.dialog()
        if d:
            screenshot(app, ev / "name-clash.png")
        pressed = job.dismiss(d) if d else None
        time.sleep(3)
        after = set(os.listdir(dest))
        replaced = (landed / "notes.md").exists() and (landed / "notes.md").read_bytes() != marker
        if d:
            record("clash_safe", not replaced, f"asked ({', '.join(d['buttons'])}); answered {pressed}" + ("; replaced anyway" if replaced else ""))
        else:
            if replaced:
                record("clash_safe", False, "replaced silently")
            elif after - before:
                record("clash_safe", True, "kept both without asking: " + ", ".join(sorted(after - before)))
            else:  # no dialog seen and nothing changed: the paste may not have run, so no verdict
                record("clash_safe", None, "no dialog seen and nothing changed")
                screenshot(app, ev / "name-clash.png")
        res["clash_safe"]["dialog"] = d

    # 3. Small files.
    dest = job.folder("small")
    job.paste([src["small"]], dest)
    timings["small_s"] = wait_for(dest, SMALL + 1, None, 300)
    n = len(list((dest / "small-files").iterdir())) if (dest / "small-files").exists() else 0
    record("small_files", n == SMALL, f"{n:,} of {SMALL:,} in {timings['small_s']} s")
    leftover = job.dialog(1)
    if leftover:
        job.dismiss(leftover)

    # 4. Big file.
    dest = job.folder("big")
    job.paste([src["big"]], dest)
    timings["big_s"] = wait_for(dest, 1, BIG_MB * 1024 * 1024, 300)
    # Some apps make the file at full size first and fill it after: check the contents until they match (60 s).
    ok = False
    for _ in range(30):
        if (dest / "big.bin").exists() and sha(dest / "big.bin") == src["big_sha"]:
            ok = True
            break
        time.sleep(2)
    record("big_file", ok, f"identical, {timings['big_s']} s" if ok else "missing or different")
    if timings["big_s"]:
        timings["big_mb_per_s"] = round(BIG_MB / max(timings["big_s"], 0.05))

    # 5. Undo.
    dest = job.folder("undo")
    job.paste([src["undo"]], dest)
    arrived = wait_for(dest, 4, None, 30) is not None
    time.sleep(1)
    u = ax("press", app["bundle"], "Edit", "Undo")
    time.sleep(5)
    leftover = job.dialog(1)
    if leftover:
        job.dismiss(leftover)
    gone = not (dest / "undo-me").exists()
    if not arrived:  # nothing to undo: no verdict
        record("undo", None, "the paste didn't arrive in 30 s")
    else:
        record("undo", gone and bool(u.get("ok") or u.get("title")), f"{u.get('title') or u.get('error')}; " +
               ("the pasted folder is gone" if gone else "the pasted folder is still there"))
    session.close(app, [vol / app["slug"] / x for x in ("odd", "small", "big", "undo")])
    return {"checks": res, "timings": timings}


def no_paste(r: dict):
    """When the first paste never arrives, the route (pasteboard, Edit > Paste) failed for that app, and the later jobs
    fail for the same reason: they say nothing about how the app copies. Every check is then no verdict."""
    first = r["checks"].get("paste_works")
    if first and first["ok"] is not True:
        for k, c in r["checks"].items():
            c["ok"] = None
            if k != "paste_works":
                c["detail"] = "not judged: the first paste never arrived"


def run(apps: list[dict], evidence: Path) -> dict:
    print("📁 building the copy fixtures (1 GB once)")
    src = build_sources()
    vol = mount()
    saved = FUNC / "pasteboard.plist"
    ax("pbsave", str(saved))
    session = Session()
    out = {}
    try:
        for app in apps:
            print(f"📋 {app['name']}")
            try:
                r = run_app(app, src, session, vol, evidence)
            except Exception as e:  # one app's failure doesn't stop the others
                r = {"checks": {}, "timings": {}, "error": repr(e)}
            no_paste(r)
            tested = [c for c in r["checks"].values() if c["ok"] is not None]
            r["score"] = round(100 * sum(1 for c in tested if c["ok"]) / len(tested)) if tested else None
            write_json(evidence / app["slug"] / "function.json", r)
            out[app["name"]] = r
    finally:
        ax("pbrestore", str(saved))
        session.cleanup()
        unmount()
    return {"checks": [{"id": k, "label": l} for k, l in CHECKS], "apps": out}
