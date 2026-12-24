"""End-to-end QA for Filee: drives build/Filee.app with scripted steps on fixture folders.

The app runs with its own config home (FILEE_HOME) and fixture folders in $TMPDIR/filee-qa, so real
folders are never written to. Each suite writes report.json and screenshots to its out folder.

    python3 qa.py                  # all suites
    python3 qa.py --only ops       # 1 suite
    python3 qa.py --list           # suite names
"""

import argparse
import hashlib
import json
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import threading
import time
import unicodedata
import zipfile
import zlib
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent
APP = ROOT / "build/Filee.app/Contents/MacOS/Filee"
BASE = Path(os.environ.get("TMPDIR", "/tmp")) / "filee-qa"
YYMMDD = datetime.now().strftime("%y%m%d")
# Time budgets (budgetMs) are tuned on a developer Mac. FILEE_QA_PERF_SCALE multiplies them for a slower machine: CI sets 2
# (GitHub's shared Mac runners, December 2026: the 36-item open took 150-170 ms against 150, the 50,000-file open 800-920 ms
# against 1,000, and the numbers vary run to run). A real 2x slowdown still fails there. Memory limits never scale.
PERF_SCALE = float(os.environ.get("FILEE_QA_PERF_SCALE") or 1)


def budget(ms: float) -> float:
    return ms * PERF_SCALE


def png_bytes(w: int, h: int, rgb: tuple) -> bytes:
    """A small valid PNG, so Quick Look and thumbnails have real images."""
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def build_fixtures(base: Path) -> dict:
    """Fresh fixture folders for 1 suite."""
    if base.exists():
        shutil.rmtree(base)
    a, b, big = base / "A", base / "B", base / "big"
    for d in (a / "sub" / "deeper", b, big):
        d.mkdir(parents=True, exist_ok=True)
    (a / "alpha.txt").write_text("alpha", encoding="utf-8")
    (a / "beta.md").write_text("# beta", encoding="utf-8")
    (a / "260320-roadmap.pptx").write_bytes(b"pptx")
    (a / "notes for the world summit ai in amsterdam with a deliberately very long file name.md").write_text("x", encoding="utf-8")
    (a / ".hidden").write_text("h", encoding="utf-8")
    (a / "sub" / "inner.txt").write_text("inner", encoding="utf-8")
    (a / "sub" / "deeper" / "deep.txt").write_text("deep", encoding="utf-8")
    # Differentiates base-1000 ("1.5 MB") from base-2 ("1.4 MB") display with no rounding-boundary
    # ambiguity either way (see FileeCore's testFormatSizeBase1000).
    (b / "sized.bin").write_bytes(b"\0" * 1_500_000)
    for i, color in enumerate([(231, 76, 60), (11, 107, 203), (47, 138, 58)], start=1):
        (a / f"IMG0{i}.png").write_bytes(png_bytes(64, 48, color))
    pics = base / "pics"
    pics.mkdir(parents=True, exist_ok=True)
    for i in range(5):
        (pics / f"photo-{i}.png").write_bytes(png_bytes(120, 80, (40 * i, 100, 200 - 30 * i)))
    for i in range(10000):
        (big / f"file-{i:05d}.txt").write_text("", encoding="utf-8")
    # A volume's logo (volumeIcons), and the same SVG as a folder's icon file, which the sidebar leaves alone.
    logo = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><circle cx="32" cy="32" r="28" fill="#e2231a"/></svg>'
    (base / "Branded").mkdir(exist_ok=True)
    (base / "Branded" / ".filee-icon.svg").write_text(logo, encoding="utf-8")
    (base / "volume-logo.svg").write_text(logo, encoding="utf-8")
    build_zip_fixtures(base / "zips")
    return {"A": str(a), "B": str(b), "big": str(big), "pics": str(pics), "branded": str(base / "Branded"),
            "volumeLogo": str(base / "volume-logo.svg"), "zips": str(base / "zips")}


def build_zip_fixtures(z: Path):
    """Malicious and awkward zips for the zip suite (SPEC 5.3), written with zipfile so nothing is ever extracted here."""
    import zipfile
    z.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(z / "fine.zip", "w") as f:
        f.writestr("fine/readme.txt", "fine")
        f.writestr("fine/second.txt", "second")
        f.writestr("fine/x.zip/folder.txt", "a folder named x.zip")
    with zipfile.ZipFile(z / "many.zip", "w") as f:
        for i in range(900):
            f.writestr(f"file-{i:03d}." + ("txt", "pdf", "png")[i % 3], f"file {i}")
    # A zip inside a zip, and a link kept as a link rather than an entry written through it.
    import io
    nested = io.BytesIO()
    with zipfile.ZipFile(nested, "w") as f:
        f.writestr("nested.txt", "inside the inner zip")
    with zipfile.ZipFile(z / "nested.zip", "w") as f:
        f.writestr("inner.zip", nested.getvalue())
    with zipfile.ZipFile(z / "links-only.zip", "w") as f:
        link = zipfile.ZipInfo("outside")
        link.create_system = 3
        link.external_attr = 0o120755 << 16
        f.writestr(link, str(z.parent / "A"))
        f.writestr("safe.txt", "safe")
    with zipfile.ZipFile(z / "quarantine.zip", "w") as f:
        locked = zipfile.ZipInfo("download.txt")
        locked.create_system = 3
        locked.external_attr = 0o100444 << 16
        f.writestr(locked, "downloaded file")
    if sys.platform == "darwin":
        # Python has no os.setxattr on macOS.
        subprocess.run(["/usr/bin/xattr", "-w", "com.apple.quarantine", "0083;abcdef01;Filee QA;ARCHIVE-QA", str(z / "quarantine.zip")], check=True)
    for name, entry, text in (("changed.zip", "old.txt", "old"), ("changed-new.zip", "new.txt", "new contents")):
        with zipfile.ZipFile(z / name, "w") as f:
            f.writestr(entry, text)
    with zipfile.ZipFile(z / "traversal.zip", "w") as f:
        f.writestr("ok.txt", "ok")
        f.writestr(zipfile.ZipInfo("../../evil.txt"), "pwned")
    with zipfile.ZipFile(z / "link-escape.zip", "w") as f:
        link = zipfile.ZipInfo("docs")
        link.create_system = 3
        link.external_attr = (0o120755 << 16)
        f.writestr(link, str(z.parent))
        f.writestr("docs/evil.txt", "pwned")
    with zipfile.ZipFile(z / "secret.zip", "w") as f:
        f.writestr("secret.txt", "scrambled")
    # zipfile can't encrypt: set the "encrypted" bit in both headers. Filee hands it to Archive Utility (not under QA).
    data = bytearray((z / "secret.zip").read_bytes())
    for at in (6, data.rfind(b"PK\x01\x02") + 8):
        data[at] |= 0x1
    (z / "secret.zip").write_bytes(bytes(data))
    # A non-recursive zip bomb in miniature: 2 directory records share 1 entry's data.
    with zipfile.ZipFile(z / "bomb.zip", "w", zipfile.ZIP_DEFLATED) as f:
        f.writestr("zeros-1.bin", b"\0" * 100_000)
    data = bytearray((z / "bomb.zip").read_bytes())
    cd, eocd = data.rfind(b"PK\x01\x02"), data.rfind(b"PK\x05\x06")
    record = bytearray(data[cd:eocd])
    record[46:57] = b"zeros-2.bin"
    out = data[:eocd] + record + data[eocd:]
    end = len(out) - 22
    out[end + 8:end + 12] = (2).to_bytes(2, "little") * 2
    out[end + 12:end + 16] = (eocd - cd + len(record)).to_bytes(4, "little")
    (z / "bomb.zip").write_bytes(bytes(out))


def write_home(home: Path, fx: dict):
    """Config home for QA: new tabs open in the fixtures, jumps point to them, 1 test action."""
    home.mkdir(parents=True, exist_ok=True)
    settings = {"newTabPath": fx["A"], "jumps": {"k": fx["A"], "a": fx["B"]},
                "favourites": [{"name": "A", "path": fx["A"]}, {"name": "B", "path": fx["B"]}],
                "volumeIcons": {"Philips": fx["volumeLogo"]}, "terminalApp": "iTerm"}
    (home / "settings.json").write_text(json.dumps(settings, indent=2), encoding="utf-8")
    actions = [
        {"name": "Mark done", "command": ["/usr/bin/touch", "{path}.done"], "extensions": ["txt", "md"], "mode": "background", "key": "ctrl+cmd+m"},
        # An external program that takes the path as an argument (decision 48).
        {"name": "Back up", "command": ["/bin/cp", "{path}", "{path}.bak"], "extensions": ["png", "jpg"], "mode": "background"},
    ]
    (home / "actions.json").write_text(json.dumps(actions, indent=2), encoding="utf-8")
    state = {"panes": [{"tabs": [{"path": fx["A"]}], "activeTab": 0}, {"tabs": [{"path": fx["B"]}], "activeTab": 0}],
             "dualPane": True, "activePane": 0, "frame": "{{80, 80}, {1400, 900}}"}
    (home / "state.json").write_text(json.dumps(state), encoding="utf-8")


def system_is_dark() -> bool:
    """macOS appearance: the first theme switch goes to the other one."""
    r = subprocess.run(["defaults", "read", "-g", "AppleInterfaceStyle"], capture_output=True, text=True)
    return r.stdout.strip() == "Dark"


def preview_suite(fx: dict) -> list:
    """The preview follows Filee's theme, not the Mac's: made while AppKit draws in the other theme, and switched after."""
    steps = [
        {"op": "navigate", "pane": 0, "path": fx["A"]},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
    ]
    for theme, other in (("light", "dark"), ("dark", "light")):
        steps += [
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "previewRemake"},
            {"op": "wait", "ms": 1200},
            {"op": "expect", "label": f"the preview in {theme} on a {other} Mac: its details are readable",
             "preview": True, "previewContains": ["IMG01.png", "Size:"], "previewContrast": 7.0},
            {"op": "screenshot", "name": f"preview-{theme}-on-{other}-mac"},
            {"op": "theme", "theme": other, "quiet": True},
            {"op": "expect", "label": f"and after a switch to {other}", "previewContrast": 7.0},
        ]
    if not fx.get("D"):
        return steps
    # The details (item 16): label and value rows, technical ones folded. Dates and sizes (item 12): the same words in the
    # list, the preview, Get Info and the status bar.
    three = datetime.fromtimestamp(os.stat(fx["D"] + "/budget.bin").st_mtime).strftime("%Y-%m-%d %H:%M")

    def info(label: str, *want: str) -> list:
        return [{"op": "command", "id": "info"}, {"op": "wait", "ms": 400}, {"op": "expect", "label": label, "infoContains": list(want)}]

    steps += [
        {"op": "navigate", "pane": 0, "path": fx["D"]},
        {"op": "select", "pane": 0, "names": ["budget.bin"]},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "rows line up, technical details folded", "previewAligned": True, "previewTechnical": False,
         "previewContains": ["budget.bin", "Kind: ", "Size: 1.43 MB", "Modified: 3 days ago", "Where: "],
         "previewLacks": ["Type ID", "Inode", "Permissions", three]},
        {"op": "expect", "label": "the list says the same", "cellText": {"budget.bin": {"size": "1.43 MB", "modified": "3 days ago"}}},
        {"op": "expect", "label": "and the status bar", "statusBar": "1.43 MB"},
        *info("and Get Info, with the exact time after it", "Size\t1.43 MB\n", f"Modified\t3 days ago ({three})\n"),
        {"op": "shots", "name": "preview-01-rows"},
        {"op": "screenshot", "target": "info", "name": "preview-02-info"},
        {"op": "previewFold", "label": "a click on Technical details"},
        {"op": "expect", "label": "the technical rows open under it, lined up", "previewAligned": True, "previewTechnical": True,
         "previewContains": ["Type ID: ", "Permissions: -rw-r--r-- (644)", f"Modified at: {three}:", "Inode: "]},
        {"op": "shots", "name": "preview-03-technical"},
        {"op": "select", "pane": 0, "names": ["poster with a long name that needs more than 1 line in the preview.png"]},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "they stay open for the next file; an image has its dimensions, an old date is a date",
         "previewAligned": True, "previewTechnical": True,
         "previewContains": ["Dimensions: 64 × 48 px", "Modified: 2025-03-04 10:20", "Type ID: public.png"]},
        {"op": "expect", "label": "the list has the same date", "cellText": {
            "poster with a long name that needs more than 1 line in the preview.png": {"modified": "2025-03-04 10:20"}}},
        {"op": "shots", "name": "preview-04-image"},
        {"op": "command", "id": "togglePreviewTechnical"},
        {"op": "expect", "label": "the command folds them (the command palette, or a key of your own)", "previewTechnical": False,
         "previewAligned": True, "previewLacks": ["Type ID"]},
        {"op": "select", "pane": 0, "names": ["budget.bin"]},
        {"op": "settings", "set": {"sizeThreeDigits": False}},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "Sizes: always 3 digits, off: the short form in every place", "previewContains": ["Size: 1.4 MB"],
         "statusBar": "1.4 MB", "cellText": {"budget.bin": {"size": "1.4 MB"}}},
        *info("Get Info too", "Size\t1.4 MB\n"),
        {"op": "settings", "set": {"sizeThreeDigits": True}},
    ]
    return steps


def build_preview_fixtures(base: Path) -> str:
    """Folder D for the preview suite: a file changed 3 days ago and an image from 2025, so both kinds of date show."""
    d = base / "D"
    d.mkdir(parents=True, exist_ok=True)
    bin_, png = d / "budget.bin", d / "poster with a long name that needs more than 1 line in the preview.png"
    bin_.write_bytes(b"\0" * 1_500_000)
    png.write_bytes(png_bytes(64, 48, (11, 107, 203)))
    noon = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0) - timedelta(days=3)
    for f, when in ((bin_, noon), (png, datetime(2025, 3, 4, 10, 20))):
        f.chmod(0o644)
        os.utime(f, (when.timestamp(), when.timestamp()))
    return str(d)


def build_details_fixtures(base: Path) -> str:
    """Folder E for the details suite: 2 text files to change, a link and a folder."""
    e = base / "E"
    (e / "Plans").mkdir(parents=True, exist_ok=True)
    for name in ("report.txt", "second.txt"):
        (e / name).write_text(name, encoding="utf-8")
        (e / name).chmod(0o644)
    (e / "link.txt").symlink_to(e / "report.txt")
    return str(e)


def details_suite(fx: dict) -> list:
    """The preview's details change the file (item 18, SPEC 5.5): Finder tags, the comment, the app that opens its type and
    its permissions, each with Undo, by mouse and from the command palette. The default app is kept in memory and the
    comment written without Finder, so a run changes nothing on this Mac but its own files."""
    E = fx.get("E", "")
    report, second = E + "/report.txt", E + "/second.txt"

    def pick(*names: str) -> list:
        return [{"op": "select", "pane": 0, "names": list(names)}, {"op": "wait", "ms": 700}]

    def undo(label: str, **want) -> list:
        return [{"op": "toastAction", "label": f"Undo on the message: {label}"}, {"op": "wait", "ms": 500},
                {"op": "fileIs", "path": report, "label": f"undone: {label}", **want}]

    return [
        {"op": "navigate", "pane": 0, "path": E},
        *pick("report.txt"),
        {"op": "bar", "id": "togglePreview"},
        {"op": "wait", "ms": 1000},
        {"op": "expect", "label": "nothing set yet: the rows say what a click adds", "previewAligned": True,
         "previewContains": ["Opens with: ", "Tags: Add tags", "Comment: "]},
        {"op": "shots", "name": "details-01-empty"},

        # Tags.
        {"op": "detailMenu", "row": "Tags", "has": ["New Tag…"], "lacks": ["Remove All Tags"], "checked": [],
         "shot": "details-02-tags-menu", "label": "Tags ▾: Finder's tags, none checked"},
        {"op": "command", "id": "editTags"},
        {"op": "detailMenu", "row": "Tags", "pick": "New Tag…", "label": "Tags ▾ > New Tag…"},
        {"op": "ask", "title": "New Tag", "initial": "", "text": "Client work", "shot": "details-03-new-tag", "press": "Add Tag",
         "label": "a tag typed by name"},
        {"op": "fileIs", "path": report, "tags": ["Client work"], "label": "the file has the tag"},
        {"op": "detailMenu", "row": "Tags", "checked": ["Client work"], "has": ["Remove All Tags"], "pick": "Red",
         "label": "it is checked in the menu; Red picked too"},
        {"op": "fileIs", "path": report, "tags": ["Client work", "Red"], "label": "both tags are on the file"},
        {"op": "expect", "label": "and in the preview, lined up", "previewContains": ["Client work", "Red"], "previewAligned": True},
        *undo("the 2nd tag", tags=["Client work"]),
        {"op": "command", "id": "redo"},
        {"op": "fileIs", "path": report, "tags": ["Client work", "Red"], "label": "Redo tags it again"},
        {"op": "detailMenu", "row": "Tags", "checked": ["Red", "Client work"], "pick": "Client work", "label": "a checked tag, clicked"},
        {"op": "fileIs", "path": report, "tags": ["Red"], "label": "comes off"},

        # The comment.
        {"op": "comment", "text": "Sent to the client on Monday", "end": "return", "label": "a comment typed, saved with ↩"},
        {"op": "fileIs", "path": report, "comment": "Sent to the client on Monday", "tags": ["Red"], "label": "the file has it"},
        {"op": "comment", "text": "not this", "end": "escape", "label": "Esc while typing"},
        {"op": "fileIs", "path": report, "comment": "Sent to the client on Monday", "label": "keeps the old comment"},
        {"op": "expect", "label": "and shows it", "previewContains": ["Comment: Sent to the client on Monday"], "previewLacks": ["not this"]},
        {"op": "comment", "text": "A longer comment that needs more than 1 line in the preview, to check that the rows below make room for it",
         "end": "stay", "label": "a long comment, still typing"},
        {"op": "expect", "label": "the rows make room while it's typed", "previewAligned": True},
        {"op": "shots", "name": "details-04-typing"},
        *pick("second.txt"),
        {"op": "fileIs", "path": report, "comment": "A longer comment that needs more than 1 line in the preview, to check that "
         "the rows below make room for it", "label": "another file selected: saved to the file it was typed for"},
        {"op": "fileIs", "path": second, "comment": "", "label": "never to the new one"},
        {"op": "expect", "label": "the new file shows its own details", "previewContains": ["second.txt", "Tags: Add tags"],
         "previewLacks": ["A longer comment", "Red"]},
        *pick("report.txt"),
        *undo("the comment", comment="Sent to the client on Monday"),
        {"op": "comment", "text": "Undone at once", "end": "return", "undoNow": True, "label": "a comment saved, ⌘Z before Finder is done"},
        {"op": "fileIs", "path": report, "comment": "Sent to the client on Monday", "tags": ["Red"],
         "label": "takes the comment back, not the step before it"},

        # The default app: another one of the apps this Mac has for .txt.
        {"op": "detailMenu", "row": "Opens with", "has": ["Open all .txt files with", "Other…"], "pickOtherApp": True,
         "shot": "details-05-apps-menu", "label": "Opens with ▾: the apps for .txt, another one picked"},
        {"op": "opensWith", "picked": True, "label": "the preview says the new app"},
        *pick("second.txt"),
        {"op": "opensWith", "picked": True, "label": "for every .txt file"},
        {"op": "toastAction", "label": "Undo on the message: the default app"},
        {"op": "wait", "ms": 700},
        {"op": "opensWith", "picked": False, "label": "undone: the old app is back"},
        *pick("report.txt"),

        # Permissions, under Technical details.
        {"op": "command", "id": "editPermissions"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "Change Permissions… opens the technical details", "previewTechnical": True, "previewAligned": True,
         "previewContains": ["Permissions: -rw-r--r-- (644)"]},
        {"op": "detailMenu", "row": "Permissions", "has": ["Owner: Read & Write", "Group: Read only", "Everyone: Read only"],
         "pick": "Everyone: Read only > No access", "shot": "details-06-permissions-menu", "label": "Permissions ▾ > Everyone > No access"},
        {"op": "fileIs", "path": report, "mode": "640", "label": "the file's mode changed"},
        {"op": "expect", "label": "the row says so", "previewContains": ["(640)"]},
        *undo("the permissions", mode="644"),
        {"op": "detailMenu", "row": "Permissions", "pick": "Runs as a Program", "label": "Permissions ▾ > Runs as a Program"},
        {"op": "fileIs", "path": report, "mode": "755", "label": "x is set where it can be read"},
        *undo("x", mode="644"),
        {"op": "shots", "name": "details-07-filled"},
        *audited("the changeable rows", names=["Tags", "Comment", "Opens with", "Permissions"]),

        # What can't change says so by not looking like a button.
        *pick("link.txt"),
        {"op": "detailMenu", "row": "Tags", "none": True, "label": "a link: its tags aren't changed here"},
        {"op": "detailMenu", "row": "Permissions", "none": True, "label": "nor its permissions"},
        *pick("report.txt", "second.txt"),
        {"op": "detailMenu", "row": "Tags", "none": True, "label": "several files: nothing to click"},
        *pick("Plans"),
        {"op": "detailMenu", "row": "Opens with", "none": True, "label": "a folder has no app"},
        {"op": "detailMenu", "row": "Tags", "pick": "Blue", "label": "but tags"},
        {"op": "fileIs", "path": E + "/Plans", "tags": ["Blue"], "label": "the folder is tagged"},
    ]


def write_templates(home: Path):
    """The person's own templates for the newfiles suite: 2 that share a name, an old one, a folder and an invisible file."""
    t = home / "templates"
    (t / "Project kit" / "Notes").mkdir(parents=True, exist_ok=True)
    (t / "Invoice.csv").write_text("item,price\n", encoding="utf-8")
    (t / "Letter.md").write_text("Dear", encoding="utf-8")
    (t / "Letter.txt").write_text("Dear,", encoding="utf-8")
    (t / ".DS_Store").write_bytes(b"")
    old = datetime(2020, 1, 1).timestamp()
    os.utime(t / "Invoice.csv", (old, old))


def newfiles_suite(fx: dict) -> list:
    """The New menu (item 19, SPEC 5.5), from File, the empty area's right-click and the top bar: a blank PowerPoint file, the
    person's own templates by name, Other… with any extension."""
    A = fx["A"]
    kinds = ["Folder", "Text File", "Word Document", "Excel Spreadsheet", "PowerPoint Presentation"]
    own = ["Invoice", "Letter.md", "Letter.txt", "Project kit"]
    every = [*kinds, *own, "Other…", "Open Templates Folder"]
    done = {"op": "key", "keys": "escape"}   # leaves the new item's name as it is
    clear = {"op": "select", "pane": 0, "names": []}

    def other(name: str) -> list:
        return [clear, {"op": "newMenu", "pick": "Other…", "label": f"File > New > Other…: {name}"},
                {"op": "ask", "title": "New File", "initial": "untitled.txt", "text": name, "press": "Create", "label": f"{name}, Create"}]

    return [
        {"op": "navigate", "pane": 0, "path": A},
        clear,
        {"op": "newMenu", "has": every, "lacks": [".DS_Store", "Letter"], "label": "File > New: the kinds, the templates by name, Other…"},
        {"op": "contextPick", "empty": True, "has": every, "pick": "PowerPoint Presentation", "label": "right-click > New > PowerPoint Presentation"},
        done,
        {"op": "fileIs", "path": A + "/New Presentation.pptx", "startsWith": "PK", "newerThan": 60, "label": "a real, blank .pptx"},
        {"op": "menuShot", "name": "newfiles-01-menu", "menu": "empty"},
        clear,
        {"op": "barMenu", "id": "newMenu", "pick": "Invoice", "label": "top bar New ▾ > Invoice"},
        done,
        {"op": "fileIs", "path": A + "/Invoice.csv", "startsWith": "item,price", "newerThan": 60, "label": "a copy of the template, dated now"},
        clear,
        {"op": "barMenu", "id": "newMenu", "pick": "Invoice", "label": "the same again"},
        done,
        {"op": "expect", "label": "gets the next free name", "exists": [A + "/Invoice.csv", A + "/Invoice 2.csv"]},
        {"op": "command", "id": "undo"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "Undo takes the 2nd away", "exists": A + "/Invoice.csv", "missing": A + "/Invoice 2.csv"},
        clear,
        {"op": "newMenu", "pick": "Project kit", "label": "a template folder"},
        done,
        {"op": "expect", "label": "comes with what's in it", "exists": A + "/Project kit/Notes"},

        clear,
        {"op": "newMenu", "pick": "Other…"},
        {"op": "ask", "title": "New File", "initial": "untitled.txt", "shot": "newfiles-02-other", "press": "Cancel", "label": "Other…, cancelled"},
        {"op": "expect", "label": "makes nothing", "missing": A + "/untitled.txt"},
        *other("script.py"),
        {"op": "fileIs", "path": A + "/script.py", "bytes": 0, "label": "an empty .py file"},
        {"op": "expect", "label": "selected", "selected": ["script.py"]},
        *other("Budget.xlsx"),
        {"op": "fileIs", "path": A + "/Budget.xlsx", "startsWith": "PK", "label": "an Office name gets a real blank document"},
        *other("memo.rtf"),
        {"op": "fileIs", "path": A + "/memo.rtf", "startsWith": "{\\rtf1", "label": "a valid .rtf"},
        *other("alpha.txt"),
        {"op": "fileIs", "path": A + "/alpha.txt", "startsWith": "alpha", "label": "a name that is taken: the old file is untouched"},
        *other("a/b.txt"),
        {"op": "expect", "label": "a “/” is refused in words", "statusContains": "can't have a “/”", "missing": A + "/a"},
        {"op": "command", "id": "templatesFolder"},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "Open Templates Folder: in a tab, 4 templates", "visible": 4},
        {"op": "shots", "name": "newfiles-03-templates-folder"},
    ]


def hide_suite(fx: dict) -> list:
    """Hide File and Show File (item 20, SPEC 5.5): the file's own invisible flag, by right-click and File menu, with Undo;
    Copy Name in Copy As."""
    A = fx["A"]
    alpha, beta = A + "/alpha.txt", A + "/beta.md"
    return [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "contextPick", "has": ["Hide File", "Copy Name"], "lacks": ["Show File"], "pick": "Copy Name", "label": "right-click > Copy As > Copy Name"},
        {"op": "expect", "label": "the name is on the clipboard", "clipboard": "alpha.txt"},
        {"op": "menuShot", "name": "hide-01-menu", "menu": "selection"},
        {"op": "contextPick", "pick": "Hide File", "label": "right-click > Hide File"},
        {"op": "fileIs", "path": alpha, "hidden": True, "label": "its invisible flag is set"},
        {"op": "expect", "label": "it leaves the list, 7 stay, the next file is selected; Undo is offered", "visible": 7, "statusContains": "Hid “alpha.txt”",
         "toastAction": "Undo", "exists": alpha},
        {"op": "shots", "name": "hide-02-hidden"},
        {"op": "toastAction", "label": "Undo on the message"},
        {"op": "wait", "ms": 400},
        {"op": "fileIs", "path": alpha, "hidden": False, "label": "undone"},
        {"op": "expect", "label": "back in the list", "visible": 8},

        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
        {"op": "menu", "path": ["File", "Hide 2 Items"], "enabled": True, "press": True, "label": "File > Hide 2 Items"},
        {"op": "fileIs", "path": beta, "hidden": True, "label": "both are hidden"},
        {"op": "command", "id": "toggleHidden"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "with invisible files shown they're back, dimmed", "visible": 9},
        {"op": "shots", "name": "hide-03-invisible-shown"},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "contextPick", "has": ["Show File"], "lacks": ["Hide File"], "pick": "Show File", "label": "right-click > Show File on a hidden one"},
        {"op": "fileIs", "path": alpha, "hidden": False, "label": "the flag is gone"},
        {"op": "select", "pane": 0, "names": ["sub"]},
        {"op": "contextPick", "has": ["Hide Folder"], "label": "a folder: Hide Folder"},
        {"op": "select", "pane": 0, "names": [".hidden"]},
        {"op": "contextPick", "greyed": "Show File", "tip": "starts with a dot", "label": "a dot name: greyed, and its tooltip says why"},
        {"op": "menu", "path": ["File", "Hide File"], "enabled": False, "label": "File > Hide File greyed for it too"},
    ]


def design_suite(fx: dict) -> list:
    """The design rules (SPEC 3): every label at a shared text size, motion by kind and none under Reduce motion, each main
    view drawn in light and dark. design_test.py checks the code for numbers typed by hand."""
    A, B = fx["A"], fx["B"]
    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "reduceMotion", "value": False},
        {"op": "design", "label": "the window's labels are at the shared sizes, motion takes its kind's time", "motion": True},
        {"op": "reduceMotion", "value": True},
        {"op": "design", "label": "no motion under Reduce motion", "motion": False},
        {"op": "reduceMotion"},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "command", "id": "info"},
        {"op": "wait", "ms": 400},
        {"op": "design", "label": "with Get Info open too"},
    ]
    for theme in ("light", "dark"):
        steps += [
            {"op": "theme", "theme": theme, "quiet": True},
            *[s for view in ("List", "Columns", "Thumbnails") for s in (
                {"op": "command", "id": f"view{view}"},
                {"op": "wait", "ms": 400},
                {"op": "design", "label": f"{view.lower()} view, {theme}"},
                {"op": "screenshot", "name": f"design-{view.lower()}-{theme}"})],
            {"op": "command", "id": "viewList"},
            {"op": "palette", "screenshot": f"design-palette-{theme}", "shortcutsFit": True, "label": f"the command palette, {theme}"},
        ]
    return steps


def panels_suite(fx: dict) -> list:
    """The sidebar and the preview slide (item 24), and a narrow window folds the sidebar to a strip (item 32)."""
    A, B = fx["A"], fx["B"]
    wide, narrow = [{"op": "window", "width": w, "height": 900} for w in (1000, 860)]
    return [
        {"op": "demoVolumes", "volumes": [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True}]},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "reduceMotion", "value": False},

        {"op": "slide", "command": "toggleSidebar", "label": "the sidebar slides shut"},
        {"op": "expect", "label": "and is hidden after", "sidebarShape": "hidden", "sidebarSaved": False},
        {"op": "slide", "command": "toggleSidebar", "label": "it slides open"},
        {"op": "expect", "label": "whole again", "sidebarShape": "open", "sidebarSaved": True},
        {"op": "slide", "command": "toggleSidebar", "label": "shut again"},
        {"op": "slide", "command": "toggleSidebar", "label": "open, with a picture on the way", "shot": "panels-01-sidebar-half-way"},
        {"op": "slide", "command": "toggleSidebar", "again": 60, "label": "a 2nd click half way turns it round"},
        {"op": "expect", "label": "open, as it was", "sidebarShape": "open"},
        {"op": "slide", "command": "togglePreview", "label": "the preview slides open"},
        {"op": "expect", "label": "the preview is there", "preview": True},
        {"op": "slide", "command": "togglePreview", "again": 60, "label": "the preview turns round too"},
        {"op": "slide", "command": "togglePreview", "label": "and slides shut"},
        {"op": "expect", "label": "the preview is gone", "preview": False},
        {"op": "slide", "command": "togglePreview", "label": "open, with a picture on the way", "shot": "panels-02-preview-half-way"},
        {"op": "slide", "command": "togglePreview", "label": "and shut"},
        {"op": "reduceMotion", "value": True},
        {"op": "slide", "command": "toggleSidebar", "moves": False, "label": "Reduce motion: shut at once"},
        {"op": "slide", "command": "toggleSidebar", "moves": False, "label": "Reduce motion: open at once"},
        {"op": "slide", "command": "togglePreview", "moves": False, "label": "Reduce motion: the preview at once"},
        {"op": "slide", "command": "togglePreview", "moves": False, "label": "and gone at once"},
        {"op": "reduceMotion", "value": False},
        # 10,000 files in both panes: as smooth, and the columns end as wide as the whole folder asks for.
        *[{"op": "navigate", "pane": p, "path": fx["big"]} for p in (1, 0)],
        {"op": "wait", "ms": 1500},
        *[{"op": "slide", "command": c, "label": f"10,000 files in both panes: {what} slides, {2 * k + way - 2}"}
          for k in (1, 2, 3) for c, what in (("toggleSidebar", "the sidebar"), ("togglePreview", "the preview")) for way in (1, 2)],
        {"op": "columnFit", "label": "the columns are as wide as measured again"},
        *[s for a, b in ((0.35, 0.65), (0.65, 0.3)) for s in (
            {"op": "dividerDrag", "from": a, "to": b, "label": f"the line between the panes dragged from {a} to {b}"},
            {"op": "columnFit", "label": "and the columns fit there"})],
        # What a list holds changes: the next change of width counts the rows there are now.
        *[{"op": "navigate", "pane": p, "path": f} for p, f in ((1, B), (0, A))],
        {"op": "dragDivider", "fraction": 0.7},
        {"op": "columnFit", "label": "in small folders, resized"},
        *[s for text, what in (("alpha", "filtered"), ("", "the filter gone")) for s in (
            {"op": "filterField", "text": text},
            {"op": "wait", "ms": 200},
            {"op": "dragDivider", "fraction": 0.65 if text else 0.7},
            {"op": "columnFit", "label": f"{what}, then resized"})],
        {"op": "command", "id": "zoomIn"},
        {"op": "dragDivider", "fraction": 0.65},
        {"op": "columnFit", "label": "larger text, then resized"},
        {"op": "command", "id": "zoomReset"},
        {"op": "dragDivider", "fraction": 0.5},
        {"op": "columnFit", "label": "the usual text, then resized"},
        {"op": "reduceMotion"},

        wide,
        {"op": "expect", "label": "1,000 pt wide: the whole sidebar", "sidebarShape": "open"},
        narrow,
        {"op": "expect", "label": "860 pt wide: a strip, both panes keep 400 pt, the choice stays saved",
         "sidebarShape": "strip", "sidebarSaved": True, "paneAtLeast": 400},
        *[s for theme in ("light", "dark") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "a11y", "label": f"the strip's button has a name and reads, {theme}", "names": ["Show Sidebar"]})],
        {"op": "barLayout", "label": "the top bar at 860 pt: nothing cut, the rest in »"},
        {"op": "shots", "name": "panels-03-narrow"},
        {"op": "windowShot", "name": "panels-03-narrow-window"},
        {"op": "strip", "press": True, "label": "a click on the strip's button"},
        {"op": "expect", "label": "opens the sidebar in the narrow window", "sidebarShape": "open"},
        {"op": "shots", "name": "panels-04-narrow-open"},
        {"op": "bar", "id": "toggleSidebar", "label": "the top bar's Sidebar button"},
        {"op": "expect", "label": "folds it again: still the person's sidebar", "sidebarShape": "strip", "sidebarSaved": True},
        {"op": "command", "id": "focusFavourites"},
        {"op": "expect", "label": "Go to Favourites opens it", "sidebarShape": "open"},
        {"op": "key", "keys": "cmd+b"},
        wide,
        {"op": "expect", "label": "a wider window brings it back", "sidebarShape": "open"},
        narrow,
        {"op": "strip", "has": ["Show Sidebar", "Hide Sidebar"], "pick": "Hide Sidebar", "label": "right-click the strip > Hide Sidebar"},
        {"op": "expect", "label": "no strip, and that is saved", "sidebarShape": "hidden", "sidebarSaved": False},
        wide,
        {"op": "expect", "label": "a wider window leaves it hidden", "sidebarShape": "hidden", "sidebarSaved": False},
        {"op": "command", "id": "toggleSidebar"},
        {"op": "reduceMotion", "value": False},
        {"op": "expect", "label": "shown again", "sidebarShape": "open", "sidebarSaved": True},
        narrow,
        {"op": "settingsShow", "pane": "sidebar"},
        {"op": "settingsSet", "key": "sidebarVisible", "value": False},
        {"op": "expect", "label": "Settings > Show sidebar, off in a narrow window: hidden, not folded", "sidebarShape": "hidden", "sidebarSaved": False},
        {"op": "settingsSet", "key": "sidebarVisible", "value": True},
        {"op": "expect", "label": "and on: its strip", "sidebarShape": "strip", "sidebarSaved": True},
        {"op": "reduceMotion"},
        {"op": "window", "width": 1400, "height": 900},
    ]


def textsize_suite(fx: dict) -> list:
    """Settings' 2 text size sliders: live, fast, the size really drawn, the reader's place, and names first at large sizes."""
    A, B, big = fx["A"], fx["B"], fx["big"]
    def look(page): return [{"op": "settingsShow", "pane": page}, {"op": "wait", "ms": 300}]
    def drag(to, label, id="fontSize", **k): return {"op": "textDrag", "id": id, "to": to, "label": label, **k}
    def shots(name): return [{"op": "wait", "ms": 200}, {"op": "shots", "name": name}]
    def both(p, q): return [{"op": "navigate", "pane": 0, "path": p}, {"op": "navigate", "pane": 1, "path": q}, {"op": "wait", "ms": 600}]
    side = "sidebarFontSize"
    def named(at, cut): return {"op": "thumbNames", "label": f"names at {at}: whole, or with … and the extension", "cut": cut}
    return [
        {"op": "demoVolumes", "volumes": [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True}]},
        *both(A, B),
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        *look("look"),
        {"op": "textSize", "list": 14, "label": "14", "checkLabel": True, "knob": 14, "icon": 18, "heading": 11, "shown": ["name", "size", "modified", "kind"]},
        # Live, at every whole size, both ends.
        drag(28, "14 to 28, live"),
        {"op": "textSize", "list": 28, "file": 28, "label": "28", "checkLabel": True, "shown": ["name", "size"], "nameAtLeast": 320, "icon": 36, "heading": 22},
        {"op": "expect", "label": "28: sizes whole", "sizesWhole": True},
        *shots("textsize-list-28"),
        drag(9, "28 to 9, live"),
        {"op": "textSize", "list": 9, "file": 9, "label": "9", "checkLabel": True, "shown": ["name", "size", "modified", "kind"], "heading": 11},
        *shots("textsize-list-09"),
        drag(14, "back to 14"),
        {"op": "textSize", "list": 14, "icon": 18, "heading": 11, "shown": ["name", "size", "modified", "kind"]},
        *shots("textsize-list-14"),
        # A long name and 1 jump from 14 to 28 (bug 63): the sizes stay whole.
        *both(fx.get("names", A), fx.get("names", A)),
        {"op": "settingsSet", "key": "fontSize", "value": 28}, {"op": "wait", "ms": 300},
        {"op": "textSize", "list": 28, "label": "28", "shown": ["name", "size"]},
        *shots("textsize-jump-28"),
        {"op": "settingsSet", "key": "fontSize", "value": 14}, {"op": "wait", "ms": 300},
        {"op": "textSize", "list": 14, "label": "14"},
        *both(A, B),
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        # A zoom: Settings shows the size drawn, and the slider ends the zoom.
        {"op": "key", "keys": "cmd+="},
        {"op": "textSize", "list": 15, "zoom": 1, "label": "15", "checkLabel": True, "knob": 15, "file": 14},
        {"op": "key", "keys": "cmd+-"}, {"op": "key", "keys": "cmd+-"},
        {"op": "textSize", "list": 13, "zoom": -1, "label": "13", "checkLabel": True, "knob": 13},
        drag(17, "13 to 17 while zoomed out"),
        {"op": "textSize", "list": 17, "zoom": 0, "label": "17", "checkLabel": True, "file": 17},
        *[{"op": "key", "keys": "cmd+="} for _ in range(8)],
        {"op": "textSize", "list": 36, "zoom": 8, "label": "36", "checkLabel": True, "knob": 28},
        {"op": "key", "keys": "cmd+0"},
        {"op": "textSize", "list": 17, "zoom": 0, "label": "17", "checkLabel": True, "knob": 17},
        drag(14, "back to 14"),
        # 10,000 files in both panes: fast, and the reader keeps their place.
        *both(big, big),
        {"op": "select", "pane": 0, "names": ["file-05000.txt"]},
        {"op": "textPlace", "pane": 1, "row": 3000},
        {"op": "wait", "ms": 500},
        drag(20, "10,000 files: 14 to 20", maxMs=100),
        drag(10, "10,000 files: 20 to 10", maxMs=100),
        drag(28, "10,000 files: as fast as a mouse", fast=True),
        drag(14, "10,000 files: and back, fast", fast=True),
        {"op": "textPlace", "label": "zoom keeps the place", "keys": ["cmd+=", "cmd+=", "cmd+-", "cmd+-", "cmd+-", "cmd+0"]},
        {"op": "menu", "path": ["View", "Group By", "Kind"], "press": True, "label": "groups"},
        {"op": "wait", "ms": 400},
        drag(18, "10,000 files in groups"),
        drag(14, "10,000 files in groups, back"),
        {"op": "menu", "path": ["View", "Group By", "None"], "press": True, "label": "no groups"},
        # The sidebar.
        *look("sidebar"),
        drag(24, "sidebar: 14 to 24", id=side, maxMs=100),
        {"op": "textSize", "list": 14, "sidebar": 24, "whole": ["Macintosh HD", "WORKSPACES", "FAVOURITES", "LOCATIONS"]},
        *shots("textsize-sidebar-24"),
        drag(10, "sidebar: 24 to 10", id=side, maxMs=100),
        *shots("textsize-sidebar-10"),
        drag(14, "sidebar: back to 14", id=side),
        {"op": "textSize", "sidebar": 14, "whole": ["Macintosh HD", "412 GB"]},
        # Columns and Thumbnails.
        *both(A, B),
        *look("look"),
        *[s for view in ("Columns", "Thumbnails") for s in (
            *(both(fx.get("names", A), A) if view == "Thumbnails" else []),
            {"op": "command", "id": "view" + view}, {"op": "key", "keys": "tab"}, {"op": "command", "id": "view" + view}, {"op": "wait", "ms": 500},
            *([named(14, 2)] if view == "Thumbnails" else []),
            drag(28, f"{view}: 14 to 28"), *([named(28, 8)] if view == "Thumbnails" else []), *shots(f"textsize-{view}-28"),
            drag(9, f"{view}: 28 to 9"), *([named(9, 1)] if view == "Thumbnails" else []), *shots(f"textsize-{view}-09"), drag(14, f"{view}: back to 14"))],
        # The smallest thumbnails, and the largest text on them.
        *[{"op": "key", "keys": "cmd+-"} for _ in range(4)], {"op": "wait", "ms": 300}, named("14, small thumbnails", 4),
        *shots("textsize-names-small"), {"op": "key", "keys": "cmd+0"},
        {"op": "command", "id": "viewList"}, {"op": "key", "keys": "tab"}, {"op": "command", "id": "viewList"},
        # A name being typed while the size changes: the text stays, its field follows the name, ↩ renames.
        *[s for view, old, new in (("List", "alpha.txt", "one.txt"), ("Columns", "one.txt", "two.txt"), ("Thumbnails", "two.txt", "alpha.txt")) for s in (
            {"op": "navigate", "pane": 0, "path": A}, {"op": "command", "id": "view" + view}, {"op": "wait", "ms": 400},
            {"op": "select", "pane": 0, "names": [old]},
            {"op": "inlineRename", "name": new, "hold": True, "reload": False, "label": f"{view}: a name typed"},
            {"op": "key", "keys": "cmd+="}, {"op": "key", "keys": "cmd+="}, {"op": "wait", "ms": 200},
            {"op": "renameField", "text": new, "label": f"{view}: ⌘+ keeps the typed name in place"},
            {"op": "settingsSet", "key": "fontSize", "value": 22}, {"op": "wait", "ms": 200},
            {"op": "renameField", "text": new, "label": f"{view}: the slider too"},
            {"op": "settingsSet", "key": "fontSize", "value": 14}, {"op": "wait", "ms": 200},
            {"op": "inlineRename", "start": False, "name": new, "label": f"{view}: ↩"},
            {"op": "expect", "label": f"{view}: renamed", "exists": A + "/" + new, "missing": A + "/" + old})],
        {"op": "command", "id": "viewList"},
        # A mistake in settings.json: the sliders change nothing, the zoom neither, and the file stays as it is.
        {"op": "key", "keys": "cmd+="},
        {"op": "settingsFile", "do": "break"},
        {"op": "settingsSet", "key": "fontSize", "value": 22}, {"op": "settingsSet", "key": side, "value": 20},
        {"op": "textSize", "list": 15, "zoom": 1, "file": 14, "sidebar": 14, "knob": 15, "label": "15", "checkLabel": True},
        {"op": "settingsFile", "do": "same", "label": "a settings.json with a mistake is never written over"},
        {"op": "settingsFile", "do": "fix"},
        {"op": "settingsSet", "key": "fontSize", "value": 14},
        {"op": "textSize", "list": 14, "zoom": 0, "file": 14, "sidebar": 14},
        # Columns: the open folder stays marked while the size changes.
        {"op": "command", "id": "viewColumns"}, {"op": "wait", "ms": 300}, {"op": "select", "pane": 0, "names": ["sub"]}, {"op": "key", "keys": "right"},
        {"op": "expect", "label": "→ into the folder", "columnsSelected": [["sub"], ["deeper"], []]},
        {"op": "key", "keys": "cmd+="}, drag(24, "columns with a folder open"), {"op": "touch", "path": A + "/new.txt"}, {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "the open folder stays marked, after a new file too", "columnsSelected": [["sub"], ["deeper"], []]},
        drag(14, "columns: back to 14"), {"op": "command", "id": "viewList"},
        # The interface font you picked stays when the sidebar's size changes.
        {"op": "settings", "set": {"uiFontName": "Menlo-Regular"}}, {"op": "wait", "ms": 600},
        *look("sidebar"), drag(20, "sidebar in another font", id=side), {"op": "textSize", "sidebar": 20, "sidebarFont": "Menlo-Regular"},
        {"op": "settings", "set": {"uiFontName": "Lato"}}, {"op": "wait", "ms": 600},
        drag(14, "sidebar: back to 14 again", id=side),
    ]


def glass_suite(fx: dict) -> list:
    """The glass sidebar (item 73): only the sidebar, solid under Reduce transparency, its memory. The windowShot pictures are
    macOS's own, over a white, a black, a striped and a picture-like window: they need an unlocked screen, so this suite runs on a Mac."""
    A, B = fx["A"], fx["B"]
    return [
        {"op": "demoVolumes", "volumes": [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True}]},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "glass", "on": True, "reduceTransparency": False, "isGlass": True, "label": "the sidebar takes the glass"},
        {"op": "wait", "ms": 2500},
        {"op": "expect", "label": "memory under 125 MB with the glass sidebar", "memoryBelowMB": 125},
        {"op": "glass", "reduceTransparency": True, "isGlass": False, "label": "Reduce transparency: solid, at once"},
        {"op": "windowShot", "name": "glass-00-solid"},
        {"op": "glass", "reduceTransparency": False, "isGlass": True, "label": "and glass again"},
        *[s for theme in ("light", "dark") for behind in ("white", "black", "stripes", "picture") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "glass", "behind": behind, "isGlass": True, "label": f"glass over {behind}, {theme}"},
            {"op": "windowShot", "name": f"glass-{theme}-{behind}"})],
        *[s for theme in ("light", "dark") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "glass", "behind": "white", "appActive": False, "isGlass": True, "label": f"another app in front: solid, {theme}"},
            {"op": "windowShot", "name": f"glass-{theme}-white-behind"},
            {"op": "glass", "behind": "white", "appActive": True, "isGlass": True, "label": f"Filee in front: glass again, {theme}"})],
        # Settings > Look: the switch, and the slider's 5 notches, live in both themes.
        *[s for n, dark, light in ((1, .50, .55), (2, .62, .70), (4, .87, .92), (5, .97, .98), (3, .75, .85)) for s in (
            {"op": "settingsSet", "key": "glassStrength", "value": n},
            {"op": "theme", "theme": "dark", "quiet": True},
            {"op": "glass", "behind": "white", "isGlass": True, "veil": dark, "label": f"Glass strength {n}, dark"},
            *([{"op": "windowShot", "name": f"glass-dark-white-notch{n}"}] if n == 1 else []),
            {"op": "theme", "theme": "light", "quiet": True},
            {"op": "glass", "behind": "black", "isGlass": True, "veil": light, "label": f"Glass strength {n}, light"},
            *([{"op": "windowShot", "name": f"glass-light-black-notch{n}"}] if n == 1 else []))],
        # The slider under a hand, 1 theme each: every step reaches the screen at once, is a colour of its own, and stays once
        # Settings is closed. No theme change in between: that draws everything again and hid a sidebar left behind.
        *[s for theme, behind in (("light", "black"), ("dark", "white")) for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "glass", "behind": behind, "isGlass": True, "label": f"the slider, {theme} over {behind}"},
            {"op": "settingsShow", "pane": "look"},
            {"op": "windowShot", "name": f"slider-{theme}-3", "sidebar": {}},
            *[u for n, last in ((2, 3), (1, 2), (3, 1), (4, 3), (5, 4)) for u in (
                {"op": "glassSlider", "to": n, "label": f"{last} to {n}, {theme}"},
                {"op": "windowShot", "name": f"slider-{theme}-{n}", "sidebar": {"apart": f"slider-{theme}-{last}", "by": 3}, "label": f"strength {n} looks different, {theme}"})],
            {"op": "glassSlider", "to": 1, "close": True, "label": f"5 to 1, then Settings closes, {theme}"},
            {"op": "windowShot", "name": f"slider-{theme}-closed", "sidebar": {"same": f"slider-{theme}-1"}, "label": f"and it stays, {theme}"},
            {"op": "pointer", "sidebar": "Macintosh HD"},
            {"op": "windowShot", "name": f"slider-{theme}-hover"},
            {"op": "pointer"},
            {"op": "settingsShow", "pane": "look"},
            {"op": "glassSlider", "to": 3, "label": f"back to Standard, {theme}"})],
        {"op": "settingsControls", "want": {"glassSidebar": True, "glassStrength": 3}, "hidden": {"glassStrength": False}, "glassNote": "",
         "spoken": {"glassStrength": ["Glass strength", "Standard"]}, "label": "the slider shows, with a name and a value for VoiceOver"},
        # Settings closed (QA drops its window at once) and opened again: new controls, the same answers.
        {"op": "settingsShow", "pane": "look"},
        {"op": "settingsReopen", "label": "Settings dropped and opened again on Look"},
        {"op": "settingsControls", "want": {"glassSidebar": True, "glassStrength": 3}, "hidden": {"glassStrength": False}, "glassNote": "", "label": "the slider is there again"},
        {"op": "settingsSet", "key": "glassSidebar", "value": False},
        {"op": "glass", "isGlass": False, "label": "Glass sidebar off: solid, and the window opaque"},
        {"op": "settingsControls", "want": {"glassSidebar": False}, "hidden": {"glassStrength": True}, "glassNote": "", "label": "no slider while it's off"},
        {"op": "settingsReopen", "label": "dropped and opened again, with the glass off"},
        {"op": "settingsControls", "want": {"glassSidebar": False}, "hidden": {"glassStrength": True}, "glassNote": "", "label": "still no slider"},
        {"op": "settingsSet", "key": "glassSidebar", "value": True},
        {"op": "glass", "isGlass": True, "label": "on: glass again"},
        {"op": "glass", "reduceTransparency": True, "isGlass": False, "label": "Reduce transparency with the switch on"},
        {"op": "settingsControls", "want": {"glassSidebar": True}, "hidden": {"glassStrength": True}, "glassNote": "Reduce transparency",
         "label": "no slider, and 1 line says why"},
        {"op": "settingsReopen", "label": "dropped and opened again, while macOS keeps it solid"},
        {"op": "settingsControls", "want": {"glassSidebar": True}, "hidden": {"glassStrength": True}, "glassNote": "Reduce transparency", "label": "the line says it again"},
        {"op": "glass", "reduceTransparency": False, "isGlass": True, "label": "and without it"},
        {"op": "command", "id": "toggleSidebar"},
        {"op": "expect", "label": "hidden", "sidebarShape": "hidden"},
        {"op": "windowShot", "name": "glass-hidden"},
        {"op": "command", "id": "toggleSidebar"},
        {"op": "glass", "isGlass": True, "label": "nothing behind but the desktop"},
        {"op": "wait", "ms": 3000},
        {"op": "expect", "label": "memory under 125 MB after both themes", "memoryBelowMB": 125},
        {"op": "glass", "on": False, "isGlass": False, "label": "solid again"},
    ]


def a11y_suite(fx: dict) -> list:
    """Accessibility (SPEC 3.11, issue #77): in each view, sheet and panel, light and dark, every control has a name, every
    row says name, kind, size and date, every button takes the keyboard and shows its focus ring, and all text reads at
    4.5:1. The audit walks what VoiceOver reads, in the app itself; it can't hear VoiceOver. Pictures: a11y-<n>-<theme>.png."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    CL, CR, pics = fx.get("CL", A), fx.get("CR", B), fx["pics"]
    locked = Path(A).parent / "a11y locked.bin"
    if not locked.exists():
        locked.write_bytes(b"0" * 1000)
        locked.chmod(0)

    def both(n: str, what: str, target: str = "", **more) -> list:
        """The audit and a picture in each theme. "target" is what is drawn: the window without it."""
        shot = {"target": target} if target else {}
        return [s for theme in ("dark", "light") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "a11y", "label": f"{what}, {theme}", **more},
            {"op": "screenshot", "name": f"a11y-{n}-{theme}", **shot})]

    steps = [
        # Made-up drives and accounts: the pictures show no real ones.
        {"op": "demoVolumes", "volumes": [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True},
                                          {"name": "Backup", "free": "1.2 TB"}]},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        *both("01-list", "the list, 2 panes", atLeast={"file rows": 8, "buttons": 8, "texts": 30},
              names=["Files", "Sidebar", "Folder contents"]),
        {"op": "command", "id": "viewColumns"},
        *both("02-columns", "columns", atLeast={"file rows": 8}),
        {"op": "command", "id": "viewThumbnails"},
        {"op": "wait", "ms": 500},
        *both("03-thumbnails", "thumbnails", atLeast={"tiles": 4}),
        {"op": "command", "id": "viewSizes"},
        {"op": "waitSizeWalk"},
        *both("04-sizes", "the Size Browser", atLeast={"file rows": 4}, names=["Files by size"]),
        {"op": "command", "id": "viewList"},
        {"op": "command", "id": "togglePreview"},
        {"op": "wait", "ms": 500},
        *both("05-preview", "the preview"),
        {"op": "command", "id": "togglePreview"},

        # Compare: names with room show whole beside their mark, in the list and in columns.
        {"op": "navigate", "pane": 1, "path": CR},
        {"op": "navigate", "pane": 0, "path": CL},
        {"op": "command", "id": "comparePanes"},
        {"op": "namesWhole", "label": "Compare, list: every name shows whole"},
        *both("06-compare", "Compare Panes", atLeast={"file rows": 8}),
        {"op": "command", "id": "viewColumns"},
        {"op": "namesWhole", "label": "Compare, columns: every name shows whole"},
        *both("07-compare-columns", "Compare Panes in columns"),
        {"op": "command", "id": "viewList"},
        {"op": "command", "id": "comparePanes"},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},

        # Filter, no match, search results.
        {"op": "type", "text": "alp"},
        *both("08-filter", "a filtered list"),
        # macOS's own picture too: the open search field in the top bar (QA's own light drawing can show it as an empty circle).
        {"op": "windowShot", "name": "a11y-08-filter-window"},
        {"op": "type", "text": "zzz"},
        *both("09-no-match", "no match: a message with its button", names=["Clear Filter"]),
        {"op": "key", "keys": "esc"},
        # "in:": the default is the whole Mac, whose real files don't belong in a check or its pictures.
        {"op": "search", "text": f"png in:../{Path(A).name}", "base": A},
        *both("10-search", "search results", atLeast={"file rows": 2}),
        {"op": "navigate", "pane": 0, "path": A},

        # Palette, sheets and panels.
        {"op": "paletteOpen", "text": "copy"},
        *both("11-palette", "the command palette", names=["Command or folder", "Results"], target="palette"),
        {"op": "paletteResign"},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "command", "id": "info"},
        {"op": "wait", "ms": 400},
        *both("12-info", "Get Info", target="info"),
        {"op": "infoClose"},
        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
        {"op": "command", "id": "batchRename"},
        {"op": "wait", "ms": 500},
        *both("13-rename", "Batch Rename", target="sheet"),
        {"op": "renameCancel"},
        {"op": "wait", "ms": 400},
        {"op": "selectPattern", "text": "*.png"},
        *both("14-pattern", "Select by Pattern", target="sheet"),
        {"op": "selectPattern", "cancel": True},
        {"op": "actionOpen"},
        *both("17-action-sheet", "the custom action sheet", target="sheet"),
        {"op": "actionCancel"},
        {"op": "clash", "source": A + "/alpha.txt", "target": A + "/beta.md", "remaining": 2, "label": "a clash sheet"},
        *both("15-clash", "the name-clash sheet", target="sheet"),
        {"op": "clash", "press": "Skip"},
        {"op": "wait", "ms": 400},

        # Transfers: one running, one failed (an icon and words, not only red).
        {"op": "startTransfer", "mode": "copy", "paths": [str(locked)], "into": B},
        {"op": "waitTransfers"},
        {"op": "queue", "label": "a failed copy says so in words", "looks": ["failed"], "actions": ["Retry"]},
        *both("16-failed", "a failed copy", names=["Retry"]),

        # Drawn buttons answer VoiceOver's press, where they are drawn.
        {"op": "navigate", "pane": 0, "path": A + "/sub"},
        {"op": "axPress", "pane": 0, "in": "path", "name": Path(A).name, "label": "VoiceOver's press on a folder in the path"},
        {"op": "expect", "label": "opens it", "path": A},

        # The keyboard on a top bar button: Space presses it, Esc goes back to the files.
        {"op": "keyFocus", "focus": "viewList", "keys": ["esc"], "inFiles": True, "label": "Esc in the top bar goes back to the files"},
    ]
    # Each section's page from its top, and the long ones further down.
    for pane in (*SETTINGS_SECTIONS, "general/folderGrants", "window/workspaces", "sidebar/favourites", "look/windowCorners", "look/uiFontName",
                 "look/iconSet", "browsing/networkPreviews", "browsing/searchLimit", "tools/jumps"):
        steps += [{"op": "settingsShow", "pane": pane}, *both("settings-" + pane.replace("/", "-"), f"Settings > {pane}", target="settings", wait=700)]
    return steps


def tabs_suite(fx: dict) -> list:
    """A tab's × has its own room: at every zoom level the name ends before it, measured on the drawn tabs with the × showing
    on all of them, few tabs (whole names) and many (names cut with "…")."""
    A, B = fx["A"], fx["B"]

    def tab(path: str) -> list:
        return [{"op": "key", "keys": "cmd+t"}, {"op": "navigate", "pane": 0, "path": path}]

    def every_zoom(what: str) -> list:
        steps = [{"op": "key", "keys": "cmd+0"}]
        steps += [{"op": "key", "keys": "cmd+-"}] * 4  # Theme.zoomRange: 4 steps down, 8 up
        steps += [{"op": "tabClose", "label": f"{what}, the smallest size: the × is clear of every name"}]
        for n in range(1, 13):
            steps += [{"op": "key", "keys": "cmd+="}, {"op": "tabClose", "label": f"{what}, {n} zoom steps up"}]
        return steps + [{"op": "key", "keys": "cmd+0"}]

    steps = [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        *tab(A + "/sub"),
        {"op": "expect", "label": "2 tabs", "tabs": 2},
        *every_zoom("2 tabs"),
    ]
    for theme in ("light", "dark"):
        steps += [{"op": "theme", "theme": theme, "quiet": True},
                  {"op": "tabClose", "label": f"2 tabs, {theme}", "screenshot": f"tabs-{theme}"}]
    for p in (A + "/sub/deeper", fx["big"], fx["pics"], fx.get("branded", "")):
        steps += tab(p)
    steps += [{"op": "expect", "label": "6 tabs, their names cut", "tabs": 6}, *every_zoom("6 tabs")]
    for theme in ("light", "dark"):
        steps += [{"op": "theme", "theme": theme, "quiet": True},
                  {"op": "tabClose", "label": f"6 tabs, {theme}", "screenshot": f"tabs-many-{theme}"}]
    for theme in ("dark", "light"):
        steps += [{"op": "theme", "theme": theme, "quiet": True}, *[{"op": "key", "keys": "cmd+="}] * 8,
                  {"op": "tabClose", "label": f"6 tabs at the largest size, {theme}", "screenshot": f"tabs-largest-{theme}"},
                  {"op": "key", "keys": "cmd+0"}]
    return steps + [
        {"op": "tab", "tab": 5, "action": "close", "label": "a click on a tab's ×"},
        {"op": "expect", "label": "closes that tab", "tabs": 5},
        {"op": "tab", "tab": 4, "action": "menu", "pick": "Close Tab", "label": "right-click > Close Tab"},
        {"op": "expect", "label": "closes it too", "tabs": 4},
        {"op": "key", "keys": "cmd+w"},
        {"op": "expect", "label": "and so does ⌘W", "tabs": 3},
    ]


def build_pathbar_fixtures(root: Path) -> str:
    """Folders to suggest, and a Git repository with 1 file of each kind of change (a git of the Mac's own, no network).
    1 commit is still to push. Returns the last commit."""
    shutil.rmtree(root, ignore_errors=True)
    for d in ("Albatross", "Alpha", "Beta", "Malta", ".archive", "Alpha/Inside", "Plain"):
        (root / d).mkdir(parents=True)
    (root / "almond.txt").write_text("a file, never suggested", encoding="utf-8")
    repo = root / "Website"
    (repo / "src" / "deep").mkdir(parents=True)
    (repo / "clean").mkdir()

    def git(*args: str) -> str:
        return subprocess.run(["git", "-C", str(repo), "-c", "user.name=QA", "-c", "user.email=qa@example.com", "-c", "commit.gpgsign=false", *args],
                              check=True, capture_output=True, text=True).stdout.strip()

    for name in ("index.html", "style.css", "old name.txt", "gone.txt", "src/deep/app.js", "clean/readme.md"):
        (repo / name).write_text(f"{name}, the first version\n" * 5, encoding="utf-8")
    git("init", "-b", "feature/path-bar")
    git("add", "-A")
    git("commit", "-m", "First")
    git("config", "remote.origin.url", str(root / "no-such-remote"))
    git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
    git("config", "branch.feature/path-bar.remote", "origin")
    git("config", "branch.feature/path-bar.merge", "refs/heads/feature/path-bar")
    git("update-ref", "refs/remotes/origin/feature/path-bar", "HEAD")
    git("commit", "--allow-empty", "-m", "Second")
    (repo / "index.html").write_text("changed", encoding="utf-8")
    (repo / "src" / "deep" / "app.js").write_text("changed", encoding="utf-8")
    git("mv", "old name.txt", "new name.txt")
    (repo / "added.txt").write_text("added", encoding="utf-8")
    git("add", "added.txt")
    (repo / "notes.txt").write_text("new", encoding="utf-8")
    (repo / "Drafts").mkdir()
    (repo / "Drafts" / "draft.txt").write_text("new", encoding="utf-8")
    (repo / "Drafts" / "build.log").write_text("ignored", encoding="utf-8")
    (repo / ".git" / "info" / "exclude").write_text("*.log\n", encoding="utf-8")
    return git("rev-parse", "HEAD")


def audited(what: str, **more) -> list:
    """The accessibility check (see a11y_suite) on what shows now, in dark, then light: for the views other suites open."""
    return [s for theme in ("dark", "light") for s in (
        {"op": "theme", "theme": theme, "quiet": True}, {"op": "a11y", "label": f"accessible: {what}, {theme}", **more})]


def pathbar_suite(fx: dict) -> list:
    """The path row (SPEC 3.9, 4.4): folders suggested while a path is typed, with the mouse and the keyboard; the Git branch
    and the tags on changed files, and their switch; the current folder's name whole in a narrow pane and at the largest zoom."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []  # listing the suite names only: no fixtures to build
    root = Path(A).parent.parent / "pathbar-fixture" / "Projects"
    last_commit = build_pathbar_fixtures(root)
    P, repo = str(root), str(root / "Website")
    marks = {"index.html": "M", "style.css": "", "new name.txt": "R", "added.txt": "A", "notes.txt": "U", "Drafts": "U", "src": "•", "clean": ""}
    return [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": P + "/Alpha"},
        {"op": "navigate", "pane": 0, "path": P},

        # Item 17: suggestions.
        {"op": "key", "keys": "cmd+l"},
        {"op": "expect", "label": "⌘L opens the field, no list before the first letter", "pathEditing": True, "suggestionsShown": False},
        {"op": "typePath", "text": P + "/al"},
        {"op": "expect", "label": "the recent folder first, then names that start with it, then those that hold it; no files, no invisible ones",
         "suggestionsShown": True, "suggestions": ["Alpha", "Albatross", "Malta"], "suggestionsRecent": 1, "suggestionChosen": ""},
        {"op": "pointer", "name": "Alpha"},
        {"op": "expect", "label": "the rows under the list don't answer the pointer", "pointed": ""},
        {"op": "pointer"},
        {"op": "pathKey", "key": "down"},
        {"op": "pathKey", "key": "down"},
        {"op": "expect", "label": "↓ ↓ chooses the 2nd folder", "suggestionChosen": "Albatross", "pathEditing": True},
        {"op": "shots", "name": "pathbar-01-suggestions"},
        *audited("the suggested folders", names=["Folder suggestions"], atLeast={"suggestions": 3}),
        {"op": "expect", "label": "the check leaves the list and the choice alone", "suggestionChosen": "Albatross", "pathEditing": True},
        {"op": "pathKey", "key": "up"},
        {"op": "pathKey", "key": "up"},
        {"op": "expect", "label": "↑ past the top: nothing chosen", "suggestionChosen": "", "suggestionsShown": True},
        {"op": "suggestClick", "name": "Malta"},
        {"op": "expect", "label": "a click goes there and ends the edit", "path": P + "/Malta", "pathEditing": False, "suggestionsShown": False},
        {"op": "typePath", "text": P + "/be"},
        {"op": "pathKey", "key": "down"},
        {"op": "pathKey", "key": "return"},
        {"op": "expect", "label": "↩ goes to the chosen folder", "path": P + "/Beta", "pathEditing": False, "suggestionsShown": False},
        {"op": "typePath", "text": P + "/Alb"},
        {"op": "pathKey", "key": "tab"},
        {"op": "expect", "label": "⇥ completes the path as before", "pathText": P + "/Albatross/"},
        {"op": "typePath", "text": P + "/alp"},
        {"op": "pathKey", "key": "down"},
        {"op": "pathKey", "key": "tab"},
        {"op": "expect", "label": "⇥ on a chosen folder fills it in and lists what's inside", "pathText": P + "/Alpha/", "suggestions": ["Inside"]},
        {"op": "typePath", "text": P + "/al"},
        {"op": "pathKey", "key": "down"},
        {"op": "typePath", "label": "typing on forgets the chosen folder at once", "text": P + "/Alpha/"},
        {"op": "expect", "label": "and only what is typed counts", "suggestionChosen": "", "suggestions": ["Inside"]},
        {"op": "pathKey", "key": "escape"},
        {"op": "expect", "label": "Esc closes the list, the edit stays", "suggestionsShown": False, "pathEditing": True},
        {"op": "pathKey", "key": "escape"},
        {"op": "expect", "label": "Esc again ends the edit", "pathEditing": False, "path": P + "/Beta"},
        {"op": "typePath", "text": P + "/Alpha"},
        {"op": "pathKey", "key": "return"},
        {"op": "expect", "label": "↩ with nothing chosen goes to the typed path, as before", "path": P + "/Alpha", "suggestionsShown": False},
        {"op": "typePath", "text": P + "/.ar"},
        {"op": "expect", "label": "a dot finds invisible folders", "suggestions": [".archive"]},
        {"op": "typePath", "text": P + "/zzz"},
        {"op": "expect", "label": "no match: no list", "suggestionsShown": False, "pathEditing": True},
        {"op": "typePath", "text": "inside"},
        {"op": "expect", "label": "a plain word: the folders here", "suggestions": ["Inside"], "suggestionsShown": True},
        {"op": "pathKey", "key": "escape"},
        {"op": "pathKey", "key": "escape"},
        {"op": "typePath", "text": fx["big"] + "/"},
        {"op": "expect", "label": "10,000 files and no folder: no list", "suggestionsShown": False},
        {"op": "pathKey", "key": "escape"},

        # Item 58: Git.
        {"op": "gitExpect", "label": "outside a repository: no branch", "gitBranch": ""},
        {"op": "navigate", "pane": 0, "path": repo},
        {"op": "gitExpect", "label": "the branch, and a tag on each changed file", "gitBranch": "feature/path-bar", "gitMarks": marks,
         "pathNameWhole": True, "taggedNamesWhole": True},
        *audited("the branch and the Git tags", names=["Git branch feature/path-bar"]),
        {"op": "gitExpect", "label": "the tooltip counts the changes", "gitTip": "4 changed · 2 new"},
        {"op": "gitExpect", "label": "and what is left to push", "gitTip": "1 commit to push"},
        {"op": "touch", "path": repo + "/.git/refs/remotes/origin/feature/path-bar", "text": last_commit + "\n"},
        {"op": "gitExpect", "label": "a push that changes only the remote branch: nothing left to push", "gitTipWithout": "to push"},
        {"op": "select", "pane": 0, "names": ["index.html"]},
        {"op": "shots", "name": "pathbar-02-git"},
        {"op": "gitMenu", "label": "the branch's menu", "contains": ["feature/path-bar", "4 changed · 2 new", "Copy Branch Name", "Go to “Website”"],
         "pick": "Copy Branch Name"},
        {"op": "expect", "label": "Copy Branch Name", "clipboard": "feature/path-bar"},
        {"op": "touch", "path": repo + "/later.txt"},
        {"op": "gitExpect", "label": "a file made later gets its tag by itself", "gitMarks": {"later.txt": "U"}},
        {"op": "select", "names": ["index.html"]},
        {"op": "inlineRename", "cancel": True, "reload": False, "label": "Rename, then Esc"},
        {"op": "gitExpect", "ms": 500, "label": "Esc in a rename: the file's tag is back", "gitMarks": {"index.html": "M"}},
        {"op": "command", "id": "viewColumns"},
        {"op": "gitExpect", "label": "tags in the columns, the names whole", "gitMarks": marks, "taggedNamesWhole": True},
        {"op": "shots", "name": "pathbar-03-columns"},
        {"op": "command", "id": "viewThumbnails"},
        {"op": "wait", "ms": 500},
        {"op": "gitExpect", "label": "tags on the thumbnails", "gitMarks": {"index.html": "M", "notes.txt": "U", "style.css": ""}},
        {"op": "shots", "name": "pathbar-04-thumbnails"},
        {"op": "command", "id": "viewList"},
        {"op": "navigate", "pane": 0, "path": repo + "/src/deep"},
        {"op": "gitExpect", "label": "inside the repository", "gitBranch": "feature/path-bar", "gitMarks": {"app.js": "M"}},
        {"op": "navigate", "pane": 0, "path": repo + "/Drafts"},
        {"op": "gitExpect", "label": "in a new folder: a tag on the new file, none on the ignored one", "gitMarks": {"draft.txt": "U", "build.log": ""}},
        {"op": "gitMenu", "label": "back to the repository's top", "pick": "Go to “Website”"},
        {"op": "expect", "label": "the top folder shows", "path": repo},
        {"op": "settingsShots", "pane": "browsing/gitStatus", "name": "pathbar-08-settings"},
        {"op": "settingsSet", "key": "gitStatus", "value": False},
        {"op": "gitExpect", "label": "Settings > Browsing > Git status, off: no branch, no tags", "gitBranch": "",
         "gitMarks": {"index.html": "", "notes.txt": "", "src": ""}},
        {"op": "settingsSet", "key": "gitStatus", "value": True},
        {"op": "gitExpect", "label": "and back on", "gitBranch": "feature/path-bar", "gitMarks": marks},

        # The current folder's name stays whole.
        {"op": "window", "width": 1000, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "gitExpect", "label": "narrow panes: the folder's name whole", "pathNameWhole": True},
        {"op": "expect", "pane": 1, "label": "the other pane's too", "pathNameWhole": True},
        {"op": "shots", "name": "pathbar-05-narrow"},
        {"op": "window", "width": 1400, "height": 900},
        *[{"op": "key", "keys": "cmd+="}] * 8,
        {"op": "wait", "ms": 300},
        {"op": "gitExpect", "label": "the largest zoom: the folder's name whole", "pathNameWhole": True},
        {"op": "shots", "name": "pathbar-06-largest"},
        {"op": "window", "width": 1000, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "gitExpect", "label": "the largest zoom in narrow panes: whole", "pathNameWhole": True},
        {"op": "typePath", "text": P + "/al"},
        {"op": "expect", "label": "the list fits the window at the largest zoom", "suggestionsShown": True},
        {"op": "shots", "name": "pathbar-07-largest-narrow"},
        {"op": "pathKey", "key": "escape"},
        {"op": "pathKey", "key": "escape"},
        {"op": "key", "keys": "cmd+0"},
        {"op": "window", "width": 1400, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "gitExpect", "label": "back to normal: the branch and the count", "gitBranch": "feature/path-bar", "countShown": True,
         "countContains": ["folders", "files"], "pathNameWhole": True},
    ]


def palette_suite(fx: dict) -> list:
    """The command palette: a plain Copy, and a height that fits its results while the field stays where it is."""
    A = fx["A"]
    steps = [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "edit", "action": "clear"},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "paletteOpen", "text": ""},
        {"op": "paletteList", "label": "every command: a full list that scrolls", "countAtLeast": 13, "fits": True},
        {"op": "paletteList", "text": "copy", "label": "“copy” finds the plain Copy first, with its key", "first": "Copy", "key": "⌘C",
         "fits": True, "sameTop": True},
        {"op": "paletteKey", "keys": "enter"},
        {"op": "expect", "label": "Enter copies the selected file, and the palette closes", "palette": False, "clipboard": A + "/alpha.txt"},
        {"op": "select", "pane": 0, "names": []},
        {"op": "paletteOpen", "text": "copy"},
        {"op": "paletteKey", "keys": "enter"},
        {"op": "expect", "label": "Copy with nothing selected leaves the clipboard alone", "clipboard": A + "/alpha.txt"},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "contextPick", "pick": "Copy", "label": "right-click > Copy"},
        {"op": "expect", "label": "copies too", "clipboard": A + "/beta.md"},
        {"op": "paletteOpen", "text": ""},
        {"op": "paletteList", "label": "opened again: the full list"},
        {"op": "paletteList", "text": "calculate folder sizes", "label": "1 result: 1 row high, the field hasn't moved", "count": 1,
         "fits": True, "sameTop": True},
        {"op": "paletteList", "text": "zzqxj", "label": "no result: only the field", "count": 0, "fits": True, "sameTop": True},
        {"op": "paletteList", "text": "zoom", "label": "and back to a few", "countAtLeast": 3, "fits": True, "sameTop": True},
        {"op": "paletteList", "text": "", "label": "cleared: the full list again", "countAtLeast": 13, "fits": True, "sameTop": True},
        {"op": "paletteClose"},
    ]
    for theme in ("light", "dark"):
        steps += [{"op": "theme", "theme": theme, "quiet": True}, {"op": "paletteOpen", "text": ""},
                  *[{"op": "paletteList", "text": text, "fits": True, "label": f"{name}, {theme}", "screenshot": f"palette-{name}-{theme}"}
                    for name, text in (("full", ""), ("copy", "copy"), ("few", "zoom"), ("none", "zzqxj"))],
                  {"op": "paletteClose"}]
    return steps


def undo_suite(fx: dict) -> list:
    """Undo belongs to its own message: a copy's is on its row, a message about something else never offers it, and it
    goes once it would undo another step. A row shows its Undo for 5 s: no slow step between a copy and its checks."""
    A, B = fx["A"], fx["B"]

    def copy(name: str) -> list:
        return [{"op": "select", "pane": 0, "names": [name]}, {"op": "key", "keys": "f5"}, {"op": "waitIdle"}]

    return [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        *copy("alpha.txt"),
        {"op": "queue", "label": "a finished copy offers Undo on its own row", "titles": ["Copied 1 item"], "actions": ["Undo"]},
        {"op": "theme", "theme": "dark"},
        {"op": "expect", "label": "the theme message after a copy has no Undo", "statusContains": "Dark theme", "toastAction": ""},
        {"op": "queue", "press": "Undo", "label": "the copy's row kept it: a click on it"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "undoes the copy, and its row goes", "missing": B + "/alpha.txt", "exists": A + "/alpha.txt",
         "transferRows": 0, "statusContains": "Undid"},
        *copy("alpha.txt"),
        {"op": "wait", "ms": 2500},
        {"op": "queue", "label": "the row stays past 2 s while it offers Undo", "rows": 1, "actions": ["Undo"]},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "⌘Z undoes the copy: its row has nothing left to offer, and goes", "missing": B + "/alpha.txt", "transferRows": 0},
        # A newer step (a copy that ends while the Trash message is up) takes the older message's Undo away.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "bar", "id": "trash"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the Trash message offers Undo", "missing": A + "/alpha.txt", "toastAction": "Undo", "statusContains": "Trash"},
        *copy("beta.md"),
        {"op": "expect", "label": "a copy ends: the Trash message stays, without an Undo that would undo the copy",
         "statusContains": "Trash", "toastAction": "", "exists": B + "/beta.md"},
        {"op": "queue", "label": "the copy has its own", "actions": ["Undo"]},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "⌘Z twice: the copy goes, then the trashed file is back", "exists": A + "/alpha.txt", "missing": B + "/beta.md"},
        # A row's right-click menu open while another copy ends: its Undo no longer applies, and does nothing.
        # (After the wait: the last row has gone.)
        {"op": "wait", "ms": 2500},
        *copy("alpha.txt"),
        {"op": "rowMenu", "open": 0},
        *copy("beta.md"),
        {"op": "rowMenu", "pick": "Undo", "label": "the 1st copy's menu, still open: a click on its Undo"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "undoes nothing: the newer copy is still there", "exists": [B + "/alpha.txt", B + "/beta.md"]},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        # The pictures, last: they take longer than a row's 5 s.
        {"op": "wait", "ms": 2500},
        *copy("alpha.txt"),
        {"op": "theme", "theme": "light"},
        {"op": "screenshot", "name": "undo-on-its-row-light"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        *copy("alpha.txt"),
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "name": "undo-on-its-row-dark"},
        {"op": "wait", "ms": 5500},
        {"op": "expect", "label": "the row goes after 5 s", "transferRows": 0},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        # An Undo that can't finish stays the next one: ⌘Z again never reaches the older step.
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "bar", "id": "trash"},
        {"op": "waitIdle"},
        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
        {"op": "key", "keys": "f6"},
        {"op": "waitIdle"},
        {"op": "touch", "path": A + "/alpha.txt", "text": "in the way"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a name is taken again: the other file goes back, and it says so", "statusContains": "1 of 2",
         "exists": [A + "/beta.md", B + "/alpha.txt"], "missing": B + "/beta.md"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "⌘Z again tries the same step, not the older Trash", "statusContains": "Undo failed", "missing": A + "/IMG01.png"},
        {"op": "workspace", "action": "removeFolder", "path": A + "/alpha.txt"},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the name is free: the file goes back", "exists": A + "/alpha.txt", "missing": [B + "/alpha.txt", A + "/IMG01.png"]},
        {"op": "key", "keys": "cmd+z"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "then the older step", "exists": A + "/IMG01.png"},
        # New Folder with Selection is 1 step.
        {"op": "select", "pane": 0, "names": ["alpha.txt", "sub"]},
        {"op": "command", "id": "newFolderWithSelection"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a file and a folder go into a new one", "exists": A + "/New Folder With Items/sub/inner.txt"},
        {"op": "key", "keys": "escape"},
        {"op": "command", "id": "undo"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Undo takes both back, then the folder goes", "exists": [A + "/alpha.txt", A + "/sub/inner.txt"],
         "missing": A + "/New Folder With Items"},
    ]


def ux_suite(fx: dict) -> list:
    """Every mouse path the UX pass added, driven like a click, checked, and shot in light and dark (<name>-light.png,
    <name>-dark.png). Only the fixture folders. Menus are picked in code: a popped-up menu would wait for a real click."""
    A, B = fx["A"], fx["B"]

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    steps = [
        # The top bar: every file command is a button, greyed when it can't run. The old command bar's other buttons
        # (Cut, Rename, Quick Look, Info, Undo, Type, Search) go in as Customize Toolbar puts them.
        {"op": "toolbarItems", "add": ["edit", "look", "history", "type", "searchMac"]},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        # The harness empties QA's private pasteboard at launch, so Paste starts greyed.
        {"op": "expect", "label": "command bar: file buttons on with a selection, Paste and Undo greyed",
         "barEnabled": {"cut": True, "copy": True, "rename": True, "trash": True, "quickLook": True, "info": True,
                        "pasteHere": False, "undo": False}},
        shots("ux-01-command-bar"),

        # New menu → Folder: made and named in place.
        {"op": "barMenu", "id": "newMenu", "pick": "Folder", "label": "New ▾ lists the kinds"},
        {"op": "expect", "label": "New ▾ > Folder makes an untitled folder and opens its name for typing",
         "exists": A + "/untitled folder", "editing": True},
        shots("ux-02-new-folder"),
        {"op": "inlineRename", "start": False, "name": "made-by-ux", "label": "the new folder named in place"},
        {"op": "expect", "label": "New Folder named with Return", "exists": A + "/made-by-ux", "missing": A + "/untitled folder"},

        # Filter button: armed, typed, cleared.
        {"op": "bar", "id": "toggleFilter"},
        {"op": "expect", "label": "Filter button arms the filter bar", "filterShows": "Type to filter this folder",
         "barOn": {"toggleFilter": True}},
        {"op": "type", "text": "alp"},
        {"op": "expect", "label": "typing after the Filter button filters", "query": "alp", "visible": 1},
        {"op": "windowShot", "name": "ux-03-filter-window"},
        shots("ux-03-filter"),
        {"op": "bar", "id": "toggleFilter"},
        {"op": "expect", "label": "a 2nd click on Filter clears it", "query": "", "filterShows": "", "barOn": {"toggleFilter": False}},

        # Sort menu.
        {"op": "barMenu", "id": "sortMenu", "pick": "Size"},
        {"op": "expect", "label": "Sort ▾ > Size sorts largest first", "sort": "size", "ascending": False},
        shots("ux-04-sort-size"),
        {"op": "barMenu", "id": "sortMenu", "pick": "Ascending"},
        {"op": "expect", "label": "Sort ▾ > Ascending flips the order", "sort": "size", "ascending": True},
        {"op": "barMenu", "id": "sortMenu", "pick": "Name"},
        {"op": "expect", "label": "Sort ▾ > Name goes back to A to Z", "sort": "name", "ascending": True},

        # Type menu.
        {"op": "barMenu", "id": "typeMenu", "pick": "Images"},
        {"op": "expect", "label": "Type ▾ > Images shows the images and the folders, the button says so",
         "types": "images", "visible": 5, "barTitle": {"typeMenu": "Images"}, "barOn": {"typeMenu": True}, "pathNameWhole": True},
        shots("ux-05-type-images"),
        {"op": "barMenu", "id": "typeMenu", "pick": "All Files"},
        {"op": "expect", "label": "Type ▾ > All Files shows everything again", "types": "all", "visible": 9,
         "barTitle": {"typeMenu": "Type"}, "barOn": {"typeMenu": False}},

        # View buttons.
        {"op": "bar", "id": "viewColumns"},
        {"op": "expect", "label": "the Columns button shows columns, lit", "view": "columns",
         "barOn": {"viewColumns": True, "viewList": False}},
        shots("ux-06-view-columns"),
        {"op": "bar", "id": "viewThumbnails"},
        {"op": "expect", "label": "the Thumbnails button shows thumbnails, lit", "view": "thumbnails",
         "barOn": {"viewThumbnails": True, "viewColumns": False}},
        shots("ux-07-view-thumbnails"),
        {"op": "bar", "id": "viewList"},
        {"op": "expect", "label": "the List button goes back to the list", "view": "list", "barOn": {"viewList": True}},

        # Preview pane with metadata.
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "bar", "id": "togglePreview"},
        {"op": "wait", "ms": 1200},
        {"op": "expect", "label": "the Preview button shows the preview with the file's details",
         "preview": True, "barOn": {"togglePreview": True}, "previewContains": ["IMG01.png", "Kind:", "Size:", "Modified:"]},
        shots("ux-08-preview"),
        {"op": "select", "pane": 0, "names": ["sub"]},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "the preview follows the selection", "previewContains": ["sub", "Kind:"]},
        {"op": "bar", "id": "togglePreview"},
        {"op": "expect", "label": "a 2nd click hides the preview", "preview": False, "barOn": {"togglePreview": False}},

        # Cut: faded rows, the chip in the status bar, Cancel.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "bar", "id": "cut"},
        {"op": "expect", "label": "Cut fades the item and the status bar says what waits", "cutChip": "1 item cut",
         "faded": ["alpha.txt"], "notFaded": ["beta.md"], "barEnabled": {"pasteHere": True}},
        shots("ux-09-cut"),
        {"op": "cancelCut"},
        {"op": "expect", "label": "the ✕ cancels the cut: no chip, no fade", "cutChip": "", "notFaded": ["alpha.txt"]},

        # Cut, then Paste with the command bar into the other pane (the transfer panel reports it), then the command bar's Undo.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "bar", "id": "cut"},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "bar", "id": "pasteHere"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the Paste button moves the cut file", "pane": 1,
         "exists": B + "/alpha.txt", "missing": A + "/alpha.txt", "cutChip": "", "barEnabled": {"undo": True}},
        {"op": "bar", "id": "undo"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the Undo button puts it back", "exists": A + "/alpha.txt", "missing": B + "/alpha.txt"},

        # Move to Trash with the command bar: the message pill offers Undo, shown and shot in each theme.
        {"op": "navigate", "pane": 0, "path": A},
    ]
    for theme in ("light", "dark"):
        steps += [
            {"op": "theme", "theme": theme},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "bar", "id": "trash"},
            {"op": "waitIdle"},
            {"op": "expect", "label": f"Trash ({theme}): the message offers Undo", "missing": A + "/alpha.txt",
             "toastAction": "Undo", "statusContains": "Trash"},
            {"op": "screenshot", "name": f"ux-10-undo-pill-{theme}"},
            {"op": "toastAction"},
            {"op": "waitIdle"},
            {"op": "expect", "label": f"Undo on the pill ({theme}) puts the file back", "exists": A + "/alpha.txt",
             "toastAction": ""},
            # A second message for the theme switch: the pill stays 5 s, too short for 2 pictures and a click on a busy Mac.
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "bar", "id": "trash"},
            {"op": "waitIdle"},
            # The theme switches while the pill is up (macOS going dark at sunset): the pill follows, the text stays readable.
            {"op": "theme", "theme": "dark" if theme == "light" else "light", "quiet": True},
            {"op": "expect", "label": f"the pill shown in {theme} stays readable after a theme switch",
             "toastAction": "Undo", "toastContrast": 4.5},
            {"op": "screenshot", "name": f"ux-10b-pill-switched-from-{theme}"},
            {"op": "key", "keys": "cmd+z"},
            {"op": "waitIdle"},
            {"op": "expect", "label": f"⌘Z after the switch from {theme} puts the file back", "exists": A + "/alpha.txt"},
        ]
    steps += [
        # The path: the > after a folder lists the folders inside.
        {"op": "navigate", "pane": 0, "path": A + "/sub/deeper"},
        {"op": "crumbMenu", "pane": 0, "title": "A", "contains": ["made-by-ux", "sub"], "pick": "made-by-ux",
         "label": "> after A lists its folders, a pick goes there"},
        {"op": "expect", "label": "the folder picked in the path's menu is open", "path": A + "/made-by-ux"},

        # Back and Forward history menus.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "navigate", "pane": 0, "path": A + "/sub"},
        {"op": "navigate", "pane": 0, "path": A + "/sub/deeper"},
        {"op": "historyMenu", "pane": 0, "back": True, "pick": "A", "label": "right-click Back lists the folders, a pick goes back 2"},
        {"op": "expect", "label": "Back's menu went 2 folders back", "path": A, "forwardCount": 2},
        shots("ux-11-history"),
        {"op": "historyMenu", "pane": 0, "back": False, "pick": "deeper", "label": "right-click Forward"},
        {"op": "expect", "label": "Forward's menu went 2 folders forward", "path": A + "/sub/deeper", "forwardCount": 0},
        {"op": "navigate", "pane": 0, "path": A},

        # Tabs: move, drop onto, menu, close.
        {"op": "addTabs", "pane": 0, "count": 2},
        {"op": "navigate", "pane": 0, "path": A + "/sub"},
        {"op": "expect", "label": "3 tabs, the last in sub", "tabs": 3, "tabOrder": ["A", "A", "sub"]},
        {"op": "tab", "pane": 0, "action": "move", "tab": 2, "to": 0, "label": "drag the sub tab to the front"},
        {"op": "expect", "label": "the dragged tab moved first and stays shown", "tabOrder": ["sub", "A", "A"], "activeTab": 0},
        shots("ux-12-tabs"),
        {"op": "tab", "pane": 0, "action": "select", "tab": 1, "label": "a click on the 2nd tab"},
        {"op": "expect", "label": "a click on a tab shows it", "activeTab": 1, "path": A},
        {"op": "tab", "pane": 0, "action": "drop", "tab": 0, "paths": [A + "/beta.md"], "copy": True, "label": "⌥-drop a file on the sub tab"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a file dropped on a tab with ⌥ is copied into its folder", "exists": [A + "/sub/beta.md", A + "/beta.md"]},
        {"op": "tab", "pane": 0, "action": "close", "tab": 2, "label": "the tab's ✕"},
        {"op": "expect", "label": "the ✕ closes that tab", "tabs": 2},
        {"op": "tab", "pane": 0, "action": "menu", "tab": 0, "pick": "Close Other Tabs", "label": "right-click a tab > Close Other Tabs"},
        {"op": "expect", "label": "Close Other Tabs leaves 1", "tabs": 1, "tabOrder": ["sub"]},
        {"op": "navigate", "pane": 0, "path": A},

        # Sidebar: Favourites +, the Drop Stack's buttons, a drop on a folder row.
        {"op": "navigate", "pane": 0, "path": A + "/sub"},
        {"op": "sidebarButton", "tip": "Add the active pane's folder to Favourites"},
        {"op": "expect", "label": "Favourites + adds the active folder", "favouritesContain": "sub"},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
        {"op": "command", "id": "stackAdd"},
        {"op": "expect", "label": "2 files in the Drop Stack", "stack": 2, "stackNames": ["alpha.txt", "beta.md"]},
        {"op": "navigate", "pane": 1, "path": B},
        shots("ux-13-sidebar-stack"),
        {"op": "sidebarButton", "tip": "Copy the stack into the active pane's folder"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the stack's Copy button copies into the active pane", "pane": 1,
         "exists": [B + "/alpha.txt", B + "/beta.md", A + "/alpha.txt"]},
        {"op": "sidebarButton", "tip": "Clear the stack"},
        {"op": "expect", "label": "the stack's ✕ clears it, the files stay", "stack": 0, "exists": A + "/alpha.txt"},
        {"op": "sidebarDrop", "row": B, "paths": [A + "/IMG03.png"], "label": "drop a file on the B row"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a file dropped on a sidebar folder moves there", "exists": B + "/IMG03.png", "missing": A + "/IMG03.png"},
        {"op": "sidebarDrop", "row": B, "paths": [B + "/IMG03.png"], "refused": True, "label": "a drop where the file already is"},

        # Rename in place in the 3 views.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "inlineRename", "visible": True, "label": "Rename opens the name in place, on top and clickable (list)"},
        {"op": "expect", "label": "list: the name is open for typing", "editing": True},
        shots("ux-14-rename-list"),
        {"op": "inlineRename", "start": False, "name": "beta-list.md"},
        {"op": "expect", "label": "list: renamed in place", "exists": A + "/beta-list.md", "missing": A + "/beta.md"},
        {"op": "bar", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["beta-list.md"]},
        {"op": "inlineRename", "visible": True, "label": "Rename opens the name in place, on top and clickable (columns)"},
        {"op": "expect", "label": "columns: the name is open for typing", "editing": True},
        shots("ux-15-rename-columns"),
        {"op": "inlineRename", "start": False, "name": "beta-cols.md"},
        {"op": "expect", "label": "columns: renamed in place", "exists": A + "/beta-cols.md", "missing": A + "/beta-list.md"},
        {"op": "bar", "id": "viewThumbnails"},
        {"op": "select", "pane": 0, "names": ["beta-cols.md"]},
        {"op": "inlineRename", "visible": True, "label": "Rename opens the name in place, on top and clickable (thumbnails)"},
        {"op": "expect", "label": "thumbnails: the name is open for typing", "editing": True},
        shots("ux-16-rename-thumbnails"),
        {"op": "inlineRename", "start": False, "name": "beta-thumb.md"},
        {"op": "expect", "label": "thumbnails: renamed in place", "exists": A + "/beta-thumb.md", "missing": A + "/beta-cols.md"},
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "inlineRename", "cancel": True, "label": "Esc in the field"},
        {"op": "expect", "label": "Esc leaves the name as it was", "exists": A + "/IMG02.png"},
        {"op": "bar", "id": "viewList"},

        # Get Info: links.
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "bar", "id": "info"},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "Get Info shows the actions as links", "infoContains": ["Copy Path", "Show in Filee", "Reveal in Finder"]},
        {"op": "theme", "theme": "light"},
        {"op": "screenshot", "target": "info", "name": "ux-17-info-light"},
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "target": "info", "name": "ux-17-info-dark"},
        {"op": "infoLink", "link": "copy"},
        {"op": "expect", "label": "Copy Path link copies the path", "clipboard": A + "/IMG02.png"},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "infoLink", "link": "reveal"},
        {"op": "expect", "label": "Show in Filee goes to the file's folder and selects it", "path": A, "selected": ["IMG02.png"]},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "infoLink", "link": "show"},
        {"op": "expect", "label": "the Where link opens the folder", "path": A},
        {"op": "infoClose"},

        # Empty-folder messages with a button.
        {"op": "navigate", "pane": 0, "path": A + "/made-by-ux"},
        {"op": "expect", "label": "an empty folder says so and offers New Folder", "messageContains": "This folder is empty", "messageAction": "New Folder"},
        shots("ux-18-empty-folder"),
        {"op": "messageAction"},
        {"op": "expect", "label": "the message's New Folder makes one", "exists": A + "/made-by-ux/untitled folder"},
        {"op": "inlineRename", "start": False, "cancel": True},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "type", "text": "zzz"},
        {"op": "expect", "label": "no match: the message offers Clear Filter", "messageContains": "No match", "messageAction": "Clear Filter"},
        shots("ux-19-no-match"),
        {"op": "messageAction"},
        {"op": "expect", "label": "Clear Filter in the message clears it", "query": "", "messageAction": ""},
        {"op": "navigate", "pane": 0, "path": A + "/sub/deeper"},
        {"op": "command", "id": "typeFilter", "args": "pdf"},
        {"op": "expect", "label": "no file of the type: the message offers Show All Files", "messageContains": "No PDF files here",
         "messageAction": "Show All Files"},
        shots("ux-20-no-type"),
        {"op": "messageAction"},
        {"op": "expect", "label": "Show All Files in the message", "types": "all", "messageAction": ""},

        # Narrow windows: AppKit puts the groups that don't fit in the » menu, never 1 capsule over another
        # (640 is the minimum width).
        {"op": "toolbarItems", "remove": ["edit", "look", "history", "type", "searchMac"]},
    ]
    for width in (1000, 800, 640):
        steps += [
            {"op": "window", "width": width, "height": 900},
            {"op": "barLayout", "label": f"top bar at {width} px: no capsule over another, the rest in »",
             **({"minOverflow": 1} if width == 640 else {})},
            shots(f"ux-21-bar-{width}"),
        ]
    steps += [{"op": "window", "width": 1400, "height": 900}]
    return steps


def spotlight_on() -> bool:
    """Spotlight indexes the startup disk (GitHub's Mac runners turn it off): the live Spotlight steps run only then."""
    r = subprocess.run(["mdutil", "-s", "/"], capture_output=True, text=True)
    return "Indexing enabled" in r.stdout


def search_suite(fx: dict) -> list:
    """Disk search (SPEC 7.3, phase 2a), driven like clicks and typing, shot in light and dark. The fixtures sit in
    $TMPDIR, which Spotlight never indexes, so those searches walk the folders; Settings > Browsing first sets "the folder
    I search from", so nothing outside the fixtures is ever searched or shown. The live Spotlight check reads only
    /System/Applications, and only where Spotlight is on."""
    A, B = fx["A"], fx["B"]

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        # Settings > Browsing > Search: where, how and how many.
        {"op": "settingsSet", "key": "searchScope", "value": "folder"},
        {"op": "settingsShots", "pane": "browsing/searchScope", "name": "search-00-settings"},
        {"op": "expect", "label": "Settings > Browsing: searches without in: stay in the folder they start from",
         "settingsAre": {"searchScope": "folder", "searchEngine": "spotlight", "searchLimit": 5000}},
        {"op": "settingsSet", "key": "searchLimit", "value": 1000},
        {"op": "expect", "label": "Settings > Browsing: the result limit", "settingsAre": {"searchLimit": 1000}},
        {"op": "settingsSet", "key": "searchEngine", "value": "walk"},
        {"op": "expect", "label": "Settings > Browsing: always walk the folders", "settingsAre": {"searchEngine": "walk"}},
        {"op": "settingsSet", "key": "searchEngine", "value": "spotlight"},

        # The top bar's Search (added from Customize Toolbar) opens the search box where the path was.
        {"op": "toolbarItems", "add": ["searchMac"]},
        {"op": "bar", "id": "searchDisk", "label": "top bar: Search"},
        {"op": "expect", "label": "Search opens the search box", "searchEditing": True},
        shots("search-01-box"),
        {"op": "searchBox", "text": "txt", "label": "typed: txt, Return"},
        {"op": "expect", "label": "results: every .txt under the folder, in a tab of their own, by a folder walk ($TMPDIR)",
         "isSearch": True, "searchText": "txt", "searchEngine": "walk", "searchHas": ["alpha.txt", "inner.txt", "deep.txt"],
         "searchLacks": ["beta.md"], "countContains": ["3 results"], "fieldContains": "txt"},
        {"op": "expect", "label": "results list: a Where column after the name",
         "listColumns": ["name", "folder", "size", "modified", "kind"]},
        {"op": "expect", "label": "Where starts at the folder searched, the whole path in its tooltip",
         "cellText": {"alpha.txt": {"folder": "A"}, "inner.txt": {"folder": "A/sub"}, "deep.txt": {"folder": "A/sub/deeper"}},
         "whereTip": {"deep.txt": A + "/sub/deeper"}},
        {"op": "expect", "label": "the path row says where it looked", "fieldContains": "in A · Including subfolders"},
        shots("search-02-results"),

        # A result in its folder, then Back to the results.
        {"op": "select", "pane": 0, "names": ["inner.txt"]},
        {"op": "expect", "label": "right-click on a result: Show in Enclosing Folder", "menuContains": ["Show in Enclosing Folder", "Open"]},
        {"op": "contextPick", "pick": "Show in Enclosing Folder"},
        {"op": "expect", "label": "Show in Enclosing Folder: the folder, the file selected", "path": A + "/sub", "selected": ["inner.txt"], "isSearch": False},
        {"op": "key", "keys": "cmd+["},
        {"op": "waitSearch"},
        {"op": "expect", "label": "Back returns to the search, run again", "isSearch": True, "searchText": "txt", "searchHas": ["inner.txt"]},
        {"op": "key", "keys": "cmd+up"},
        {"op": "expect", "label": "Up from results: the folder the search started from", "path": A, "isSearch": False},

        # The query language.
        {"op": "search", "text": "ext:md !beta", "base": A},
        {"op": "expect", "label": "ext:md !beta", "searchHas": ["notes for the world summit ai in amsterdam with a deliberately very long file name.md"], "searchLacks": ["beta.md", "alpha.txt"]},
        {"op": "search", "text": "type:folder", "base": A},
        {"op": "expect", "label": "type:folder", "searchHas": ["sub", "deeper"], "searchLacks": ["alpha.txt"]},
        {"op": "search", "text": "size:>1mb in:../B", "base": A},
        {"op": "expect", "label": "size:>1mb in:../B (a relative folder)", "searchHas": ["sized.bin"], "visible": 1},
        {"op": "search", "text": "re:^IMG0[12]", "base": A},
        {"op": "expect", "label": "re:^IMG0[12]", "searchHas": ["IMG01.png", "IMG02.png"], "searchLacks": ["IMG03.png"]},
        {"op": "search", "text": "modified:today ext:png", "base": A},
        {"op": "expect", "label": "modified:today ext:png", "visible": 3},
        {"op": "search", "text": "hidden", "base": A},
        {"op": "expect", "label": "invisible files stay out unless shown", "searchLacks": [".hidden"]},
        {"op": "search", "text": "zzzqqq", "base": A},
        {"op": "expect", "label": "nothing found: says so, and offers to edit the search", "messageContains": "Nothing found"},
        shots("search-03-nothing-found"),
        {"op": "search", "text": "size:huge", "base": A},
        {"op": "expect", "label": "a filter it can't read: named, nothing searched", "statusContains": "Not understood", "messageContains": "Type a name"},

        # Views: a list or thumbnails, never 1-folder views.
        {"op": "search", "text": "png", "base": A},
        {"op": "key", "keys": "cmd+3"},
        {"op": "expect", "label": "results as thumbnails", "view": "thumbnails"},
        shots("search-04-thumbnails"),
        {"op": "key", "keys": "cmd+4"},
        {"op": "expect", "label": "Columns isn't for results: says so, stays", "view": "thumbnails", "statusContains": "list or as thumbnails"},
        {"op": "key", "keys": "cmd+5"},

        # Not a path in the path field (⌘L): a search. A folder's right-click menu: Search in This Folder.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "searchBox", "path": True, "text": "alpha", "label": "⌘L, typed alpha, Return"},
        {"op": "expect", "label": "the path field searches what isn't a path", "isSearch": True, "searchHas": ["alpha.txt"]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "folderMenuPick", "folder": B, "pick": "Search in This Folder…"},
        {"op": "expect", "label": "Search in This Folder…: the box, with in: and the folder", "searchEditing": True, "fieldContains": "in:\""},
        shots("search-05-in-folder"),
        {"op": "searchBox", "text": "in:\"" + B + "\" sized"},
        {"op": "expect", "label": "searched in that folder only", "searchHas": ["sized.bin"], "visible": 1},
    ]
    if spotlight_on():
        steps += [
            # Live Spotlight, read-only, on Apple's own apps.
            {"op": "search", "text": "^calculator ext:app in:/System/Applications", "base": A, "timeout": 20},
            {"op": "expect", "label": "Spotlight: Calculator.app in /System/Applications", "searchEngine": "spotlight", "searchHas": ["Calculator.app"]},
            shots("search-06-spotlight"),
            {"op": "search", "text": "^calculator ext:app in:/System/Applications", "base": A, "walk": True},
            {"op": "expect", "label": "Search Without Spotlight finds it too", "searchEngine": "walk", "searchHas": ["Calculator.app"]},
        ]
    return steps
def colours_suite(fx: dict) -> list:
    """The Location colours theme (SPEC 3, Location colours): each pane in the colour of its place, set from the Settings window's Colours
    pane, shot in light and dark. A made-up volume "Backup" is a fixture folder (demoVolumes), so no real disk shows."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []  # without fixtures, Path("").parent is the current folder: never make folders there
    backup = str(Path(A).parent / "Backup")
    acme = str(Path(A).parent / "Clients" / "Acme")
    clients = str(Path(A).parent / "Clients")
    for d in (Path(backup) / "2026", Path(acme)):
        d.mkdir(parents=True, exist_ok=True)
    (Path(backup) / "2026" / "photos.zip").write_bytes(b"zip")
    (Path(backup) / "report.pdf").write_bytes(b"%PDF")
    (Path(acme) / "contract.pdf").write_bytes(b"%PDF")
    (Path(acme) / "brief.md").write_text("# brief", encoding="utf-8")
    with zipfile.ZipFile(Path(backup) / "Letters.zip", "w") as z:
        z.writestr("Letters/may.txt", "may")
    volumes = [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True},
               {"name": "Backup", "path": backup, "free": "1.2 TB", "local": True}]
    disk_menu = [c.capitalize() for c in ("red", "orange", "yellow", "green", "blue", "purple", "pink", "teal", "grey")] \
        + ["", "Automatic", "", "Colour Panes by Disk", "Location Colours Settings…"]
    return [
        {"op": "demoVolumes", "volumes": volumes},
        {"op": "navigate", "pane": 1, "path": backup},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "accent theme (default): no pane has a location colour", "noTint": True},
        {"op": "expect", "label": "accent theme: the other pane neither", "pane": 1, "noTint": True},
        {"op": "settingsShow", "pane": "look/locationColours"},
        {"op": "expect", "label": "Settings > Look lists this Mac and the Backup volume",
         "settingsLocations": ["Macintosh HD (this Mac)", "Backup"]},
        {"op": "shots", "name": "colours-00-settings-accent", "target": "settings"},

        # Pane colours in Settings > Look turns it on: both panes take their place's colour at once.
        {"op": "settingsSet", "key": "colourTheme", "value": "location", "label": "Settings > Look > Pane colours: the colour of the place"},
        {"op": "expect", "label": "the startup disk is blue, and white text reads on its selection",
         "tint": "#2f6fdb", "tintSource": "startup", "fillContrast": 4.5},
        {"op": "expect", "label": "the Backup volume's pane takes the volume's sidebar colour", "pane": 1,
         "tintSource": "Backup", "tintMatchesSidebar": "Backup", "fillContrast": 4.5},
        {"op": "select", "pane": 1, "names": ["report.pdf"]},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "shots", "name": "colours-01-mac-and-backup"},

        # A click on a well opens its grid of colours; picking 1 there doesn't open the round colour panel as well.
        {"op": "pickLocationColour", "key": "Backup", "hex": "#16a085", "label": "Settings > Look: Backup's well clicked, teal picked, no colour panel"},
        # A colour well in Settings: Backup goes orange, in the pane and in the sidebar.
        {"op": "locationColour", "key": "Backup", "hex": "#e08a1e", "label": "Settings > Look: Backup's well to orange"},
        {"op": "expect", "label": "Backup's pane follows the new colour", "pane": 1, "tint": "#e08a1e", "tintSource": "Backup",
         "fillContrast": 4.5, "sidebarVolumeColour": {"Backup": "#e08a1e"}},
        {"op": "shots", "name": "colours-02-backup-orange"},

        # Each disk has 1 colour (roadmap item 30): the line over a pane, the disk in its drive bar and the disk's icon at
        # the start of its path are the same shade, in both panes, in Light and in Dark.
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "expect", "label": "Light: this Mac's line, drive and path icon are 1 blue", "thread": True, "diskInk": "#2f6fdb"},
        {"op": "expect", "label": "Light: Backup's are 1 orange", "pane": 1, "thread": True, "diskInk": "#e08a1e"},
        {"op": "theme", "theme": "dark", "quiet": True},
        {"op": "expect", "label": "Dark: this Mac's line, drive and path icon are 1 blue", "thread": True, "diskInk": "#2f6fdb"},
        {"op": "expect", "label": "Dark: Backup's are 1 orange", "pane": 1, "thread": True, "diskInk": "#e08a1e"},
        {"op": "theme", "theme": "light", "quiet": True},
        # A zip on Backup keeps Backup's colour: its browsing copy is on the startup disk.
        {"op": "navigate", "pane": 0, "path": backup},
        {"op": "select", "pane": 0, "names": ["Letters.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "expect", "label": "inside a zip: still the colour and the drive of the disk it is on", "thread": True,
         "tint": "#e08a1e", "diskInk": "#e08a1e", "driveCurrent": "Backup"},
        {"op": "shots", "name": "colours-02b-zip-on-backup"},
        {"op": "command", "id": "closeTab"},
        {"op": "navigate", "pane": 0, "path": A},

        # Add Folder…: a client folder gets its own colour (green, the 1st free one), for everything inside it.
        {"op": "addLocationFolder", "path": clients, "label": "Settings > Look > Add Folder… (Clients)"},
        {"op": "navigate", "pane": 0, "path": acme},
        {"op": "select", "pane": 0, "names": ["contract.pdf"]},
        {"op": "expect", "label": "a folder inside the added one is green", "tint": "#2f8a3a", "fillContrast": 4.5},
        {"op": "expect", "label": "its line is the folder's green; the disk keeps its blue in the drive bar and the path",
         "thread": False, "diskInk": "#2f6fdb"},
        {"op": "expect", "label": "Settings lists the folder", "settingsLocations": ["Backup", clients]},
        {"op": "shots", "name": "colours-03-client-folder"},
        {"op": "key", "keys": "tab"},
        {"op": "expect", "label": "Tab: the Backup pane is active, both keep their colours", "activePane": 1},
        {"op": "expect", "label": "the inactive pane keeps green", "pane": 0, "tint": "#2f8a3a"},
        {"op": "shots", "name": "colours-04-backup-active"},
        {"op": "settingsShow", "pane": "look/locationColours"},
        {"op": "shots", "name": "colours-05-settings-location", "target": "settings"},

        # Hand-edited settings.json works too: a tag name, and back to the accent theme.
        {"op": "settings", "set": {"locationColours": {"Backup": "purple", clients: "green"}}},
        {"op": "expect", "label": "settings.json: Backup as a tag name (purple)", "pane": 1, "tint": "#8e44ad"},
        {"op": "settings", "set": {"colourTheme": "accent"}},
        {"op": "expect", "label": "back to the accent theme: no colours", "noTint": True},
        {"op": "expect", "label": "back to the accent theme: the other pane neither", "pane": 1, "noTint": True},
        {"op": "shots", "name": "colours-06-accent-again"},

        # The mouse way, in 1 right-click: a disk's Disk Colour menu, in the drive bar and in the sidebar.
        {"op": "drive", "pane": 0, "name": "Backup", "action": "menu", "checked": ["Purple"],
         "items": ["Open “Backup”", "Open the Top of the Drive", "Open in Other Pane", "Reveal in Finder", "Disk Colour"] + disk_menu
         + ["", "Drive Bar Settings…"], "label": "a drive's right-click has Disk Colour, purple checked"},
        {"op": "menuShot", "name": "colours-07-drive-menu", "menu": "drive", "drive": "Backup"},
        {"op": "settingsShow", "pane": "look/locationColours"},
        {"op": "expect", "label": "Settings is open on Backup's purple", "wellColours": {"Backup": "#8e44ad"}},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "menu", "pick": "Disk Colour > Teal"},
        {"op": "expect", "label": "the open Settings follows the menu: Backup's well is teal", "wellColours": {"Backup": "#16a085"}},
        {"op": "expect", "label": "Teal: the panes take their disk's colour at once", "pane": 1, "tint": "#16a085", "thread": True,
         "diskInk": "#16a085", "sidebarVolumeColour": {"Backup": "#16a085"}},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "menu", "checked": ["Teal", "Colour Panes by Disk"]},
        {"op": "shots", "name": "colours-08-backup-teal"},
        {"op": "sidebarMenu", "section": "Locations", "row": "Backup", "pick": "Disk Colour > Automatic"},
        {"op": "expect", "label": "Automatic, from the sidebar: Backup's own colour again", "pane": 1, "tintSource": "Backup",
         "tintMatchesSidebar": "Backup", "thread": True},
        {"op": "drive", "pane": 0, "name": "Macintosh HD", "action": "menu", "pick": "Disk Colour > Pink"},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "this Mac can be pink too", "pane": 0, "tint": "#d63384", "thread": True, "diskInk": "#d63384"},
        {"op": "drive", "pane": 0, "name": "Macintosh HD", "action": "menu", "pick": "Disk Colour > Automatic"},
        {"op": "drive", "pane": 0, "name": "Macintosh HD", "action": "menu", "pick": "Disk Colour > Colour Panes by Disk"},
        {"op": "expect", "label": "Colour Panes by Disk off: the accent look again, no colours", "noTint": True},
    ]


def panes_suite(fx: dict) -> list:
    """Pane polish (SPEC 3, pane polish; DJ's Keep list, PR 4): the active pane's accent edge, sizes in 3 digits with the unit
    in its own column, bigger type-filter buttons, calm motion and Reduce Motion, and a Settings switch for each. Light and
    dark shots of every state. Sparse files give the sizes without writing 60 MB."""
    B = fx["B"]
    if not fx["A"]:
        return []  # listing the suite names only: no fixtures to build
    # Beside the fixtures, not in them: suites() builds every suite's steps, and the Size Browser's suite walks the fixtures.
    root = Path(fx["A"]).parent.parent / "panes-fixture" / "Panes"
    for d in ("02 Design", "03 Copy", "04 Build"):
        (root / d).mkdir(parents=True, exist_ok=True)
    sizes = {"Brand guide.pdf": 8_808_038, "Budget 2027.xlsx": 86_016, "Contract.pdf": 640_000,
             "Hero loop.mp4": 50_331_648, "README.md": 2_970, "notes.txt": 512}
    for name, n in sizes.items():
        with open(root / name, "wb") as f:
            f.truncate(n)
    folder = str(root)
    three = {"Brand guide.pdf": "8.40 MB", "Budget 2027.xlsx": "84.0 KB", "Contract.pdf": "625 KB",
             "Hero loop.mp4": "48.0 MB", "README.md": "2.90 KB", "notes.txt": "512 B"}
    on = {"activePaneEdge": True, "sizeThreeDigits": True, "calmMotion": True}
    # Empty folders that help (roadmap 32): 2 empty folders and 2 files to copy and cut, fresh each run.
    empty, empty2, empty3, clip = root.parent / "Empty", root.parent / "Empty 2", root.parent / "Empty 3", root.parent / "Clip"
    for d in (empty, empty2, empty3, clip):
        shutil.rmtree(d, ignore_errors=True)
        d.mkdir(parents=True)
    (clip / "one.txt").write_text("one", encoding="utf-8")
    (clip / "two.txt").write_text("two", encoding="utf-8")
    empty, empty2, empty3, clip = str(empty), str(empty2), str(empty3), str(clip)
    return [
        {"op": "settings", "set": on},
        {"op": "reduceMotion", "value": False},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": folder},
        {"op": "select", "pane": 0, "names": ["Contract.pdf"]},

        # 1. The active pane: a 3 px accent edge on its left, none on the other pane.
        {"op": "expect", "label": "the active pane has the 3 px accent edge on its left", "activeEdge": True, "edgeAccent": True,
         "selectionEmphasized": True},
        {"op": "expect", "label": "the other pane has none", "pane": 1, "activeEdge": False},
        # 6. Sizes: 3 significant digits, numbers and units each in a straight line, tabular digits.
        {"op": "expect", "label": "sizes in 3 digits, the unit apart, numbers and units lined up", "sizeCells": three},
        # 10. Bigger type-filter buttons, with a hover, each with its word (roadmap item 33).
        {"op": "hoverType", "type": "images"},
        {"op": "expect", "label": "type-filter buttons are 28 px wide, each with its short word; the pointer lights the Images button",
         "typeButtonSize": 28, "typeWords": ["ALL", "PDF", "PPT", "DOC", "XLS", "MD", "VID", "IMG"],
         "typeHover": "images"},
        {"op": "shots", "name": "panes-01-edge-sizes-types"},
        {"op": "hoverType"},
        {"op": "key", "keys": "tab"},
        {"op": "expect", "label": "Tab: the edge moves to the other pane", "pane": 1, "activeEdge": True, "edgeAccent": True},
        {"op": "expect", "label": "and leaves this one", "pane": 0, "activeEdge": False},
        {"op": "key", "keys": "tab"},
        # The edge and the selection follow the key window, not only the active pane (Codex's note on FileView).
        {"op": "keyWindow", "value": False},
        {"op": "expect", "label": "another window has the keys: the edge goes grey, the selection unemphasized",
         "activeEdge": True, "edgeAccent": False, "selectionEmphasized": False},
        {"op": "shots", "name": "panes-02-window-not-key"},
        {"op": "keyWindow"},
        {"op": "expect", "label": "the window has the keys again: accent edge and selection", "edgeAccent": True,
         "selectionEmphasized": True},

        # 2. Calm motion: a copy fills its row, a dragged row lifts, the spring-loading ring pulses.
        {"op": "expect", "label": "motion is on (the switch on, Reduce Motion off)", "motion": True},
        {"op": "rowFill", "names": ["04 Build"], "fraction": 0.62},
        {"op": "expect", "label": "the row being copied fills to 62%", "rowFill": {"04 Build": 0.62, "03 Copy": -1}},
        {"op": "lift", "names": ["Budget 2027.xlsx"]},
        {"op": "expect", "label": "the dragged row lifts away (half opacity)", "lifted": {"Budget 2027.xlsx": 0.5, "Contract.pdf": 1}},
        {"op": "springCue", "name": "02 Design", "emphasized": True},
        {"op": "expect", "label": "the folder about to spring open pulses once", "springPulses": 1},
        {"op": "shots", "name": "panes-03-motion"},
        {"op": "springCue"},
        {"op": "lift", "end": True},
        {"op": "rowFill", "names": ["04 Build"], "fraction": 1},
        {"op": "expect", "label": "a finished copy fills the whole row", "rowFill": {"04 Build": 1}},
        {"op": "rowFill", "names": ["04 Build"]},
        {"op": "expect", "label": "the fill goes when the copy ends; the row is back", "rowFill": {"04 Build": -1},
         "lifted": {"Budget 2027.xlsx": 1}},

        # Reduce Motion (System Settings > Accessibility): no motion at all, the switch notwithstanding.
        {"op": "reduceMotion", "value": True},
        {"op": "expect", "label": "Reduce Motion turns motion off", "motion": False},
        {"op": "rowFill", "names": ["04 Build"], "fraction": 0.62},
        {"op": "lift", "names": ["Budget 2027.xlsx"]},
        {"op": "springCue", "name": "02 Design", "emphasized": True},
        {"op": "expect", "label": "Reduce Motion: no fill, no lift, no pulse", "rowFill": {"04 Build": -1},
         "lifted": {"Budget 2027.xlsx": 1}, "springPulses": 1},
        {"op": "shots", "name": "panes-04-reduce-motion"},
        {"op": "springCue"},
        {"op": "lift", "end": True},
        {"op": "rowFill", "names": ["04 Build"]},
        {"op": "reduceMotion", "value": False},

        # A switch for each taste in Settings, driven as a click.
        {"op": "settingsShots", "pane": "window/activePaneEdge", "name": "panes-05-settings"},
        {"op": "settingsSet", "key": "activePaneEdge", "value": False},
        {"op": "expect", "label": "Settings > Window: the edge off", "activeEdge": False},
        {"op": "settingsSet", "key": "sizeThreeDigits", "value": False},
        {"op": "expect", "label": "Settings > Look: sizes back to the short form, in 1 label", "sizeText": {"README.md": "2.9 KB", "Contract.pdf": "625 KB"}},
        {"op": "settingsSet", "key": "calmMotion", "value": False},
        {"op": "expect", "label": "Settings > Look: motion off", "motion": False},
        {"op": "rowFill", "names": ["04 Build"], "fraction": 0.62},
        {"op": "expect", "label": "motion off: no copy fill", "rowFill": {"04 Build": -1}},
        {"op": "rowFill", "names": ["04 Build"]},
        {"op": "shots", "name": "panes-06-all-off"},
        {"op": "settingsShots", "pane": "look/calmMotion", "name": "panes-07-settings-off"},
        {"op": "settingsSet", "key": "activePaneEdge", "value": True},
        {"op": "settingsSet", "key": "sizeThreeDigits", "value": True},
        {"op": "settingsSet", "key": "calmMotion", "value": True},
        {"op": "expect", "label": "all 3 back on from Settings", "activeEdge": True, "sizeCells": three, "typeButtonSize": 28, "motion": True},
        {"op": "reduceMotion"},

        # 32. Empty folders that help: an icon, "Drop files here, or", New Folder, and Paste while the clipboard holds files.
        {"op": "edit", "action": "clear"},
        {"op": "navigate", "pane": 0, "path": empty},
        {"op": "expect", "label": "an empty folder: the icon, the message, New Folder alone (nothing on the clipboard)",
         "messageContains": "This folder is empty", "messageIcon": True, "messageActions": ["New Folder"]},
        {"op": "shots", "name": "panes-08-empty"},
        {"op": "navigate", "pane": 0, "path": clip},
        {"op": "select", "pane": 0, "names": ["one.txt", "two.txt"]},
        {"op": "edit", "action": "copy"},
        {"op": "navigate", "pane": 0, "path": empty},
        {"op": "expect", "label": "2 files copied: Paste 2 Items beside New Folder", "messageContains": "Drop files here, or",
         "messageActions": ["New Folder", "Paste 2 Items"]},
        {"op": "shots", "name": "panes-09-empty-paste"},
        {"op": "messageAction", "index": 1},
        {"op": "waitIdle"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "Paste 2 Items copies them here, the originals stay",
         "exists": [empty + "/one.txt", empty + "/two.txt", clip + "/one.txt"], "visible": 2, "messageActions": []},
        {"op": "navigate", "pane": 0, "path": empty2},
        {"op": "edit", "action": "clear"},
        {"op": "expect", "label": "the clipboard emptied elsewhere: Paste goes", "messageActions": ["New Folder"]},
        {"op": "navigate", "pane": 0, "path": clip},
        {"op": "select", "pane": 0, "names": ["one.txt"]},
        {"op": "edit", "action": "cut"},
        {"op": "navigate", "pane": 0, "path": empty2},
        {"op": "expect", "label": "1 file cut: Move 1 Item Here", "messageActions": ["New Folder", "Move 1 Item Here"]},
        {"op": "messageAction", "index": 1},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Move 1 Item Here moves it", "exists": empty2 + "/one.txt", "missing": clip + "/one.txt",
         "cutChip": ""},
        {"op": "navigate", "pane": 0, "path": clip},
        {"op": "select", "pane": 0, "names": ["two.txt"]},
        {"op": "edit", "action": "copy"},
        {"op": "navigate", "pane": 0, "path": empty3},
        {"op": "expect", "label": "1 file copied: Paste 1 Item", "messageIcon": True, "messageActions": ["New Folder", "Paste 1 Item"]},

        # 33. The pane divider's grip: 3 dots half way down the line, under the drag strip; the accent under the pointer.
        {"op": "expect", "label": "the grip sits on the divider, half way down, under the drag strip", "dividerGrip": True,
         "dividerGripPlaced": True, "dividerGripHot": False},
        {"op": "dividerGrip", "hover": True},
        {"op": "expect", "label": "the pointer over the divider lights the grip", "dividerGripHot": True},
        {"op": "shots", "name": "panes-11-divider-grip"},
        {"op": "dividerGrip", "hover": False},
        {"op": "dragDivider", "fraction": 0.3},
        {"op": "expect", "label": "the grip follows the dragged divider", "paneSplit": 0.3, "dividerGripPlaced": True},
        {"op": "dividerGrip", "doubleClick": True},
        {"op": "expect", "label": "a double-click on the divider splits the panes 50/50", "paneSplit": 0.5, "dividerGripPlaced": True},
        {"op": "key", "keys": "cmd+1"},
        {"op": "expect", "label": "1 pane: no divider, no grip", "dual": False, "dividerGrip": False},
        {"op": "key", "keys": "cmd+2"},

        # The narrowest pane (240 pt): New Folder and Paste stack inside it instead of running past its edges.
        {"op": "dragDivider", "at": 5},
        {"op": "expect", "label": "a 240 pt pane: both buttons stay inside it", "paneLeft": 240,
         "messageActions": ["New Folder", "Paste 1 Item"], "messageButtonsInside": True},
        {"op": "shots", "name": "panes-13-empty-narrow"},
        {"op": "messageAction", "index": 1},
        {"op": "waitIdle"},
        {"op": "expect", "label": "the stacked Paste still pastes", "exists": empty3 + "/two.txt"},
        {"op": "dividerGrip", "doubleClick": True},
        {"op": "expect", "label": "back to 50/50", "paneSplit": 0.5},
    ]


def info_suite(fx: dict) -> list:
    """Checksums and permissions in Get Info (roadmap R3, SPEC 3 Get Info): the streaming checksum (SHA-256, SHA-1, MD5)
    worked out only when Calculate is clicked, Cancel, Copy, the match against the clipboard; Owner, Group and Everyone
    set from their ▾ menus, Executable, Undo, a folder (never recursive), a link (not editable); the Settings switches.
    Light and dark shots of the panel (info-<n>-light.png, -dark.png). Only the suite's own fixture folder."""
    if not fx["A"]:
        return []  # listing the suite names only
    # Beside the fixtures, not in them (as panes_suite): the Size Browser's suite walks the fixtures.
    root = Path(fx["A"]).parent.parent / "info-fixture" / "Info"
    if root.exists():
        shutil.rmtree(root)
    (root / "Shared" / "inner").mkdir(parents=True)
    brand = root / "Brand guide.pdf"
    data = b"".join(hashlib.sha256(str(i).encode()).digest() for i in range(40_000))  # 1.28 MB, 2 chunks
    brand.write_bytes(data)
    big = root / "Hero loop.mov"
    with open(big, "wb") as f:
        f.truncate(48 * 1024 * 1024)  # sparse: 48 MB of zeros without writing them
    script = root / "build.sh"
    script.write_text("#!/bin/sh\necho built\n", encoding="utf-8")
    inner = root / "Shared" / "inner" / "notes.txt"
    inner.write_text("x", encoding="utf-8")
    os.chmod(brand, 0o644)
    os.chmod(big, 0o644)
    os.chmod(script, 0o644)
    os.chmod(inner, 0o644)
    os.chmod(root / "Shared", 0o755)
    (root / "build link").symlink_to(script)
    folder = str(root)
    sha256 = hashlib.sha256(data).hexdigest()
    sha1 = hashlib.sha1(data).hexdigest()
    md5 = hashlib.md5(data).hexdigest()
    zeros = hashlib.sha256(b"\0" * (48 * 1024 * 1024)).hexdigest()
    wrong = sha256[:-1] + ("0" if sha256[-1] != "0" else "1")

    def info(names: list) -> list:
        return [{"op": "select", "pane": 0, "names": names}, {"op": "key", "keys": "cmd+i"}, {"op": "wait", "ms": 400}]

    return [
        {"op": "settings", "set": {"infoChecksumAlgorithm": "sha256"}},
        {"op": "navigate", "pane": 0, "path": folder},
        *info(["Brand guide.pdf"]),
        {"op": "expect", "label": "a file's Get Info: a Checksum row with Calculate, and Owner, Group, Everyone and Executable rows",
         "infoContains": ["Checksum\tSHA-256 ▾", "Calculate", "Permissions\t-rw-r--r-- (644)", "Owner\t", "Read & Write ▾",
                          "Group\t", "Everyone\tRead only ▾", "Executable\tNo ▾"]},
        {"op": "expect", "label": "nothing is worked out before Calculate is clicked", "infoLacks": [sha256]},
        {"op": "shots", "target": "info", "name": "info-01-file"},

        # The checksum: Calculate, then the digest, Copy and the clipboard check.
        {"op": "infoLink", "link": "checksum"},
        {"op": "waitChecksum", "digest": sha256, "label": "SHA-256 of a 2-chunk file, as hashlib gives it"},
        {"op": "expect", "label": "the digest shows, with Copy and Compare with Clipboard", "infoContains": [sha256, "Copy", "Compare with Clipboard"]},
        {"op": "setClipboard", "text": f"SHA256 (Brand guide.pdf) = {sha256.upper()}"},
        {"op": "infoLink", "link": "compare"},
        {"op": "expect", "label": "a matching checksum on the clipboard (BSD format, upper case)", "infoContains": ["✓ Matches the clipboard"]},
        {"op": "shots", "target": "info", "name": "info-02-match"},
        {"op": "setClipboard", "text": f"{wrong}  Brand guide.pdf"},
        {"op": "infoLink", "link": "compare"},
        {"op": "expect", "label": "a different checksum on the clipboard", "infoContains": ["✗ Doesn't match the clipboard"]},
        {"op": "shots", "target": "info", "name": "info-03-mismatch"},
        {"op": "setClipboard", "text": "not a checksum"},
        {"op": "infoLink", "link": "compare"},
        {"op": "expect", "label": "no checksum on the clipboard", "infoContains": ["No SHA-256 on the clipboard"]},
        {"op": "infoLink", "link": "copyChecksum"},
        {"op": "expect", "label": "Copy puts the digest on the clipboard", "clipboard": sha256},

        # The ▾ menu: another algorithm, worked out at once.
        {"op": "infoMenu", "link": "algorithm", "titles": ["✓ SHA-256", "SHA-1", "MD5"], "pick": "MD5"},
        {"op": "waitChecksum", "digest": md5, "label": "MD5 from the ▾ menu"},
        {"op": "expect", "label": "the row says MD5", "infoContains": ["Checksum\tMD5 ▾", md5]},
        {"op": "infoMenu", "link": "algorithm", "titles": ["SHA-256", "SHA-1", "✓ MD5"], "pick": "SHA-1"},
        {"op": "waitChecksum", "digest": sha1, "label": "SHA-1 from the ▾ menu"},

        # A big file: Cancel stops it; a new Get Info forgets the old digest but keeps the algorithm picked last.
        *info(["Hero loop.mov"]),
        {"op": "infoMenu", "link": "algorithm", "titles": ["SHA-256", "✓ SHA-1", "MD5"], "label": "a new Get Info keeps the last pick"},
        {"op": "settings", "set": {"infoChecksumAlgorithm": "sha256"}},
        *info(["Hero loop.mov"]),
        {"op": "expect", "label": "a new Get Info starts again at Calculate", "infoContains": ["Calculate"], "infoLacks": [sha1]},
        {"op": "infoLink", "link": "checksum", "then": "cancelChecksum"},
        {"op": "waitChecksum", "state": "idle", "label": "Cancel stops the checksum"},
        {"op": "expect", "label": "after Cancel: Calculate again, no digest", "infoContains": ["Calculate"], "infoLacks": [zeros]},
        {"op": "infoLink", "link": "checksum"},
        {"op": "waitChecksum", "digest": zeros, "ms": 30000, "label": "SHA-256 of 48 MB, streamed"},
        {"op": "expect", "label": "memory under 125 MB after a 48 MB checksum", "memoryBelowMB": 125},

        # Permissions: Executable, Everyone, Undo.
        *info(["build.sh"]),
        {"op": "infoMenu", "link": "executable", "titles": ["Yes: runs as a program", "✓ No"], "pick": "Yes"},
        {"op": "expect", "label": "Executable: Yes makes it 755 on disk", "infoMode": "755", "modeOnDisk": [str(script), "755"],
         "infoContains": ["Executable\tYes ▾", "-rwxr-xr-x (755)"]},
        {"op": "shots", "target": "info", "name": "info-04-executable"},
        {"op": "infoMenu", "link": "access", "who": "everyone", "titles": ["Read & Write", "✓ Read only", "No access"],
         "pick": "No access"},
        {"op": "expect", "label": "Everyone: No access takes x away too (750)", "modeOnDisk": [str(script), "750"],
         "infoContains": ["Everyone\tNo access ▾"]},
        {"op": "key", "keys": "cmd+z"},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "⌘Z puts the permissions back, and the open Get Info shows it", "modeOnDisk": [str(script), "755"],
         "infoMode": "755", "infoContains": ["Everyone\tRead only ▾"]},
        {"op": "infoMenu", "link": "access", "who": "group", "titles": ["Read & Write", "✓ Read only", "No access"],
         "pick": "Read & Write"},
        {"op": "expect", "label": "an edit after Undo starts from the mode on disk (775, not 770)", "modeOnDisk": [str(script), "775"],
         "infoMode": "775"},

        # A folder: x follows read, and nothing inside changes.
        *info(["Shared"]),
        {"op": "expect", "label": "a folder: no Checksum or Executable row", "infoLacks": ["Checksum\t", "Executable\t"],
         "infoContains": ["Permissions\tdrwxr-xr-x (755)"]},
        {"op": "infoMenu", "link": "access", "who": "group", "titles": ["Read & Write", "✓ Read only", "Write only (Drop Box)", "No access"],
         "pick": "No access"},
        {"op": "expect", "label": "a folder's group set to No access: 705, what's inside untouched",
         "modeOnDisk": [str(root / "Shared"), "705"], "infoMode": "705"},
        {"op": "expect", "label": "never recursive", "modeOnDisk": [str(inner), "644"]},
        {"op": "infoMenu", "link": "access", "who": "group", "pick": "Read only"},
        {"op": "expect", "label": "Read only gives the folder's search bit back: 755", "modeOnDisk": [str(root / "Shared"), "755"]},
        {"op": "shots", "target": "info", "name": "info-05-folder"},

        # A link: shown, not editable, no checksum.
        *info(["build link"]),
        {"op": "expect", "label": "a link: permissions shown without ▾, no checksum", "infoContains": ["Owner\t"],
         "infoLacks": ["Checksum\t", "Read & Write ▾", "Read only ▾"]},

        # Several items: neither.
        *info(["Brand guide.pdf", "build.sh"]),
        {"op": "expect", "label": "several items: no checksum and no permission rows", "infoLacks": ["Checksum\t", "Owner\t"]},

        # The next Get Info starts with the last algorithm picked (settings.json keeps it).
        {"op": "settings", "set": {"infoChecksumAlgorithm": "md5"}},
        *info(["Brand guide.pdf"]),
        {"op": "expect", "label": "MD5 last time: MD5 first now", "infoContains": ["Checksum\tMD5 ▾"]},
        {"op": "settings", "set": {"infoChecksumAlgorithm": "sha256"}},
        {"op": "infoClose"},
        {"op": "expect", "label": "memory stays in budget after the info suite", "memoryBelowMB": 125},
    ]


def cloud_suite(fx: dict) -> list:
    """Cloud status (SPEC 3, Cloud status; roadmap R7): the badge of each sync state, in the list and the thumbnails;
    only the rows on screen are read; Download Now and Remove Download from the right-click menu, the File menu and the
    top bar, each offered only when it has something to do; a local folder offers neither; a Settings switch for each.
    QA can't make real cloud files and must never download or evict one: the `cloudStatus` op stands in for macOS's
    keys, and the commands only record what they would ask macOS for."""
    B = fx["B"]
    if not fx["A"]:
        return []  # listing the suite names only: no fixtures to build
    root = Path(fx["A"]).parent.parent / "cloud-fixture"
    cloud = root / "Dropbox"
    many = root / "Many"
    (cloud / "Team folder").mkdir(parents=True, exist_ok=True)
    many.mkdir(parents=True, exist_ok=True)
    states = {"Brief.pdf": "cloudOnly", "Budget 2027.xlsx": "downloading", "Draft.docx": "uploading", "Notes.md": "conflict",
              "Plan.txt": "error", "Team folder": "shared", "Synced.txt": "synced"}
    for name in states:
        if name != "Team folder":
            (cloud / name).write_text(name + "\n", encoding="utf-8")
    for i in range(600):
        (many / f"file-{i:04d}.txt").write_text("x", encoding="utf-8")
    badges = {"Brief.pdf": "cloudOnly", "Budget 2027.xlsx": "downloading", "Draft.docx": "uploading", "Notes.md": "conflict",
              "Plan.txt": "error", "Team folder": "shared", "Synced.txt": ""}
    on = {"cloudBadges": True}
    return [
        {"op": "settings", "set": on},
        {"op": "navigate", "pane": 1, "path": B},
        # 1. 600 cloud files: only the rows on screen are read (about 1.7 ms each on a real File Provider folder).
        {"op": "navigate", "pane": 0, "path": str(many)},
        {"op": "cloudStatus", "pane": 0, "folder": str(many), "states": {f"file-{i:04d}.txt": "cloudOnly" for i in range(600)}},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "600 cloud-only files: the rows on screen show the badge", "cloudBadges": {"file-0000.txt": "cloudOnly", "file-0010.txt": "cloudOnly"}},
        {"op": "expect", "label": "and only those rows were read, not the whole folder", "cloudReadsAtLeast": 10, "cloudReadsAtMost": 150},

        # 2. Each state's badge after the name, with its tooltip; a synced file shows none.
        {"op": "navigate", "pane": 0, "path": str(cloud)},
        {"op": "cloudStatus", "pane": 0, "folder": str(cloud), "states": states},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "a badge for cloud-only, downloading, uploading, conflict, error and shared; none when synced", "cloudBadges": badges},
        {"op": "select", "pane": 0, "names": ["Notes.md"]},
        {"op": "shots", "name": "cloud-01-badges"},
        {"op": "key", "keys": "cmd+3"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "the thumbnails show the same badges in each tile's corner", "thumbCloud": badges},
        {"op": "shots", "name": "cloud-02-thumbnails"},
        {"op": "key", "keys": "cmd+5"},
        {"op": "wait", "ms": 400},

        # 3. Download Now: only for what isn't downloaded. Picked from the right-click menu.
        {"op": "select", "pane": 0, "names": ["Brief.pdf"]},
        {"op": "contextPick", "pane": 0, "has": ["Download Now"], "lacks": ["Remove Download"], "pick": "Download Now",
         "label": "a cloud-only file offers Download Now, not Remove Download"},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "Download Now asked macOS to download it; synced now, the badge goes",
         "cloudCalls": ["download Brief.pdf"], "cloudBadges": {"Brief.pdf": ""}, "statusContains": "Downloading 1 item"},

        # 4. Remove Download: a synced file's local copy is freed (evicted, never deleted); it stays in the cloud.
        {"op": "select", "pane": 0, "names": ["Synced.txt"]},
        {"op": "contextPick", "pane": 0, "has": ["Remove Download"], "lacks": ["Download Now"], "pick": "Remove Download",
         "label": "a downloaded, synced file offers Remove Download"},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "Remove Download evicted it: cloud-only now, the file still there",
         "cloudCalls": ["download Brief.pdf", "removeDownload Synced.txt"], "cloudBadges": {"Synced.txt": "cloudOnly"},
         "exists": str(cloud / "Synced.txt"), "statusContains": "stays in the cloud"},
        {"op": "shots", "name": "cloud-03-after-commands"},

        # 5. A file with changes still to upload (or in conflict) keeps its copy: neither command is offered.
        {"op": "select", "pane": 0, "names": ["Draft.docx"]},
        {"op": "contextPick", "pane": 0, "lacks": ["Download Now", "Remove Download"],
         "label": "an uploading file offers neither: its local changes are never thrown away"},
        {"op": "select", "pane": 0, "names": ["Notes.md", "Draft.docx", "Synced.txt"]},
        {"op": "contextPick", "pane": 0, "has": ["Download Now"], "lacks": ["Remove Download"],
         "label": "a mixed selection offers only what applies to some of it"},
        # Remove Download on a mix from the File menu: only the safe ones would go; here none are, so nothing is asked.
        {"op": "select", "pane": 0, "names": ["Notes.md", "Draft.docx"]},
        {"op": "mainMenu", "menu": "File", "has": ["Download Now", "Remove Download"], "enabled": ["Download Now", "Remove Download"],
         "label": "File > Download Now and Remove Download, enabled in a cloud folder"},
        {"op": "menu", "path": ["File", "Remove Download"], "press": True},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "Remove Download leaves a conflict and an upload alone, and says so",
         "cloudCalls": ["download Brief.pdf", "removeDownload Synced.txt"], "statusContains": "Nothing to remove"},

        # 6. The top bar's Cloud buttons (Customize Toolbar), the mouse route.
        {"op": "toolbarItems", "add": ["cloud"]},
        {"op": "cloudStatus", "pane": 0, "folder": str(cloud), "states": {"Brief.pdf": "cloudOnly"}},
        {"op": "select", "pane": 0, "names": ["Brief.pdf"]},
        {"op": "expect", "label": "the Cloud buttons can run on a cloud selection", "canRun": {"cloudDownload": True, "cloudRemoveDownload": True}},
        {"op": "bar", "id": "cloudDownload"},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "the top bar's Download button downloads it",
         "cloudCalls": ["download Brief.pdf", "removeDownload Synced.txt", "download Brief.pdf"], "cloudBadges": {"Brief.pdf": ""}},
        {"op": "shots", "name": "cloud-04-top-bar"},

        # 7. A local folder: no badge, no command.
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "selectAll", "pane": 0},
        {"op": "expect", "label": "a local folder: the Cloud buttons are greyed", "canRun": {"cloudDownload": False, "cloudRemoveDownload": False}},
        {"op": "contextPick", "pane": 0, "lacks": ["Download Now", "Remove Download"], "label": "and the right-click menu has neither"},
        {"op": "toolbarItems", "remove": ["cloud"]},

        # 8. The switch in Settings > Browsing, driven as a click; the commands stay.
        {"op": "navigate", "pane": 0, "path": str(cloud)},
        {"op": "cloudStatus", "pane": 0, "folder": str(cloud), "states": states},
        {"op": "wait", "ms": 500},
        {"op": "settingsShots", "pane": "browsing/cloudBadges", "name": "cloud-05-settings"},
        {"op": "settingsSet", "key": "cloudBadges", "value": False},
        {"op": "expect", "label": "Settings > Browsing: badges off", "cloudBadges": {k: "" for k in badges}},
        {"op": "select", "pane": 0, "names": ["Brief.pdf"]},
        {"op": "expect", "label": "the Cloud button still works with badges off", "canRun": {"cloudDownload": True}},
        {"op": "shots", "name": "cloud-06-off"},
        {"op": "settingsSet", "key": "cloudBadges", "value": True},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "back on from Settings", "cloudBadges": badges, "canRun": {"cloudDownload": True}},
        {"op": "wait", "ms": 3000},
        {"op": "measure", "pane": 0},
        {"op": "expect", "label": "memory under 125 MB", "memoryBelowMB": 125},
    ]


def icons_suite(fx: dict) -> list:
    """Interface icons (SPEC 3, Icons): Phosphor and the Filee symbols, the duotone accents, the weight rule and the SF
    Symbols fallback, each set from Settings > Look and shot in light and dark (the window and 3x close-ups of the
    command bar, sidebar and title bar). Fake volumes (demoVolumes): no real disk shows."""
    A, B = fx["A"], fx["B"]
    backup = str(Path(A).parent / "Backup")
    Path(backup).mkdir(parents=True, exist_ok=True)
    volumes = [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True},
               {"name": "Backup", "path": backup, "free": "1.2 TB", "local": True}]

    def close_ups(name: str) -> list:
        return [{"op": "closeUp", "target": t, "name": f"{name}-{t}"} for t in ("topBar", "sidebar", "title")]

    return [
        {"op": "demoVolumes", "volumes": volumes},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "command", "id": "stackAdd"},
        {"op": "expect", "label": "every icon in icons.json ships (its weights, duotone layers, an SF Symbol) and the title "
                                  "bar shows the chevrons", "iconsResolve": True},
        {"op": "expect", "label": "default: Phosphor", "iconSet": "phosphor"},
        {"op": "expect", "label": "default: Filee's features in duotone with the accent", "featureDuotone": True},
        {"op": "expect", "label": "weight: Bold at 16 pt, Regular at 24 pt", "iconWeights": {"16": "bold", "12": "bold", "24": "regular"}},
        # The idle budget (125 MB, CLAUDE.md Facts) with every Phosphor icon drawn, before any screenshot: the 1st
        # "shots" step adds about 54 MB with either icon set (full-window bitmaps and 2 theme switches; measured on
        # DJMac-3, 20th December 2026: 53 MB idle with Phosphor, 56 MB with SF Symbols). The budgets suite is the full gate.
        {"op": "wait", "ms": 1000},
        {"op": "expect", "label": "memory under 125 MB with the Phosphor icons drawn", "memoryBelowMB": 125},
        {"op": "shots", "name": "icons-01-phosphor"},
        *close_ups("icons-01-phosphor"),
        {"op": "settingsShow", "pane": "look/iconSet"},
        {"op": "settingsControls", "label": "Settings > Look shows Filee's icons, auto weight, soft fill on",
         "want": {"iconSet": "phosphor", "iconWeight": "auto", "duotoneSymbols": True}},
        {"op": "settingsShots", "pane": "look/iconSet", "name": "icons-02-settings"},

        # The duotone switch: the features go back to plain template icons.
        {"op": "settingsSet", "key": "duotoneSymbols", "value": False, "label": "Settings > Look: Soft fill in icons off"},
        {"op": "expect", "label": "duotone off: features are plain template icons", "featureDuotone": False},
        {"op": "settingsControls", "label": "the switch shows it", "want": {"duotoneSymbols": False}},
        *close_ups("icons-03-no-duotone"),

        # The weight, from settings.json: Regular everywhere.
        {"op": "settings", "set": {"iconWeight": "regular"}},
        {"op": "expect", "label": "iconWeight regular: Regular at 16 pt too", "iconWeights": {"16": "regular", "24": "regular"}},
        *close_ups("icons-04-regular"),
        {"op": "settings", "set": {"iconWeight": "auto"}},

        # The SF Symbols set: Apple's icons everywhere, no duotone.
        {"op": "settingsSet", "key": "iconSet", "value": "system", "label": "Settings > Look: Apple's icons"},
        {"op": "expect", "label": "SF Symbols set", "iconSet": "system", "featureDuotone": False},
        {"op": "shots", "name": "icons-05-sf-symbols"},
        *close_ups("icons-05-sf-symbols"),

        # And back: Phosphor with duotone.
        {"op": "settingsSet", "key": "iconSet", "value": "phosphor", "label": "back to Filee's own"},
        {"op": "settingsSet", "key": "duotoneSymbols", "value": True, "label": "soft fill on"},
        {"op": "expect", "label": "Phosphor and duotone again", "iconSet": "phosphor", "featureDuotone": True},
        {"op": "command", "id": "viewSizes"},
        {"op": "wait", "ms": 800},
        {"op": "shots", "name": "icons-06-size-browser"},
        {"op": "command", "id": "viewList"},
    ]


def topbar_suite(fx: dict) -> list:
    """The top bar (SPEC 3, Top bar; DJ's Keep list, PR 3): 1 row of capsules in the window's toolbar, the folder's name
    and path, every button greyed by canRun and lit by isOn, the filter field, Show toolbar labels from Settings and from
    the right-click menu, Customize Toolbar, the » overflow at narrow widths, and the idle memory budget. Each state is
    shot in light and dark (the window, a 3x close-up of the bar, and macOS's own picture of the window with its glass)."""
    A, B = fx["A"], fx["B"]

    def shots(name: str) -> list:
        # The window and a 3x close-up of the bar, each in light and dark. (windowShot, macOS's own picture with the
        # glass, isn't used: with Stage Manager on, a window in the background is captured as its tilted thumbnail.)
        return [{"op": "shots", "name": name},
                {"op": "closeUp", "target": "topBar", "name": name + "-bar"}]

    return [
        {"op": "settings", "set": {"toolbarLabels": False}},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": []},
        {"op": "expect", "label": "the default bar: Back/Forward, the folder, views, Sort, files, Filee, panes, filter",
         "topBarOrder": ["nav", "title", "flexible", "views", "sort", "files", "filee", "panes", "filter"]},
        {"op": "expect", "label": "the folder's name and its path in the bar, the panes below it", "titleBar": True},
        {"op": "expect", "label": "icons only by default", "toolbarLabels": False},
        # Memory before any screenshot (the 1st shots step adds about 54 MB: icon-foundation notes).
        {"op": "wait", "ms": 1000},
        {"op": "expect", "label": "memory under 125 MB with the top bar drawn", "memoryBelowMB": 125},
        {"op": "expect", "label": "nothing selected: Copy, Trash and Copy to Other greyed, Paste greyed, views and panes on",
         "barEnabled": {"copy": False, "trash": False, "copyToOther": False, "pasteHere": False, "back": False,
                        "viewList": True, "toggleSidebar": True, "newMenu": True, "sortMenu": True, "stackMenu": True},
         "barOn": {"viewList": True, "viewColumns": False, "toggleSidebar": True, "toggleDualPane": True, "togglePreview": False}},
        {"op": "barMouse", "id": "trash", "label": "a click on the greyed Trash does nothing",
         "voice": {"role": "AXButton", "label": "Trash", "enabled": False}},
        {"op": "expect", "exists": A + "/alpha.txt"},
        *shots("topbar-01-icons"),
        # As in the front window: QA never brings Filee to the front, where the buttons have their full strength.
        {"op": "barFront", "on": True}, *shots("topbar-01-front"), {"op": "barFront", "on": False},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "expect", "label": "a selection: Copy, Trash and Copy to Other on; the tooltips name where files go",
         "barEnabled": {"copy": True, "trash": True, "copyToOther": True},
         "barTips": {"copyToOther": "in the other pane", "pasteHere": "Paste into"}},
        {"op": "bar", "id": "copy"},
        {"op": "expect", "label": "Copy lights Paste", "barEnabled": {"pasteHere": True}},
        {"op": "bar", "id": "viewColumns"},
        {"op": "expect", "label": "the Columns button: columns, lit, List off", "view": "columns",
         "barOn": {"viewColumns": True, "viewList": False}},
        # The buttons are drawn by Filee: a press with mouse events, the keyboard, and what VoiceOver gets.
        {"op": "barMouse", "id": "viewList", "label": "a click on List", "voice": {"role": "AXRadioButton", "label": "List", "enabled": True, "on": True}},
        {"op": "expect", "label": "shows the list", "view": "list", "barOn": {"viewList": True, "viewColumns": False}},
        {"op": "barMouse", "id": "viewColumns", "out": True, "label": "a press on Columns let go beside it",
         "voice": {"role": "AXRadioButton", "on": False}},
        {"op": "expect", "label": "does nothing", "view": "list"},
        {"op": "keyFocus", "focus": "viewList", "keys": ["right", "space"], "label": "the keyboard on the views: → and Space"},
        {"op": "expect", "label": "press Columns", "view": "columns", "barOn": {"viewColumns": True}},
        {"op": "keyFocus", "keys": ["esc"], "inFiles": True, "label": "Esc goes back to the files"},
        {"op": "bar", "id": "viewList"},
        {"op": "bar", "id": "togglePreview"},
        {"op": "expect", "label": "the Preview button shows the preview, lit", "preview": True, "barOn": {"togglePreview": True}},
        {"op": "bar", "id": "togglePreview"},
        {"op": "expect", "label": "and hides it", "preview": False, "barOn": {"togglePreview": False}},
        {"op": "navigate", "pane": 0, "path": A + "/sub"},
        {"op": "expect", "label": "the bar follows the folder; Back lights", "titleBar": True, "barEnabled": {"back": True}},
        {"op": "bar", "id": "back"},
        {"op": "expect", "label": "the Back button goes back", "path": A},
        {"op": "barMenu", "id": "stackMenu", "pick": "Add Selection to Drop Stack", "label": "Stack ▾ lists the drop stack's commands"},
        {"op": "expect", "label": "Stack ▾ > Add puts the selection on the drop stack", "stackNames": ["alpha.txt"]},
        {"op": "barMenu", "id": "stackMenu", "pick": "Clear Drop Stack"},
        {"op": "expect", "label": "Stack ▾ > Clear empties it", "stackNames": []},

        # The filter field: typed there or in the files, the same filter.
        {"op": "filterField", "text": "alp"},
        {"op": "expect", "label": "typing in the filter field filters the folder", "query": "alp", "visible": 1},
        *shots("topbar-02-filter"),
        {"op": "filterField", "text": ""},
        {"op": "expect", "label": "an empty field shows everything", "query": "", "filterField": ""},
        {"op": "type", "text": "bet"},
        {"op": "expect", "label": "typing in the files shows in the field", "query": "bet", "filterField": "bet"},
        {"op": "key", "keys": "escape"},
        {"op": "expect", "label": "Esc clears both", "query": "", "filterField": ""},

        # Labels: from the right-click menu, then from Settings.
        {"op": "toolbarMenu", "checked": "Icon Only", "pick": "Icon and Text", "label": "right-click a capsule: Icon and Text"},
        {"op": "expect", "label": "Icon and Text: a word beside each icon, saved in settings.json", "toolbarLabels": True},
        {"op": "toolbarMenu", "checked": "Icon and Text"},
        {"op": "barLayout", "label": "with labels at 1400 px: no capsule over another"},
        *shots("topbar-03-labels"),
        {"op": "settingsSet", "key": "toolbarLabels", "value": False},
        {"op": "expect", "label": "Settings > Window > Words beside toolbar icons off: icons only again", "toolbarLabels": False},
        {"op": "settingsSet", "key": "toolbarLabels", "value": True},
        {"op": "expect", "label": "and on", "toolbarLabels": True},
        {"op": "command", "id": "toggleToolbarLabels"},
        {"op": "expect", "label": "View > Toolbar Labels switches them too", "toolbarLabels": False},

        # Customize Toolbar: the old command bar's buttons go back in.
        {"op": "toolbarItems", "add": ["edit", "history"]},
        {"op": "expect", "label": "Customize Toolbar adds Edit and Undo/Redo before the filter",
         "topBarOrder": ["nav", "title", "flexible", "views", "sort", "files", "filee", "panes", "edit", "history", "filter"],
         "barEnabled": {"cut": True, "rename": True, "undo": False}},
        {"op": "bar", "id": "rename"},
        {"op": "expect", "label": "the Rename button opens the name in place", "editing": True},
        {"op": "key", "keys": "escape"},
        {"op": "toolbarItems", "remove": ["edit", "history"]},
        {"op": "expect", "label": "and takes them out", "topBarOrder": ["nav", "title", "flexible", "views", "sort", "files", "filee", "panes", "filter"]},

        # Type filter highlighted in its capsule while it narrows the listing.
        {"op": "toolbarItems", "add": ["type"]},
        {"op": "barMenu", "id": "typeMenu", "pick": "Images"},
        {"op": "expect", "label": "Type ▾ > Images: the button says Images and is lit, icons only too",
         "types": "images", "barTitle": {"typeMenu": "Images"}, "barOn": {"typeMenu": True}, "toolbarLabels": False},
        {"op": "barMenu", "id": "typeMenu", "pick": "All Files"},
        {"op": "toolbarItems", "remove": ["type"]},

        # Hidden and shown: the panes move up into its room and back.
        {"op": "command", "id": "toggleToolbar"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "View > Show or Hide Toolbar hides the top bar", "toolbar": False},
        {"op": "shots", "name": "topbar-04-hidden"},
        {"op": "command", "id": "toggleToolbar"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "and shows it again", "toolbar": True, "titleBar": True},
    ] + [step for width in (1000, 800, 640) for step in [
        {"op": "window", "width": width, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "barLayout", "label": f"top bar at {width} px: the rest in », Back/Forward and the folder stay",
         **({"minOverflow": 1} if width == 640 else {})},
        *shots(f"topbar-05-{width}"),
    ]] + [
        {"op": "window", "width": 1400, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "barLayout", "label": "back at 1400 px: every default group in the bar", "maxOverflow": 0},
    ]


def navigation_suite(fx: dict) -> list:
    """Navigation (SPEC 3 and 6; DJ's Keep list, PR 5): the drive bar above each pane's tabs, Locations (cloud folders,
    disks, the Trash), Recent folders in the sidebar and Go > Recent Folders, Tags, the path bar's ▾ folder menus, and a
    Settings switch for each. Made-up drives and cloud folders (demoVolumes): no real disk or account shows.
    The tag search runs on the whole Mac, so no screenshot is taken of its results."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    base = Path(A).parent
    backup = base / "Backup"
    (backup / "Photos").mkdir(parents=True, exist_ok=True)
    clouds = base / "Clouds"
    old_copy = "iCloudDrive-iCloudDrive (8-2-26 5:34 PM)"
    for d in ("Dropbox", "GoogleDrive-demo@example.com", "iCloud", old_copy):
        (clouds / d).mkdir(parents=True, exist_ok=True)
    backup, photos = str(backup), str(backup / "Photos")
    volumes = [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True},
               {"name": "Backup", "path": backup, "free": "1.2 TB", "local": True}]
    demo_clouds = [{"provider": "Dropbox", "account": "", "path": str(clouds / "Dropbox")},
                   {"provider": "Google Drive", "account": "demo@example.com", "path": str(clouds / "GoogleDrive-demo@example.com")},
                   {"provider": "iCloud Drive", "account": "", "path": str(clouds / "iCloud")},
                   {"provider": "Old iCloud", "account": "8-2-26 5:34 PM", "path": str(clouds / old_copy)}]
    sections = ["Favourites", "Workspaces", "Locations", "Recent", "Tags", "Drop Stack"]
    on = {"driveBar": True, "sidebarLocations": True, "locationProviderIcons": False,
          "sidebarRecent": True, "sidebarTags": True}
    return [
        {"op": "settings", "set": on},
        {"op": "demoVolumes", "volumes": volumes, "clouds": demo_clouds},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "memory under 125 MB with the drive bars and the new sidebar", "memoryBelowMB": 125},

        # Locations: the cloud folders, then the disks, then the Trash; Recent and Tags under them.
        {"op": "expect", "label": "the sidebar: Favourites, Workspaces, Locations, Recent, Tags, Drop Stack", "sidebarSections": sections},
        {"op": "expect", "label": "Locations: the cloud folders, then the disks, then the Trash (no AirDrop)",
         "sidebarRows": {"Locations": ["Dropbox", "Google Drive", "iCloud Drive", "Old iCloud", "Macintosh HD", "Backup", "Trash"]}},
        {"op": "expect", "label": "an old iCloud Drive copy: named apart from the real one, its date in grey",
         "cloudCell": {"name": "Old iCloud", "detail": "8-2-26 5:34 PM", "accent": True,
                       "tooltipStarts": "Old iCloud (8-2-26 5:34 PM)"}},
        {"op": "expect", "label": "a cloud folder: 1 accent cloud, the account in grey, the full name on hover",
         "cloudCell": {"name": "Google Drive", "detail": "demo@example.com", "accent": True,
                       "tooltipStarts": "Google Drive (demo@example.com)"}},
        {"op": "expect", "label": "Tags: Finder's colours in Finder's order", "sidebarRowsStart": {"Tags": ["Red", "Orange", "Yellow"]}},
        {"op": "shots", "name": "nav-01-sidebar"},
        {"op": "sidebarOpen", "section": "Locations", "row": "Dropbox"},
        {"op": "expect", "label": "a click on a cloud folder opens it", "path": str(clouds / "Dropbox")},
        {"op": "navigate", "pane": 0, "path": A},

        # The drive bar: the sidebar's disks above each pane's tabs.
        {"op": "expect", "label": "the drive bar is above the tabs, with the sidebar's disks", "driveBar": True,
         "drives": ["Macintosh HD", "Backup"], "driveCurrent": "Macintosh HD"},
        {"op": "expect", "label": "the other pane has its own drive bar", "pane": 1, "driveBar": True, "driveCurrent": "Macintosh HD"},
        {"op": "drive", "pane": 0, "name": "Backup"},
        {"op": "expect", "label": "a click on a drive never opened goes to its top", "path": backup, "driveCurrent": "Backup"},
        {"op": "navigate", "pane": 0, "path": photos},
        {"op": "drive", "pane": 0, "name": "Macintosh HD"},
        {"op": "expect", "label": "a click on the startup disk goes back to the last folder there", "path": A,
         "driveCurrent": "Macintosh HD"},
        {"op": "drive", "pane": 0, "name": "Backup"},
        {"op": "expect", "label": "and Backup back to its last folder", "path": photos, "volumeMemory": {backup: photos}},
        {"op": "drive", "pane": 0, "name": "Backup"},
        {"op": "expect", "label": "a second click on the drive it's on goes to its top", "path": backup},
        # A tab brought to the front counts as the last folder shown on its drive (Codex, PR 27).
        {"op": "navigate", "pane": 0, "path": photos},
        {"op": "addTabs", "pane": 0, "count": 1},
        {"op": "navigate", "pane": 0, "path": backup},
        {"op": "tab", "pane": 0, "action": "select", "tab": 0, "label": "back to the Photos tab"},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "drive", "pane": 0, "name": "Backup"},
        {"op": "expect", "label": "the drive goes back to the folder of the tab last shown on it", "path": photos},
        {"op": "tab", "pane": 0, "action": "close", "tab": 1},
        {"op": "expect", "label": "1 tab again", "tabs": 1},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "drop", "paths": [A + "/alpha.txt"], "copy": True},
        {"op": "waitIdle"},
        {"op": "expect", "label": "files dropped on a drive are copied onto it", "exists": [backup + "/alpha.txt", A + "/alpha.txt"]},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "drop", "paths": [backup + "/alpha.txt"], "refused": True},
        {"op": "expect", "label": "a drop onto the folder that already holds the file is refused", "exists": backup + "/alpha.txt"},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "menu",
         "items": ["Open “Backup”", "Open the Top of the Drive", "Open in Other Pane", "Reveal in Finder", "Disk Colour",
                   "Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Pink", "Teal", "Grey", "", "Automatic", "",
                   "Colour Panes by Disk", "Location Colours Settings…", "", "Drive Bar Settings…"]},
        {"op": "drive", "pane": 0, "name": "Backup", "action": "menu", "pick": "Open in Other Pane"},
        {"op": "expect", "label": "a drive's right-click Open in Other Pane", "pane": 1, "path": backup, "driveCurrent": "Backup"},
        {"op": "shots", "name": "nav-02-drive-bar"},

        # Recent: 1 list for both panes, newest first, in the sidebar and in Go > Recent Folders.
        {"op": "expect", "label": "Recent: the folders both panes showed, newest first",
         "recentFirst": [backup, photos, A], "sidebarRowsStart": {"Recent": ["Backup", "Photos", "A"]}},
        {"op": "recentMenu", "starts": ["Backup", "Photos", "A"], "pick": "A"},
        {"op": "expect", "label": "Go > Recent Folders opens a folder in the active pane", "path": A},
        {"op": "sidebarMenu", "section": "Recent", "row": "Photos", "pick": "Remove from Recent"},
        {"op": "expect", "label": "Recent: right-click Remove from Recent", "sidebarRowsLack": {"Recent": ["Photos"]}},
        {"op": "sidebarOpen", "section": "Recent", "row": "Backup"},
        {"op": "expect", "label": "a click on a recent folder opens it", "path": backup},
        {"op": "sidebarButton", "tip": "Clear the recent folders"},
        {"op": "expect", "label": "the Recent heading's ✕ clears the list", "sidebarRows": {"Recent": []}},
        {"op": "recentMenu", "items": ["No Recent Folders"]},
        {"op": "navigate", "pane": 0, "path": A},

        # Tags: a click lists the files with that tag, from Spotlight, on the whole Mac.
        {"op": "sidebarMenu", "section": "Tags", "row": "Red", "items": ["Show Files Tagged “Red”", "Show Them in the Other Pane", "", "Tags Settings…"]},
        {"op": "sidebarOpen", "section": "Tags", "row": "Red"},
        {"op": "expect", "label": "a click on Red: a Spotlight search for tag:Red on the whole Mac", "isSearch": True,
         "searchText": "tag:Red", "searchEngine": "spotlight", "searchScopeTitle": "Whole Mac"},
        {"op": "navigate", "pane": 0, "path": A},

        # The way to the setting itself (item 76): a tag's menu, and each section title's.
        {"op": "sidebarMenu", "section": "Tags", "row": "Red", "pick": "Tags Settings…"},
        {"op": "settingsAt", "setting": "sidebarTags", "pane": "sidebar", "label": "a tag's right-click > Tags Settings… opens Settings on Tags"},
        {"op": "sidebarMenu", "section": "Locations", "items": ["Locations Settings…"], "pick": "Locations Settings…"},
        {"op": "settingsAt", "setting": "sidebarLocations", "pane": "sidebar", "label": "right-click the Locations title: Settings on Locations"},
        {"op": "shots", "target": "settings", "name": "nav-07-settings-from-menu"},
        {"op": "sidebarMenu", "section": "Favourites", "items": ["Favourites Settings…"], "pick": "Favourites Settings…"},
        {"op": "settingsAt", "setting": "favourites", "pane": "sidebar", "label": "and the Favourites title: Settings on the favourites"},

        # The Trash in Locations takes drops.
        {"op": "sidebarDrop", "paths": [A + "/beta.md"], "row": "~/.Trash"},
        {"op": "expect", "label": "files dropped on the Trash go to the Trash", "missing": A + "/beta.md"},

        # The path bar's folder menus: the › after a folder lists the folders inside it, the current folder's too.
        {"op": "expect", "label": "a › follows the current folder", "trailingArrow": True},
        {"op": "crumbMenu", "title": "A", "contains": ["sub"], "pick": "sub"},
        {"op": "expect", "label": "the › after the current folder lists its folders; a pick opens it", "path": A + "/sub"},
        {"op": "crumbMenu", "title": "A", "contains": ["sub"]},
        {"op": "expect", "label": "the › after a parent lists the folders beside this one", "path": A + "/sub"},
        {"op": "shots", "name": "nav-03-path-menus"},

        # A Settings switch for each.
        {"op": "settingsShots", "pane": "sidebar/sidebarLocations", "name": "nav-04-settings"},
        {"op": "settingsSet", "key": "driveBar", "value": False},
        {"op": "expect", "label": "Settings > Window: the drive bar off, the tabs move up", "driveBar": False},
        {"op": "settingsSet", "key": "sidebarLocations", "value": False},
        {"op": "expect", "label": "Settings > Sidebar: Volumes (the disks only) instead of Locations",
         "sidebarRows": {"Volumes": ["Macintosh HD", "Backup"]}},
        {"op": "settingsSet", "key": "sidebarRecent", "value": False},
        {"op": "settingsSet", "key": "sidebarTags", "value": False},
        {"op": "expect", "label": "Settings > Sidebar: Recent and Tags off",
         "sidebarSections": ["Favourites", "Workspaces", "Volumes", "Drop Stack"]},
        {"op": "shots", "name": "nav-05-all-off"},
        {"op": "settingsShots", "pane": "sidebar/sidebarLocations", "name": "nav-06-settings-off"},
        {"op": "settingsSet", "key": "sidebarLocations", "value": True},
        {"op": "settingsSet", "key": "locationProviderIcons", "value": True},
        {"op": "expect", "label": "macOS icons for cloud folders: the icon macOS gives the folder, not the accent cloud",
         "cloudCell": {"name": "Google Drive", "accent": False}},
        {"op": "settingsSet", "key": "locationProviderIcons", "value": False},
        {"op": "settingsSet", "key": "driveBar", "value": True},
        {"op": "settingsSet", "key": "sidebarRecent", "value": True},
        {"op": "settingsSet", "key": "sidebarTags", "value": True},
        {"op": "expect", "label": "all back on from Settings", "sidebarSections": sections, "driveBar": True, "trailingArrow": True,
         "cloudCell": {"name": "Google Drive", "accent": True}},
    ]


def menus_suite(fx: dict) -> list:
    """Paste Undo and the menu quick wins (Keep plan PR 1), all through the main menu as a click reaches it: Edit > Undo
    and Redo after a paste, View > Sort By, View > Show or Hide Path Bar, Window > Transfers, and their Settings switches.
    Shots in light and dark (menus-<n>-light.png, -dark.png). Only the fixture folders."""
    A, B = fx["A"], fx["B"]

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    def menu(path: list, **kw) -> dict:
        return {"op": "menu", "path": path, **kw}

    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        menu(["Edit", "Undo"], enabled=False, label="Edit > Undo is greyed while nothing can be undone"),

        # 1. Copy, Paste, then Edit > Undo with the mouse: the pasted copies go, the originals stay.
        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
        {"op": "edit", "action": "copy"},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "edit", "action": "paste"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Paste copies the 2 files into B", "exists": [B + "/alpha.txt", B + "/beta.md"]},
        shots("menus-01-pasted"),
        menu(["Edit", "Undo"], enabled=True, titlePrefix="Undo Create 2 Items",
             label="after the paste Edit > Undo is on and says what it undoes"),
        menu(["Edit", "Undo"], press=True, label="click Edit > Undo"),
        {"op": "waitIdle"},
        {"op": "expect", "label": "Edit > Undo after a paste removes the copies, the originals stay",
         "missing": [B + "/alpha.txt", B + "/beta.md"], "exists": [A + "/alpha.txt", A + "/beta.md"]},
        shots("menus-02-paste-undone"),
        menu(["Edit", "Redo"], enabled=True, press=True, label="click Edit > Redo"),
        {"op": "waitIdle"},
        {"op": "expect", "label": "Edit > Redo brings the copies back", "exists": [B + "/alpha.txt", B + "/beta.md"]},
        menu(["Edit", "Undo"], press=True, label="and Edit > Undo takes them away again"),
        {"op": "waitIdle"},
        {"op": "expect", "label": "the copies are gone again", "missing": [B + "/alpha.txt", B + "/beta.md"]},

        # Cut, Paste, Edit > Undo: the file moves back.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "edit", "action": "cut"},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "edit", "action": "paste"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Cut and Paste move the file", "exists": B + "/alpha.txt", "missing": A + "/alpha.txt"},
        menu(["Edit", "Undo"], titlePrefix="Undo Move", press=True, label="click Edit > Undo Move"),
        {"op": "waitIdle"},
        {"op": "expect", "label": "Edit > Undo after a cut and paste moves the file back",
         "exists": A + "/alpha.txt", "missing": B + "/alpha.txt"},

        # 2. View > Sort By: in the menu bar from launch (menu search finds it), the Sort button's items, with check marks.
        {"op": "navigate", "pane": 0, "path": A},
    ]
    for title in ["Name", "Kind", "Extension", "Size", "Date Modified", "Date Added", "Date Created", "Item Count",
                  "Ascending", "Descending"]:
        steps.append(menu(["View", "Sort By", title], enabled=True, label=f"View > Sort By > {title} is in the menu bar"))
    steps += [
        menu(["View", "Sort By", "Name"], checked=True, label="the current sort has the check mark"),
        menu(["View", "Sort By", "Size"], press=True, label="click View > Sort By > Size"),
        {"op": "expect", "label": "View > Sort By > Size sorts largest first", "sort": "size", "ascending": False},
        menu(["View", "Sort By", "Size"], checked=True, label="Size has the check mark now"),
        menu(["View", "Sort By", "Name"], checked=False, label="and Name has none"),
        menu(["View", "Sort By", "Descending"], checked=True, label="Descending is checked"),
        shots("menus-03-sorted-by-size"),
        menu(["View", "Sort By", "Ascending"], press=True, label="click View > Sort By > Ascending"),
        {"op": "expect", "label": "the order flips", "sort": "size", "ascending": True},
        menu(["View", "Sort By", "Name"], press=True, label="click View > Sort By > Name"),
        {"op": "expect", "label": "back to A to Z", "sort": "name", "ascending": True},

        # 3. View > Show or Hide Path Bar (⌥⌘P), and its Settings switch.
        {"op": "expect", "label": "the path bar shows at first", "pathBar": True},
        menu(["View", "Show or Hide Path Bar"], checked=True, label="View > Show or Hide Path Bar is checked"),
        menu(["View", "Show or Hide Path Bar"], press=True, label="click View > Show or Hide Path Bar"),
        {"op": "expect", "label": "the path bar goes from both panes", "pathBar": False},
        {"op": "expect", "label": "in the other pane too", "pane": 1, "pathBar": False},
        menu(["View", "Show or Hide Path Bar"], checked=False, label="and its check mark goes"),
        shots("menus-04-no-path-bar"),
        {"op": "key", "keys": "cmd+l"},
        {"op": "expect", "label": "⌘L still opens the path for typing", "pathEditing": True},
        {"op": "key", "keys": "escape"},
        {"op": "expect", "label": "Escape hides the row again", "pathBar": False},
        {"op": "key", "keys": "alt+cmd+p"},
        {"op": "expect", "label": "⌥⌘P shows the path bar again", "pathBar": True},
        {"op": "settingsSet", "key": "pathBarVisible", "value": False},
        {"op": "expect", "label": "Settings > Window > Path bar off hides it", "pathBar": False},
        {"op": "settingsSet", "key": "pathBarVisible", "value": True},
        {"op": "expect", "label": "and on shows it", "pathBar": True},

        # 4. Window > Transfers (⌥⌘L): the progress panel any time, and its Settings switch.
        {"op": "expect", "label": "no Transfers panel while nothing runs", "transfersShown": False},
        menu(["Window", "Transfers"], checked=False, label="Window > Transfers is unchecked"),
        menu(["Window", "Transfers"], press=True, label="click Window > Transfers"),
        {"op": "expect", "label": "the panel opens and says nothing runs", "transfersShown": True,
         "transfersEmptyText": "No copies or moves running"},
        menu(["Window", "Transfers"], checked=True, label="and Window > Transfers is checked"),
        shots("menus-05-transfers-open"),
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "key", "keys": "f5"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a copy shows its row in the open panel", "exists": B + "/beta.md", "transferRows": 1},
        {"op": "wait", "ms": 5500},
        {"op": "expect", "label": "after the row goes the panel stays open", "transferRows": 0, "transfersShown": True,
         "transfersEmptyText": "No copies or moves running"},
        {"op": "key", "keys": "alt+cmd+l"},
        {"op": "expect", "label": "⌥⌘L closes it", "transfersShown": False},
        {"op": "settingsSet", "key": "transfersVisible", "value": True},
        {"op": "expect", "label": "Settings > Window > Keep the Transfers panel open shows it", "transfersShown": True},
        {"op": "settingsSet", "key": "pathBarVisible", "value": False},
        {"op": "settingsShots", "pane": "window", "name": "menus-06-settings-window"},
        {"op": "settingsSet", "key": "pathBarVisible", "value": True},
        {"op": "settingsSet", "key": "transfersVisible", "value": False},
        {"op": "expect", "label": "and off hides it", "transfersShown": False},
        {"op": "expect", "label": "memory stays in budget", "memoryBelowMB": 125},
    ]
    return steps


def macos27_suite(fx: dict, fallback: bool = False) -> list:
    """macOS 27.3 fixes (roadmap PR R1b: items 3, 6, 22), shot in light and dark.
    3: the square-corner override is gated by macOS version. On a tested macOS it is in place, and every Filee window
       and panel (main window, Settings, Get Info, Batch Rename, command palette) answers as settings.json says through
       open, square/rounded flips, theme switches and resizes: the crash test. "macos27-fallback" runs the same app with
       FILEE_QA_MACOS=27.4 (an untested release): no override at all, the system's rounded corners, Square greyed in
       Settings with a line saying why.
    6: menu icons: text only in the menu bar, icons in right-click menus (macOS 27 hides them unless told).
    22: Quick Look renders Markdown (macOS 27.3+): the side preview shows a .md file, and Quick Look draws it unlike the
       same text as .txt."""
    A = fx["A"]
    md = ""
    if A:
        folder = Path(A).parent / "markdown"
        folder.mkdir(parents=True, exist_ok=True)
        md = str(folder / "release-notes.md")
        Path(md).write_text("# Release notes\n\n## What's new\n\n- **Square corners** gated by macOS version\n"
                            "- Menu icons in right-click menus\n- Markdown previews\n\n> Quick Look draws this.\n\n"
                            "```\nfilee status --json\n```\n\n| Item | State |\n|---|---|\n| 3 | done |\n", encoding="utf-8")
    pre = "fallback-" if fallback else ""
    gate = {"installed": False, "note": True} if fallback else {"note": False}

    def shots(name: str, **kw) -> dict:
        return {"op": "shots", "name": "macos27-" + pre + name, **kw}

    def corners(label: str, effective: str, at_least: int = 1) -> dict:
        eff = "rounded" if fallback else effective
        return {"op": "cornersAll", "label": label, "effective": eff, "atLeast": at_least, **gate}

    steps = [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "settings", "set": {"windowCorners": "rounded", "cornerRadius": 4}},
        corners("rounded by default: no square mask on any window", "rounded"),
        {"op": "settings", "set": {"windowCorners": "square", "cornerRadius": 0}},
        corners("settings.json Square: the main window squares (fallback: stays rounded, no override)", "square"),
        shots("01-main-square"),
        # Every other Filee window and panel, open together with Square on.
        {"op": "settingsShow", "pane": "look/windowCorners"},
        {"op": "settingsShots", "pane": "look/windowCorners", "name": "macos27-" + pre + "02-settings-corners", "keepOpen": True},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "key", "keys": "cmd+i"},
        {"op": "wait", "ms": 500},
        {"op": "shots", "target": "info", "name": "macos27-" + pre + "03-info-square"},
        {"op": "select", "pane": 0, "names": ["IMG01.png", "IMG02.png"]},
        {"op": "key", "keys": "cmd+r"},
        {"op": "wait", "ms": 400},
        {"op": "shots", "target": "rename", "name": "macos27-" + pre + "04-rename-square"},
        corners("main window, Settings, Get Info and Batch Rename all answer the same", "square", 3),
        {"op": "renameCancel"},
        {"op": "wait", "ms": 300},
        {"op": "paletteOpen"},
        corners("the command palette too", "square", 2),
        {"op": "paletteClose"},
    ]
    # Flip square and rounded, switch the theme and resize, 6 times: no crash, every window still answers right.
    for i in range(6):
        sq = i % 2 == 0
        steps += [
            {"op": "settings", "set": {"windowCorners": "rounded" if sq else "square"}},
            {"op": "theme", "theme": "dark" if sq else "light", "quiet": True},
            {"op": "window", "width": 1200 if sq else 1400, "height": 800 if sq else 900},
            {"op": "wait", "ms": 150},
            corners(f"flip {i + 1}: still alive, every window right", "rounded" if sq else "square", 2),
        ]
    steps += [
        {"op": "settings", "set": {"windowCorners": "square"}},
        shots("05-after-flips"),
        {"op": "infoClose"},
        {"op": "settings", "set": {"windowCorners": "rounded", "cornerRadius": 4}},
        corners("back to rounded", "rounded"),

        # 6. Menu icons.
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "menuImages", "iconsAtLeast": 1,
         "label": "menu bar: text only (images hidden); right-click menus: icons shown (macOS 27+)"},

        # 22. Quick Look Markdown in the side preview.
        {"op": "navigate", "pane": 0, "path": str(Path(md).parent) if md else A},
        {"op": "command", "id": "togglePreview"},
        {"op": "select", "pane": 0, "names": ["release-notes.md"]},
        {"op": "wait", "ms": 1500},
        {"op": "command", "id": "togglePreviewTechnical"},
        {"op": "expect", "label": "the preview shows the Markdown file's details", "preview": True,
         "previewContains": ["release-notes.md", "Kind:", "Type ID: net.daringfireball.markdown"]},
        {"op": "command", "id": "togglePreviewTechnical"},
        {"op": "quickLookMarkdown", "path": md, "previewPath": md, "name": "macos27-" + pre + "06-quicklook",
         "label": "Quick Look renders Markdown (27.3+): the .md draws unlike the same text as .txt; the preview shows it"},
        shots("07-preview-markdown"),
        {"op": "windowShot", "name": "macos27-" + pre + "07-preview-markdown-window"},
        {"op": "command", "id": "togglePreview"},
        {"op": "expect", "label": "the preview hides again", "preview": False},
    ]
    return steps


def select_suite(fx: dict) -> list:
    """Roadmap R2: Select by Pattern (Edit menu, ⌃⌘A, the empty-space right-click) and the search box's Names /
    Contents switch, with their Settings rows. Shots in light and dark (select-<n>-light.png, -dark.png). Only the
    fixture folders: Settings > Browsing first keeps searches in the folder they start from, and the fixtures sit in
    $TMPDIR, which Spotlight never indexes, so a Contents search there shows its explanation."""
    A = fx["A"]

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    pngs = ["IMG01.png", "IMG02.png", "IMG03.png"]
    return [
        {"op": "navigate", "pane": 1, "path": fx["B"]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "A: 8 items shown", "visible": 8},
        # Edit > Select by Pattern…, clicked: the sheet.
        {"op": "menu", "path": ["Edit", "Select by Pattern"], "enabled": True, "press": True, "label": "Edit > Select by Pattern…"},
        {"op": "selectPattern", "text": "*.png", "statusContains": "3 of 8 match", "button": "Select 3",
         "shot": "select-01-wildcards", "label": "*.png: 3 of 8, as typed"},
        {"op": "selectPattern", "text": "*.png; *.md", "statusContains": "5 of 8 match", "label": "2 patterns with ;"},
        {"op": "selectPattern", "text": "*.png", "apply": True, "label": "Select 3"},
        {"op": "expect", "label": "the 3 images selected", "selected": pngs},
        shots("select-02-selected"),
        # ⌃⌘A, a regular expression, added to the selection.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "key", "keys": "ctrl+cmd+a"},
        {"op": "selectPattern", "text": "^img0[12]\\.png$", "regex": True, "add": True, "statusContains": "2 of 8 match",
         "shot": "select-03-regex", "apply": True, "label": "⌃⌘A: regex, Add to selection"},
        {"op": "expect", "label": "alpha.txt kept, IMG01 and IMG02 added", "selectedCount": 3},
        {"op": "selectPattern", "text": "IMG0[12]", "regex": True, "caseSensitive": True, "statusContains": "2 of 8 match",
         "label": "case sensitive regex"},
        {"op": "selectPattern", "text": "img0[12]", "regex": True, "caseSensitive": True, "statusContains": "0 of 8 match",
         "button": "", "label": "case sensitive: img0 matches nothing, Select greyed"},
        {"op": "selectPattern", "text": "(unclosed", "regex": True, "statusContains": "Not a valid regular expression",
         "button": "", "shot": "select-04-invalid", "cancel": True, "label": "a broken regex: said, Select greyed, Cancel"},
        {"op": "expect", "label": "Cancel leaves the selection", "selectedCount": 3},
        # The empty-space right-click: Select by Pattern… and Invert Selection.
        {"op": "contextPick", "empty": True, "has": ["Select All", "Select by Pattern…", "Invert Selection"],
         "pick": "Invert Selection", "label": "right-click the empty area: Invert Selection"},
        {"op": "expect", "label": "inverted: the other 5", "selectedCount": 5},
        {"op": "contextPick", "empty": True, "pick": "Select by Pattern…", "label": "right-click: Select by Pattern…"},
        {"op": "selectPattern", "text": "beta", "statusContains": "1 of 8 match", "apply": True, "label": "no wildcard: contains"},
        {"op": "expect", "label": "beta.md alone", "selected": ["beta.md"]},
        {"op": "menu", "path": ["Edit", "Invert Selection"], "enabled": True, "press": True, "label": "Edit > Invert Selection"},
        {"op": "expect", "label": "every item but beta.md", "selectedCount": 7},

        # Select by Pattern keeps the last way picked (settings.json), and Settings > Browsing says where a search looks.
        {"op": "settings", "set": {"selectPatternMode": "regex"}},
        {"op": "expect", "label": "settings.json: Select by Pattern starts with a regex", "settingsAre": {"selectPatternMode": "regex"}},
        {"op": "settings", "set": {"selectPatternMode": "wildcard"}},
        {"op": "settingsSet", "key": "searchScope", "value": "folder"},
        {"op": "expect", "label": "searches stay in the folder they start from", "settingsAre": {"searchScope": "folder"}},

        # The Names / Contents switch beside the search box.
        {"op": "command", "id": "searchDisk", "label": "Search the Mac…: the box"},
        {"op": "expect", "label": "the switch beside the box, on Names", "searchEditing": True, "searchSwitchShown": True,
         "searchSwitchSegment": 0},
        {"op": "searchSwitch", "contents": True, "label": "a click on Contents keeps the box open"},
        {"op": "expect", "label": "Contents on, the box still edited", "searchEditing": True, "searchSwitchSegment": 1,
         "statusContains": "Spotlight's index"},
        shots("select-07-contents-switch"),
        {"op": "searchBox", "text": "alpha", "contents": True, "label": "Contents: alpha, Return"},
        {"op": "expect", "label": "searched as text:alpha (inside files)", "isSearch": True, "searchText": "text:alpha",
         "searchEngine": "spotlight", "searchSwitchShown": False},
        {"op": "expect", "label": "$TMPDIR isn't in Spotlight's index: the pane says so and offers names",
         "messageContains": "Nothing found inside files", "statusContains": "Spotlight doesn't index"},
        shots("select-08-contents-explained"),
        {"op": "command", "id": "searchDisk", "label": "Change Search…: back on Contents, the word shown plain"},
        {"op": "expect", "label": "the box shows alpha, Contents on", "searchSwitchSegment": 1, "fieldContains": "alpha"},
        {"op": "searchBox", "text": "alpha", "contents": False, "label": "Names: alpha, Return"},
        {"op": "expect", "label": "Names: alpha.txt by its name", "searchText": "alpha", "searchHas": ["alpha.txt"]},
        {"op": "searchBox", "text": "alpha", "contents": True},
        {"op": "messageAction", "label": "Search Names Instead"},
        {"op": "waitSearch"},
        {"op": "expect", "label": "Search Names Instead: alpha by name", "searchText": "alpha", "searchHas": ["alpha.txt"]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "memory under 125 MB after the sheets and searches", "memoryBelowMB": 125},
    ]


def build_group_fixtures(base: Path) -> str:
    """Folder G for the groups suite: 4 kinds, sizes from 0 bytes to 48 MB (sparse files), dates from today to 2025,
    and Finder tags (Red, Blue), written as Finder writes them."""
    g = base / "G"
    if g.exists():
        shutil.rmtree(g)
    (g / "Projects").mkdir(parents=True)
    now = time.time()
    day = 86400
    files = {  # name: (size, age in days or a timestamp, tag)
        "Brand guide.pdf": (8_400_000, 0, "Red"), "Contract.pdf": (1_200_000, 1, "Red"), "Notes.txt": (2_900, 3, None),
        "empty.txt": (0, 0, None), "Hero loop.mp4": (48_000_000, 20, "Blue"),
        "DSC_0412.jpg": (14_000_000, datetime(2025, 6, 15, 12).timestamp(), None), "DSC_0419.jpg": (14_000_000, 0, None),
    }
    start = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    for name, (size, when, tag) in files.items():
        f = g / name
        with open(f, "wb") as h:
            h.truncate(size)
        # Today: an hour after midnight (or now, if that's later); n days ago: that day at noon.
        t = when if when > 10_000 else (min(now, start + 3600) if when == 0 else start - when * day + 12 * 3600)
        os.utime(f, (t, t))
        if tag:
            hexdata = plistlib.dumps([tag + "\n0"], fmt=plistlib.FMT_BINARY).hex()
            subprocess.run(["xattr", "-wx", "com.apple.metadata:_kMDItemUserTags", hexdata, str(f)], check=True)
    t = min(now, start + 3600)
    os.utime(g / "Projects", (t, t))
    return str(g)


def build_compare_fixtures(base: Path) -> tuple:
    """Folders CL and CR for the compare suite (SPEC 3.8): the same names in both, one only on each side, a newer copy,
    a file of another size with the same date, a name that differs only in case, a folder on both sides with other
    dates, a folder on one side that is a file on the other, and an invisible file on the left only."""
    out = []
    t0 = time.time() - 3 * 86400
    for side in ("CL", "CR"):
        d = base / side
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True)
        out.append(d)
    cl, cr = out

    def write(path: Path, size: int, when: float) -> None:
        path.write_bytes(b"x" * size)
        os.utime(path, (when, when))

    for d in (cl, cr):
        write(d / "same.txt", 100, t0)
        write(d / "newer.pdf", 400, t0 + (86400 if d == cl else 0))
        write(d / "size.csv", 200 if d == cl else 300, t0)
        (d / "Shared").mkdir()
        os.utime(d / "Shared", (t0 + (0 if d == cl else 9000),) * 2)
    write(cl / "Report.PDF", 50, t0)
    write(cr / "report.pdf", 50, t0)
    write(cl / "only-left.md", 10, t0)
    write(cr / "only-right.key", 10, t0)
    write(cl / ".hidden-left", 10, t0)
    (cl / "Notes").mkdir()
    write(cr / "Notes", 10, t0)
    return str(cl), str(cr)


def build_ticks_fixtures(base: Path) -> dict:
    """Separate sparse, dense and timing pairs keep compare's fixtures and checks intact."""
    out = {}
    when = time.time() - 86400
    for prefix, count in (("T", 400), ("D", 400), ("M", 10_000)):
        for side in ("L", "R"):
            folder = base / ("Ticks " + prefix) / side
            shutil.rmtree(folder, ignore_errors=True)
            folder.mkdir(parents=True)
            out[prefix + side] = str(folder)
            for i in range(count):
                name = f"file-{i:05d}.txt"
                size = 20 + (1 if side == "R" and (prefix == "D" or prefix == "M" and i % 2) else 0)
                stamp = when
                if prefix == "T":
                    if i == 0:
                        name = "a-only-left.md" if side == "L" else "a-only-right.md"
                    elif i == count - 1:
                        name = "Report.PDF" if side == "L" else "report.pdf"
                        stamp += 100 if side == "L" else 0
                path = folder / name
                path.write_bytes(b"x" * size)
                os.utime(path, (stamp, stamp))
    return out


def ticks_suite(fx: dict) -> list:
    """Both folders on the divider: geometry, real hit targets, jumps, row changes and resize forwarding."""
    if not fx.get("TL"):
        return []
    CL, CR = fx["CL"], fx["CR"]
    TL, TR, DL, DR, ML, MR = [fx[k] for k in ("TL", "TR", "DL", "DR", "ML", "MR")]
    steps = [
        {"op": "navigate", "pane": 1, "path": CR},
        {"op": "command", "id": "viewList"},
        {"op": "navigate", "pane": 0, "path": CL},
        {"op": "command", "id": "viewList"},
        {"op": "ticks", "on": False, "label": "no ticks before Compare Panes"},
        {"op": "command", "id": "comparePanes"},
        {"op": "ticks", "counts": [4, 4], "label": "each side's marks and row-centre positions",
         "marks": {"0": {"newer.pdf": "newer", "only-left.md": "onlyHere", "size.csv": "differs", "Notes": "differs"},
                   "1": {"newer.pdf": "older", "only-right.key": "onlyHere", "size.csv": "differs", "Notes": "differs"}},
         "positions": {"0": {"size.csv": 6.5 / 7}, "1": {"size.csv": 6.5 / 7}}},
        {"op": "shots", "name": "ticks-01-marks-and-selection"},
        {"op": "settings", "set": {"dividerButtons": False}},
        {"op": "ticks", "side": 0, "name": "size.csv", "words": "The same date, but smaller"},
        {"op": "ticks", "action": "hover", "side": 1, "name": "newer.pdf", "label": "older is short and a pointed tick grows"},
        {"op": "ticks", "action": "offTick", "label": "the empty central lane still hits ResizeHandle"},
        {"op": "ticks", "action": "coalesce", "label": "several row invalidations build once in one turn"},
        {"op": "select", "pane": 0, "names": ["Shared"]},
        {"op": "ticks", "action": "remember"},
        {"op": "command", "id": "expand"},
        {"op": "ticks", "action": "changed", "counts": [4, 4], "label": "open-folder children count as unmarked rows"},
        {"op": "ticks", "action": "remember"},
        {"op": "touch", "path": CL + "/Shared/child-late.txt", "bytes": 3},
        {"op": "wait", "ms": 1500},
        {"op": "ticks", "action": "changed", "counts": [4, 4], "label": "an expanded child's disk change updates the row map"},
        {"op": "command", "id": "collapse"},
        {"op": "ticks", "action": "remember"},
        {"op": "query", "pane": 0, "text": "only"},
        {"op": "ticks", "action": "changed", "counts": [1, 4], "label": "text filter rebuilds row positions"},
        {"op": "query", "pane": 0, "text": ""},
        {"op": "ticks", "action": "remember"},
        {"op": "command", "id": "sort", "args": "descending"},
        {"op": "ticks", "action": "changed", "label": "sorting moves the map"},
        {"op": "command", "id": "sort", "args": "ascending"},
        {"op": "ticks", "action": "remember"},
        {"op": "command", "id": "groupBy", "args": "kind"},
        {"op": "ticks", "action": "changed", "label": "Group By includes headers"},
        {"op": "ticks", "action": "remember"},
        {"op": "command", "id": "collapseGroups"},
        {"op": "ticks", "action": "changed", "counts": [4, 4], "label": "folded differences move to their headers"},
        {"op": "ticks", "action": "click", "side": 0, "name": "Notes", "label": "a tick opens its folded group first"},
        {"op": "ticks", "selected": {"0": ["Notes"], "1": ["Notes"]}, "visible": {"0": ["Notes"], "1": ["Notes"]}},
        {"op": "command", "id": "groupBy", "args": "none"},
        {"op": "ticks", "action": "remember"},
        {"op": "command", "id": "compareDifferencesOnly"},
        {"op": "ticks", "action": "changed", "label": "Differences Only uses the rows that remain"},
        {"op": "command", "id": "compareDifferencesOnly"},
        {"op": "ticks", "action": "remember"},
        {"op": "touch", "path": CL + "/z-new.txt", "bytes": 8},
        {"op": "wait", "ms": 1500},
        {"op": "ticks", "action": "changed", "counts": [5, 4], "label": "a disk change moves ticks without restarting Compare"},
        {"op": "navigate", "pane": 1, "path": TR},
        {"op": "navigate", "pane": 0, "path": TL},
        {"op": "ticks", "counts": [2, 2], "offscreen": {"0": ["Report.PDF"], "1": ["report.pdf"]}},
        {"op": "ticks", "action": "click", "side": 0, "name": "Report.PDF", "label": "drawn-point hitTest jump from outside both viewports"},
        {"op": "ticks", "selected": {"0": ["Report.PDF"], "1": ["report.pdf"]},
         "visible": {"0": ["Report.PDF"], "1": ["report.pdf"]}},
        {"op": "ticks", "action": "scrollBar", "label": "the left pane's scroll bar is clear of the ticks"},
        {"op": "ticks", "action": "remember"},
        {"op": "ticks", "action": "scroll", "label": "scrolling never rebuilds the map"},
        {"op": "ticks", "action": "unchanged"},
        {"op": "ticks", "action": "drag", "side": 0, "name": "Report.PDF", "label": "dragging a tick moves the divider without rebuilding rows"},
        {"op": "ticks", "action": "doubleClick", "side": 0, "name": "Report.PDF", "label": "a double-click on a tick leaves the divider where it is"},
        {"op": "command", "id": "equalPanes"},
        {"op": "ticks", "action": "click", "side": 0, "name": "a-only-left.md", "label": "only-here selects here and scrolls the other to a neighbour"},
        {"op": "ticks", "selected": {"0": ["a-only-left.md"], "1": ["report.pdf"]}, "visible": {"1": ["file-00001.txt"]}},
        {"op": "key", "keys": "alt+cmd+]"},
        {"op": "ticks", "selected": {"0": ["Report.PDF"], "1": ["report.pdf"]}, "label": "Next Difference"},
        {"op": "command", "id": "nextDifference"},
        {"op": "ticks", "selected": {"0": ["a-only-left.md"]}, "label": "next wraps to the first row"},
        {"op": "key", "keys": "alt+cmd+["},
        {"op": "ticks", "selected": {"0": ["Report.PDF"]}, "label": "previous wraps to the last row"},
        {"op": "command", "id": "previousDifference"},
        {"op": "ticks", "selected": {"0": ["a-only-left.md"]}, "label": "Previous Difference"},
        {"op": "menu", "path": ["View", "Next Difference"], "enabled": True},
        {"op": "contextPick", "pane": 0, "empty": True, "has": ["Next Difference", "Previous Difference"]},
        {"op": "paletteOpen", "text": "Next Difference"},
        {"op": "paletteList", "first": "Next Difference", "key": "⌥⌘]", "countAtLeast": 1},
        {"op": "key", "keys": "escape"},
        {"op": "query", "pane": 1, "text": "file"},
        {"op": "ticks", "action": "click", "side": 0, "name": "Report.PDF", "label": "a filtered twin does not select or scroll"},
        {"op": "ticks", "counts": [2, 0]},
        {"op": "query", "pane": 1, "text": ""},
        {"op": "settings", "set": {"dividerButtons": True}},
        {"op": "shots", "name": "ticks-02-400-files"},
        {"op": "settings", "set": {"dividerButtons": False}},
    ]
    for mode in ("viewColumns", "viewThumbnails", "viewSizes", "viewList"):
        steps += [
            {"op": "navigate", "pane": 1, "path": TR},
            {"op": "command", "id": mode},
            {"op": "navigate", "pane": 0, "path": TL},
            {"op": "command", "id": mode},
            {"op": "wait", "ms": 600},
            {"op": "ticks", "counts": [2, 2], "label": mode + " uses its own rows"},
            {"op": "ticks", "action": "click", "side": 0, "name": "Report.PDF", "label": mode + " reveals both copies"},
            {"op": "ticks", "selected": {"0": ["Report.PDF"], "1": ["report.pdf"]},
             "visible": {"0": ["Report.PDF"], "1": ["report.pdf"]}},
            {"op": "ticks", "action": "scrollBar", "label": mode + ": the scroll bar is clear of the ticks"},
        ]
    steps += [
        {"op": "command", "id": "typeFilter", "args": "pdf"},
        {"op": "ticks", "counts": [1, 2], "label": "type filtering changes rows and counts"},
        {"op": "command", "id": "typeFilter", "args": "all"},
        {"op": "navigate", "pane": 1, "path": DR},
        {"op": "navigate", "pane": 0, "path": DL},
        {"op": "ticks", "counts": [400, 400], "mergedWords": "differences, from “file-", "label": "merged ticks describe their first and last items"},
        {"op": "ticks", "action": "click", "side": 0, "name": "file-00000.txt", "label": "a merged tick jumps to its first item"},
        {"op": "ticks", "selected": {"0": ["file-00000.txt"], "1": ["file-00000.txt"]}},
        {"op": "ticks", "action": "click", "side": 0, "index": 40, "halfHidden": True,
         "label": "a row half under the column headings comes out whole"},
        {"op": "settings", "set": {"dividerButtons": True}},
        {"op": "shots", "name": "ticks-03-dense-400"},
        {"op": "navigate", "pane": 1, "path": MR},
        {"op": "navigate", "pane": 0, "path": ML},
        {"op": "ticks", "action": "measure", "mapBudgetMs": 10, "label": "10,000-file refresh and map cost"},
        {"op": "ticks", "action": "remember"},
        {"op": "window", "width": 1400, "height": 760},
        {"op": "ticks", "action": "changed", "label": "height changes reproject cached positions"},
        {"op": "window", "width": 1400, "height": 900},
        {"op": "query", "pane": 0, "text": "file-00000"},
        {"op": "query", "pane": 1, "text": "file-00000"},
        {"op": "ticks", "on": False, "label": "matching represented rows leave no map"},
        {"op": "menu", "path": ["View", "Next Difference"], "enabled": False},
        {"op": "query", "pane": 0, "text": ""},
        {"op": "query", "pane": 1, "text": ""},
        {"op": "command", "id": "comparePanes"},
        {"op": "ticks", "on": False, "unmarked": True, "label": "ending Compare removes the map, and the marks of rows just out of view"},
        {"op": "command", "id": "comparePanes"},
        {"op": "command", "id": "singlePane"},
        {"op": "ticks", "on": False, "label": "one pane removes the map"},
        {"op": "command", "id": "dualPane"},
        {"op": "navigate", "pane": 1, "path": CR},
        {"op": "navigate", "pane": 0, "path": CR},
        {"op": "command", "id": "comparePanes"},
        {"op": "ticks", "on": False, "label": "the same folder cannot show ticks"},
        {"op": "command", "id": "comparePanes"},
    ]
    return steps


def compare_suite(fx: dict) -> list:
    """Compare Panes (roadmap item 8, SPEC 3.8): the 2 panes' folders by name, presence, size and date, metadata only.
    Turned on from the top bar, View > Compare Panes and the empty-space right-click menu; each row marked only here,
    newer, older or different (the same faded); the compare bar's Select Differences, Differences Only and End; it
    follows changes on disk, another folder and the Settings rules, and ends with 1 pane. Shots in light and dark
    (compare-<n>-light.png, -dark.png)."""
    CL, CR = fx.get("CL", ""), fx.get("CR", "")
    if not CL:
        return []
    left = {"same.txt": "same", "newer.pdf": "newer", "size.csv": "differs", "Report.PDF": "same", "Shared": "notCompared",
            "Notes": "differs", "only-left.md": "onlyHere"}
    right = {"same.txt": "same", "newer.pdf": "older", "size.csv": "differs", "report.pdf": "same", "Shared": "notCompared",
             "Notes": "differs", "only-right.key": "onlyHere"}
    drawn_left = {k: ("faded" if v == "same" else v) for k, v in left.items()}
    drawn_right = {k: ("faded" if v == "same" else v) for k, v in right.items()}
    none_left = {k: "none" for k in left}

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    return [
        {"op": "navigate", "pane": 1, "path": CR},
        {"op": "command", "id": "viewList"},
        {"op": "navigate", "pane": 0, "path": CL},
        {"op": "command", "id": "viewList"},
        {"op": "expect", "label": "off at first: no bar, no marks", "compareOn": False, "compareMarks": {"0": none_left}},
        {"op": "menu", "path": ["View", "Compare Panes"], "enabled": True, "checked": False,
         "label": "View > Compare Panes is there, unchecked"},
        # The mouse route: the top bar's Compare button (Panes capsule).
        {"op": "bar", "id": "comparePanes", "label": "the top bar's Compare button, clicked"},
        {"op": "expect", "label": "on: a bar under each pane's path", "compareOn": True},
        {"op": "expect", "label": "the message counts each pane, not both as 1 total", "statusContains": "Different items: 4 here, 4 there"},
        {"op": "expect", "label": "left pane: only here, newer, different, matching (case ignored), a folder's contents not compared",
         "compareMarks": {"0": left}},
        {"op": "expect", "label": "right pane: the mirror image", "compareMarks": {"1": right}},
        {"op": "expect", "label": "the invisible file isn't compared", "compareMarks": {"0": {".hidden-left": "none"}}},
        {"op": "expect", "label": "each row draws its mark after the name; the same items fade",
         "compareDrawn": {"0": drawn_left, "1": drawn_right}},
        {"op": "expect", "label": "the bars count them",
         "compareSummary": {"0": "1 only here · 1 newer · 2 differ · 2 with matching details · 1 folder, contents not compared",
                            "1": "1 only here · 1 older · 2 differ · 2 with matching details · 1 folder, contents not compared"}},
        {"op": "expect", "label": "both lines of each bar show whole", "compareTextFits": True},
        {"op": "expect", "label": "the top bar's Compare button is lit", "barOn": {"comparePanes": True}},
        {"op": "menu", "path": ["View", "Compare Panes"], "checked": True, "label": "View > Compare Panes is checked"},
        shots("compare-01-marks"),
        # Select Differences, from each pane's bar.
        {"op": "compareBar", "pane": 0, "click": "select", "label": "left bar: Select Differences"},
        {"op": "expect", "label": "the 4 differences on the left are selected",
         "compareSelected": {"0": ["newer.pdf", "size.csv", "Notes", "only-left.md"]}},
        {"op": "compareBar", "pane": 1, "click": "select", "label": "right bar: Select Differences"},
        {"op": "expect", "label": "and on the right", "compareSelected": {"1": ["newer.pdf", "size.csv", "Notes", "only-right.key"]}},
        {"op": "menu", "path": ["View", "Select Differences"], "enabled": True, "label": "View > Select Differences is enabled"},
        # Differences Only, from the bar's checkbox: both panes hide what is the same.
        {"op": "compareBar", "pane": 1, "click": "only", "label": "Differences Only, ticked"},
        {"op": "expect", "label": "only the differences show, in both panes",
         "compareVisible": {"0": ["newer.pdf", "size.csv", "Notes", "only-left.md"],
                            "1": ["newer.pdf", "size.csv", "Notes", "only-right.key"]}},
        {"op": "menu", "path": ["View", "Show Differences Only"], "checked": True, "label": "View > Show Differences Only is checked"},
        shots("compare-02-differences-only"),
        # A change on disk compares again: a new file, and same.txt rewritten on the right (newer, another size).
        {"op": "touch", "path": CR + "/late.txt", "bytes": 5},
        {"op": "touch", "path": CR + "/same.txt", "bytes": 7},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "the new file is only on the right, same.txt is now older on the left (and shows)",
         "compareMarks": {"1": {"late.txt": "onlyHere", "same.txt": "newer"}, "0": {"same.txt": "older"}},
         "compareVisible": {"0": ["newer.pdf", "size.csv", "Notes", "only-left.md", "same.txt"]}},
        # The empty-space right-click menu: Compare > Differences Only, off again.
        {"op": "contextPick", "pane": 0, "empty": True, "has": ["Compare", "Compare Panes", "Select Differences", "Differences Only"],
         "pick": "Compare > Differences Only", "label": "right-click > Compare > Differences Only, unticked"},
        {"op": "expect", "label": "every item shows again", "compareVisible": {"0": list(left) + [], "1": list(right) + ["late.txt"]}},
        # The rules come from Settings > Tools and keys (settings.json).
        {"op": "settings", "set": {"compareDates": False}},
        {"op": "expect", "label": "dates off: newer.pdf is the same, same.txt differs by size",
         "compareMarks": {"0": {"newer.pdf": "same", "same.txt": "differs"}}},
        {"op": "settings", "set": {"compareDates": True, "compareIgnoreCase": False}},
        {"op": "expect", "label": "case counts: Report.PDF and report.pdf are 2 items",
         "compareMarks": {"0": {"Report.PDF": "onlyHere", "newer.pdf": "newer"}, "1": {"report.pdf": "onlyHere"}}},
        {"op": "settings", "set": {"compareIgnoreCase": True}},
        {"op": "expect", "label": "case ignored again", "compareMarks": {"0": {"Report.PDF": "same"}}},
        # Another folder: compared again. The same folder in both panes: the bar says so.
        {"op": "navigate", "pane": 0, "path": CR},
        {"op": "expect", "label": "both panes on 1 folder: a note, no marks, nothing to select",
         "compareNote": "same folder", "compareMarks": {"0": {"late.txt": "none"}}, "compareSelectEnabled": {"0": False}},
        {"op": "navigate", "pane": 0, "path": CL},
        {"op": "expect", "label": "back to CL: compared again", "compareMarks": {"0": {"only-left.md": "onlyHere"}}},
        # The other views draw the marks too.
        {"op": "command", "id": "viewThumbnails"},
        shots("compare-03-thumbnails"),
        {"op": "command", "id": "viewColumns"},
        {"op": "expect", "label": "columns: the marks too", "compareDrawn": {"0": {"only-left.md": "onlyHere"}}},
        shots("compare-04-columns"),
        {"op": "command", "id": "viewList"},
        # End: the bar's ✕.
        {"op": "compareBar", "pane": 0, "click": "end", "label": "the bar's ✕ ends it"},
        {"op": "expect", "label": "off: bars gone, no marks, nothing faded", "compareOn": False,
         "compareMarks": {"0": none_left}, "compareDrawn": {"0": {k: "none" for k in left}}},
        # On from the menu, then 1 pane ends it.
        {"op": "menu", "path": ["View", "Compare Panes"], "press": True, "label": "View > Compare Panes, clicked"},
        {"op": "expect", "label": "on again", "compareOn": True},
        {"op": "command", "id": "singlePane"},
        {"op": "expect", "label": "1 pane: Compare Panes ends", "compareOn": False},
        {"op": "command", "id": "dualPane"},
        # From the right-click menu.
        {"op": "contextPick", "pane": 0, "empty": True, "pick": "Compare > Compare Panes", "label": "right-click > Compare > Compare Panes"},
        {"op": "expect", "label": "on from the right-click menu", "compareOn": True},
        {"op": "settingsShots", "pane": "tools/compareDates", "name": "compare-05-settings"},
        {"op": "command", "id": "comparePanes"},
        {"op": "expect", "label": "off again", "compareOn": False},
        # Differences Only from the start (Settings).
        {"op": "settings", "set": {"compareDifferencesOnly": True}},
        {"op": "bar", "id": "comparePanes", "label": "Compare, with Differences Only from Settings"},
        {"op": "expect", "label": "starts with only the differences", "compareOn": True,
         "compareVisible": {"0": ["newer.pdf", "size.csv", "Notes", "only-left.md", "same.txt"]}},
        {"op": "settings", "set": {"compareDifferencesOnly": False}},
        {"op": "bar", "id": "comparePanes", "label": "the Compare button again: off"},
        {"op": "expect", "label": "off, and every item back", "compareOn": False, "compareVisible": {"0": list(left)}},
        {"op": "expect", "label": "memory under 125 MB after comparing", "memoryBelowMB": 125},
    ]


def build_name_fixtures(base: Path) -> str:
    """Long names for the thumbnails (textsize): spaces, dashes, none of either, other scripts, a folder."""
    d = base / "names"
    (d / "A folder. With a dot in its long name and more").mkdir(parents=True, exist_ok=True)
    for n in ("260320-roadmap.pptx", "IMG_20261223_screenshot_final_version.png", "Screenshot 2026-12-23 at 14.01.33.png", "short.txt",
              "a" * 60 + ".gz", "日本語のとても長いファイル名です本当に長い名前.pdf", "تقرير المشروع النهائي الطويل جدا.pdf",
              "family" + "👨‍👩‍👧‍👦" * 6 + " pictures.heic"):
        (d / n).write_text("x" * 158, encoding="utf-8")
    return str(d)


def build_sort_fixtures(base: Path) -> str:
    """Folder S for the sorts suite: names in 1 order, dates in the other, and Inbox (a folderSorts rule) the same.
    Folder S2 beside S tests 2-column sorting: 2 kinds (Image and PDF), dates and names in different orders, and
    2 images sharing the exact same date so name breaks the tie."""
    s = base / "S"
    if s.exists():
        shutil.rmtree(s)
    (s / "Inbox").mkdir(parents=True)
    now = time.time()
    for folder in (s, s / "Inbox"):
        # Alpha is the oldest, Delta the newest: by name A to Z, by date the reverse.
        for n, name in enumerate(["Alpha.txt", "Bravo.txt", "Charlie.txt", "Delta.txt"]):
            f = folder / name
            f.write_text(name * (n + 1), encoding="utf-8")
            t = now - (4 - n) * 86400
            os.utime(f, (t, t))
    t = now - 10 * 86400
    os.utime(s / "Inbox", (t, t))
    s2 = base / "S2"
    if s2.exists():
        shutil.rmtree(s2)
    s2.mkdir(parents=True)
    t0 = int(now) - 5 * 86400
    # (name, size, modified): a_img.png and m_img.png share t0 + 1*86400 so name breaks the tie.
    two_files = [
        ("z_img.png", 100, t0 + 4 * 86400),
        ("a_img.png", 500, t0 + 1 * 86400),
        ("m_img.png", 300, t0 + 1 * 86400),
        ("c_doc.pdf", 200, t0 + 3 * 86400),
        ("b_doc.pdf", 600, t0 + 2 * 86400),
        ("d_doc.pdf", 400, t0),
    ]
    for name, size, mtime in two_files:
        f = s2 / name
        f.write_bytes(b"x" * size)
        os.utime(f, (mtime, mtime))
    return str(s)


def sorts_suite(fx: dict) -> list:
    """Sort per folder (roadmap item 39, SPEC 3 Sort per folder): a folder keeps the sort a header click or Sort By gives
    it; others follow a settings.json folderSorts rule or the default (sortBy, Settings > Browsing). Sort By's grey line
    says which; Reset to Default Sort forgets a folder's own; Use as Default for All Folders makes it sortBy. Columns
    sort each column by its own folder. Shots in light and dark (sorts-<n>-light.png, -dark.png)."""
    S, B = fx.get("S", ""), fx["B"]
    inbox = S + "/Inbox"
    by_name = ["Alpha.txt", "Bravo.txt", "Charlie.txt", "Delta.txt"]
    by_date = list(reversed(by_name))

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": S},
        {"op": "command", "id": "viewList"},
        {"op": "expect", "label": "S: the default, Name A to Z", "sort": "name", "ascending": True, "sortSource": "default",
         "visibleNames": ["Inbox"] + by_name, "savedSort": "none"},
        {"op": "menu", "path": ["View", "Sort By", "Reset to Default Sort"], "enabled": False,
         "label": "nothing of its own: Reset to Default Sort greyed"},
        {"op": "menu", "path": ["View", "Sort By", "Use as Default for All Folders"], "enabled": False,
         "label": "already the default: Use as Default greyed"},
        # Sort ▾ > Date Modified: S keeps it.
        {"op": "barMenu", "id": "sortMenu", "pick": "Date Modified", "label": "Sort ▾ > Date Modified"},
        {"op": "expect", "label": "S by date, newest first, kept for S", "sort": "modified", "ascending": False,
         "sortSource": "own", "savedSort": "modified descending", "visibleNames": ["Inbox"] + by_date},
        {"op": "menu", "path": ["View", "Sort By", "Date Modified"], "checked": True, "label": "View > Sort By: Date Modified checked"},
        {"op": "menu", "path": ["View", "Sort By", "Reset to Default Sort"], "enabled": True, "label": "Reset to Default Sort lit"},
        shots("sorts-01-own"),
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "expect", "label": "B: still the default", "sort": "name", "ascending": True, "sortSource": "default"},
        {"op": "navigate", "pane": 0, "path": S},
        {"op": "expect", "label": "back in S: its own sort", "sort": "modified", "sortSource": "own", "visibleNames": ["Inbox"] + by_date},
        # Direction is kept too.
        {"op": "command", "id": "sort", "args": "ascending", "label": "palette: Sort Ascending"},
        {"op": "expect", "label": "oldest first, kept", "savedSort": "modified ascending", "visibleNames": ["Inbox"] + by_name},
        # Reset: the folder follows the default again, in both panes when both show it.
        {"op": "navigate", "pane": 1, "path": S},
        {"op": "expect", "pane": 1, "label": "pane 2 opens S in its own sort", "sort": "modified", "ascending": True},
        {"op": "menu", "path": ["View", "Sort By", "Reset to Default Sort"], "press": True, "label": "View > Sort By > Reset to Default Sort"},
        {"op": "expect", "pane": 0, "label": "S forgot its sort: Name again", "sort": "name", "ascending": True, "sortSource": "default",
         "savedSort": "none", "visibleNames": ["Inbox"] + by_name},
        {"op": "expect", "pane": 1, "label": "… and pane 2 showing S too", "sort": "name", "ascending": True,
         "visibleNames": ["Inbox"] + by_name},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": S},
        # A folderSorts rule (as Downloads has): Inbox newest first without a click.
        {"op": "settings", "set": {"folderSorts": {inbox: "modified descending", "~/Downloads": "added descending"}}},
        {"op": "navigate", "pane": 0, "path": inbox},
        {"op": "expect", "label": "Inbox: newest first from its rule", "sort": "modified", "ascending": False,
         "sortSource": "rule", "visibleNames": by_date, "savedSort": "none"},
        shots("sorts-02-rule"),
        {"op": "barMenu", "id": "sortMenu", "pick": "Name", "label": "Sort ▾ > Name in Inbox"},
        {"op": "expect", "label": "its own sort wins over the rule", "sort": "name", "sortSource": "own", "visibleNames": by_name},
        {"op": "contextPick", "empty": True, "has": ["Sort By", "Reset to Default Sort", "Use as Default for All Folders"],
         "pick": "Sort By > Reset to Default Sort", "label": "right-click the empty area: Sort By > Reset to Default Sort"},
        {"op": "expect", "label": "back to the rule", "sortSource": "rule", "visibleNames": by_date},
        # Columns: each column in its own folder's sort.
        {"op": "navigate", "pane": 0, "path": S},
        {"op": "command", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["Inbox"]},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "columns: S by name, Inbox by its rule (newest first)",
         "columnNames": [["Inbox"] + by_name, by_date]},
        shots("sorts-03-columns"),
        {"op": "command", "id": "viewList"},
        # Use as Default for All Folders: Size, largest first, for every folder without its own.
        {"op": "barMenu", "id": "sortMenu", "pick": "Size", "label": "Sort ▾ > Size"},
        {"op": "barMenu", "id": "sortMenu", "pick": "Use as Default for All Folders", "label": "Sort ▾ > Use as Default for All Folders"},
        {"op": "expect", "label": "settings.json sortBy size descending", "settingsAre": {"sortBy": "size descending"}},
        {"op": "menu", "path": ["View", "Sort By", "Use as Default for All Folders"], "enabled": False,
         "label": "now the default: Use as Default greyed"},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "expect", "label": "B follows the new default: size", "sort": "size", "ascending": False, "sortSource": "default"},
        # Settings > Browsing > Sort folders by.
        {"op": "sortSettings", "key": 4, "label": "Settings > Browsing > Sort folders by: Date Modified (newest first)"},
        {"op": "expect", "label": "settings.json sortBy modified descending", "settingsAre": {"sortBy": "modified descending"}},
        {"op": "expect", "label": "B re-sorted at once", "sort": "modified", "ascending": False, "sortSource": "default"},
        {"op": "sortSettings", "key": 0, "label": "Settings: Name"},
        {"op": "expect", "label": "settings.json sortBy name ascending", "settingsAre": {"sortBy": "name ascending"}},
        {"op": "sortSettings", "order": 1, "label": "Settings: Descending"},
        {"op": "expect", "label": "settings.json sortBy name descending", "settingsAre": {"sortBy": "name descending"}},
        {"op": "settingsShots", "pane": "browsing/sortBy", "name": "sorts-04-settings"},
        {"op": "sortSettings", "order": 0, "label": "Settings: Ascending again"},
        # settings.json edited by hand: a bad value falls back to the default.
        {"op": "settings", "set": {"sortBy": "added descending"}},
        {"op": "expect", "label": "settings.json edited by hand: added", "settingsAre": {"sortBy": "added descending"}},
        {"op": "settings", "set": {"sortBy": "name"}},
        {"op": "expect", "label": "a key alone takes its own direction", "settingsAre": {"sortBy": "name ascending"}},
    ]
    if not S:
        return steps
    S2 = str(Path(S).parent / "S2")
    kind_only = ["a_img.png", "m_img.png", "z_img.png", "b_doc.pdf", "c_doc.pdf", "d_doc.pdf"]
    kind_mod_desc = ["z_img.png", "a_img.png", "m_img.png", "c_doc.pdf", "b_doc.pdf", "d_doc.pdf"]
    kind_mod_asc = ["a_img.png", "m_img.png", "z_img.png", "d_doc.pdf", "b_doc.pdf", "c_doc.pdf"]
    kind_desc_mod_asc = ["d_doc.pdf", "b_doc.pdf", "c_doc.pdf", "a_img.png", "m_img.png", "z_img.png"]
    kind_size_desc = ["a_img.png", "m_img.png", "z_img.png", "b_doc.pdf", "d_doc.pdf", "c_doc.pdf"]
    kind_size_asc = ["z_img.png", "m_img.png", "a_img.png", "c_doc.pdf", "d_doc.pdf", "b_doc.pdf"]
    size_desc = ["b_doc.pdf", "a_img.png", "d_doc.pdf", "m_img.png", "c_doc.pdf", "z_img.png"]
    steps += [
        # Sort by 2 columns (issue #92): Kind, then Shift-click Modified.
        {"op": "navigate", "pane": 0, "path": S2},
        {"op": "command", "id": "viewList"},
        {"op": "barMenu", "id": "sortMenu", "pick": "Kind", "label": "S2: Sort ▾ > Kind"},
        {"op": "expect", "label": "S2: 1 sort shows no rank marks", "sort": "kind", "ascending": True,
         "thenSort": "none", "sortMarks": {}, "visibleNames": kind_only},
        {"op": "headerClick", "column": "modified", "shift": True, "label": "S2: Shift-click Modified heading"},
        {"op": "expect", "label": "Kind asc, then Modified desc (tied date broken by name)",
         "sort": "kind", "ascending": True, "thenSort": "modified descending",
         "sortMarks": {"kind": "1", "modified": "2"}, "savedSort": "kind ascending, modified descending",
         "visibleNames": kind_mod_desc},
        shots("sorts-05-two-columns"),
        {"op": "headerClick", "column": "modified", "shift": True, "label": "Shift-click Modified again flips it"},
        {"op": "expect", "label": "Modified flipped to ascending", "sort": "kind", "ascending": True,
         "thenSort": "modified ascending", "sortMarks": {"kind": "1", "modified": "2"},
         "savedSort": "kind ascending, modified ascending", "visibleNames": kind_mod_asc},
        {"op": "headerClick", "column": "kind", "shift": True, "label": "Shift-click first heading flips first, keeps second"},
        {"op": "expect", "label": "Kind desc, Modified asc kept", "sort": "kind", "ascending": False,
         "thenSort": "modified ascending", "sortMarks": {"kind": "1", "modified": "2"},
         "visibleNames": kind_desc_mod_asc},
        {"op": "headerClick", "column": "kind", "shift": True, "label": "Shift-click Kind back to ascending"},
        # Another folder and back: remembered per folder.
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "expect", "label": "B has no second sort", "sort": "name", "thenSort": "none", "sortMarks": {}},
        {"op": "navigate", "pane": 0, "path": S2},
        {"op": "expect", "label": "back in S2: both keys and marks restored", "sort": "kind", "ascending": True,
         "thenSort": "modified ascending", "sortMarks": {"kind": "1", "modified": "2"}, "visibleNames": kind_mod_asc},
        # View > Then Sort By: greyed first key, Size, Ascending, None, greyed directions.
        {"op": "menu", "path": ["View", "Then Sort By", "Kind"], "enabled": False,
         "label": "View > Then Sort By: first key is greyed"},
        {"op": "menu", "path": ["View", "Then Sort By", "Date Modified"], "checked": True, "enabled": True,
         "label": "View > Then Sort By: Date Modified checked"},
        {"op": "menu", "path": ["View", "Then Sort By", "Size"], "press": True, "label": "View > Then Sort By > Size"},
        {"op": "expect", "label": "second sort is now Size descending", "thenSort": "size descending",
         "sortMarks": {"kind": "1", "size": "2"}, "visibleNames": kind_size_desc},
        {"op": "menu", "path": ["View", "Then Sort By", "Ascending"], "press": True,
         "label": "View > Then Sort By > Ascending"},
        {"op": "expect", "label": "second sort flipped to Size ascending", "thenSort": "size ascending",
         "visibleNames": kind_size_asc},
        {"op": "menu", "path": ["View", "Then Sort By", "None"], "press": True, "label": "View > Then Sort By > None"},
        {"op": "expect", "label": "second sort cleared, marks gone", "thenSort": "none",
         "sortMarks": {}, "visibleNames": kind_only},
        {"op": "menu", "path": ["View", "Then Sort By", "None"], "checked": True,
         "label": "None checked with no second sort"},
        {"op": "menu", "path": ["View", "Then Sort By", "Ascending"], "enabled": False, "checked": False,
         "label": "Ascending greyed and unchecked with no second sort"},
        {"op": "menu", "path": ["View", "Then Sort By", "Descending"], "enabled": False, "checked": False,
         "label": "Descending greyed and unchecked with no second sort"},
        # Sort button menu and empty-area right-click menu.
        {"op": "barMenu", "id": "sortMenu", "pick": "Then Sort By > Date Modified",
         "label": "Sort ▾ > Then Sort By > Date Modified"},
        {"op": "expect", "label": "Sort button set second sort to Date Modified", "thenSort": "modified descending",
         "sortMarks": {"kind": "1", "modified": "2"}, "visibleNames": kind_mod_desc},
        {"op": "contextPick", "empty": True, "has": ["Sort By", "Then Sort By", "Group By"],
         "pick": "Then Sort By > Size", "label": "right-click empty area > Then Sort By > Size"},
        {"op": "expect", "label": "right-click set second sort to Size", "thenSort": "size descending",
         "sortMarks": {"kind": "1", "size": "2"}, "visibleNames": kind_size_desc},
        # Plain click on another heading drops the second sort.
        {"op": "headerClick", "column": "size", "shift": False, "label": "plain click on Size heading drops second sort"},
        {"op": "expect", "label": "plain click started over with Size descending", "sort": "size", "ascending": False,
         "thenSort": "none", "sortMarks": {}, "visibleNames": size_desc},
        # Reset to Default Sort and Use as Default for All Folders with 2 keys.
        {"op": "barMenu", "id": "sortMenu", "pick": "Kind"},
        {"op": "headerClick", "column": "modified", "shift": True},
        {"op": "menu", "path": ["View", "Sort By", "Reset to Default Sort"], "press": True,
         "label": "Reset to Default Sort clears both keys"},
        {"op": "expect", "label": "S2 reset to Name alone", "sort": "name", "ascending": True,
         "thenSort": "none", "sortMarks": {}, "savedSort": "none"},
        {"op": "barMenu", "id": "sortMenu", "pick": "Kind"},
        {"op": "headerClick", "column": "modified", "shift": True},
        {"op": "barMenu", "id": "sortMenu", "pick": "Use as Default for All Folders",
         "label": "Use as Default for All Folders with 2 keys"},
        {"op": "expect", "label": "settings.json sortBy holds both keys",
         "settingsAre": {"sortBy": "kind ascending, modified descending"}},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "expect", "label": "B follows the 2-key default", "sort": "kind", "ascending": True,
         "thenSort": "modified descending", "sortSource": "default"},
        {"op": "settings", "set": {"sortBy": "name ascending"}},
        # A folderSorts rule with 2 keys.
        {"op": "navigate", "pane": 0, "path": S2},
        {"op": "menu", "path": ["View", "Sort By", "Reset to Default Sort"], "press": True},
        {"op": "settings", "set": {"folderSorts": {S2: "kind ascending, modified descending", "~/Downloads": "added descending"}}},
        {"op": "expect", "label": "S2 follows its 2-key folderSorts rule", "sort": "kind", "ascending": True,
         "thenSort": "modified descending", "sortSource": "rule", "sortMarks": {"kind": "1", "modified": "2"},
         "visibleNames": kind_mod_desc},
        # Group By Kind keeps the second sort inside each group.
        {"op": "menu", "path": ["View", "Group By", "Kind"], "press": True, "label": "Group By Kind with 2-key sort"},
        {"op": "expect", "label": "Documents and Images keep second sort order inside",
         "groups": ["Documents · 3", "Images · 3"], "rowNames": kind_mod_desc[3:] + kind_mod_desc[:3]},
        shots("sorts-06-two-grouped"),
        {"op": "menu", "path": ["View", "Group By", "None"], "press": True},
        # Columns view respects the 2-key sort.
        {"op": "command", "id": "viewColumns"},
        {"op": "expect", "label": "Columns view shows S2 sorted by both keys", "columnNames": [kind_mod_desc]},
        {"op": "command", "id": "viewList"},
        # Workspace saved and opened with 2 keys.
        {"op": "workspace", "action": "save", "name": "TwoSort", "label": "save workspace with 2-key sort"},
        {"op": "settings", "set": {"folderSorts": {"~/Downloads": "added descending"}}},
        {"op": "expect", "label": "S2 back to Name alone before opening workspace", "sort": "name", "thenSort": "none"},
        {"op": "workspace", "action": "open", "name": "TwoSort", "label": "open workspace TwoSort"},
        {"op": "expect", "label": "workspace restored both keys and marks", "sort": "kind", "ascending": True,
         "thenSort": "modified descending", "sortMarks": {"kind": "1", "modified": "2"}, "visibleNames": kind_mod_desc},
        # The workspace's sort stays through a settings change, though the folder's own is Name.
        {"op": "settings", "set": {"sortBy": "size descending"}},
        {"op": "expect", "label": "a settings change leaves the workspace's sort", "sort": "kind",
         "thenSort": "modified descending", "visibleNames": kind_mod_desc},
        {"op": "settings", "set": {"sortBy": "name ascending"}},
        {"op": "workspace", "action": "delete", "name": "TwoSort"},
        # The same folder in both panes: 1 sort, shown in both.
        {"op": "navigate", "pane": 0, "path": S2},
        {"op": "navigate", "pane": 1, "path": S2},
        {"op": "navigate", "pane": 0, "path": S2},
        {"op": "barMenu", "id": "sortMenu", "pick": "Kind"},
        {"op": "headerClick", "column": "size", "shift": True, "label": "S2 in both panes: Shift-click Size in one"},
        {"op": "expect", "pane": 0, "label": "this pane: Kind, then Size", "thenSort": "size descending",
         "sortMarks": {"kind": "1", "size": "2"}, "rowNames": kind_size_desc,
         "sortSpoken": {"kind": "Kind, sorted first", "size": "Size, sorted second, descending"}},
        {"op": "expect", "pane": 1, "label": "the other pane too, with its marks", "sort": "kind", "thenSort": "size descending",
         "sortMarks": {"kind": "1", "size": "2"}, "rowNames": kind_size_desc},
        shots("sorts-07-size-second"),
        # Columns shown again, in another order: each heading keeps its own mark, a hidden one takes its mark along.
        {"op": "settings", "set": {"columns": ["name", "modified", "kind"]}},
        {"op": "expect", "label": "Size hidden: only Kind has a mark", "sortMarks": {"kind": "1"}},
        {"op": "settings", "set": {"columns": ["name", "kind", "size", "modified"]}},
        {"op": "expect", "label": "Size back, columns in another order", "sortMarks": {"kind": "1", "size": "2"}},
        {"op": "settings", "set": {"columns": ["name", "size", "modified", "kind"]}},
        {"op": "navigate", "pane": 1, "path": B},
        # A folder opened in place: its files follow the second sort, both ways.
        {"op": "navigate", "pane": 0, "path": S},
        {"op": "barMenu", "id": "sortMenu", "pick": "Kind"},
        {"op": "select", "pane": 0, "names": ["Inbox"]},
        {"op": "command", "id": "expand"},
        {"op": "expect", "label": "Inbox opened in place: names A to Z", "rowNames": ["Inbox"] + by_name + by_name},
        {"op": "headerClick", "column": "modified", "shift": True, "label": "S: Shift-click Modified"},
        {"op": "expect", "label": "newest first inside Inbox too", "rowNames": ["Inbox"] + by_date + by_date},
        {"op": "headerClick", "column": "modified", "shift": True, "label": "S: Shift-click Modified again"},
        {"op": "expect", "label": "oldest first inside Inbox too", "rowNames": ["Inbox"] + by_name + by_name},
    ]
    return steps


def groups_suite(fx: dict) -> list:
    """Group By (roadmap item 15, SPEC 3 Group By): the list's rows under collapsible headers by Kind, Date Modified,
    Size or Tags, from View > Group By, the Sort button's menu, the right-click menus and Settings > Browsing. A header
    is never a file: arrow keys and Select All pass over it, its right-click selects nothing, a drop on it goes to
    the folder. Shots in light and dark (groups-<n>-light.png, -dark.png)."""
    G, A, B, big = fx.get("G", ""), fx["A"], fx["B"], fx["big"]
    kind = ["Folders · 1", "Documents · 4", "Images · 2", "Movies · 1"]
    folded = ["▸ " + k for k in kind]

    def shots(name: str) -> dict:
        return {"op": "shots", "name": name}

    return [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": G},
        {"op": "command", "id": "viewList"},
        {"op": "expect", "label": "G: 8 items, no groups by default", "visible": 8, "rows": 8, "groupBy": "none", "grouped": False},
        {"op": "menu", "path": ["View", "Group By", "None"], "checked": True, "enabled": True, "label": "View > Group By > None is checked"},
        {"op": "menu", "path": ["View", "Group By", "Kind"], "press": True, "label": "View > Group By > Kind, clicked"},
        {"op": "expect", "label": "4 kind groups, headers above their rows", "groups": kind, "rows": 12, "groupBy": "kind",
         "savedGroup": "kind"},
        {"op": "menu", "path": ["View", "Group By", "Kind"], "checked": True, "label": "Kind is checked"},
        shots("groups-01-kind"),
        # A header is never selected: arrow keys pass over it, Select All leaves it out.
        {"op": "select", "pane": 0, "names": ["DSC_0419.jpg"]},
        {"op": "key", "keys": "down"},
        {"op": "expect", "label": "↓ from the last image skips the Movies header", "selected": ["Hero loop.mp4"],
         "noHeaderSelected": True},
        {"op": "key", "keys": "up"},
        {"op": "expect", "label": "↑ back over the header", "selected": ["DSC_0419.jpg"], "noHeaderSelected": True},
        {"op": "select", "pane": 0, "names": ["Projects"]},
        {"op": "key", "keys": "up"},
        {"op": "expect", "label": "↑ on the first row: the header above isn't selected", "selected": ["Projects"],
         "noHeaderSelected": True},
        {"op": "key", "keys": "shift+down"},
        {"op": "expect", "label": "⇧↓ extends past the Documents header", "selected": ["Projects", "Brand guide.pdf"],
         "noHeaderSelected": True},
        {"op": "selectAll"},
        {"op": "expect", "label": "Select All: the 8 items, no header", "selectedCount": 8, "noHeaderSelected": True},
        {"op": "command", "id": "invertSelection"},
        {"op": "expect", "label": "Invert Selection: nothing, no header", "selectedCount": 0, "noHeaderSelected": True},
        # A click on a header folds its group; ⌥-click folds every group.
        {"op": "select", "pane": 0, "names": ["Contract.pdf"]},
        {"op": "groupHeader", "title": "Images", "label": "click the Images header"},
        {"op": "expect", "label": "Images folded: its 2 rows hidden, the selection kept",
         "groups": [kind[0], kind[1], "▸ Images · 2", kind[3]], "rows": 10, "selected": ["Contract.pdf"]},
        shots("groups-02-folded"),
        {"op": "groupHeader", "title": "Images", "label": "click it again"},
        {"op": "expect", "label": "Images open again", "groups": kind, "rows": 12},
        {"op": "groupHeader", "title": "Movies", "option": True, "label": "⌥-click a header"},
        {"op": "expect", "label": "⌥-click: every group folded", "groups": folded, "rows": 4},
        {"op": "groupHeader", "title": "Movies", "option": True, "label": "⌥-click again"},
        {"op": "expect", "label": "every group open", "groups": kind, "rows": 12},
        # The header's right-click: its own items, then the empty area's menu. Nothing gets selected.
        {"op": "select", "pane": 0, "names": ["Notes.txt"]},
        {"op": "groupHeader", "title": "Movies", "rightClick": True,
         "has": ["Collapse “Movies”", "Collapse All Groups", "Expand All Groups", "Group By", "Sort By", "Paste"],
         "pick": "Collapse All Groups", "label": "right-click a header: Collapse All Groups"},
        {"op": "expect", "label": "all folded, the header wasn't selected", "groups": folded, "noHeaderSelected": True},
        # A change on disk reloads the pane with nothing selected: the groups stay folded (the reload's fallback
        # selection doesn't open one; only a filter match does).
        {"op": "touch", "path": G + "/.reload-check"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "a reload keeps every group folded", "groups": folded},
        {"op": "menu", "path": ["View", "Group By", "Expand All Groups"], "enabled": True, "press": True,
         "label": "View > Group By > Expand All Groups"},
        {"op": "expect", "label": "all open", "groups": kind},
        {"op": "menu", "path": ["View", "Group By", "Expand All Groups"], "enabled": False, "label": "nothing folded: Expand All greyed"},
        {"op": "expect", "label": "a drop on a header goes to the folder itself", "dropOnHeaderGoesHere": "Documents"},
        {"op": "expect", "label": "… and on another", "dropOnHeaderGoesHere": "Movies"},
        # The other mouse paths: the empty area's right-click, the Sort button's menu, the palette's command.
        {"op": "contextPick", "empty": True, "has": ["Group By", "None", "Kind", "Date Modified", "Size", "Tags"], "once": ["Group By", "Sort By"],
         "pick": "Group By > Size", "label": "right-click the empty area: Group By > Size"},
        {"op": "expect", "label": "size bands, largest first, folders first",
         "groups": ["Folders · 1", "Medium (1 to 100 MB) · 5", "Tiny (under 100 KB) · 1", "Zero bytes · 1"], "groupBy": "size"},
        shots("groups-03-size"),
        {"op": "barMenu", "id": "sortMenu", "pick": "Tags", "label": "Sort ▾ > Group By > Tags"},
        {"op": "expect", "label": "tags by name, No Tags last", "groups": ["Blue · 1", "Red · 2", "No Tags · 5"], "groupBy": "tags"},
        shots("groups-04-tags"),
        {"op": "command", "id": "groupBy", "args": "date", "label": "palette: Group by Date Modified"},
        {"op": "expect", "label": "date bands, newest first",
         "groups": ["Today · 4", "Yesterday · 1", "Previous 7 Days · 1", "Previous 30 Days · 1", "2025 · 1"], "groupBy": "date"},
        shots("groups-05-date"),
        # The filter narrows the groups; a match in a folded group opens it.
        {"op": "command", "id": "groupBy", "args": "kind"},
        {"op": "type", "text": "dsc"},
        {"op": "expect", "label": "filter dsc: only Images, 2", "visible": 2, "groups": ["Images · 2"]},
        {"op": "key", "keys": "escape"},
        {"op": "groupHeader", "title": "Images"},
        {"op": "type", "text": "0419"},
        {"op": "expect", "label": "the best match is in the folded group: it opens and is selected",
         "groups": ["Images · 1"], "selected": ["DSC_0419.jpg"]},
        {"op": "key", "keys": "escape"},
        # Only the list draws groups: elsewhere the items are greyed. The folder remembers its own.
        {"op": "command", "id": "viewColumns"},
        {"op": "menu", "path": ["View", "Group By", "Size"], "enabled": False, "label": "Columns view: Group By greyed"},
        {"op": "command", "id": "viewList"},
        {"op": "expect", "label": "back in the list: still grouped by kind", "groups": kind},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "A has no Group By of its own", "groupBy": "none", "grouped": False},
        {"op": "navigate", "pane": 0, "path": G},
        {"op": "expect", "label": "G remembers Kind", "groupBy": "kind", "groups": kind},
        # Settings > Browsing: the default for folders without their own.
        {"op": "settingsSet", "key": "groupBy", "value": "size", "label": "Settings > Browsing > Group lists by: Size"},
        {"op": "expect", "label": "settings.json groupBy size", "settingsAre": {"groupBy": "size"}},
        {"op": "settingsShots", "pane": "browsing/groupBy", "name": "groups-06-settings"},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "expect", "label": "B follows the default: size", "groupBy": "size", "groups": ["Medium (1 to 100 MB) · 1"]},
        {"op": "navigate", "pane": 0, "path": G},
        {"op": "expect", "label": "G keeps its own Kind", "groupBy": "kind"},
        {"op": "settingsSet", "key": "groupBy", "value": "none", "label": "Settings back to None"},
        {"op": "settings", "set": {"groupBy": "kind"}},
        {"op": "expect", "label": "settings.json edited by hand: kind", "settingsAre": {"groupBy": "kind"}},
        {"op": "settings", "set": {"groupBy": "none"}},
        {"op": "menu", "path": ["View", "Group By", "None"], "press": True, "label": "View > Group By > None"},
        {"op": "expect", "label": "no headers again", "rows": 8, "grouped": False, "savedGroup": "none"},
        # 10,000 files grouped and back, inside the memory budget.
        {"op": "navigate", "pane": 0, "path": big},
        {"op": "command", "id": "groupBy", "args": "kind"},
        {"op": "expect", "label": "10,000 files in 1 group", "groups": ["Documents · 10,000"], "rows": 10001},
        {"op": "command", "id": "groupBy", "args": "date"},
        # Bug 54: 10,000 tags are read in the background, the list without groups meanwhile.
        {"op": "command", "id": "groupBy", "args": "tags", "groupsNow": [], "label": "Group By Tags doesn't hold up a big folder"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "the groups come when the tags are read", "groups": ["No Tags · 10,000"], "rows": 10001},
        {"op": "command", "id": "groupBy", "args": "none"},
        {"op": "expect", "label": "10,000 rows, no headers", "rows": 10000},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "memory under 125 MB after grouping 10,000 files", "memoryBelowMB": 125},
    ]


def rows_suite(fx: dict) -> list:
    """Clear rows (SPEC 3.3; SPEC 3, Rows and buttons; roadmap items 9 to 11): the names get their room before Kind, short
    words in Kind with the whole ones in the tooltip, a size never cut; the soft tint under the pointer in the list, the
    columns, the Size Browser and the sidebar; and 1 look for on and selected. Light and dark shots of every state."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []  # listing the suite names only: no fixtures to build
    # Beside the fixtures, not in them (as in panes_suite).
    root = Path(A).parent.parent / "rows-fixture" / "Rows"
    shutil.rmtree(root, ignore_errors=True)
    for d in ("01 Brief", "02 Design"):
        (root / d).mkdir(parents=True)
    (root / "02 Design" / "inside.txt").write_text("x", encoding="utf-8")
    sizes = {"Brand guidelines for the spring campaign.pdf": 8_808_038, "Budget.xlsx": 1_023_000_000, "Contract.docx": 640_000,
             "Hero loop.mp4": 50_331_648, "Launch.pptx": 5_347_738, "Mood.png": 89_395, "Notes.txt": 888, "Timeline.csv": 2_304,
             "app.ts": 1_022_976, "backup.zip": 9_999_999}
    for name, n in sizes.items():
        with open(root / name, "wb") as f:
            f.truncate(n)
    # Enough rows to scroll.
    for i in range(60):
        (root / f"z{i:02d}.txt").write_text("x", encoding="utf-8")
    folder = str(root)
    kinds = {"01 Brief": "Folder", "Brand guidelines for the spring campaign.pdf": "PDF", "Budget.xlsx": "Excel", "Contract.docx": "Word",
             "Hero loop.mp4": "Movie", "Launch.pptx": "PowerPoint", "Mood.png": "Image", "Notes.txt": "Text", "Timeline.csv": "CSV",
             "app.ts": "Code", "backup.zip": "Archive"}
    return [
        {"op": "settings", "set": {"driveBar": True, "calmMotion": True, "sizeThreeDigits": True}},
        {"op": "reduceMotion", "value": False},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": folder},
        {"op": "select", "pane": 0, "names": ["Contract.docx"]},

        # Item 9: names first.
        {"op": "expect", "label": "Kind says it in short words", "kinds": kinds},
        {"op": "expect", "label": "the whole kind is in the tooltip", "kindTips": {"Budget.xlsx": "spreadsheet", "Hero loop.mp4": "movie"}},
        {"op": "expect", "label": "every size and unit shows whole", "sizesWhole": True},
        {"op": "shots", "name": "rows-01-kinds"},
        {"op": "key", "keys": "cmd+1"},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "1 pane, room for all: names and kinds whole", "nameFits": True, "kindSqueezed": False, "sizesWhole": True},
        {"op": "shots", "name": "rows-02-one-pane"},
        {"op": "key", "keys": "cmd+2"},
        {"op": "window", "width": 1000, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "narrow: Kind gives way, the name has the rest, sizes whole", "kindSqueezed": True, "sizesWhole": True},
        {"op": "shots", "name": "rows-03-narrow"},
        {"op": "settings", "set": {"sizeThreeDigits": False}},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "sizes whole without 3 digits too", "sizesWhole": True},
        {"op": "settings", "set": {"sizeThreeDigits": True}},
        {"op": "command", "id": "folderSizes"},
        {"op": "wait", "ms": 1000},
        {"op": "expect", "label": "folder sizes that come in later aren't cut either", "sizesWhole": True},
        {"op": "key", "keys": "cmd+="},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "zoomed in: sizes whole", "sizesWhole": True},
        {"op": "expect", "pane": 1, "label": "zoomed in: the other pane's too", "sizesWhole": True},
        {"op": "key", "keys": "cmd+0"},
        {"op": "window", "width": 1400, "height": 900},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "wide again: sizes whole", "sizesWhole": True},
        {"op": "expect", "pane": 1, "label": "wide again: the other pane's sizes whole too", "sizesWhole": True},
        {"op": "command", "id": "sort", "args": "kind"},
        {"op": "expect", "label": "sorted by the words Kind shows: Archive, Code, CSV, Excel", "sort": "kind",
         "visibleNames": ["01 Brief", "02 Design", "backup.zip", "Timeline.csv", "app.ts", "Budget.xlsx"]},
        {"op": "command", "id": "sort", "args": "name"},

        # Item 10: the row under the pointer.
        {"op": "pointer", "name": "Mood.png", "from": "fading", "label": "the pointer on a file: its tint fades in"},
        {"op": "expect", "label": "only that row has the tint", "pointed": "Mood.png"},
        {"op": "shots", "name": "rows-04-pointer-list"},
        {"op": "pointer", "name": "Contract.docx", "label": "on the selected row"},
        {"op": "expect", "label": "the selection stays as it is, the last row's tint is gone", "pointed": ""},
        {"op": "select", "pane": 0, "names": ["Notes.txt"]},
        {"op": "expect", "label": "selected no more, still under the pointer: tinted", "pointed": "Contract.docx"},
        {"op": "pointer", "name": "Hero loop.mp4", "scroll": 4, "label": "the list scrolls under a still pointer"},
        {"op": "expect", "label": "the tint is on the row that came under it", "pointed": "Timeline.csv"},
        {"op": "command", "id": "reload"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "a reload keeps the tint under the pointer", "pointed": "Timeline.csv"},
        {"op": "pointer"},
        {"op": "expect", "label": "the pointer leaves: no tint", "pointed": ""},
        {"op": "reduceMotion", "value": True},
        {"op": "pointer", "name": "Timeline.csv", "from": "still", "label": "Reduce Motion: the tint, without the fade"},
        {"op": "pointer"},
        {"op": "reduceMotion", "value": False},
        {"op": "pointer", "sidebar": "B", "from": "fading", "label": "the pointer on a favourite"},
        {"op": "expect", "label": "the sidebar's row has the tint", "pointedSidebar": "B"},
        {"op": "shots", "name": "rows-05-pointer-sidebar"},
        {"op": "pointer", "sidebar": "Favourites", "label": "on a sidebar heading"},
        {"op": "expect", "label": "a heading takes none", "pointedSidebar": ""},
        {"op": "key", "keys": "cmd+4"},
        {"op": "wait", "ms": 400},
        {"op": "pointer", "name": "Mood.png", "from": "fading", "label": "columns: the pointer on a file"},
        {"op": "expect", "label": "columns: only that row has the tint", "pointed": "Mood.png"},
        {"op": "shots", "name": "rows-06-pointer-columns"},
        {"op": "pointer"},
        {"op": "key", "keys": "cmd+6"},
        {"op": "waitSizeWalk", "label": "the sizes are in"},
        {"op": "pointer", "name": "Hero loop.mp4", "from": "fading", "label": "Size Browser: the pointer on a file"},
        {"op": "expect", "label": "Size Browser: only that row has the tint", "pointed": "Hero loop.mp4"},

        # Items 11 and 34: on is a light tint of the accent, off is plain, and only the selected row has the accent itself.
        {"op": "expect", "label": "the views and the panes' buttons are on in the same light accent", "barOn": {"viewSizes": True, "viewList": False},
         "barAccent": ["viewSizes", "toggleSidebar", "toggleDualPane"]},
        {"op": "shots", "name": "rows-07-pointer-sizes"},
        {"op": "closeUp", "target": "topBar", "name": "rows-08-bar-sizes"},
        {"op": "pointer"},
        {"op": "bar", "id": "viewList"},
        {"op": "bar", "id": "viewList"},
        {"op": "expect", "label": "a 2nd click on List leaves it on", "view": "list", "barOn": {"viewList": True, "viewSizes": False},
         "barAccent": ["viewList"]},
        {"op": "expect", "label": "All types, the pane's drive and its current folder: the light accent", "typeOn": "all", "driveOn": True},
        {"op": "expect", "label": "the other pane's drive, folder and type button are grey, as its selection", "pane": 1, "typeOn": "all", "typeGrey": True, "driveOn": False},
        {"op": "click", "target": "type:images"},
        {"op": "expect", "label": "Images on: the light accent moves to it, the others keep their full colours", "types": "images", "typeOn": "images",
         "typeButtonSize": 28},
        {"op": "select", "pane": 0, "names": ["Mood.png"]},
        {"op": "expect", "label": "the selected row stands out from everything that is lit", "accentOnlyOnRow": 1.4},
        {"op": "shots", "name": "rows-09-on"},
        {"op": "closeUp", "target": "topBar", "name": "rows-10-bar-list"},
        {"op": "theme", "theme": "dark"},
        {"op": "expect", "label": "the same in dark", "accentOnlyOnRow": 1.4, "typeOn": "images", "driveOn": True, "barAccent": ["viewList", "toggleSidebar"]},
        {"op": "theme", "theme": "light"},
        {"op": "click", "target": "type:all"},
        {"op": "keyWindow", "value": False},
        {"op": "expect", "label": "another window has the keys: the drive goes grey with the selection", "driveOn": False, "selectionEmphasized": False},
        {"op": "keyWindow"},

        {"op": "edgeAtDivider", "label": "the left pane's last column can be grabbed at the line between the panes"},
        # Widths a person drags last until the next folder (SPEC 3.3), in both panes.
        *[s for p, name in ((0, "arrived.txt"), (1, "arrived too.txt")) for s in (
            {"op": "navigate", "pane": p, "path": folder},
            {"op": "columnDrag", "pane": p, "column": "name", "by": 150, "label": f"pane {p}: Name 150 pt wider"},
            {"op": "columnDrag", "pane": p, "column": "name", "by": -200, "label": f"pane {p}: Name 200 pt narrower"},
            {"op": "headerClick", "pane": p, "column": "modified", "label": f"pane {p}: a click on Modified"},
            {"op": "columnsKept", "pane": p, "label": f"pane {p}: sorting keeps the widths"},
            {"op": "headerClick", "pane": p, "column": "name", "label": f"pane {p}: a click on Name"},
            {"op": "touch", "path": f"{folder}/{name}"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": f"pane {p}: the new file is in", "pane": p, "visible": 73 + p},
            {"op": "columnsKept", "pane": p, "label": f"pane {p}: a new file keeps the widths"},
            {"op": "dragDivider", "fraction": 0.4 + 0.2 * p},
            {"op": "columnsKept", "pane": p, "label": f"pane {p}: the line between the panes keeps them"})],
        {"op": "shots", "name": "rows-11-dragged"},
        {"op": "dragDivider", "fraction": 0.5},
        *[s for p in (0, 1) for s in (
            {"op": "navigate", "pane": p, "path": A},
            {"op": "wait", "ms": 300},
            {"op": "navigate", "pane": p, "path": folder},
            {"op": "wait", "ms": 300},
            {"op": "columnsKept", "pane": p, "kept": False, "label": f"pane {p}: another folder and back: the columns fit again"})],
        {"op": "columnFit", "label": "as if nothing had been dragged"},
    ]


def build_duplicate_fixtures(base: Path) -> str:
    """Only the duplicates suite owns these files; links and packages must never add copies."""
    root = base / "duplicates"
    for folder in (root / "left", root / "right", root / "Test.app", root / "empty"):
        folder.mkdir(parents=True, exist_ok=True)
    data = b"same" * 1024
    for name in ("left/a.txt", "right/b.txt", "right/c.txt", "Test.app/copy.txt", ".hidden"):
        (root / name).write_bytes(data)
    (root / "left/different.txt").write_bytes(b"diff" * 1024)
    os.link(root / "left/a.txt", root / "left/z-hard.txt")
    (root / "symlink").symlink_to(root / "left/a.txt")
    return str(root)


def duplicates_suite(fx: dict) -> list:
    root = fx.get("duplicates", "")
    a, b, c = (root + name for name in ("/left/a.txt", "/right/b.txt", "/right/c.txt"))
    return [
        {"op": "navigate", "pane": 0, "path": root},
        {"op": "contextPick", "empty": True, "has": ["Calculate Folder Sizes", "Find Duplicates…"],
         "label": "empty-space menu offers Find Duplicates"},
        {"op": "select", "names": ["left"]},
        {"op": "contextPick", "has": ["Tools", "Find Duplicates…"], "label": "1 folder offers Tools > Find Duplicates"},
        {"op": "mainMenu", "menu": "View", "has": ["Find Duplicates…"], "keys": {"Find Duplicates…": ""},
         "label": "menu bar command has no default key"},
        {"op": "duplicates", "path": root, "sets": 1, "kept": [a], "ticked": 0, "button": "Move 0 Copies to Trash",
         "shot": "duplicates-initial", "label": "3 copies, links/packages/hidden excluded, nothing ticked"},
        *audited("Find Duplicates", names=["Duplicate sets and copies", "Select All Sets", "Close", "Move 0 Copies to Trash", f"Keep {a}",
                                           f"Select set 1 for Trash, keeping {a}"], atLeast={"buttons": 6}),
        {"op": "duplicates", "keys": "cmd+backspace", "stays": True,
         "label": "⌘⌫ here never reaches Move to Trash, which would act on the folder selected in the window behind"},
        {"op": "duplicates", "menuBlocked": [["File", "Move to Trash"], ["Edit", "Copy to"], ["View", "Then Sort By", "Kind"]], "menuAllowed": [["View", "Zoom In"]],
         "label": "whatever their keys, the menus' file commands are off here; Zoom stays on"},
        {"op": "duplicates", "keys": "cmd+z", "stays": False, "label": "⌘Z still goes to Undo"},
        {"op": "duplicates", "keepSet": 0, "keep": b, "kept": [b], "ticked": 0, "label": "changing Keep does not tick"},
        {"op": "duplicates", "tick": 0, "ticked": 2, "button": "Move 2 Copies to Trash", "shot": "duplicates-selected",
         "apply": True, "label": "only the 2 other copies go to Trash"},
        {"op": "expect", "exists": b, "missing": [a, c], "label": "kept copy survives"},
        {"op": "command", "id": "undo"},
        {"op": "expect", "exists": [a, b, c], "label": "1 Undo restores every trashed copy"},
        {"op": "duplicates", "path": root, "sets": 1, "keepSet": 0, "keep": b, "tick": 0, "ticked": 2},
        {"op": "touch", "path": a, "bytes": 4096},
        {"op": "duplicates", "apply": True, "label": "changed copy is skipped"},
        {"op": "expect", "exists": [a, b], "missing": c, "statusContains": "skipped because they changed",
         "label": "changed file stays in place and the message explains why"},
        {"op": "command", "id": "undo"},
        {"op": "duplicates", "path": root, "sets": 1, "keepSet": 0, "keep": b, "tick": 0},
        {"op": "noTrash", "folder": root + "/right", "confirm": True},
        {"op": "duplicates", "apply": True},
        {"op": "expect", "exists": [b, c], "statusContains": "no Trash", "label": "no Trash never deletes permanently"},
        {"op": "noTrash"},
        {"op": "duplicates", "path": root + "/empty", "sets": 0, "ticked": 0, "statusContains": "No duplicates found"},
        {"op": "duplicates", "path": fx["big"], "stop": True, "statusContains": "Stopped", "ticked": 0,
         "label": "Stop cancels a new search"},
        {"op": "duplicates", "close": True},
        {"op": "duplicates", "closed": True, "label": "closing releases the results"},
    ]


def suites(fx: dict) -> dict:
    A, B, big, pics = fx["A"], fx["B"], fx["big"], fx.get("pics", "")
    first, second = ("light", "dark") if system_is_dark() else ("dark", "light")
    return {
        "browse": [
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "expect", "label": "A listed, hidden file not shown", "visible": 8, "path": A},
            {"op": "click", "target": "type:powerpoint"},
            {"op": "expect", "label": "type filter: PowerPoint shows the deck and the folder", "visible": 2, "types": "powerpoint"},
            {"op": "screenshot", "name": "00-type-filter"},
            {"op": "command", "id": "typeFilter", "args": "markdown"},
            {"op": "expect", "label": "Show Only Markdown Files", "visible": 3, "types": "markdown"},
            {"op": "select", "names": ["sub"]},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "the filter stays with the tab in a subfolder", "path": A + "/sub", "visible": 1, "types": "markdown"},
            {"op": "key", "keys": "cmd+up"},
            {"op": "click", "target": "type:markdown"},
            {"op": "expect", "label": "a 2nd click on the type shows everything again", "visible": 8, "types": "all"},
            {"op": "key", "keys": "cmd+g"},
            {"op": "expect", "label": "cmd+g opens the path bar", "pathEditing": True},
            {"op": "key", "keys": "escape"},
            {"op": "key", "keys": "cmd+o"},
            {"op": "expect", "label": "cmd+o opens the path bar", "pathEditing": True},
            {"op": "pastePath", "pane": 0, "text": A + "/sub/deeper"},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "cmd+o, a folder path: opens the folder", "path": A + "/sub/deeper", "pathEditing": False},
            {"op": "key", "keys": "cmd+o"},
            {"op": "pastePath", "pane": 0, "text": A + "/beta.md"},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "cmd+o, a file path: opens its folder and selects the file",
             "path": A, "selected": ["beta.md"], "pathEditing": False},
            {"op": "key", "keys": "cmd+b"},
            {"op": "expect", "label": "cmd+b hides the sidebar", "sidebar": False},
            {"op": "key", "keys": "cmd+b"},
            {"op": "expect", "label": "cmd+b shows it again", "sidebar": True},
            {"op": "select", "pane": 0, "names": ["beta.md"]},
            {"op": "key", "keys": "cmd+="},
            {"op": "expect", "label": "cmd+= enlarges the files, the tab names, the path and the type icons, and keeps the selection",
             "zoom": 1, "selected": ["beta.md"]},
            {"op": "screenshot", "name": "00-zoom"},
            {"op": "key", "keys": "cmd+0"},
            {"op": "expect", "label": "cmd+0 resets the size and leaves the sidebar", "zoom": 0, "sidebar": True},
            {"op": "expect", "label": "rounded corners by default", "corners": "rounded", "radius": 4},
            {"op": "command", "id": "focusFavourites"},
            {"op": "settings", "set": {"windowCorners": "square", "cornerRadius": 0}},
            {"op": "expect", "label": "settings.json squares the window and the highlights at once, selections stay",
             "corners": "square", "radius": 0, "sidebarSelected": A},
            {"op": "screenshot", "name": "00-square"},
            {"op": "settings", "set": {"windowCorners": "rounded", "cornerRadius": 8}},
            {"op": "expect", "label": "and rounds them again", "corners": "rounded", "radius": 8, "selected": ["beta.md"]},
            {"op": "settings", "set": {"cornerRadius": 4}},
            {"op": "key", "keys": "cmd+h"},
            {"op": "expect", "label": "cmd+h goes to the home folder", "path": "~"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "under the tabs: the folder's folders and files, and the volume's free space",
             "countContains": ["1 folder · 7 files", " free"]},
            {"op": "expect", "label": "favourites show the plain folder icon", "plainFavourites": True},
            {"op": "expect", "label": "name column fits the longest name", "nameFits": True},
            {"op": "screenshot", "name": "01-list"},
            {"op": "select", "pane": 0, "names": ["sub"]},
            {"op": "key", "keys": "cmd+i"},
            {"op": "wait", "ms": 500},
            {"op": "expect", "label": "cmd+i: a folder's size, size on disk and contents, walked in the background",
             "infoContains": ["Size\t9 B\n", "On disk\t", "Files\t2\n", "Folders\t1\n", "Permissions\tdrwx"]},
            {"op": "select", "pane": 0, "names": ["IMG01.png"]},
            {"op": "key", "keys": "ctrl+cmd+i"},
            {"op": "wait", "ms": 500},
            {"op": "expect", "label": "ctrl+cmd+i still opens Get Info: an image's size on disk and dimensions",
             "infoContains": ["IMG01.png", "On disk\t", "Dimensions\t64 × 48 px"]},
            {"op": "infoClose"},
            {"op": "expect", "label": "right-click Open With: a submenu, default app first, 1 entry per app with its icon",
             "openWithMenu": True},
            {"op": "select", "names": ["sub"]},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "Enter opens a folder", "path": A + "/sub"},
            {"op": "key", "keys": "cmd+up"},
            {"op": "expect", "label": "cmd+up goes back up and selects the folder we came from", "path": A, "selected": ["sub"]},
            {"op": "key", "keys": "cmd+["},
            {"op": "expect", "label": "cmd+[ goes back", "path": A + "/sub"},
            {"op": "key", "keys": "cmd+]"},
            {"op": "expect", "label": "cmd+] goes forward", "path": A},
            {"op": "key", "keys": "cmd+down"},
            {"op": "expect", "label": "cmd+down selects the last item and stays in the folder", "path": A, "selectedLast": True},
            {"op": "navigate", "pane": 0, "path": A + "/sub"},
            {"op": "key", "keys": "cmd+1"},
            {"op": "key", "keys": "alt+cmd+up"},
            {"op": "expect", "label": "alt+cmd+up shows the enclosing folder in the other pane, this folder selected, dual pane on",
             "pane": 1, "path": A, "selected": ["sub"], "activePane": 0, "dual": True},
            {"op": "expect", "label": "and the active pane stays in its folder", "path": A + "/sub"},
            {"op": "navigate", "pane": 0, "path": A + "/sub/deeper"},
            {"op": "expect", "label": "the path above the files shows each folder down to this one", "crumbsEnd": ["A", "sub", "deeper"]},
            {"op": "crumb", "title": "A"},
            {"op": "expect", "label": "a click on a folder in the path goes there and selects the folder we came from",
             "path": A, "selected": ["sub"], "pathEditing": False},
            {"op": "select", "names": ["sub"]},
            {"op": "key", "keys": "right"},
            {"op": "expect", "label": "right arrow expands the folder in place", "path": A},
            {"op": "command", "id": "collapseAll"},
            {"op": "expect", "label": "Collapse All closes every folder", "rows": 8},
            {"op": "key", "keys": "alt+cmd+right"},
            {"op": "expect", "label": "alt+cmd+right expands all, 1 level", "rows": 10},
            {"op": "command", "id": "expandAll"},
            {"op": "expect", "label": "Expand All again goes 1 level deeper", "rows": 11},
            {"op": "select", "names": ["sub/deeper/deep.txt"]},
            {"op": "key", "keys": "alt+cmd+left"},
            {"op": "expect", "label": "alt+cmd+left collapses all, selects the top folder", "rows": 8, "selected": ["sub"]},
            {"op": "click", "target": "titleCopy"},
            {"op": "expect", "label": "the top bar copy button copies the full path", "clipboard": A},
            {"op": "click", "pane": 1, "target": "pathField"},
            {"op": "expect", "label": "a click on a pane's path opens it for editing in that pane", "pathEditing": True, "activePane": 1},
            {"op": "pastePath", "pane": 1, "text": "'" + A + "/sub/inner.txt'\n"},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "a pasted file path (quoted) goes to its folder and selects it", "pane": 1,
             "path": A + "/sub", "selected": ["inner.txt"], "pathEditing": False},
            {"op": "navigate", "pane": 1, "path": B},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "names": ["sub"]},
            {"op": "key", "keys": "cmd+4"},
            {"op": "expect", "label": "cmd+4 columns", "view": "columns"},
            {"op": "select", "names": ["sub"]},
            {"op": "key", "keys": "right"},
            {"op": "expect", "label": "columns: right enters the folder's column", "selected": ["deeper"]},
            {"op": "key", "keys": "right"},
            {"op": "expect", "label": "columns: right again goes 1 level deeper", "selected": ["deep.txt"]},
            {"op": "screenshot", "name": "02-columns"},
            {"op": "key", "keys": "left"},
            {"op": "key", "keys": "left"},
            {"op": "expect", "label": "columns: left comes back", "selected": ["sub"]},
            {"op": "key", "keys": "cmd+3"},
            {"op": "expect", "label": "cmd+3 thumbnails", "view": "thumbnails"},
            {"op": "wait", "ms": 800},
            {"op": "screenshot", "name": "03-thumbnails"},
            {"op": "key", "keys": "cmd+5"},
            {"op": "expect", "label": "cmd+5 list", "view": "list"},
            {"op": "key", "keys": "tab"},
            {"op": "expect", "label": "Tab switches the active pane", "activePane": 1},
            {"op": "key", "keys": "tab"},
            {"op": "expect", "label": "Tab switches back", "activePane": 0},
            {"op": "key", "keys": "cmd+1"},
            {"op": "expect", "label": "cmd+1 single pane", "dual": False},
            {"op": "screenshot", "name": "04-single"},
            {"op": "key", "keys": "cmd+2"},
            {"op": "expect", "label": "cmd+2 dual pane", "dual": True},
            {"op": "expect", "label": "mounted volumes have an eject button, the startup disk none", "ejectButtons": True},
            {"op": "select", "names": ["alpha.txt"]},
            {"op": "key", "keys": "shift+cmd+d"},
            {"op": "expect", "label": "shift+cmd+d copies the path and says so in a toast", "statusContains": "Copied path " + A + "/alpha.txt"},
            {"op": "screenshot", "name": "05c-toast"},
            {"op": "key", "keys": "f1"},
            {"op": "expect", "label": "F1 (Fn+= on the Kinesis) toggles to single pane", "dual": False},
            {"op": "key", "keys": "f1"},
            {"op": "expect", "label": "F1 again: dual pane", "dual": True},
            {"op": "expect", "label": "the panes start at equal halves", "paneSplit": 0.5},
            {"op": "dragDivider", "fraction": 0.3},
            {"op": "expect", "label": "dragging the divider narrows the left pane", "paneSplit": 0.3},
            {"op": "dragDivider", "at": 5},
            {"op": "expect", "label": "the divider stops at the minimum pane width (240)", "paneLeft": 240},
            {"op": "key", "keys": "cmd+1"},
            {"op": "key", "keys": "cmd+2"},
            {"op": "expect", "label": "single then dual pane keeps the divider where it was", "dual": True, "paneLeft": 240},
            {"op": "command", "id": "equalPanes"},
            {"op": "expect", "label": "Make Panes Equal Width (and a double-click on the divider) resets it", "paneSplit": 0.5},
            {"op": "expect", "label": "top bar: the chevrons, the folder and its path, above the panes", "titleBar": True},
            {"op": "expect", "label": "sidebar rows sized from sidebarFontSize (14)", "sidebarFont": 14},
            {"op": "expect", "label": "each mounted volume has an icon and its own colour", "volumeIcons": True},
            {"op": "expect", "label": "volumeIcons gives a volume named Philips its logo", "volumeLogo": "Philips"},
            {"op": "navigate", "pane": 0, "path": A + "/sub"},
            {"op": "key", "keys": "shift+cmd+f"},
            {"op": "expect", "label": "shift+cmd+f adds the folder to Favourites, under A", "favouritesContain": "A(sub)",
             "statusContains": "Added “sub” to Favourites"},
            {"op": "key", "keys": "alt+cmd+f"},
            {"op": "expect", "label": "alt+cmd+f: the sidebar has the keyboard, on the current folder", "sidebarFocus": A + "/sub"},
            {"op": "key", "keys": "up"},
            {"op": "expect", "label": "up moves in the sidebar", "sidebarFocus": A},
            {"op": "key", "keys": "enter"},
            {"op": "expect", "label": "enter opens the row and gives the keyboard back to the pane", "path": A, "sidebarFocus": ""},
            {"op": "key", "keys": "shift+alt+cmd+f"},
            {"op": "expect", "label": "shift+alt+cmd+f: Volumes, first row", "sidebarFocus": "/"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "escape goes back to the pane", "sidebarFocus": "", "path": A},
            {"op": "navigate", "pane": 0, "path": A + "/sub"},
            {"op": "key", "keys": "shift+cmd+f"},
            {"op": "expect", "label": "shift+cmd+f again removes it, and says so", "favouritesLack": "A(sub)",
             "statusContains": "Removed “sub” from Favourites"},
            {"op": "key", "keys": "shift+cmd+f"},
            {"op": "expect", "label": "and adds it back", "favouritesContain": "A(sub)", "favouritesLack": "sub sub"},
            {"op": "screenshot", "name": "09-favourites-tree"},
            {"op": "foldFavourite", "path": A},
            {"op": "expect", "label": "the chevron folds A", "favouritesContain": "-A(sub)"},
            {"op": "foldFavourite", "path": A},
            {"op": "expect", "label": "and unfolds it", "favouritesContain": "A(sub)", "favouritesLack": "-A"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "command", "id": "toggleTheme"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "theme switch: pinned to 1 theme, colours follow", "theme": first},
            {"op": "screenshot", "name": "05a-theme-1"},
            {"op": "key", "keys": "ctrl+cmd+l"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "ctrl+cmd+l switches to the other theme", "theme": second},
            {"op": "screenshot", "name": "05b-theme-2"},
            {"op": "click", "target": "titleTheme"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "the status bar theme button switches back", "theme": first},
            {"op": "command", "id": "systemTheme"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "Use System Theme follows macOS again", "theme": "system"},
            {"op": "key", "keys": "cmd+t"},
            {"op": "expect", "label": "cmd+t new tab", "tabs": 2},
            {"op": "key", "keys": "cmd+w"},
            {"op": "expect", "label": "cmd+w closes the tab", "tabs": 1},
            {"op": "key", "keys": "shift+cmd+i"},
            {"op": "expect", "label": "shift+cmd+i shows invisible files", "visible": 9},
            {"op": "key", "keys": "shift+cmd+i"},
            {"op": "expect", "label": "and hides them again", "visible": 8},
            {"op": "key", "keys": "cmd+j a"},
            {"op": "expect", "label": "cmd+j a jumps to B", "path": B},
            {"op": "key", "keys": "cmd+j k"},
            {"op": "expect", "label": "cmd+j k jumps to A", "path": A},
            {"op": "palette", "label": "shift+cmd+p palette opens, every shortcut in view", "screenshot": "00-palette", "shortcutsFit": True},
            {"op": "paletteOpen", "text": ""},
            {"op": "paletteKey", "keys": "escape"},
            {"op": "expect", "label": "Esc in the palette's field closes it", "palette": False},
            {"op": "paletteOpen", "text": "zz"},
            {"op": "paletteKey", "keys": "escape", "focus": "list"},
            {"op": "expect", "label": "Esc closes the palette after a click in its list", "palette": False},
            {"op": "paletteOpen", "text": ""},
            {"op": "paletteKey", "keys": "cmd+w"},
            {"op": "expect", "label": "cmd+w closes the palette and leaves the tab", "palette": False, "tabs": 1},
            {"op": "paletteOpen", "text": ""},
            {"op": "paletteResign"},
            {"op": "expect", "label": "a click outside the palette closes it", "palette": False},
            {"op": "command", "id": "palette"},
            {"op": "command", "id": "palette"},
            {"op": "expect", "label": "shift+cmd+p again closes the palette", "palette": False},
            {"op": "navigate", "pane": 0, "path": pics},
            {"op": "expect", "label": "an image folder opens as thumbnails", "view": "thumbnails"},
            {"op": "screenshot", "name": "08-auto-thumbnails"},
            # revealInNewTab: an OS-triggered reveal (Finder/default-browser, simulated with "revealPath")
            # opens a new tab instead of using the active pane, when the setting is on.
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "settings", "set": {"revealInNewTab": True}},
            {"op": "revealPath", "path": A + "/sub"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "revealInNewTab: revealing a folder opens a new tab at that folder",
             "tabs": 2, "path": A + "/sub"},
            {"op": "key", "keys": "cmd+w"},
            {"op": "revealPath", "path": A + "/alpha.txt"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "revealInNewTab: revealing a file opens a new tab at its parent folder, with the file selected",
             "tabs": 2, "path": A, "selected": ["alpha.txt"]},
            {"op": "key", "keys": "cmd+w"},
            # Revealing several files that share a parent folder opens 1 tab with every file selected,
            # not 1 tab per file.
            {"op": "revealPaths", "paths": [A + "/alpha.txt", A + "/beta.md"]},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "revealInNewTab: revealing 2 files in the same folder opens 1 new tab, both selected",
             "tabs": 2, "path": A, "selected": ["alpha.txt", "beta.md"]},
            {"op": "key", "keys": "cmd+w"},
            # sizeUnitBase1000: the selection status bar switches units live, no reopen needed.
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "select", "names": ["sized.bin"]},
            {"op": "expect", "label": "file size shows base-2 units by default", "statusBar": "1.43 MB"},
            {"op": "settings", "set": {"sizeUnitBase1000": True}},
            {"op": "expect", "label": "sizeUnitBase1000: the status bar switches to base-10 units live", "statusBar": "1.50 MB"},
            {"op": "settings", "set": {"sizeUnitBase1000": False}},
            # The CLI's own "filee reveal" (filee://reveal, the same route qa.py's "cli" suite exercises)
            # always uses the active pane, even with revealInNewTab on — it's explicitly exempted.
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "url", "url": f"filee://reveal?path={A}&rid=qarid-tab-exempt"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "filee://reveal (the CLI's path) still uses the active pane, revealInNewTab notwithstanding",
             "tabs": 1, "path": A},
            # hideSingleTabBar: the tab bar hides with 1 tab, shows again with 2, and reacts live (not
            # just at pane creation) when closing back down to 1.
            {"op": "settings", "set": {"hideSingleTabBar": True}},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "hideSingleTabBar: hides with a single tab", "tabBarHidden": True},
            {"op": "key", "keys": "cmd+t"},
            {"op": "expect", "label": "hideSingleTabBar: shows again with a 2nd tab", "tabs": 2, "tabBarHidden": False},
            {"op": "key", "keys": "cmd+w"},
            {"op": "expect", "label": "hideSingleTabBar: hides live when closing back down to 1 tab", "tabs": 1, "tabBarHidden": True},
            {"op": "settings", "set": {"hideSingleTabBar": False}},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "hideSingleTabBar off: the bar shows again, live, with no tab-count change", "tabBarHidden": False},
        ],
        "filter": [
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "type", "text": "road"},
            {"op": "expect", "label": "typing filters", "visible": 1, "query": "road", "selected": ["260320-roadmap.pptx"]},
            {"op": "screenshot", "name": "05-filter"},
            {"op": "key", "keys": "backspace"},
            {"op": "expect", "label": "backspace edits the filter", "query": "roa"},
            {"op": "expect", "label": "the filter bar shows what was typed, above the list", "filterShows": "roa"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "escape clears it", "query": "", "visible": 8},
            {"op": "expect", "label": "the filter bar hides when the filter is empty", "filterShows": ""},
            {"op": "type", "text": "img"},
            {"op": "expect", "label": "fuzzy: 3 images", "visible": 3},
            {"op": "key", "keys": "escape"},
        ],
        "ops": [
            {"op": "navigate", "pane": 1, "path": B},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "expect", "label": "today's file menu has Open but no Convert to JPEG yet",
             "menuContains": ["Open", "Copy Path"], "menuExcludes": ["Convert to JPEG"]},
            {"op": "expect", "label": "file menu offers Cut/Copy/Paste", "menuContains": ["Cut", "Copy", "Paste"]},
            {"op": "select", "pane": 0, "names": []},
            {"op": "expect", "label": "empty-space menu offers New, Open Terminal Here (not Ghostty by name) and Paste",
             "menuContains": ["Paste"], "menuExcludes": ["Open Ghostty Here"]},
            # The empty-space Cut/Copy rows must be real no-ops: a right-click on empty space doesn't clear a
            # pane's existing selection (ListView.menu(for:)), so if they reused "cut"/"copy" they'd silently
            # act on whatever was still selected.
            {"op": "select", "pane": 0, "names": ["beta.md"]},
            {"op": "command", "id": "copyPath"},
            {"op": "expect", "label": "clipboard holds beta.md's path", "clipboard": A + "/beta.md"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "command", "id": "copyEmpty"},
            {"op": "expect", "label": "the empty-space Copy row is a no-op: clipboard and selection are untouched",
             "clipboard": A + "/beta.md", "selected": ["alpha.txt"]},
            {"op": "command", "id": "cutEmpty"},
            {"op": "expect", "label": "the empty-space Cut row is a no-op too: clipboard still untouched",
             "clipboard": A + "/beta.md", "selected": ["alpha.txt"]},
            {"op": "command", "id": "copy"},
            {"op": "expect", "label": "the real Copy (on the actual selection) still works",
             "clipboard": A + "/alpha.txt", "statusContains": "Copied 1 item"},
            {"op": "expect", "label": "no New in a file's menu: it's in the empty area's",
             "menuContains": ["Copy to B", "Move to B"],
             "menuExcludes": ["New", "New Folder", "New Text File", "Text File", "Copy to Other Pane", "Move to Other Pane"]},
            {"op": "contextPick", "pane": 0, "empty": True, "has": ["New", "Text File"], "label": "the empty area's menu keeps New"},
            {"op": "menu", "path": ["Edit", "Copy to B"], "enabled": True, "label": "Edit > Copy to B names the other pane's folder"},
            {"op": "menu", "path": ["Edit", "Move to B"], "enabled": True, "label": "Edit > Move to B too"},
            {"op": "command", "id": "singlePane"},
            {"op": "contextPick", "pane": 0, "has": ["Copy to Folder…", "Move to Folder…"], "label": "1 pane: Copy to Folder… (it asks which)"},
            {"op": "command", "id": "dualPane"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "f5"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "F5 copies to the other pane", "exists": [B + "/alpha.txt", A + "/alpha.txt"]},
            {"op": "expect", "label": "the copy shows a progress row above the status bar", "transferRows": 1},
            {"op": "wait", "ms": 5500},
            {"op": "expect", "label": "the finished row goes after 5 s (it offers Undo)", "transferRows": 0},
            {"op": "transferDemo", "name": "06-transfer-progress"},
            {"op": "select", "pane": 0, "names": ["beta.md"]},
            {"op": "key", "keys": "f6"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "F6 moves to the other pane", "exists": B + "/beta.md", "missing": A + "/beta.md"},
            {"op": "key", "keys": "cmd+z"},
            {"op": "expect", "label": "cmd+z undoes the move", "exists": A + "/beta.md", "missing": B + "/beta.md"},
            {"op": "key", "keys": "shift+cmd+z"},
            {"op": "expect", "label": "shift+cmd+z redoes it", "exists": B + "/beta.md"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "f5"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "copy onto an existing name keeps both", "exists": B + "/alpha 2.txt"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "cmd+backspace"},
            {"op": "expect", "label": "cmd+backspace moves to the Trash", "missing": A + "/alpha.txt"},
            {"op": "key", "keys": "cmd+z"},
            {"op": "expect", "label": "cmd+z puts it back", "exists": A + "/alpha.txt"},
            {"op": "touch", "path": A + "/gone.txt"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "noTrash", "folder": A, "confirm": False},
            {"op": "select", "pane": 0, "names": ["gone.txt"]},
            {"op": "key", "keys": "cmd+backspace"},
            {"op": "expect", "label": "a volume without a Trash asks first: Cancel keeps the file", "exists": A + "/gone.txt"},
            {"op": "noTrash", "folder": A, "confirm": True},
            {"op": "select", "pane": 0, "names": ["gone.txt"]},
            {"op": "key", "keys": "cmd+backspace"},
            {"op": "expect", "label": "and Delete deletes it for good", "missing": A + "/gone.txt",
             "statusContains": "Deleted 1 item for good"},
            {"op": "noTrash"},
            {"op": "key", "keys": "shift+cmd+n"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "shift+cmd+n makes a folder", "exists": A + "/untitled folder"},
            {"op": "select", "pane": 0, "names": ["sub"]},
            {"op": "command", "id": "expand"},
            {"op": "select", "pane": 0, "names": ["sub/inner.txt"]},
            {"op": "key", "keys": "shift+cmd+n"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "new folder goes next to the selected file", "exists": A + "/sub/untitled folder"},
            {"op": "command", "id": "collapseAll"},
            {"op": "select", "pane": 0, "names": ["sub"]},
            {"op": "key", "keys": "ctrl+cmd+c"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": "ctrl+cmd+c zips", "exists": A + "/sub.zip"},
            {"op": "select", "pane": 0, "names": ["sub.zip"]},
            {"op": "command", "id": "extract"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": "extract next to the zip", "exists": A + "/sub 2/deeper/deep.txt"},
            {"op": "select", "pane": 0, "names": ["sub.zip"]},
            {"op": "command", "id": "open"},
            {"op": "wait", "ms": 1500},
            {"op": "archive", "action": "wait"},
            {"op": "archive", "path": A + "/sub.zip", "inside": True, "label": "opening a zip browses it, read-only"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "command", "id": "duplicate"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "duplicate", "exists": A + "/alpha 2.txt"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "ctrl+cmd+m"},
            {"op": "wait", "ms": 1200},
            {"op": "expect", "label": "custom action ran from its key", "exists": A + "/alpha.txt.done"},
            {"op": "select", "pane": 0, "names": ["IMG01.png"]},
            {"op": "action", "name": "Back up", "wait": 3000},
            {"op": "expect", "label": "an external program ran with the path argument", "exists": A + "/IMG01.png.bak"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "ctrl+cmd+d"},
            {"op": "expect", "label": "ctrl+cmd+d adds to the drop stack", "stack": 1},
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "command", "id": "stackCopyHere"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "drop stack copied here", "exists": B + "/alpha 3.txt"},
            {"op": "command", "id": "stackClear"},
            {"op": "expect", "label": "stack cleared", "stack": 0},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["260320-roadmap.pptx"]},
            {"op": "edit", "action": "copy"},
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "edit", "action": "paste"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "Edit > Copy then Paste copies the file", "exists": [B + "/260320-roadmap.pptx", A + "/260320-roadmap.pptx"]},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["alpha 2.txt"]},
            {"op": "edit", "action": "cut"},
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "edit", "action": "paste"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "Edit > Cut then Paste moves the file", "exists": B + "/alpha 4.txt", "missing": A + "/alpha 2.txt"},
            {"op": "navigate", "pane": 0, "path": A + "/sub/deeper"},
            {"op": "crumb", "title": "A", "drop": [A + "/sub/deeper/deep.txt"]},
            {"op": "waitIdle"},
            {"op": "expect", "label": "a file dropped on a folder in the path moves there", "exists": A + "/deep.txt",
             "missing": A + "/sub/deeper/deep.txt"},
            {"op": "crumb", "title": "sub", "drop": [A + "/deep.txt"], "copy": True},
            {"op": "waitIdle"},
            {"op": "expect", "label": "a drop with option copies", "exists": [A + "/deep.txt", A + "/sub/deep.txt"]},
            {"op": "crumb", "title": "deeper", "drop": [A + "/sub"], "refused": True},
            {"op": "expect", "label": "a folder can't be dropped into its own subfolder", "exists": A + "/sub/deeper"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": []},
            {"op": "command", "id": "newWordDoc"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "New Word Document from the template", "exists": A + "/New Document.docx"},
            {"op": "command", "id": "newExcelDoc"},
            {"op": "key", "keys": "escape"},
            {"op": "expect", "label": "New Excel Spreadsheet from the template", "exists": A + "/New Spreadsheet.xlsx"},
            {"op": "select", "pane": 0, "names": ["IMG01.png"]},
            {"op": "expect", "label": "Convert to JPEG shows for an image", "menuContains": ["Convert to JPEG"]},
            {"op": "command", "id": "convertToJPEG"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "Convert to JPEG writes a .jpg next to the original", "exists": [A + "/IMG01.png", A + "/IMG01.jpg"]},
            {"op": "select", "pane": 0, "names": ["IMG01.png"]},
            {"op": "expect", "label": "Create PDF from Selection shows for an image", "menuContains": ["Create PDF from Selection"]},
            {"op": "command", "id": "createPDF"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "Create PDF writes a .pdf next to the image", "exists": A + "/IMG01.pdf"},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "expect", "label": "Convert to JPEG does not show for a text file", "menuExcludes": ["Convert to JPEG"]},
            {"op": "select", "pane": 0, "names": ["IMG02.png", "sub"]},
            {"op": "expect", "label": "an image + a folder together hides the image-only rows",
             "menuExcludes": ["Convert to JPEG", "Create PDF from Selection"]},
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "command", "id": "copy"},
            {"op": "select", "pane": 0, "names": ["sub"]},
            {"op": "command", "id": "pasteIntoFolder"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "pasting on a right-clicked folder pastes into it, not beside it",
             "exists": A + "/sub/alpha.txt"},
            # defaultConflictChoice: FILEE_QA_CONFLICT (autoConflict) is always set for the whole QA run
            # (qa.py launches every suite with it), so it's cleared here with the "autoConflict" op to
            # actually exercise the settings-driven fallback rather than trivially pass either way.
            {"op": "touch", "path": A + "/conflict-test.txt"},
            {"op": "touch", "path": B + "/conflict-test.txt"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["conflict-test.txt"]},
            {"op": "edit", "action": "copy"},
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "autoConflict", "set": None},
            {"op": "settings", "set": {"defaultConflictChoice": "keepBoth"}},
            {"op": "edit", "action": "paste"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "defaultConflictChoice keeps both with no alert, once FILEE_QA_CONFLICT is cleared",
             "exists": [B + "/conflict-test.txt", B + "/conflict-test 2.txt"]},
            # Review Focus: FILEE_QA_CONFLICT wins over a configured default conflict policy.
            {"op": "touch", "path": A + "/conflict-test2.txt"},
            {"op": "touch", "path": B + "/conflict-test2.txt"},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["conflict-test2.txt"]},
            {"op": "edit", "action": "copy"},
            {"op": "navigate", "pane": 0, "path": B},
            {"op": "autoConflict", "set": "keepBoth"},
            {"op": "settings", "set": {"defaultConflictChoice": "replace"}},
            {"op": "edit", "action": "paste"},
            {"op": "waitIdle"},
            {"op": "expect", "label": "FILEE_QA_CONFLICT (keepBoth) wins over a different defaultConflictChoice (replace)",
             "exists": [B + "/conflict-test2.txt", B + "/conflict-test2 2.txt"]},
            {"op": "screenshot", "name": "06-after-ops"},
        ],
        "rename": [
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "select", "pane": 0, "names": ["IMG01.png", "IMG02.png", "IMG03.png"]},
            {"op": "key", "keys": "cmd+r"},
            {"op": "wait", "ms": 400},
            {"op": "rename", "base": "YYMMDD-world-summit-ai"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "sequence rename with the capture date",
             "exists": [f"{A}/{YYMMDD}-world-summit-ai_01.png", f"{A}/{YYMMDD}-world-summit-ai_02.png", f"{A}/{YYMMDD}-world-summit-ai_03.png"],
             "missing": A + "/IMG01.png", "selectedCount": 3},
            {"op": "key", "keys": "cmd+z"},
            {"op": "expect", "label": "1 undo reverts the whole batch", "exists": [A + "/IMG01.png", A + "/IMG03.png"]},
            {"op": "select", "pane": 0, "names": ["beta.md"]},
            {"op": "key", "keys": "cmd+r"},
            {"op": "type", "text": "gamma"},
            {"op": "key", "keys": "enter"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "cmd+r inline rename keeps the extension", "exists": A + "/gamma.md", "missing": A + "/beta.md"},
            # A file arrives while a rename is open (crash of 13th October 2026): the rename stays open.
            {"op": "select", "pane": 0, "names": ["alpha.txt"]},
            {"op": "key", "keys": "cmd+r"},
            {"op": "type", "text": "omega"},
            {"op": "touch", "path": A + "/arrived.txt"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": "a file arriving during a rename keeps the rename open", "renaming": True, "exists": A + "/alpha.txt"},
            {"op": "key", "keys": "enter"},
            {"op": "wait", "ms": 500},
            {"op": "expect", "label": "then the rename and the new file both show", "renaming": False,
             "exists": [A + "/omega.txt", A + "/arrived.txt"], "missing": A + "/alpha.txt", "visible": 9},
            {"op": "select", "pane": 0, "names": ["gamma.md", "omega.txt"]},
            {"op": "command", "id": "prefixToday"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "Add Today's Date prefixes YYMMDD- without a sheet",
             "exists": [f"{A}/{YYMMDD}-gamma.md", f"{A}/{YYMMDD}-omega.txt"], "missing": A + "/gamma.md", "selectedCount": 2},
            {"op": "select", "pane": 0, "names": [f"{YYMMDD}-gamma.md", "arrived.txt"]},
            {"op": "command", "id": "prefixToday"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "a name that starts with a date keeps it",
             "exists": [f"{A}/{YYMMDD}-gamma.md", f"{A}/{YYMMDD}-arrived.txt"], "missing": f"{A}/{YYMMDD}-{YYMMDD}-gamma.md"},
            {"op": "key", "keys": "cmd+z"},
            {"op": "expect", "label": "1 undo takes the date off again", "exists": A + "/arrived.txt", "missing": f"{A}/{YYMMDD}-arrived.txt"},
            {"op": "touch", "path": A + "/Café Menu_Final.PDF"},
            {"op": "wait", "ms": 800},
            {"op": "select", "pane": 0, "names": ["Café Menu_Final.PDF", "arrived.txt"]},
            {"op": "command", "id": "slugifyNames"},
            {"op": "wait", "ms": 300},
            {"op": "expect", "label": "Slugify Names renames without a sheet, a slug stays as it is",
             "exists": [A + "/cafe-menu-final.PDF", A + "/arrived.txt"], "missing": A + "/Café Menu_Final.PDF", "selectedCount": 2},
            {"op": "key", "keys": "cmd+z"},
            {"op": "expect", "label": "1 undo puts the old name back", "exists": A + "/Café Menu_Final.PDF", "missing": A + "/cafe-menu-final.PDF"},
        ],
        "sizes": [
            # Size Browser (SPEC 3.5): the fixture base holds A, B (1.5 MB), big (10,000 empty files), pics, Branded.
            {"op": "navigate", "pane": 0, "path": str(Path(A).parent)},
            {"op": "key", "keys": "cmd+6"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": "cmd+6 opens the Size Browser, the walk ends, largest first",
             "view": "sizes", "sizeWalking": False, "sizeRows": ["B"]},
            {"op": "screenshot", "name": "08-sizes"},
            # The headings, in both panes (DJ, 24th December 2026): a click sorts, any edge drags to any width.
            {"op": "navigate", "pane": 1, "path": str(Path(A).parent)},
            {"op": "key", "keys": "cmd+6"},
            {"op": "wait", "ms": 1500},
            {"op": "expect", "label": "the second pane has its own Size Browser", "pane": 1, "activePane": 1, "view": "sizes",
             "sizeWalking": False, "sizeRows": ["B"]},
            {"op": "edgeAtDivider", "label": "the left pane's last column can be grabbed at the line between the panes"},
            # Through the window: from the pane's edge inwards, then 100 pt past it, where the headings scroll along. Then back.
            *[{"op": "columnDrag", "pane": p, "column": "items", "by": by, "window": window, "label": f"pane {p}: Files {by:+} pt{where}"}
              for p in (0, 1) for by, window, where in ((-40, True, " from the pane's edge"), (140, True, ", past the pane's edge"), (-100, False, ""))],
            *[s for p in (0, 1) for s in (
                {"op": "headerClick", "pane": p, "column": "name", "label": f"pane {p}: a click on Name"},
                {"op": "expect", "label": f"pane {p}: names from A", "pane": p, "sizeRows": ["A"], "sizeRowsEnd": ["zips"]},
                {"op": "headerClick", "pane": p, "column": "name", "label": f"pane {p}: another click on Name"},
                {"op": "expect", "label": f"pane {p}: turns the names round", "pane": p, "sizeRows": ["zips"], "sizeRowsEnd": ["A"]},
                {"op": "headerClick", "pane": p, "column": "items", "label": f"pane {p}: a click on Files"},
                {"op": "expect", "label": f"pane {p}: the most files first", "pane": p, "sizeRows": ["big"]},
                {"op": "headerClick", "pane": p, "column": "size", "label": f"pane {p}: a click on Size"},
                {"op": "expect", "label": f"pane {p}: largest first again", "pane": p, "sizeRows": ["B"]},
                {"op": "columnDrag", "pane": p, "column": "name", "by": 300, "label": f"pane {p}: Name 300 pt wider"},
                {"op": "columnDrag", "pane": p, "column": "name", "by": -400, "label": f"pane {p}: Name 400 pt narrower"},
                {"op": "columnDrag", "pane": p, "column": "bar", "by": 60, "label": f"pane {p}: Share 60 pt wider"},
                {"op": "columnDrag", "pane": p, "column": "size", "by": 40, "label": f"pane {p}: Size 40 pt wider"},
                {"op": "headerClick", "pane": p, "column": "percent", "label": f"pane {p}: a click on %"},
                {"op": "columnsKept", "pane": p, "label": f"pane {p}: sorting keeps the widths"},
                {"op": "headerClick", "pane": p, "column": "size", "label": f"pane {p}: Size again"})],
            {"op": "dragDivider", "fraction": 0.4},
            *[{"op": "columnsKept", "pane": p, "label": f"pane {p}: the divider keeps the widths"} for p in (0, 1)],
            {"op": "shots", "name": "08a-sizes-dragged"},
            {"op": "dragDivider", "fraction": 0.5},
            {"op": "navigate", "pane": 1, "path": B},
            {"op": "wait", "ms": 300},
            {"op": "columnsKept", "pane": 1, "kept": False, "label": "another folder fits the columns again"},
            {"op": "key", "keys": "cmd+5"},
            {"op": "key", "keys": "tab"},
            {"op": "expect", "label": "back in the first pane", "activePane": 0},
            {"op": "select", "pane": 0, "names": ["B"]},
            {"op": "key", "keys": "right"},
            {"op": "expect", "label": "right enters the folder without a new walk", "path": B, "view": "sizes",
             "sizeWalking": False, "sizeRows": ["sized.bin"]},
            {"op": "key", "keys": "left"},
            {"op": "expect", "label": "left goes back up and selects the folder it came from",
             "path": str(Path(A).parent), "selected": ["B"], "sizeWalking": False},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "wait", "ms": 800},
            {"op": "expect", "label": "the Size Browser stays for the tab; a folder inside the tree needs no walk", "view": "sizes",
             "sizeWalking": False},
            # FSEvents (SPEC 3.5): a 3 MB file lands in A from outside Filee. After 1 s of quiet A is read again and the
            # base's total follows, with no new walk: A now outweighs B.
            {"op": "navigate", "pane": 0, "path": str(Path(A).parent)},
            {"op": "waitSizeWalk", "label": "back at the base: no walk needed"},
            {"op": "touch", "path": A + "/grow.bin", "bytes": 3_000_000},
            {"op": "wait", "ms": 2000},
            {"op": "waitSizeWalk", "label": "the refresh after the change ends"},
            {"op": "expect", "label": "a change on disk updates the sizes without a new walk: A goes first",
             "sizeRows": ["A", "B"], "sizeWalking": False, "sizeRefreshesAtLeast": 1},
            {"op": "theme", "theme": "light"},
            {"op": "screenshot", "name": "08b-sizes-refreshed-light"},
            {"op": "theme", "theme": "dark"},
            {"op": "screenshot", "name": "08b-sizes-refreshed-dark"},
            # Skipped folders: A, listed in Settings > Tools and keys > "Also skip" (settings.json), stands in
            # for Desktop (a test can't touch the real one). The walk skips it and says so.
            {"op": "settings", "set": {"sizeSkipFolders": [A]}},
            {"op": "waitSizeWalk", "label": "the walk with A skipped ends"},
            {"op": "expect", "label": "a skipped folder has no size and is counted in the line above the rows",
             "sizeSkipped": 1, "sizeRows": ["B"], "sizeStatusContains": ["1 folder skipped"]},
            {"op": "theme", "theme": "light"},
            {"op": "screenshot", "name": "08c-sizes-skipped-light"},
            {"op": "theme", "theme": "dark"},
            {"op": "screenshot", "name": "08c-sizes-skipped-dark"},
            {"op": "theme", "theme": "light"},
            {"op": "select", "pane": 0, "names": ["A"]},
            {"op": "key", "keys": "right"},
            {"op": "wait", "ms": 300},
            {"op": "waitSizeWalk", "label": "entering the skipped folder walks it"},
            {"op": "expect", "label": "opening a skipped folder sizes it: the walk starts there", "path": A,
             "sizeSkipped": 0, "sizeRows": ["grow.bin"], "sizeStatusLacks": "skipped"},
            {"op": "settings", "set": {"sizeSkipFolders": []}},
            {"op": "waitSizeWalk", "label": "the skip list is cleared"},
            # The Size Browser's settings, in Settings > Tools and keys.
            {"op": "settings", "set": {"sizeSkipFolders": ["~/Library/Developer"]}},
            {"op": "settingsShots", "pane": "tools/sizeSkipFolders", "name": "08d-settings-size-browser"},
            {"op": "settings", "set": {"sizeSkipFolders": []}},
            {"op": "key", "keys": "cmd+5"},
            {"op": "expect", "label": "cmd+5 goes back to the list", "view": "list"},
        ],
        "budgets": [
            # Reduce transparency off, whatever the Mac says: GitHub's virtual Macs draw no glass otherwise.
            {"op": "glass", "on": True, "reduceTransparency": False, "isGlass": True, "label": "with the glass sidebar on, as a person has it"},
            {"op": "navigate", "pane": 0, "path": big},
            {"op": "measure", "pane": 0, "query": "fl9"},
            {"op": "expect", "label": "10,000 files listed", "visible": 10000},
            {"op": "screenshot", "name": "07-big"},
            # Rows that scroll away are given back: each stayed alive once, 7 MB for every 600 (glass: 25 MB).
            {"op": "select", "pane": 0, "names": ["file-00000.txt", "file-00001.txt", "file-00002.txt"]},
            *[{"op": "scrollRows", "pane": 0, "notches": 200, "label": f"200 notches of the wheel down and up, round {n}: no old rows kept, none mixed up"} for n in (1, 2, 3)],
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "wait", "ms": 3000},
            {"op": "expect", "label": "memory under 125 MB after scrolling 10,000 files", "memoryBelowMB": 125},
            {"op": "key", "keys": "cmd+t"},
            {"op": "key", "keys": "cmd+t"},
            {"op": "key", "keys": "tab"},
            {"op": "key", "keys": "cmd+t"},
            {"op": "wait", "ms": 3000},  # idle: the app's own memory relief runs 2 s after a folder change (as in worst)
            {"op": "measure", "pane": 0},
            # 125, not 120 (DJ, 15th December 2026): the command bar and preview put this at 119-123 MB right after the
            # 10,000-file folder (main: 116-118), and the same build moves about 4 MB from hour to hour (freed malloc memory).
            {"op": "expect", "label": "memory under 125 MB with 2 panes and 5 tabs", "memoryBelowMB": 125},
            {"op": "settingsTimes", "rounds": 3, "label": "how long Settings takes with nothing made ahead"},
            {"op": "settingsTimes", "rounds": 3, "warm": True, "keepFor": 60, "label": "how long Settings takes to open again and to change section, as in the app"},
            # Settings costs memory only while it's open: every page visited, then closed, over and over.
            {"op": "settingsMemory", "rounds": 3, "keepsMB": 4, "label": "closing Settings gives its memory back"},
        ],
        "ux": ux_suite(fx),
        "search": search_suite(fx),
        "settings": settings_suite(fx),
        "colours": colours_suite(fx),
        "panes": panes_suite(fx),
        "zip": zip_suite(fx),
        "icons": icons_suite(fx),
        "topbar": topbar_suite(fx),
        "actions": actions_suite(fx),
        "menus": menus_suite(fx),
        "macos27": macos27_suite(fx),
        "macos27-fallback": macos27_suite(fx, fallback=True),
        "navigation": navigation_suite(fx),
        "info": info_suite(fx),
        "duplicates": duplicates_suite(fx),
        "select": select_suite(fx),
        "groups": groups_suite(fx),
        "rows": rows_suite(fx),
        "compare": compare_suite(fx),
        "ticks": ticks_suite(fx),
        "sorts": sorts_suite(fx),
        "recovery": recovery_suite(fx),
        "verify": verify_suite(fx),
        "clash": clash_suite(fx),
        "queue": queue_suite(fx),
        "progress": progress_suite(fx),
        "spine": spine_suite(fx),
        "menubar": menubar_suite(fx),
        "quick": quick_suite(fx),
        "access": access_suite(fx),
        "slow": slow_suite(fx),
        "cloud": cloud_suite(fx),
        "workspaces": workspaces_suite(fx),
        "undo": undo_suite(fx),
        "design": design_suite(fx),
        "panels": panels_suite(fx),
        "glass": glass_suite(fx),
        "textsize": textsize_suite(fx),
        "a11y": a11y_suite(fx),
        "tabs": tabs_suite(fx),
        "palette": palette_suite(fx),
        "pathbar": pathbar_suite(fx),
        "preview": preview_suite(fx),
        "menuicons": menuicons_suite(fx),
        "shortcuts": shortcuts_suite(fx),
        "customactions": customactions_suite(fx),
        "customactions-readonly": customactions_readonly_suite(fx),
        "details": details_suite(fx),
        "newfiles": newfiles_suite(fx),
        "hide": hide_suite(fx),
        "arrivals": arrivals_suite(fx),
        "leftovers": leftovers_suite(fx),
    }


def arrivals_suite(fx: dict) -> list:
    """Item 31: new arrivals glow once across views, ignore renames and New Folder, and offer Undo while still next."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    many = Path(A).parent / "ManySrc"
    manyDst = Path(A).parent / "ManyDst"
    otherDst = Path(A).parent / "OtherDst"
    outside = Path(A).parent / "Outside"
    for d in (many, manyDst, otherDst, outside):
        d.mkdir(parents=True, exist_ok=True)
    for i in range(3000):
        (many / f"m-{i:04d}.txt").write_text("x", encoding="utf-8")
    (outside / "move-me.txt").write_text("moved", encoding="utf-8")
    (outside / "later.txt").write_text("later", encoding="utf-8")
    (outside / "thumb.png").write_bytes(png_bytes(64, 48, (47, 138, 58)))
    for theme in ("light", "dark"):
        (outside / f"shot-plain-{theme}.txt").write_text("plain", encoding="utf-8")
        (outside / f"shot-selected-{theme}.txt").write_text("selected", encoding="utf-8")
        (outside / f"shot-thumb-{theme}.png").write_bytes(png_bytes(64, 48, (11, 107, 203)))
    for name in ("slow-1.txt", "slow-2.txt", "hidden-pane.txt", "return.txt"):
        (outside / name).write_text(name, encoding="utf-8")
    nested = Path(A).parent / "Nested"
    (nested / "Nest").mkdir(parents=True, exist_ok=True)
    (nested / "Nest" / "there.txt").write_text("there before", encoding="utf-8")
    M, MD, OD, O, NP = str(many), str(manyDst), str(otherDst), str(outside), str(nested)
    many_files = [str(many / f"m-{i:04d}.txt") for i in range(3000)]
    # The job is over, and the folder it went to is listed again.
    landed = [{"op": "waitTransfers"}, {"op": "wait", "ms": 300}]
    return [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "arrivals", "action": "resetCounts"},

        # Copy glows in the other pane, once; sort, reload and zoom never restart it; gone after 2.2 s.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "copy glows in the other pane",
         "glowing": ["alpha.txt"], "glowStarts": {"alpha.txt": 1},
         "rowVoiceOver": {"alpha.txt": "just arrived"}},
        {"op": "arrivals", "action": "activate", "pane": 1},
        {"op": "command", "id": "sort", "args": "size"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "key", "keys": "cmd+="},
        {"op": "expect", "pane": 1, "label": "sort, reload and zoom keep the same single glow",
         "glowing": ["alpha.txt"], "glowStarts": {"alpha.txt": 1}},
        {"op": "key", "keys": "cmd+0"},
        {"op": "arrivals", "action": "activate", "pane": 0},
        {"op": "wait", "ms": 2200},
        {"op": "expect", "pane": 1, "label": "glow is gone after 2.2 s",
         "glowing": [], "glowStarts": {"alpha.txt": 1}},

        # Pointer on arrived row shows Undo; click undoes the copy.
        {"op": "pointer", "pane": 1, "name": "alpha.txt"},
        {"op": "expect", "pane": 1, "label": "Undo button appears on hovered arrived row", "undoOnRow": "alpha.txt"},
        {"op": "arrivals", "pane": 1, "action": "rowUndo", "name": "alpha.txt", "label": "clicking row Undo reverts copy"},
        {"op": "expect", "pane": 1, "label": "copy removed and Undo button gone", "missing": B + "/alpha.txt", "undoOnRow": ""},

        # A newer copy takes the older one's Undo away; right-click shows Undo This Copy first with separator.
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": B},
        *landed,
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/beta.md"], "into": B},
        *landed,
        {"op": "pointer", "pane": 1, "name": "alpha.txt"},
        {"op": "expect", "pane": 1, "label": "newer copy removes Undo from older copy's row", "undoOnRow": ""},
        {"op": "pointer", "pane": 1, "name": "beta.md"},
        {"op": "expect", "pane": 1, "label": "Undo shows on the newer copy's row", "undoOnRow": "beta.md"},
        {"op": "select", "pane": 1, "names": ["beta.md"]},
        {"op": "arrivals", "pane": 1, "action": "contextUndo", "firstTitle": "Undo This Copy",
         "separatorAfterFirst": True, "hasIcon": True, "pick": True, "label": "right-click Undo This Copy reverts it"},
        # alpha.txt's copy is the next Undo again, so its row may offer it: only the file is checked.
        {"op": "expect", "pane": 1, "label": "beta.md is gone", "missing": B + "/beta.md"},

        # A move glows and offers Undo This Move in right-click.
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "move", "paths": [O + "/move-me.txt"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "moved file glows", "glowing": ["move-me.txt"], "glowStarts": {"move-me.txt": 1}},
        {"op": "select", "pane": 1, "names": ["move-me.txt"]},
        {"op": "arrivals", "pane": 1, "action": "contextUndo", "firstTitle": "Undo This Move",
         "separatorAfterFirst": True, "hasIcon": True, "pick": False, "label": "right-click Undo This Move shows"},

        # Leaving the folder and coming back: a fresh copy, so the 2 s are enough on a slow Mac too.
        {"op": "startTransfer", "mode": "copy", "paths": [O + "/return.txt"], "into": B},
        *landed,
        {"op": "navigate", "pane": 1, "path": OD},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "expect", "pane": 1, "label": "leaving and returning within 2 s keeps going",
         "glowStarts": {"return.txt": 1}, "glowingToo": ["return.txt"]},

        # External write glows; external rename does not; partial download waits until renamed to final name.
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "arrivals", "action": "writeFile", "path": B + "/external.txt", "text": "hello"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "expect", "pane": 1, "label": "file written outside Filee glows", "glowing": ["external.txt"]},
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "renameFile", "from": B + "/external.txt", "to": B + "/renamed.txt"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "expect", "pane": 1, "label": "rename outside Filee does not glow", "glowing": []},
        {"op": "arrivals", "action": "writeFile", "path": B + "/archive.crdownload", "text": "part"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "expect", "pane": 1, "label": "partial download does not glow", "glowing": []},
        {"op": "arrivals", "action": "renameFile", "from": B + "/archive.crdownload", "to": B + "/archive.zip"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "expect", "pane": 1, "label": "completed download glows once renamed to final name", "glowing": ["archive.zip"]},

        # Another app's file glows while Filee copies into the same folder; the copy's own file waits for its end.
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [O + "/slow-1.txt", O + "/slow-2.txt"], "into": B, "pauseMs": 4000},
        {"op": "arrivals", "action": "writeFile", "path": B + "/meanwhile.txt", "text": "hello"},
        {"op": "wait", "ms": 4600},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "wait", "ms": 200},
        {"op": "expect", "pane": 1, "label": "another app's file glows during a copy, the copy's own file not yet",
         "exists": B + "/slow-1.txt", "glowStarts": {"meanwhile.txt": 1, "slow-1.txt": 0}},
        *landed,
        {"op": "expect", "pane": 1, "label": "the copy's files glow once it ends",
         "glowStarts": {"meanwhile.txt": 1, "slow-1.txt": 1, "slow-2.txt": 1}},

        # A pane hidden by Single Pane keeps the glow for when it shows again.
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "activate", "pane": 0},
        {"op": "command", "id": "singlePane"},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [O + "/hidden-pane.txt"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "nothing glows in a hidden pane", "glowing": [], "glowStarts": {"hidden-pane.txt": 0}},
        {"op": "command", "id": "dualPane"},
        {"op": "wait", "ms": 200},
        {"op": "expect", "pane": 1, "label": "the pane shows again and its file glows",
         "glowing": ["hidden-pane.txt"], "glowStarts": {"hidden-pane.txt": 1}},

        # Inside a folder opened in place, and in a deeper column.
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "activate", "pane": 1},
        {"op": "navigate", "pane": 1, "path": NP},
        {"op": "select", "pane": 1, "names": ["Nest"]},
        {"op": "command", "id": "expand"},
        {"op": "wait", "ms": 300},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "arrivals", "action": "writeFile", "path": NP + "/Nest/in-list.txt", "text": "hello"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "wait", "ms": 200},
        {"op": "expect", "pane": 1, "label": "an outside file glows in a folder opened in place",
         "glowing": ["in-list.txt"], "glowStarts": {"in-list.txt": 1, "there.txt": 0}},
        {"op": "wait", "ms": 2200},
        {"op": "command", "id": "viewColumns"},
        {"op": "wait", "ms": 300},
        {"op": "select", "pane": 1, "names": ["Nest"]},
        {"op": "wait", "ms": 300},
        {"op": "arrivals", "action": "writeFile", "path": NP + "/Nest/in-column.txt", "text": "hello"},
        {"op": "arrivals", "pane": 1, "action": "reload"},
        {"op": "wait", "ms": 200},
        {"op": "expect", "pane": 1, "label": "an outside file glows in a deeper column",
         "glowing": ["in-column.txt"], "glowStarts": {"in-column.txt": 1, "in-list.txt": 1, "there.txt": 0}},
        {"op": "command", "id": "viewList"},
        {"op": "navigate", "pane": 1, "path": B},

        # New Folder never glows.
        {"op": "wait", "ms": 2200},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "arrivals", "action": "activate", "pane": 0},
        {"op": "command", "id": "newFolder"},
        {"op": "key", "keys": "escape"},
        {"op": "arrivals", "pane": 0, "action": "reload"},
        {"op": "expect", "pane": 0, "label": "New Folder does not glow", "glowing": []},

        # Copy into a folder not on screen glows when opened.
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [O + "/later.txt"], "into": OD},
        *landed,
        {"op": "navigate", "pane": 1, "path": OD},
        {"op": "expect", "pane": 1, "label": "unseen arrival glows when opened",
         "glowing": ["later.txt"], "glowStarts": {"later.txt": 1}},

        # 3,000 files copied: only rows on screen start glowing.
        {"op": "navigate", "pane": 1, "path": MD},
        {"op": "wait", "ms": 300},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": many_files, "into": MD},
        {"op": "waitTransfers", "ms": 60000},
        {"op": "wait", "ms": 300},
        {"op": "expect", "pane": 1, "label": "only visible rows start glowing out of 3,000", "glowStartsAtMost": 120},

        # Columns and Thumbnails views glow.
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "arrivals", "action": "activate", "pane": 1},
        {"op": "command", "id": "viewColumns"},
        {"op": "wait", "ms": 300},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG01.png"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "Columns view glows", "glowing": ["IMG01.png"]},
        {"op": "command", "id": "viewThumbnails"},
        {"op": "wait", "ms": 300},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [O + "/thumb.png"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "Thumbnails view glows", "glowing": ["thumb.png"]},
        {"op": "command", "id": "viewList"},

        # Reduce Motion: still tint for 2 s. The wait lets thumb.png's moving glow end first.
        {"op": "wait", "ms": 2200},
        {"op": "reduceMotion", "value": True},
        {"op": "arrivals", "action": "resetCounts"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png"], "into": B},
        *landed,
        {"op": "expect", "pane": 1, "label": "Reduce Motion uses still glow", "glowing": ["IMG02.png"], "glowStill": True},
        {"op": "reduceMotion"},

        # windowShot, because a glow lives in an animation and the other pictures draw the window without its animations.
        # Fresh copy per picture in light and dark so theme switches never outlast the 2 s glow.
        *[s for theme in ("light", "dark") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "navigate", "pane": 1, "path": B},
            {"op": "navigate", "pane": 0, "path": A},
            {"op": "arrivals", "action": "activate", "pane": 0},
            {"op": "startTransfer", "mode": "copy", "paths": [f"{O}/shot-plain-{theme}.txt"], "into": B},
            *landed,
            {"op": "expect", "pane": 1, "label": f"a plain row's glow fills the row, {theme}",
             "glowing": [f"shot-plain-{theme}.txt"], "glowRingInside": []},
            {"op": "windowShot", "name": f"arrivals-plain-other-pane-{theme}"},
            {"op": "arrivals", "action": "activate", "pane": 1},
            {"op": "startTransfer", "mode": "copy", "paths": [f"{O}/shot-selected-{theme}.txt"], "into": B},
            *landed,
            {"op": "select", "pane": 1, "names": [f"shot-selected-{theme}.txt"]},
            {"op": "expect", "pane": 1, "label": f"the glow's ring is inside the selected row's colour, {theme}",
             "glowRingInside": [f"shot-selected-{theme}.txt"]},
            {"op": "pointer", "pane": 1, "name": f"shot-selected-{theme}.txt"},
            {"op": "expect", "pane": 1, "label": f"the Undo button is clear of the glow's ring, {theme}",
             "undoOnRow": f"shot-selected-{theme}.txt", "undoClearOfRing": True},
            {"op": "windowShot", "name": f"arrivals-selected-undo-{theme}"},
            {"op": "pointer", "pane": 1},
            {"op": "command", "id": "viewThumbnails"},
            {"op": "startTransfer", "mode": "copy", "paths": [f"{O}/shot-thumb-{theme}.png"], "into": B},
            *landed,
            {"op": "windowShot", "name": f"arrivals-thumb-{theme}"},
            {"op": "command", "id": "viewList"},
        )],
    ]


def customactions_suite(fx: dict) -> list:
    """Custom actions editor (item 41, issue #95): Settings > Files and menus list, ActionSheet live checks and fixes,
    key recording, comments/unknown members kept, disk conflicts, invalid files, ⌘⌫ safety, and Light/Dark shots."""
    A = fx["A"]
    if not A:
        return []
    comment = "// keep this actions comment"
    seeded = (
        f"{comment}\n[\n"
        '  {\n'
        '    "name": "Mark done",\n'
        '    "command": ["/usr/bin/touch", "{path}.done"],\n'
        '    "extensions": ["txt", "md"],\n'
        '    "key": "ctrl+cmd+m",\n'
        '    "extraMeta": "keep me"\n'
        '  },\n'
        '  {\n'
        '    "name": "Back up",\n'
        '    "command": ["/bin/cp", "{path}", "{path}.bak"],\n'
        '    "extensions": ["png", "jpg"]\n'
        '  }\n'
        ']\n'
    )
    bad_json = '[\n  {\n    "name": "Broken"\n  }\n]\n'
    return [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "actionRead", "write": seeded},
        {"op": "settingsShow", "pane": "files/actionsFile"},
        {"op": "actionRead", "names": ["Mark done", "Back up"], "label": "list light shot", "screenshot": "customactions-list-light"},
        {"op": "theme", "theme": "dark", "quiet": True},
        {"op": "actionRead", "label": "list dark shot", "screenshot": "customactions-list-dark"},
        {"op": "theme", "theme": "light", "quiet": True},
        # 1. Create a new action using controls only, save, run from right-click menu and by its key.
        {"op": "actionOpen", "label": "open new action sheet"},
        {"op": "actionSet", "field": "name", "value": "Stamp"},
        {"op": "actionSet", "field": "command", "value": "/usr/bin/touch "},
        {"op": "actionSet", "field": "insert", "value": "{path}"},
        {"op": "actionSet", "field": "command", "value": "/usr/bin/touch {path}.stamp"},
        {"op": "actionSet", "field": "appliesTo", "value": "types"},
        {"op": "actionSet", "field": "types", "value": "txt, .MD"},
        {"op": "actionKey", "start": True, "keys": "ctrl+cmd+y", "key": "ctrl+cmd+y", "recording": False},
        {"op": "actionRead", "label": "sheet light shot", "saveEnabled": True, "previewContains": "/usr/bin/touch",
         "screenshot": "customactions-sheet-light", "target": "sheet"},
        {"op": "theme", "theme": "dark", "quiet": True},
        {"op": "actionRead", "label": "sheet dark shot", "screenshot": "customactions-sheet-dark", "target": "sheet"},
        {"op": "actionRead", "label": "sheet minimum size dark", "size": [520, 420],
         "screenshot": "customactions-sheet-min-dark", "target": "sheet"},
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "actionRead", "label": "sheet minimum size light", "size": [520, 420],
         "screenshot": "customactions-sheet-min-light", "target": "sheet"},
        {"op": "actionSave", "label": "save new action"},
        {"op": "actionRead", "names": ["Mark done", "Back up", "Stamp"], "label": "a new action is in the list, comments and unknown fields kept", "statusContains": "Added “Stamp”",
         "textContains": [comment, '"extraMeta": "keep me"', '"ctrl+cmd+y"']},
        # Types decide where it shows; Custom Actions… appears when at least 1 fits.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "contextPick", "pane": 0, "has": ["Stamp", "Custom Actions…"], "pick": "Stamp",
         "label": "run Stamp from right-click menu"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "Stamp ran from menu", "exists": A + "/alpha.txt.stamp"},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "expect", "label": "Stamp hidden for png", "menuContains": ["Back up", "Custom Actions…"],
         "menuExcludes": ["Stamp"]},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "key", "keys": "ctrl+cmd+y"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "Stamp ran from its key", "exists": A + "/beta.md.stamp"},
        # 2. Rename and change command keep hand-written comment and unknown member.
        {"op": "actionOpen", "name": "Mark done"},
        {"op": "actionSet", "field": "name", "value": "Mark finished"},
        {"op": "actionSet", "field": "command", "value": "/usr/bin/touch {path}.fin"},
        {"op": "actionSave"},
        {"op": "actionRead", "textContains": [comment, '"extraMeta": "keep me"', '"Mark finished"', '{path}.fin'],
         "label": "an edit changes only its own fields", "textLacks": ['"Mark done"']},
        # 3. Live checks and fixes: double name, open quote, missing program, bare program fix, pipe fix, reserved key, command clash.
        {"op": "actionOpen"},
        {"op": "actionSet", "field": "name", "value": "Back up"},
        {"op": "actionRead", "saveEnabled": False, "findingError": "Another action has this name", "label": "a name already taken blocks Save"},
        {"op": "actionSet", "field": "name", "value": "Check test"},
        {"op": "actionSet", "field": "command", "value": '/bin/echo "oops'},
        {"op": "actionRead", "saveEnabled": False, "findingError": "quote", "label": "an open quote blocks Save"},
        {"op": "actionSet", "field": "command", "value": "/no/such/program {path}"},
        {"op": "actionRead", "saveEnabled": True, "findingWarning": "not found", "label": "a missing program is a warning"},
        {"op": "actionSet", "field": "command", "value": "echo {path}"},
        {"op": "actionRead", "saveEnabled": False, "findingFix": "Use /bin/echo", "label": "a bare program offers its full path"},
        {"op": "actionFix", "title": "Use /bin/echo", "label": "fix bare program"},
        {"op": "actionRead", "saveEnabled": True},
        {"op": "actionSet", "field": "command", "value": "/bin/echo {path} | /usr/bin/wc"},
        {"op": "actionRead", "findingWarning": "only works through the shell", "findingFix": "Turn Shell on", "label": "a pipe offers the shell"},
        {"op": "actionFix", "title": "Turn Shell on", "label": "fix shell warning"},
        {"op": "actionSet", "field": "shell", "value": True},
        {"op": "actionKey", "start": True, "keys": "cmd+d"},
        {"op": "actionRead", "saveEnabled": False, "findingError": "Edit > Copy", "label": "⌘D is refused"},
        {"op": "actionKey", "start": True, "keys": "cmd+r"},
        {"op": "actionRead", "saveEnabled": True, "findingWarning": "runs instead", "label": "a command's key is a warning"},
        # ⌘⌫ inside the sheet leaves the selected file behind alone.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "actionKey", "keys": "cmd+backspace", "menuBlocked": [["File", "Move to Trash"]]},
        {"op": "expect", "label": "⌘⌫ in sheet keeps alpha.txt", "exists": A + "/alpha.txt"},
        # Edit Action… in Keyboard Shortcuts, and the command: both lead here.
        {"op": "actionCancel"},
        {"op": "actionOpen", "name": "Mark finished", "via": "shortcuts", "label": "Edit Action… from Keyboard Shortcuts"},
        {"op": "actionRead", "open": True, "saveEnabled": True},
        {"op": "actionCancel"},
        {"op": "command", "id": "customActions"},
        {"op": "actionRead", "open": False, "addEnabled": True},
        {"op": "actionOpen"},
        # 4. File changed on disk while the sheet is open.
        {"op": "actionCancel"},
        {"op": "actionOpen", "name": "Back up"},
        {"op": "actionSet", "field": "name", "value": "Back up 2"},
        # Closing Settings drops its window: an action half made keeps it open.
        {"op": "actionKey", "close": True, "settingsOpen": True, "label": "Settings can't close over an unfinished action"},
        {"op": "actionKey", "keys": "cmd+w", "settingsOpen": True, "label": "nor by ⌘W"},
        {"op": "actionRead", "open": True, "saveEnabled": True, "previewContains": "/bin/cp", "label": "the unfinished action is still there"},
        {"op": "actionRead", "write": seeded.replace('"Back up"', '"Back up disk"')},
        {"op": "actionSave", "expectOpen": True, "errorContains": "changed in actions.json", "label": "a change on disk meanwhile is not written over"},
        {"op": "actionCancel"},
        # A new action whose name came into the file meanwhile: 2 with 1 name would run the wrong one.
        {"op": "actionRead", "write": seeded},
        {"op": "actionOpen"},
        {"op": "actionSet", "field": "name", "value": "Late"},
        {"op": "actionSet", "field": "command", "value": "/bin/echo {path}"},
        {"op": "actionRead", "write": seeded.replace('"Back up"', '"Late"')},
        {"op": "actionSave", "expectOpen": True, "errorContains": "has this name now", "label": "a name added on disk meanwhile is refused"},
        # Cancel right after Save: nothing is saved behind it.
        {"op": "actionSet", "field": "name", "value": "Too late"},
        {"op": "actionCancel", "saveFirst": True},
        {"op": "actionRead", "names": ["Mark done", "Late"], "textLacks": ["Too late"], "label": "Cancel right after Save saves nothing"},
        # ⌘⌫ in Settings (no sheet) also leaves the selected file behind alone.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "actionKey", "keys": "cmd+backspace", "menuBlocked": [["File", "Move to Trash"]]},
        {"op": "expect", "label": "⌘⌫ in Settings keeps alpha.txt", "exists": A + "/alpha.txt"},
        # 5. Remove and Undo.
        {"op": "actionRead", "write": seeded},
        {"op": "actionRemove", "name": "Back up", "statusContains": "Removed “Back up”", "canUndo": True},
        {"op": "actionRead", "names": ["Mark done"], "canUndo": True},
        # Closed and opened again soon: the same window (the app keeps it 60 s). Later: a new one. Undo is there in both.
        {"op": "settingsReopen", "keepFor": 30, "after": 0.3, "dropped": False, "label": "Settings opened again soon is the same window"},
        {"op": "actionRead", "names": ["Mark done"], "canUndo": True, "label": "Undo is still there in the same window"},
        {"op": "actionKey", "close": True, "settingsOpen": False},
        {"op": "wait", "ms": 300},
        {"op": "settingsShow", "pane": "files/actionsFile"},
        {"op": "actionRead", "names": ["Mark done"], "canUndo": True, "label": "Undo is still there after Settings closed and opened"},
        {"op": "actionUndo", "label": "Undo restores Back up"},
        {"op": "actionRead", "names": ["Mark done", "Back up"], "canUndo": False},
        # 6. File with a mistake stays byte for byte the same; + and Edit… disabled.
        {"op": "actionRead", "write": bad_json, "count": 0, "addEnabled": False, "editEnabled": False,
         "statusContains": "has no command", "textEquals": bad_json, "label": "a file with a mistake shows it and stays as it is"},
        # ⌘W closes Settings, not a tab of the window behind it.
        {"op": "actionKey", "keys": "cmd+w", "handled": True, "settingsOpen": False, "label": "⌘W closes Settings"},
        {"op": "actionRead", "write": seeded},
        {"op": "settingsShow", "pane": "files/actionsFile"},
        {"op": "actionRead", "count": 2, "label": "opened again, the list is as the file is now"},
    ]


def customactions_readonly_suite(fx: dict) -> list:
    """Custom actions editor under FILEE_READONLY=1: refuses Save and Remove without changing actions.json."""
    A = fx["A"]
    if not A:
        return []
    seeded = '[\n  { "name": "Mark done", "command": ["/usr/bin/touch", "{path}.done"] }\n]\n'
    return [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "actionRead", "write": seeded},
        {"op": "actionOpen", "name": "Mark done"},
        {"op": "actionSet", "field": "name", "value": "Renamed"},
        {"op": "actionSave", "expectOpen": True, "errorContains": "Read-only", "label": "read-only refuses Save"},
        {"op": "actionCancel"},
        {"op": "actionRemove", "name": "Mark done", "expectOk": True, "statusContains": "Read-only", "label": "read-only refuses Remove"},
        {"op": "actionRead", "textEquals": seeded, "label": "read-only leaves the file as it is"},
    ]


def shortcuts_suite(fx: dict) -> list:
    """Keyboard Shortcuts window (Help > Keyboard Shortcuts, ⌘/): search, record, clash confirmation, remove,
    back to default, Undo, Restore Defaults, comments kept, disk reload, and Light/Dark screenshots."""
    A, B = fx["A"], fx["B"]
    comment = "// keep this hand-written comment"
    move_to_trash, copy_to_other = ["File", "Move to Trash"], ["Edit", "Copy to"]
    no_undo = '[\n  { "key": "cmd+z", "command": "-undo" }\n]\n'
    trash_on_free_key = '[\n  { "key": "alt+cmd+y", "command": "trash" }\n]\n'
    # ⌃⌘M is the custom action "Mark done" in actions.json: it wins over a command there.
    shadowed = '[\n  { "key": "cmd+r", "command": "-rename" },\n  { "key": "ctrl+cmd+m", "command": "rename" }\n]\n'
    detailed = ('[\n  {\n    // why this key\n    "key": "alt+cmd+y",\n    "command": "go",\n'
                '    "args": { "path": "~/Work", "note": "mine" },\n    "when": "always"\n  }\n]\n')
    seeded = f"{comment}\n[\n]\n"
    disk_edit = "// disk comment\n[\n  { \"key\": \"alt+cmd+z\", \"command\": \"reload\" }\n]\n"
    return [
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "shortcutsFile", "write": seeded, "contains": [comment]},
        {"op": "key", "keys": "cmd+/"},
        {"op": "wait", "ms": 200},
        {"op": "shortcutsList", "label": "cmd+/ opens Keyboard Shortcuts", "visible": True, "countAtLeast": 50},
        {"op": "shortcutsClose", "label": "closes cleanly"},
        {"op": "menu", "path": ["Help", "Keyboard Shortcuts"], "enabled": True, "press": True,
         "label": "Help > Keyboard Shortcuts… opens it"},
        {"op": "shortcutsList", "label": "search by title", "visible": True, "text": "rename", "first": "Rename…",
         "id": "rename", "keys": ["⌘R"]},
        {"op": "shortcutsList", "label": "search by key symbol", "text": "⌘R", "countAtLeast": 1,
         "id": "rename", "keys": ["⌘R"]},
        {"op": "shortcutsList", "label": "search by key text", "text": "cmd+r", "countAtLeast": 3,
         "id": "rename", "keys": ["⌘R"]},
        {"op": "shortcutsList", "label": "clear search shows all rows", "text": "", "countAtLeast": 50},
        {"op": "shortcutsRecord", "label": "a click on Rename's key, then a free key (alt+cmd+k)", "id": "rename", "index": 0, "click": True,
         "keys": "alt+cmd+k", "recording": False, "statusContains": "Rename… is now ⌥⌘K"},
        {"op": "shortcutsList", "label": "Rename row shows new key and File menu updated", "id": "rename", "keys": ["⌥⌘K"],
         "menuPath": ["File", "Rename…"], "menuKey": "alt+cmd+k", "screenshot": "shortcuts-changed"},
        {"op": "shortcutsRecord", "label": "Move to Trash on another key", "id": "trash", "index": 0, "click": True,
         "keys": "ctrl+cmd+y", "recording": False, "statusContains": "⌃⌘Y"},
        {"op": "expect", "label": "the Trash button's tooltip follows", "barTips": {"trash": "(⌃⌘Y)"}},
        {"op": "shortcutsUndo", "label": "Undo gives Trash its key back"},
        {"op": "expect", "label": "and its tooltip", "barTips": {"trash": "(⌘⌫)"}},
        {"op": "shortcutsFile", "label": "hand-written comment preserved", "contains": [comment, "alt+cmd+k"]},
        {"op": "shortcutsClose"},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "key", "keys": "cmd+r"},
        {"op": "expect", "label": "old key cmd+r no longer renames", "renaming": False},
        {"op": "key", "keys": "alt+cmd+k"},
        {"op": "expect", "label": "new key alt+cmd+k opens inline rename", "renaming": True},
        {"op": "key", "keys": "escape"},
        {"op": "shortcutsOpen"},
        {"op": "shortcutsRecord", "label": "⌘D is refused and keeps recording", "id": "rename", "index": 0,
         "keys": "cmd+d", "recording": True, "statusContains": "Edit > Copy"},
        {"op": "shortcutsRecord", "label": "⌘F is refused and keeps recording", "keys": "cmd+f",
         "recording": True, "statusContains": "Edit > Paste"},
        {"op": "shortcutsRecord", "label": "⌘J is refused: it starts the jumps", "keys": "cmd+j", "recording": True,
         "statusContains": "starts ⌘J"},
        {"op": "shortcutsRecord", "label": "a plain letter is refused", "keys": "e", "recording": True, "statusContains": "Add ⌘ or ⌃",
         "screenshot": "shortcuts-refused"},
        {"op": "shortcutsRecord", "label": "Esc cancels recording", "keys": "escape", "recording": False},
        {"op": "shortcutsList", "label": "Copy shows the Edit menu's ⌘C", "id": "copy", "keys": ["⌘C"]},
        {"op": "shortcutsList", "label": "Undo shows ⌘Z", "id": "undo", "keys": ["⌘Z"]},
        # Each of these 4 keys has a file of its own, so 1 leak never hides (or fakes) another.
        {"op": "shortcutsRecord", "label": "⌘⌫ on a row never reaches Move to Trash", "row": "rename", "keys": "cmd+backspace",
         "handled": True, "recording": False, "menuBlocked": [move_to_trash]},
        {"op": "shortcutsRecord", "label": "⌃⌘M never runs the custom action", "row": "rename", "keys": "ctrl+cmd+m"},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "⌘⌫ on a row leaves the file behind", "exists": [A + "/alpha.txt"], "missing": [A + "/alpha.txt.done"]},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "shortcutsRecord", "label": "F5 on a row never reaches Copy to Other Pane", "row": "rename", "keys": "f5", "handled": True,
         "menuBlocked": [copy_to_other]},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "F5 on a row copies nothing", "missing": [B + "/IMG01.png"]},
        {"op": "shortcutsRecord", "label": "Enter on a row records its key", "row": "rename", "keys": "enter", "recording": True},
        {"op": "shortcutsRecord", "keys": "escape", "recording": False},
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "shortcutsRecord", "label": "clash with Reload shows sheet", "id": "rename", "index": 0,
         "keys": "shift+cmd+r", "clash": True, "clashContains": "Reload"},
        {"op": "shortcutsRecord", "label": "⌘⌫ on the clash sheet: Move to Trash is off", "keys": "cmd+backspace", "clash": True,
         "menuBlocked": [move_to_trash]},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "⌘⌫ on the clash sheet leaves the file behind", "exists": [A + "/IMG02.png"]},
        {"op": "select", "pane": 0, "names": ["IMG03.png"]},
        {"op": "shortcutsRecord", "label": "F5 on the clash sheet: Copy to Other Pane is off", "keys": "f5", "clash": True,
         "menuBlocked": [copy_to_other]},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "F5 on the clash sheet copies nothing", "missing": [B + "/IMG03.png"]},
        {"op": "shortcutsClash", "useHere": False, "label": "cancel clash keeps both keys"},
        {"op": "shortcutsList", "id": "rename", "keys": ["⌥⌘K"]},
        {"op": "shortcutsList", "id": "reload", "keys": ["⇧⌘R"]},
        {"op": "shortcutsRecord", "id": "rename", "index": 0, "keys": "shift+cmd+r", "clash": True},
        {"op": "shortcutsClash", "useHere": True, "label": "accept clash moves key to Rename"},
        {"op": "shortcutsList", "id": "rename", "keys": ["⇧⌘R"]},
        {"op": "shortcutsList", "id": "reload", "keys": []},
        {"op": "shortcutsRemove", "id": "rename", "index": 0, "label": "remove Rename key"},
        {"op": "shortcutsList", "id": "rename", "keys": []},
        {"op": "shortcutsReset", "id": "rename", "label": "back to default restores ⌘R"},
        {"op": "shortcutsList", "id": "rename", "keys": ["⌘R"]},
        {"op": "shortcutsUndo", "label": "Undo reverts back to empty"},
        {"op": "shortcutsList", "id": "rename", "keys": []},
        {"op": "shortcutsRestore", "confirm": True, "label": "Restore Defaults restores all keys"},
        {"op": "shortcutsList", "id": "rename", "keys": ["⌘R"]},
        {"op": "shortcutsList", "id": "reload", "keys": ["⇧⌘R"]},
        {"op": "shortcutsFile", "label": "comment still kept after Restore Defaults", "contains": [comment]},
        {"op": "shortcutsFile", "write": disk_edit, "contains": ["// disk comment"]},
        {"op": "shortcutsFile", "write": "[\n]\n"},
        {"op": "shortcutsRecord", "label": "a clash, and then the key's owner changes on disk", "id": "rename", "index": 0,
         "keys": "shift+cmd+r", "clash": True, "clashContains": "Reload"},
        {"op": "shortcutsFile", "write": trash_on_free_key.replace("alt+cmd+y", "shift+cmd+r")},
        {"op": "shortcutsClash", "useHere": True, "label": "Use Here asks again about the new owner", "clash": True,
         "clashContains": "Move to Trash"},
        {"op": "shortcutsClash", "useHere": False, "clash": False},
        {"op": "shortcutsFile", "label": "the new owner's entry is kept", "contains": ['"shift+cmd+r", "command": "trash"']},
        {"op": "shortcutsFile", "write": detailed},
        {"op": "shortcutsRecord", "label": "another key for a detailed entry", "id": "go", "args": "~/Work", "index": 0,
         "keys": "alt+cmd+u", "recording": False},
        {"op": "shortcutsFile", "label": "its comment, args and other fields stay",
         "contains": ["// why this key", '"key": "alt+cmd+u"', '"note": "mine"', '"when": "always"'], "lacks": ["alt+cmd+y"]},
        {"op": "shortcutsUndo", "label": "an Undo that can't be saved says so and stays available", "locked": True},
        {"op": "shortcutsList", "statusContains": "nothing was undone", "canUndo": True},
        {"op": "shortcutsUndo", "label": "then it works"},
        {"op": "shortcutsFile", "label": "the old key is back", "contains": ["alt+cmd+y"], "lacks": ["alt+cmd+u"]},
        {"op": "shortcutsFile", "write": shadowed},
        {"op": "shortcutsList", "label": "a key a custom action has isn't shown in the menu", "text": "rename",
         "menuPath": ["File", "Rename…"], "menuKey": "", "screenshot": "shortcuts-shadowed"},
        # Accessibility (SPEC 3.11): a changed key with its reset button, a command without one, a key being recorded.
        {"op": "shortcutsList", "text": ""},
        *audited("Keyboard Shortcuts", names=["Search keyboard shortcuts", "Keyboard shortcuts", "Key for Open"], atLeast={"buttons": 20}),
        {"op": "shortcutsList", "text": "rename"},
        *audited("a changed key", names=["Key for Rename…", "Rename…: back to ⌘R"]),
        {"op": "shortcutsList", "text": "new word"},
        *audited("a command without a key", names=["Key for New Word Document"]),
        {"op": "shortcutsRecord", "id": "newWordDoc", "recording": True, "screenshot": "shortcuts-recording"},
        *audited("a key being recorded", names=["Key for New Word Document"]),
        {"op": "shortcutsRecord", "keys": "escape", "recording": False},
        {"op": "shortcutsList", "label": "the new file commands are in Files", "text": "files", "id": "newWordDoc", "keys": [], "countAtLeast": 20},
        {"op": "shortcutsClose"},
        {"op": "shortcutsFile", "write": no_undo},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "command", "id": "copyToOther"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a copy to undo", "exists": [B + "/beta.md"]},
        {"op": "shortcutsOpen"},
        {"op": "shortcutsRecord", "label": "⌘Z in this window, without an Undo binding", "row": "rename", "keys": "cmd+z", "handled": True,
         "menuBlocked": [["Edit", "Undo"]]},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "the last file operation isn't undone", "exists": [B + "/beta.md"]},
        {"op": "shortcutsFile", "write": disk_edit, "contains": ["// disk comment"]},
        {"op": "shortcutsList", "text": "zzqxj", "label": "nothing found says so", "count": 0, "statusContains": "No command"},
        {"op": "shortcutsList", "text": "", "label": "the whole list", "screenshot": "shortcuts-full"},
        {"op": "shortcutsList", "label": "disk edit shows in open window", "id": "reload", "keys": ["⇧⌘R", "⌥⌘Z"]},
        {"op": "shortcutsList", "text": "rename", "screenshot": "shortcuts-light", "label": "Light screenshot"},
        {"op": "theme", "theme": "dark", "quiet": True},
        {"op": "shortcutsList", "text": "rename", "screenshot": "shortcuts-dark", "label": "Dark screenshot"},
        {"op": "theme", "theme": "light", "quiet": True},
        {"op": "shortcutsRestore", "confirm": True},
        {"op": "shortcutsClose"},
    ]


ABSENT_DISK = "/Volumes/Filee QA Absent Disk"


def workspaces_suite(fx: dict) -> list:
    """Workspaces (SPEC 3.7, roadmap item 7): a saved pane setup owns its tabs (folder, view, sort) and the window's
    layout (dual pane, divider, sidebar, preview). Saved and opened through Window > Workspaces, the sidebar's section
    and Settings > Window. A folder that is gone, on a disk that isn't connected (a workspace in state.json from the
    start) or refused by macOS keeps its tab with a message saying why. Light and Dark shots of each state."""
    A, B, pics = fx["A"], fx["B"], fx["pics"]
    if not A:
        return []
    old = Path(A).parent / "Old Project"
    (old / "drafts").mkdir(parents=True, exist_ok=True)
    (old / "brief.txt").write_text("brief", encoding="utf-8")
    private = Path(A).parent / "Private Notes"
    private.mkdir(parents=True, exist_ok=True)
    (private / "plan.txt").write_text("private", encoding="utf-8")
    O, P = str(old), str(private)
    return [
        {"op": "expect", "label": "state.json's workspace (a disk not connected) loads, the sidebar lists it",
         "workspaces": ["Archive Disk"], "sidebarRows": {"Workspaces": ["Archive Disk"]}},
        {"op": "expect", "label": "the Workspaces section sits under Favourites",
         "sidebarSections": ["Favourites", "Workspaces", "Locations", "Recent", "Tags", "Drop Stack"]},
        # A setup: left A sorted by size + a 2nd tab on Old Project; right pics as thumbnails; preview on; divider at 0.35.
        {"op": "navigate", "pane": 1, "path": pics},
        {"op": "key", "keys": "cmd+3"},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "menu", "path": ["View", "Sort By", "Size"], "press": True},
        {"op": "key", "keys": "cmd+t"},
        {"op": "navigate", "pane": 0, "path": O},
        {"op": "menu", "path": ["View", "Show or Hide Preview"], "press": True},
        {"op": "dragDivider", "fraction": 0.35},
        {"op": "workspace", "action": "save", "name": "Clients"},
        {"op": "expect", "label": "Save Workspace keeps it, makes it current and says what it holds",
         "workspaces": ["Archive Disk", "Clients"], "currentWorkspace": "Clients", "statusContains": "Saved workspace “Clients”"},
        {"op": "expect", "label": "each tab is kept with its view and sort",
         "savedTabs": {"Clients": [A + "|list|size", O + "|list|name", pics + "|thumbnails|name"]}},
        {"op": "shots", "name": "workspaces-01-saved"},
        # Everything changed: 1 pane, other folders, no preview, equal halves, list view on the right.
        {"op": "menu", "path": ["View", "Show or Hide Preview"], "press": True},
        {"op": "key", "keys": "cmd+w"},
        {"op": "menu", "path": ["View", "Sort By", "Name"], "press": True},
        {"op": "expect", "label": "A is sorted by name again in its own memory", "pane": 0, "path": A, "sort": "name"},
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "navigate", "pane": 1, "path": pics},
        {"op": "key", "keys": "cmd+5"},
        {"op": "menu", "path": ["View", "Make Panes Equal Width"], "press": True},
        {"op": "key", "keys": "cmd+1"},
        {"op": "menu", "path": ["Window", "Workspaces", "Clients"], "checked": True,
         "label": "Window > Workspaces lists it, checked as the current workspace"},
        {"op": "menu", "path": ["Window", "Workspaces", "Update “Clients”"], "enabled": True,
         "label": "Update names the current workspace"},
        {"op": "menu", "path": ["Window", "Workspaces", "Clients"], "press": True},
        {"op": "expect", "label": "opening it puts the tabs back, sort included", "pane": 0, "tabPaths": [A, O],
         "tabViews": ["list", "list"], "path": O, "dual": True, "preview": True, "paneSplit": 0.35},
        {"op": "tab", "pane": 0, "tab": 0, "action": "select"},
        {"op": "expect", "label": "the left pane's first tab is sorted by size, as saved (its folder says name)", "pane": 0,
         "path": A, "sort": "size"},
        {"op": "expect", "label": "the right pane is back in thumbnails, whatever the folder's memory says now", "pane": 1,
         "tabPaths": [pics], "view": "thumbnails"},
        {"op": "shots", "name": "workspaces-02-opened"},
        # The sidebar: a click opens, the right-click menu, + saves.
        {"op": "sidebarMenu", "section": "Workspaces", "row": "Clients",
         "items": ["Open Workspace", "Update with This Window", "Rename…", "", "Delete Workspace", "Manage Workspaces…"]},
        {"op": "workspace", "action": "rename", "name": "Clients", "to": "Client Work"},
        {"op": "expect", "label": "Rename keeps its place and stays current", "workspaces": ["Archive Disk", "Client Work"],
         "currentWorkspace": "Client Work", "sidebarRows": {"Workspaces": ["Archive Disk", "Client Work"]}},
        {"op": "tab", "pane": 0, "tab": 1, "action": "select"},
        {"op": "sidebarButton", "tip": "Save the window's tabs and layout"},
        {"op": "expect", "label": "the section's + saves the window under its folder's name",
         "workspaces": ["Archive Disk", "Client Work", "Old Project"], "currentWorkspace": "Old Project"},
        {"op": "sidebarMenu", "section": "Workspaces", "row": "Old Project", "pick": "Delete Workspace"},
        {"op": "expect", "label": "Delete goes at once, with Undo on the message", "workspaces": ["Archive Disk", "Client Work"],
         "toastAction": "Undo"},
        {"op": "toastAction"},
        {"op": "expect", "label": "Undo puts it back in its place", "workspaces": ["Archive Disk", "Client Work", "Old Project"]},
        {"op": "sidebarOpen", "section": "Workspaces", "row": "Client Work"},
        {"op": "expect", "label": "a click on the sidebar row opens it", "currentWorkspace": "Client Work", "pane": 0, "tabPaths": [A, O]},
        {"op": "shots", "name": "workspaces-03-sidebar"},
        # A folder that has gone keeps its tab, says why, and Try Again shows it once it's back.
        {"op": "workspace", "action": "removeFolder", "path": O},
        {"op": "workspace", "action": "open", "name": "Client Work"},
        {"op": "expect", "label": "a gone folder keeps its tab; the message counts it", "pane": 0, "tabPaths": [A, O],
         "statusContains": "1 folder isn't there"},
        {"op": "expect", "label": "the tab says what's missing and where it was", "pane": 0, "path": O,
         "messageStarts": "Folder moved or unavailable\n", "messageContains": "/Old Project\n", "messageFits": True,
         "messageActions": ["Try Again", "Open “" + Path(O).parent.name + "”"]},
        {"op": "expect", "label": "no count for a gone folder: Unavailable, not 0 items", "pane": 0,
         "countContains": ["Unavailable"], "countLacks": "0 items", "statusBar": "Unavailable"},
        {"op": "expect", "label": "the path still names the gone folder, not …", "pane": 0, "pathNameWhole": True},
        {"op": "shots", "name": "workspaces-04-folder-gone"},
        # The narrowest window: the message wraps, whole, with the buttons under it.
        {"op": "window", "width": 640, "height": 900},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "in a narrow pane the message still says what to do", "pane": 0,
         "messageContains": "Try Again", "messageFits": True, "messageButtonsInside": True},
        {"op": "shots", "name": "workspaces-04-folder-gone-narrow"},
        {"op": "window", "width": 1400, "height": 900},
        {"op": "wait", "ms": 200},
        # Try Again while it's still gone: the tab and its message stay.
        {"op": "messageAction", "pane": 0, "index": 0},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "Try Again while gone keeps the tab and says why", "pane": 0, "path": O,
         "messageStarts": "Folder moved or unavailable\n"},
        # Made again, the tab lists it (the folder's watch reloads it too).
        {"op": "workspace", "action": "restoreFolder", "path": O},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "back: the tab lists it (an empty folder now)", "pane": 0, "path": O, "refusal": "", "visible": 0},
        # A disk that isn't connected (the workspace state.json had at launch).
        {"op": "workspace", "action": "open", "name": "Archive Disk"},
        {"op": "expect", "label": "a disk that isn't connected: its tab stays and names the disk", "pane": 0,
         "path": ABSENT_DISK + "/Shoots", "messageStarts": "Disk not connected\n",
         "messageContains": "Connect “Filee QA Absent Disk”, then click Try Again", "messageFits": True, "statusBar": "Unavailable",
         "messageActions": ["Try Again", "Close Tab"], "tabs": 2},
        {"op": "shots", "name": "workspaces-05-disk-not-connected"},
        # A folder macOS refuses: the same calm Grant Access… message as anywhere else.
        {"op": "workspace", "action": "open", "name": "Client Work"},
        {"op": "navigate", "pane": 1, "path": P},
        {"op": "workspace", "action": "save", "name": "Private"},
        {"op": "folderAccess", "deny": P},
        {"op": "workspace", "action": "open", "name": "Private"},
        {"op": "expect", "label": "a refused folder keeps its tab with Grant Access…", "pane": 1, "path": P, "refusal": "privacy",
         "messageActions": ["Grant Access…", "Open Privacy Settings"]},
        {"op": "shots", "name": "workspaces-06-refused"},
        {"op": "folderAccess", "allow": P},
        # Settings > Window: the table, rename in place, order, −, Open Selected, the sidebar switch.
        {"op": "settingsShots", "pane": "window/workspaces", "name": "workspaces-07-settings"},
        {"op": "expect", "label": "Settings lists every workspace", "settingsWorkspaceRows": ["Archive Disk", "Client Work", "Old Project", "Private"]},
        {"op": "settingsSet", "key": "workspaceRows", "value": ["Client Work", "Archive Disk", "Old Project", "Private"]},
        {"op": "expect", "label": "↑ ↓ reorder the menu and the sidebar too", "workspaces": ["Client Work", "Archive Disk", "Old Project", "Private"],
         "sidebarRows": {"Workspaces": ["Client Work", "Archive Disk", "Old Project", "Private"]}},
        {"op": "settingsSet", "key": "workspaceRows", "value": ["Client Work", "Disk Archive", "Old Project", "Private"]},
        {"op": "expect", "label": "a name edited in its cell renames it", "workspaces": ["Client Work", "Disk Archive", "Old Project", "Private"]},
        {"op": "settingsSet", "key": "workspaceRows", "value": ["Client Work", "client work", "Old Project", "Private"]},
        {"op": "expect", "label": "a name another workspace has is refused", "workspaces": ["Client Work", "Disk Archive", "Old Project", "Private"]},
        {"op": "settingsSet", "key": "workspaceRows", "value": ["Client Work", "Disk Archive", "Old Project"]},
        {"op": "expect", "label": "− deletes it", "workspaces": ["Client Work", "Disk Archive", "Old Project"]},
        {"op": "workspace", "action": "settingsOpen", "index": 0},
        {"op": "expect", "label": "Open Selected Workspace opens the row", "currentWorkspace": "Client Work", "pane": 0, "tabPaths": [A, O]},
        {"op": "settingsSet", "key": "sidebarWorkspaces", "value": False},
        {"op": "expect", "label": "the switch hides the sidebar section", "sidebarSections": ["Favourites", "Locations", "Recent", "Tags", "Drop Stack"]},
        {"op": "menu", "path": ["Window", "Workspaces", "Old Project"], "enabled": True,
         "label": "Window > Workspaces still lists them with the section off"},
        {"op": "settingsSet", "key": "sidebarWorkspaces", "value": True},
        {"op": "expect", "label": "and shows it again", "sidebarRows": {"Workspaces": ["Client Work", "Disk Archive", "Old Project"]}},
        # Repeated use stays inside the memory budget.
        {"op": "workspace", "action": "open", "name": "Old Project"},
        {"op": "workspace", "action": "open", "name": "Client Work"},
        {"op": "workspace", "action": "open", "name": "Disk Archive"},
        {"op": "workspace", "action": "open", "name": "Client Work"},
        {"op": "wait", "ms": 3000},
        {"op": "measure", "pane": 0},
        {"op": "expect", "label": "memory under 125 MB after opening workspaces again and again", "memoryBelowMB": 125},
    ]


def build_leftovers_fixtures(base: Path) -> dict:
    """Folders for the leftovers suite: One, Two and Three (3 files each, an invisible one in One), a folder with subfolders for
    the columns, links whose targets are written from the link's own folder, and a folder with its own sort."""
    root = base / "Leftovers"
    if root.exists():
        shutil.rmtree(root)
    for folder in ("One", "Two", "Three", "Sorted", "Columns/Inner/Deep", "Disk", "Disk2", "Links/Targets", "Links/Shortcuts"):
        (root / folder).mkdir(parents=True)
    for folder in ("One", "Two", "Three", "Sorted", "Columns/Inner"):
        for n, name in enumerate(("a.txt", "b.txt", "c.txt")):
            (root / folder / name).write_text("x" * (n + 1), encoding="utf-8")
    (root / "One" / ".invisible").write_text("x", encoding="utf-8")
    for folder in ("Open/Box", "Stack", "Target"):
        (root / folder).mkdir(parents=True)
    for name in ("Open/Box/seen.txt", "Open/Box/.unseen", "Stack/a.txt", "Stack/b.txt", "Target/a.txt"):
        (root / name).write_text(name, encoding="utf-8")
    (root / "Links" / "Targets" / "report.txt").write_text("report", encoding="utf-8")
    (root / "Links" / "Shortcuts" / "to report").symlink_to("../Targets/report.txt")
    return {name: str(root / name) for name in ("One", "Two", "Three", "Sorted", "Columns", "Links", "Gone", "Open", "Stack", "Target", "Disk", "Disk2")}


def write_leftovers_state(home: Path, f: dict) -> None:
    """Starts with 3 tabs: a folder that is gone, One (shown) and Sorted, whose own sort is by size."""
    state = json.loads((home / "state.json").read_text(encoding="utf-8"))
    state["panes"][0] = {"tabs": [{"path": f["Gone"]}, {"path": f["One"]}, {"path": f["Sorted"]}], "activeTab": 1}
    state["folders"] = {f["Sorted"]: {"view": "list", "sort": "size", "ascending": False}}
    (home / "state.json").write_text(json.dumps(state), encoding="utf-8")


def leftovers_suite(fx: dict) -> list:
    """The bug hunt of December 2026, 9 to 22: what stayed on screen, or went missing, after a click. Each step failed before its
    fix. (Replace without a Trash is in the clash suite, a rename's Git tag in pathbar.)"""
    f = fx.get("leftovers")
    if not f:
        return []
    A, B, one, two, three = fx["A"], fx["B"], f["One"], f["Two"], f["Three"]
    return [
        # Tabs at launch: a folder that's gone keeps its tab, and the shown tab is the one that was.
        {"op": "expect", "label": "a gone folder keeps its tab at launch", "tabs": 3, "tabOrder": ["Gone", "One", "Sorted"], "activeTab": 1, "path": one},
        {"op": "workspace", "action": "save", "name": "Mixed"},
        {"op": "expect", "label": "a workspace keeps the sort of a tab not shown yet",
         "savedTabs": {"Mixed": [f["Gone"] + "|list|name", one + "|list|name", f["Sorted"] + "|list|size", B + "|list|name"]}},

        # Closing other tabs leaves the shown tab's selection alone. The tab has an older one from the last visit to go back to.
        {"op": "select", "pane": 0, "names": ["a.txt"]},
        {"op": "tab", "pane": 0, "action": "select", "tab": 2},
        {"op": "tab", "pane": 0, "action": "select", "tab": 1},
        {"op": "select", "pane": 0, "names": ["b.txt", "c.txt"]},
        {"op": "tab", "pane": 0, "action": "close", "tab": 0},
        {"op": "expect", "label": "the × of another tab: this one's selection stays", "tabs": 2, "activeTab": 0, "path": one, "selected": ["b.txt", "c.txt"]},
        {"op": "tab", "pane": 0, "action": "select", "tab": 0, "label": "a click on the tab already shown"},
        {"op": "expect", "label": "keeps it too", "selected": ["b.txt", "c.txt"]},
        {"op": "tab", "pane": 0, "action": "menu", "tab": 0, "pick": "Close Other Tabs"},
        {"op": "expect", "label": "and Close Other Tabs", "tabs": 1, "path": one, "selected": ["b.txt", "c.txt"]},

        # Open in Other Pane with 1 pane on screen brings the other one.
        {"op": "command", "id": "singlePane"},
        {"op": "sidebarMenu", "section": "Favourites", "row": "A", "pick": "Open in Other Pane"},
        {"op": "expect", "label": "the sidebar's Open in Other Pane shows that pane", "dual": True, "pane": 1, "path": A},

        # Rename in place, then a click in the other pane: the name is kept and the keyboard stays where the click was.
        {"op": "navigate", "pane": 1, "path": B},
        *[step for view, name, new in (("viewColumns", "a.txt", "columns.txt"), ("viewThumbnails", "columns.txt", "thumbnails.txt")) for step in (
            {"op": "navigate", "pane": 0, "path": two},
            {"op": "command", "id": view},
            {"op": "wait", "ms": 300},
            {"op": "select", "pane": 0, "names": [name]},
            {"op": "inlineRename", "name": new, "leave": True, "label": f"{view}: a name typed, then a click in the other pane"},
            {"op": "expect", "label": f"{view}: the typed name is kept", "exists": two + "/" + new, "missing": two + "/" + name, "activePane": 1},
        )],
        {"op": "command", "id": "viewList"},

        # Keys that change files stay with the text while a path is typed.
        {"op": "navigate", "pane": 0, "path": one},
        {"op": "select", "pane": 0, "names": ["a.txt"]},
        {"op": "key", "keys": "cmd+l"},
        {"op": "key", "keys": "cmd+up"},
        {"op": "expect", "label": "⌘↑ in the path field moves in the text, not to the folder above", "pathEditing": True, "path": one},
        {"op": "key", "keys": "shift+cmd+backspace"},
        {"op": "expect", "label": "⇧⌘⌫ in the path field never asks to empty the Trash", "windowSheet": False, "pathEditing": True},
        {"op": "key", "keys": "escape"},

        # The interface font: a family, and one font as the font panel gives it.
        {"op": "settings", "set": {"uiFontName": "Menlo-Regular"}},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "a font chosen in the font panel is used, bold too", "uiFonts": ["Menlo-Regular", "Menlo-Bold"]},
        {"op": "expect", "label": "in the drive bar too (57)", "barFonts": ["Menlo-Regular", "Menlo-Bold"]},
        {"op": "message", "text": "A message"},
        {"op": "expect", "label": "and in messages", "toastFont": "Menlo-Bold"},
        {"op": "settings", "set": {"uiFontName": "Menlo"}},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "and a family's name", "uiFonts": ["Menlo-Regular", "Menlo-Bold"]},
        {"op": "settings", "set": {"uiFontName": "Lato"}},

        # Invisible files follow the setting in the open window.
        {"op": "expect", "label": "3 files shown", "visible": 3},
        {"op": "settingsSet", "key": "showHidden", "value": True},
        {"op": "expect", "label": "Settings > invisible files: shown at once", "visible": 4},
        {"op": "settings", "set": {"showHidden": False}},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "settings.json: hidden at once", "visible": 3},

        # Get Info's Points to: from the link's own folder.
        {"op": "navigate", "pane": 0, "path": f["Links"] + "/Shortcuts"},
        {"op": "select", "pane": 0, "names": ["to report"]},
        {"op": "command", "id": "info"},
        {"op": "wait", "ms": 400},
        {"op": "infoLink", "link": "show", "last": True, "label": "a click on Points to"},
        {"op": "expect", "label": "shows the file the link leads to", "path": f["Links"] + "/Targets", "selected": ["report.txt"]},
        {"op": "infoClose"},

        # Select by Pattern: Select straight after typing takes the pattern on screen, not the one before.
        {"op": "navigate", "pane": 0, "path": three},
        {"op": "selectPattern", "text": "a*", "statusContains": "1 of 3 match"},
        {"op": "selectPattern", "typeAndSelect": "[bc]*", "label": "a new pattern typed, Select at once"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "selects the new pattern's files", "selected": ["b.txt", "c.txt"], "windowSheet": False},

        # Columns: the open folder stays marked in the 1st column when it lists again.
        {"op": "navigate", "pane": 0, "path": f["Columns"]},
        {"op": "command", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["Inner"]},
        {"op": "key", "keys": "right"},
        {"op": "expect", "label": "→ goes into the folder", "columnsSelected": [["Inner"], ["Deep"], []]},
        {"op": "touch", "path": f["Columns"] + "/new.txt"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "a new file in the 1st column leaves the open folder marked", "columnNames": [["Inner", "new.txt"]],
         "columnsSelected": [["Inner"], ["Deep"], []]},
        {"op": "command", "id": "viewList"},

        # The terminal chosen in Settings, by name.
        {"op": "menu", "path": ["Go", "Open iTerm Here"], "enabled": True, "label": "the Go menu names the terminal from Settings"},
        {"op": "paletteOpen", "text": "iterm"},
        {"op": "paletteList", "label": "so does the command palette", "first": "Open iTerm Here"},
        {"op": "paletteClose"},

        # Files from 3 folders at once (Finder's Reveal in Filee): a tab for each, in order, the first one shown.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "1 tab", "tabs": 1},
        {"op": "revealPaths", "paths": [one + "/b.txt", three + "/c.txt", one + "/c.txt", f["Sorted"] + "/a.txt"]},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "files from 3 folders: 3 tabs in order, the first shown with its files selected", "tabs": 3,
         "tabOrder": ["One", "Three", "Sorted"], "activeTab": 0, "selected": ["b.txt", "c.txt"]},
        {"op": "tab", "pane": 0, "action": "select", "tab": 1},
        {"op": "expect", "label": "the 2nd has its own", "path": three, "selected": ["c.txt"]},
        *more_leftovers(fx, f),
    ]


def more_leftovers(fx: dict, f: dict) -> list:
    """The same hunt, 23 to 44: Codex's and agy's second round. Each step failed before its fix."""
    B, one, two, three = fx["B"], f["One"], f["Two"], f["Three"]
    stack, target, opened, columns = f["Stack"], f["Target"], f["Open"], f["Columns"]
    return [
        # 40: a click on a tab of the other pane gives it the keys, so ⌘⌫ never acts on the files left behind.
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "select", "pane": 0, "names": ["a.txt"]},
        {"op": "key", "keys": "tab"},
        {"op": "key", "keys": "tab"},
        {"op": "expect", "label": "the left pane has the keyboard", "activePane": 0, "filesFocused": True},
        {"op": "tab", "pane": 1, "action": "select", "tab": 0, "label": "a click on the right pane's tab"},
        {"op": "expect", "label": "makes it the active pane, with the keyboard", "activePane": 1, "filesFocused": True},
        {"op": "tab", "pane": 0, "action": "select", "tab": 0},
        {"op": "expect", "label": "and back", "activePane": 0, "filesFocused": True, "path": one},

        # 41: Move Here keeps in the Drop Stack what a clash left where it was.
        {"op": "navigate", "pane": 0, "path": stack},
        {"op": "select", "pane": 0, "names": ["a.txt", "b.txt"]},
        {"op": "command", "id": "stackAdd"},
        {"op": "navigate", "pane": 0, "path": target},
        {"op": "autoConflict", "set": "skip"},
        {"op": "command", "id": "stackMoveHere"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Move Here: the skipped file stays in the Drop Stack, the moved one leaves it", "stackNames": ["a.txt"],
         "exists": [stack + "/a.txt", target + "/b.txt"], "missing": [stack + "/b.txt"]},
        {"op": "autoConflict", "set": "keepBoth"},
        {"op": "command", "id": "stackClear"},

        # 42: search results are no folder, so a drop on their tab's name is refused.
        {"op": "search", "text": "a.txt in:.", "base": three},
        {"op": "wait", "ms": 600},
        {"op": "tab", "pane": 0, "action": "drop", "tab": 0, "paths": [two + "/a.txt"], "copy": True, "refused": True,
         "label": "a drop on a search tab's name is refused"},
        {"op": "expect", "label": "and copies nothing", "missing": three + "/a 2.txt"},

        # 43: a folder opened in place follows invisible files on and off.
        {"op": "navigate", "pane": 0, "path": opened},
        {"op": "command", "id": "viewList"},
        {"op": "select", "pane": 0, "names": ["Box"]},
        {"op": "command", "id": "expand"},
        {"op": "expect", "label": "Box open: its 1 visible file", "rowNames": ["Box", "seen.txt"]},
        {"op": "command", "id": "toggleHidden"},
        {"op": "expect", "label": "invisible files on: inside Box too, at once", "rowNames": ["Box", ".unseen", "seen.txt"]},
        {"op": "command", "id": "toggleHidden"},
        {"op": "expect", "label": "and off", "rowNames": ["Box", "seen.txt"]},

        # 52: in a deeper column, Invert Selection turns round that column's files.
        {"op": "navigate", "pane": 0, "path": columns},
        {"op": "command", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["Inner"]},
        {"op": "key", "keys": "right"},
        {"op": "select", "pane": 0, "names": ["a.txt"]},
        {"op": "command", "id": "invertSelection"},
        {"op": "expect", "label": "Invert Selection in the second column selects its other files", "selected": ["Deep", "b.txt", "c.txt"]},
        {"op": "command", "id": "viewList"},

        # 51: a disk goes: only the panes on it go home, not one on a disk whose name starts the same.
        {"op": "navigate", "pane": 0, "path": f["Disk"]},
        {"op": "navigate", "pane": 1, "path": f["Disk2"]},
        {"op": "leaveVolume", "path": f["Disk"]},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "the pane on the ejected disk goes home", "pane": 0, "path": "~"},
        {"op": "expect", "label": "the pane on the other disk stays", "pane": 1, "path": f["Disk2"]},
        {"op": "navigate", "pane": 1, "path": B},

        # 56: a selected thumbnail in the pane that isn't active, in the theme that isn't the Mac's.
        *[s for theme in ("dark", "light") for s in (
            {"op": "theme", "theme": theme, "quiet": True},
            {"op": "navigate", "pane": 0, "path": two},
            {"op": "command", "id": "viewThumbnails"},
            {"op": "wait", "ms": 300},
            {"op": "select", "pane": 0, "names": ["b.txt"]},
            {"op": "thumbGrey", "pane": 0, "name": "b.txt", "label": f"{theme}: a selected thumbnail takes the grey of Filee's theme"})],
        {"op": "command", "id": "viewList"},

        # 60: 1 icon for a command everywhere.
        {"op": "expect", "label": "Copy to the other pane has its own icon in the palette", "paletteIcons": {"copyToOther": "arrow.right.doc.on.clipboard", "copy": "doc.on.doc"}},

        # 44: Invert Selection with everything selected leaves nothing selected, in columns too.
        {"op": "navigate", "pane": 0, "path": two},
        {"op": "command", "id": "viewColumns"},
        {"op": "command", "id": "selectAll"},
        {"op": "expect", "label": "columns: all selected", "selectedCount": 3},
        {"op": "command", "id": "invertSelection"},
        {"op": "expect", "label": "columns: inverted, nothing is", "selectedCount": 0},

        # 25: the open column's folder goes: the keys and the target are the column before it.
        {"op": "navigate", "pane": 0, "path": columns},
        {"op": "command", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["Inner"]},
        {"op": "key", "keys": "right"},
        {"op": "expect", "label": "the keyboard is in Inner", "filesFocused": True, "columnsSelected": [["Inner"], ["Deep"], []]},
        {"op": "remove", "path": columns + "/Inner"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "Inner deleted: the 1st column has the keyboard, its 1st file is selected", "filesFocused": True,
         "columnsSelected": [["new.txt"]]},
        {"op": "command", "id": "viewList"},

        # 26: another view opened while another window has the keys is grey like the rest.
        {"op": "keyWindow", "value": False},
        {"op": "command", "id": "viewColumns"},
        {"op": "command", "id": "viewList"},
        {"op": "expect", "label": "a view changed in a window without the keys: a grey selection", "emphasis": False},
        {"op": "keyWindow", "value": True},
        {"op": "expect", "label": "with them: the accent colour", "emphasis": True},
        {"op": "keyWindow"},

        # 27: Calculate Folder Sizes stops with its folder, and when chosen again.
        {"op": "sizePause", "ms": 700},
        {"op": "navigate", "pane": 0, "path": opened},
        {"op": "command", "id": "folderSizes"},
        {"op": "expect", "label": "folder sizes start", "statusContains": "Calculating 1 item"},
        {"op": "command", "id": "folderSizes"},
        {"op": "expect", "label": "chosen again: they stop", "statusContains": "Stopped calculating"},
        {"op": "wait", "ms": 1200},
        {"op": "expect", "label": "and never say they're done", "statusContains": "Stopped calculating"},
        {"op": "command", "id": "folderSizes"},
        {"op": "navigate", "pane": 0, "path": two},
        {"op": "wait", "ms": 1200},
        {"op": "expect", "label": "the folder left: no “Folder sizes calculated” for another one", "statusLacks": "calculated"},
        {"op": "sizePause", "ms": 0},
        {"op": "navigate", "pane": 0, "path": opened},
        {"op": "command", "id": "folderSizes"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "left alone, they finish", "statusContains": "Folder sizes calculated"},

        # 23: a file's details read too late never show under “Select a file”.
        {"op": "navigate", "pane": 0, "path": two},
        {"op": "select", "pane": 0, "names": []},
        {"op": "command", "id": "togglePreview"},
        {"op": "wait", "ms": 1200},
        {"op": "previewLate", "name": "b.txt", "label": "a file chosen, then none: its details don't come back"},
        {"op": "command", "id": "togglePreview"},

        # 24: the same picture asked for twice.
        {"op": "navigate", "pane": 0, "path": fx["A"]},
        {"op": "thumbnailTwice", "name": "IMG01.png", "label": "2 tiles wait for 1 picture: both get it"},

        # 32: an open Settings window follows settings.json. 33: only a workspace's name can be typed.
        {"op": "settingsControls", "want": {"menuIcons": True}, "label": "Settings: icons in menus on"},
        {"op": "settings", "set": {"menuIcons": False}},
        {"op": "wait", "ms": 600},
        {"op": "settingsControls", "want": {"menuIcons": False}, "asIs": True, "label": "settings.json changed: the switch on screen follows"},
        {"op": "settings", "set": {"menuIcons": True}},
        {"op": "wait", "ms": 600},
        {"op": "workspaceColumns", "editable": [True, False], "label": "Settings > Workspaces: Holds isn't a field"},
    ]


def write_workspace_state(home: Path, fx: dict) -> None:
    """The workspaces suite starts with 1 saved workspace whose left tab is on a disk that isn't connected."""
    state = json.loads((home / "state.json").read_text(encoding="utf-8"))
    state["workspaces"] = [{"name": "Archive Disk", "dualPane": True, "activePane": 0, "paneSplit": 0.5,
                            "sidebarVisible": True, "sidebarWidth": 260, "previewVisible": False,
                            "panes": [{"tabs": [{"path": fx["A"]}, {"path": ABSENT_DISK + "/Shoots", "view": "list"}], "activeTab": 1},
                                      {"tabs": [{"path": fx["B"]}], "activeTab": 0}]}]
    (home / "state.json").write_text(json.dumps(state), encoding="utf-8")


def menuicons_suite(fx: dict) -> list:
    """Right-click menu icons (roadmap R15, SPEC 3 Icons): every item of the menus on a file, a folder, several items,
    the empty area, a group header, a path crumb's folder, a tab, a sidebar row and a drive has a Phosphor icon (each
    through Icons.symbol), except the choices of a list (Sort By's keys, Group By's groups), which keep their check
    mark. The menu bar stays text only. Settings > Look > Icons in right-click menus turns them off and on. Each menu
    drawn off screen with its items' own icons, in light and dark (menuicons-<n>-light.png, -dark.png); Locations'
    provider marks in a window shot."""
    A, B = fx["A"], fx["B"]
    clouds = [("Dropbox", "", "Dropbox"), ("Google Drive", "demo@example.com", "GoogleDrive-demo@example.com"),
              ("iCloud Drive", "", "iCloud Drive"), ("OneDrive", "Personal", "OneDrive-Personal"),
              ("Proton Drive", "demo@proton.me", "ProtonDrive-demo@proton.me")]
    for _, _, f in clouds:
        (Path(A).parent / "Clouds" / f).mkdir(parents=True, exist_ok=True)

    def check(label: str, menu: str, at_least: int, **kw) -> dict:
        return {"op": "menuIcons", "menu": menu, "iconsAtLeast": at_least, "label": label, **kw}

    def shots(name: str, menu: str, **kw) -> list:
        return [{"op": "menuShot", "name": name, "menu": menu, **kw}]

    return [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "command", "id": "viewList"},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        check("a file's menu: every item has an icon (Sort and Group choices aside)", "selection", 25),
        {"op": "select", "pane": 0, "names": ["sub"]},
        check("a folder's menu: Open in New Tab, Favourites, Paste into it: all with icons", "selection", 25),
        {"op": "select", "pane": 0, "names": ["alpha.txt", "IMG01.png"]},
        check("several items: Batch Rename and the rest with icons", "selection", 25),
        check("the empty area: New, View, Sort By, Select by Pattern… with icons; the sort keys without", "empty", 20),
        check("a path crumb's folder menu", "folder", 10),
        check("a tab's menu: Close Tab, Duplicate Tab and the folder's items", "tab", 10),
        check("a drive's menu", "drive", 3),
        {"op": "menu", "path": ["View", "Group By", "Kind"], "press": True, "label": "View > Group By > Kind"},
        check("a group header's menu: Collapse “Images” and the empty area's items", "header", 20, title="Images"),
        {"op": "menu", "path": ["View", "Group By", "None"], "press": True, "label": "View > Group By > None"},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "menuImages", "iconsAtLeast": 25,
         "label": "menu bar: text only (images hidden); right-click menus: icons shown (macOS 27+)"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "memory under 125 MB with the menus built", "memoryBelowMB": 125},

        # The menus, light and dark.
        *shots("menuicons-01-file", "selection"),
        {"op": "select", "pane": 0, "names": ["sub"]},
        *shots("menuicons-02-folder", "selection"),
        *shots("menuicons-03-empty", "empty"),
        *shots("menuicons-04-tab", "tab"),

        # Settings > Look: the switch, as a click.
                {"op": "settingsShots", "pane": "look/menuIcons", "name": "menuicons-06-settings"},
        {"op": "settingsSet", "key": "menuIcons", "value": False},
        {"op": "expect", "label": "settings.json: menuIcons false", "settingsAre": {"menuIcons": False}},
        check("switched off: no icon of Filee's own in a folder's menu", "selection", 0, off=True),
        check("switched off: none in the empty area's menu", "empty", 0, off=True),
        *shots("menuicons-07-off", "selection"),
        {"op": "settingsSet", "key": "menuIcons", "value": True},
        {"op": "expect", "label": "settings.json: menuIcons true", "settingsAre": {"menuIcons": True}},
        check("switched on again: the icons are back", "selection", 25),

        # Locations: Google Drive, Dropbox, OneDrive and Proton Drive in their own line marks, iCloud the plain cloud
        # (made-up cloud folders: no real account shows).
        {"op": "settings", "set": {"sidebarLocations": True, "locationProviderIcons": False}},
        {"op": "demoVolumes", "volumes": [{"name": "Macintosh HD", "path": "/", "free": "412 GB", "internal": True}],
         "clouds": [{"provider": p, "account": a, "path": str(Path(A).parent / "Clouds" / f)} for p, a, f in clouds]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "Locations lists the 5 made-up cloud folders",
         "sidebarRowsStart": {"Locations": [c[0] for c in clouds]}},
        *[{"op": "expect", "label": f"{p}: its own mark, in the accent colour", "cloudCell": {"name": p, "icon": icon, "accent": True}}
          for (p, _, _), icon in zip(clouds, ["cloud.dropbox", "cloud.googleDrive", "icloud", "cloud.oneDrive", "cloud.protonDrive"])],
        {"op": "shots", "name": "menuicons-08-cloud-marks"},
        check("a sidebar cloud folder's menu", "sidebar", 4, row="OneDrive", section="Locations"),
        *shots("menuicons-05-sidebar", "sidebar", row="OneDrive", section="Locations"),
        {"op": "settings", "set": {"locationProviderIcons": True}},
        {"op": "expect", "label": "Provider icons in Locations on: macOS's own icon instead",
         "cloudCell": {"name": "Google Drive", "accent": False}},
        {"op": "settings", "set": {"locationProviderIcons": False}},
    ]


def clash_suite(fx: dict) -> list:
    """The name-clash sheet (SPEC 5.8, roadmap item 10): both items side by side (preview, kind, date, size, which is
    newer), Skip / Keep Both / Keep Newer / Replace / Stop, Merge for 2 folders, "Do this for the other N clashes".
    Sheets drawn alone first (Light and Dark), then real copies and moves answered on the sheet a transfer puts up."""
    A = fx["A"]
    if not A:
        return []
    root = Path(A).parent / "clash"
    src, dst, src2 = root / "Incoming", root / "Selects", root / "Card"
    old = time.time() - 18 * 86400

    def put(path: Path, text: str, mtime: float = 0) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        if mtime:
            os.utime(path, (mtime, mtime))

    put(src / "Budget 2027.xlsx", "budget, new and longer")
    put(dst / "Budget 2027.xlsx", "budget, old", old)
    (src / "cover.png").write_bytes(png_bytes(96, 64, (11, 107, 203)))
    os.utime(src / "cover.png", (old, old))
    (dst / "cover.png").write_bytes(png_bytes(96, 64, (231, 76, 60)))
    put(src / "Shoot" / "a.txt", "a new")
    put(src / "Shoot" / "only-new.txt", "new")
    put(src / "Shoot" / "Sub" / "deep.txt", "deep")
    put(dst / "Shoot" / "a.txt", "a old", old)
    put(dst / "Shoot" / "kept.txt", "kept")
    put(dst / "Shoot" / "Sub" / "other.txt", "other")
    put(src2 / "Roll" / "x.txt", "card x")
    put(dst / "Roll" / "x.txt", "selects x")
    put(src / "share" / "plan.txt", "new plan")
    put(src / "share" / "Set" / "in.txt", "new")
    put(root / "Share" / "plan.txt", "old plan", old)
    put(root / "Share" / "Set" / "old.txt", "old", old)
    S, D, C, NT = str(src), str(dst), str(src2), str(root / "Share")
    return [
        {"op": "navigate", "pane": 0, "path": D},
        {"op": "navigate", "pane": 1, "path": S},
        # Drawn alone: nothing is copied.
        {"op": "clash", "label": "file clash: both sides, the newer marked, ↩ is Keep Both",
         "source": S + "/Budget 2027.xlsx", "target": D + "/Budget 2027.xlsx", "remaining": 4,
         "expect": {"title": "“Budget 2027.xlsx” is already in Selects", "sourceBadge": "NEWER · copying",
                    "targetBadge": "OLDER · there", "sourceSize": "22 B", "targetSize": "11 B",
                    "buttons": ["Skip", "Keep Both", "Keep Newer", "Replace", "Stop"], "defaultButton": "Keep Both",
                    "apply": "Do this for the other 4 clashes", "attached": True, "compact": False, "subtitle": "Replace moves the one"},
         "shot": "clash-01-file", "press": "Skip"},
        {"op": "clash", "label": "2 folders: Merge in place of Keep Newer, item counts, no tick for a lone clash",
         "source": S + "/Shoot", "target": D + "/Shoot",
         "expect": {"buttons": ["Skip", "Keep Both", "Merge", "Replace", "Stop"], "sourceSize": "3 items",
                    "targetSize": "3 items", "bothFolders": True, "apply": "", "compact": True, "noteFits": True,
                    "note": "Merge adds this folder's items to the one there, which keeps its own",
                    "subtitle": "Replace moves the whole folder already there to the Trash."},
         "shot": "clash-02-folder", "press": "Skip"},
        {"op": "clash", "label": "a file, with folders among the others: the sheet says what the tick does to them",
         "source": S + "/Budget 2027.xlsx", "target": D + "/Budget 2027.xlsx", "remaining": 11, "remainingFolders": 3,
         "expect": {"note": "3 of the other clashes are folders. With the box ticked, Keep Newer merges them", "noteFits": True},
         "shot": "clash-05-files-and-folders", "press": "Skip"},
        {"op": "clash", "label": "a folder, with files among the others: the tick covers folders only",
         "source": S + "/Shoot", "target": D + "/Shoot", "remaining": 11, "remainingFolders": 3,
         "expect": {"note": "it covers the other folders; files still ask", "noteFits": True, "compact": False},
         "shot": "clash-06-folder-ticked", "press": "Skip"},
        {"op": "clash", "label": "a move says moving; an older copy is marked older", "mode": "move",
         "source": S + "/cover.png", "target": D + "/cover.png", "remaining": 1,
         "expect": {"sourceBadge": "OLDER · moving", "targetBadge": "NEWER · there", "subtitle": "Moving from Incoming"},
         "shot": "clash-03-move", "press": "Skip"},

        # A real copy of 3 clashing items, answered once: Keep Newer for all. The newer budget replaces the old one,
        # the older cover is skipped, the Shoot folders merge, and inside them the newer a.txt wins: 1 sheet only.
        {"op": "autoConflict", "set": None},
        {"op": "startTransfer", "mode": "copy", "paths": [S + "/Budget 2027.xlsx", S + "/cover.png", S + "/Shoot"], "into": D},
        {"op": "clash", "label": "the copy waits on its sheet, attached to the window", "ms": 5000,
         "expect": {"sourceBadge": "NEWER · copying", "apply": "Do this for the other 2 clashes", "attached": True,
                    "note": "1 of the other clashes is a folder. With the box ticked, Keep Newer merges it", "noteFits": True},
         "press": "Keep Newer", "all": True},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "Keep Newer for all: the newer budget replaced the old, the older cover stayed",
         "fileText": {D + "/Budget 2027.xlsx": "budget, new and longer"}, "missing": D + "/cover 2.png"},
        {"op": "expect", "label": "and the folders merged: new items in, the folder's own kept, newer a.txt won",
         "exists": [D + "/Shoot/only-new.txt", D + "/Shoot/kept.txt", D + "/Shoot/Sub/deep.txt", D + "/Shoot/Sub/other.txt"],
         "fileText": {D + "/Shoot/a.txt": "a new"}, "missing": D + "/Shoot 2"},
        {"op": "expect", "label": "the copy left its sources alone", "exists": [S + "/Shoot/a.txt", S + "/cover.png"]},

        # A move: Merge on the folder sheet, then the clash inside gets its own sheet; Keep Both there.
        {"op": "startTransfer", "mode": "move", "paths": [C + "/Roll"], "into": D},
        {"op": "clash", "label": "move: the folder sheet", "ms": 5000, "expect": {"bothFolders": True, "sourceBadge": "moving"},
         "press": "Merge"},
        {"op": "clash", "label": "inside the merge: a sheet for x.txt, its tick for the clashes inside", "ms": 5000,
         "expect": {"title": "“x.txt” is already in Roll", "apply": "Do this for the other clashes inside", "bothFolders": False},
         "shot": "clash-04-inside", "press": "Keep Both"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "Merge + Keep Both: both x.txt in Selects/Roll, the emptied card folder gone",
         "fileText": {D + "/Roll/x.txt": "selects x", D + "/Roll/x 2.txt": "card x"}, "missing": C + "/Roll"},

        # Stop on the sheet stops the transfer; nothing more is copied.
        {"op": "startTransfer", "mode": "copy", "paths": [S + "/cover.png", S + "/Budget 2027.xlsx"], "into": D},
        {"op": "clash", "label": "Stop", "ms": 5000, "press": "Stop"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "Stop: the second item wasn't asked about or copied", "missing": [D + "/cover 2.png", D + "/Budget 2027 2.xlsx"]},

        # Settings: Keep Newer as a default.
        {"op": "settings", "set": {"defaultConflictChoice": "keepNewer"}, "label": "Keep Newer as the default policy loads"},
        {"op": "startTransfer", "mode": "copy", "paths": [S + "/Shoot"], "into": D},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "default Keep Newer: no sheet, the folder merged again (no Shoot 2)", "missing": D + "/Shoot 2"},

        # A volume without a Trash (a network share): the sheet says that Replace deletes, even with an answer set in Settings.
        {"op": "settings", "set": {"defaultConflictChoice": "replace"}},
        {"op": "noTrash", "folder": NT},
        {"op": "startTransfer", "mode": "move", "paths": [S + "/share/plan.txt", S + "/share/Set"], "into": NT},
        {"op": "clash", "label": "no Trash there: asked although Settings says Replace, and the sheet says it deletes", "ms": 5000,
         "expect": {"subtitle": "No Trash here: Replace deletes the one there for good."}, "shot": "clash-07-no-trash", "press": "Replace"},
        {"op": "clash", "label": "the folder too", "ms": 5000,
         "expect": {"subtitle": "No Trash here: Replace deletes the whole folder there for good."}, "shot": "clash-08-no-trash-folder",
         "press": "Replace"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "both replaced, the originals moved",
         "fileText": {NT + "/plan.txt": "new plan", NT + "/Set/in.txt": "new"}, "missing": [NT + "/Set/old.txt", S + "/share/plan.txt", S + "/share/Set"]},
        {"op": "noTrash"},
        {"op": "settings", "set": {"defaultConflictChoice": None}},
        {"op": "expect", "label": "memory under 125 MB after the sheets", "memoryBelowMB": 125},
    ]


def slow_suite(fx: dict) -> list:
    """Slow folders and network drives (SPEC 3.10; roadmap items 21 and 22). A fixture lists slowly and counts as on a network
    drive (the op slowFolder): the window isn't held, grey rows follow the files that have arrived in every view, and there
    are none in an ordinary folder. Thumbnails and the side preview stay off there until Show Preview or the setting."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    root = Path(A).parent / "NAS"
    photos, small = root / "Photos", root / "Notes"
    photos.mkdir(parents=True, exist_ok=True)
    small.mkdir(exist_ok=True)
    names = [f"photo-{i:02d}.png" for i in range(24)]
    for i, n in enumerate(names):
        (photos / n).write_bytes(png_bytes(120, 80, (10 * i, 100, 220 - 8 * i)))
    (small / "plan.txt").write_text("plan", encoding="utf-8")
    P, S = str(photos), str(small)

    def slowly(view: str, name: str) -> list:
        """Opens Photos slowly in a view: grey rows with the files so far, then the whole folder."""
        return [
            {"op": "slowFolder", "open": P, "heldMs": budget(250), "label": f"{view}: the window isn't held for a slow drive"},
            {"op": "expect", "label": f"{view}: the last folder's files are gone at once, and it doesn't say Empty folder", "visible": 0,
             "messageActions": [], "countContains": ["Loading…"], "countLacks": "0 items"},
            {"op": "wait", "ms": 1600},
            {"op": "expect", "label": f"{view}: files that have arrived, then grey ones", "view": view, "loading": "slow", "hasPlaceholders": True,
             "countContains": ["Loading…", "so far"], "messageActions": []},
            {"op": "a11y", "wait": 0, "label": f"{view}: accessible with grey rows"},
            {"op": "command", "id": "selectAll"},
            {"op": "shots", "name": name},
            {"op": "waitLoaded", "label": f"{view}: the grey ones go when it's done"},
            {"op": "expect", "label": f"{view}: the whole folder", "visible": 24, "loading": "no", "hasPlaceholders": False,
             "countContains": ["24 files"], "countLacks": "Loading"},
        ]

    return [
        {"op": "navigate", "pane": 1, "path": B},
        # An ordinary folder, 10,000 files too: no grey rows.
        {"op": "slowFolder", "open": fx["big"], "label": "an ordinary folder of 10,000 files"},
        {"op": "waitLoaded", "sawPlaceholders": False, "label": "never shows grey rows"},
        {"op": "expect", "label": "and lists whole", "visible": 10000, "selected": ["file-00000.txt"]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "slowFolder", "network": str(root), "slow": P, "batch": 4, "delayMs": 700},
        *slowly("list", "slow-01-list"),
        # Left while it lists: nothing of it lands in the next folder.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "slowFolder", "open": P},
        {"op": "wait", "ms": 900},
        {"op": "slowFolder", "open": S},
        {"op": "waitLoaded", "label": "another folder, opened while a slow one lists"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "shows its own files only", "path": S, "visible": 1, "selected": ["plan.txt"], "hasPlaceholders": False},
        # A choice made while it lists stays.
        {"op": "slowFolder", "open": P},
        # A folder gives its files in any order: wait for this one, however slow the Mac is.
        {"op": "waitLoaded", "arrived": names[1]},
        {"op": "select", "pane": 0, "names": [names[1]]},
        {"op": "waitLoaded"},
        {"op": "expect", "label": "a file selected while the folder lists stays selected", "selected": [names[1]]},
        # Thumbnails (item 21): off, and an image folder doesn't switch to them on its own.
        {"op": "expect", "label": "an image folder on a network drive opens as a list", "view": "list"},
        {"op": "command", "id": "viewThumbnails"},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "thumbnails there: the type's icon, no file is read, and it says why", "view": "thumbnails",
         "asksThumbnails": False, "statusContains": "Thumbnails are off on network drives"},
        {"op": "shots", "name": "slow-02-thumbnails-off"},
        {"op": "navigate", "pane": 0, "path": A},
        # Fewer at a time: the grey tiles are in the picture, not under the last visible row.
        {"op": "slowFolder", "slow": P, "batch": 2, "delayMs": 700},
        *slowly("thumbnails", "slow-03-thumbnails"),
        {"op": "slowFolder", "slow": P, "batch": 4, "delayMs": 700},
        {"op": "command", "id": "viewColumns"},
        {"op": "navigate", "pane": 0, "path": A},
        *slowly("columns", "slow-04-columns"),
        {"op": "command", "id": "viewList"},
        # A slow folder opened inside a view (bug 58): as a row of the list, then as the next column.
        {"op": "navigate", "pane": 0, "path": str(root)},
        {"op": "select", "pane": 0, "names": ["Photos"]},
        {"op": "slowFolder", "run": "expand", "heldMs": budget(250), "label": "list: the window isn't held for a slow folder opened in place"},
        {"op": "expect", "label": "1 grey row stands for its files", "rowNames": ["Notes", "Photos"], "hasPlaceholders": True, "selected": ["Photos"]},
        {"op": "command", "id": "selectAll"},
        {"op": "expect", "label": "and it can't be selected", "selected": ["Notes", "Photos"]},
        {"op": "select", "pane": 0, "names": ["Photos"]},
        {"op": "shots", "name": "slow-08-inside-list"},
        {"op": "wait", "ms": 6000},
        {"op": "expect", "label": "then they're all there, the selection kept", "rowNames": ["Notes", "Photos", *names], "hasPlaceholders": False, "selected": ["Photos"]},
        {"op": "command", "id": "collapse"},
        {"op": "command", "id": "viewColumns"},
        {"op": "select", "pane": 0, "names": ["Notes"]},
        {"op": "slowFolder", "select": "Photos", "heldMs": budget(250), "label": "columns: nor for the next column"},
        {"op": "expect", "label": "grey rows in the new column", "hasPlaceholders": True, "columnsSelected": [["Photos"], []]},
        {"op": "key", "keys": "right"},
        {"op": "shots", "name": "slow-09-inside-columns"},
        {"op": "wait", "ms": 6000},
        {"op": "expect", "label": "the files come, and the first is selected: → went in before them", "hasPlaceholders": False, "columnsSelected": [["Photos"], [names[0]]]},
        # Left while it lists.
        {"op": "key", "keys": "left"},
        {"op": "select", "pane": 0, "names": ["Notes"]},
        {"op": "slowFolder", "select": "Photos"},
        {"op": "select", "pane": 0, "names": ["Notes"]},
        {"op": "wait", "ms": 6000},
        {"op": "expect", "label": "a slow column that was left never lands in another", "hasPlaceholders": False, "columnsSelected": [["Notes"], []]},
        {"op": "command", "id": "viewList"},
        {"op": "navigate", "pane": 0, "path": P},
        {"op": "waitLoaded"},
        # The side preview.
        {"op": "select", "pane": 0, "names": [names[2]]},
        {"op": "command", "id": "togglePreview"},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "the preview is off, with a button; the details don't open the image", "previewOff": True, "previewShows": "",
         "previewContains": [names[2], "Kind: ", "Size: "], "previewLacks": ["Dimensions"]},
        {"op": "shots", "name": "slow-05-preview-off"},
        *audited("the preview switched off, with its button", names=["Show Preview"]),
        {"op": "showPreview", "label": "a click on Show Preview"},
        {"op": "wait", "ms": 900},
        {"op": "expect", "label": "shows this file, with its dimensions", "previewOff": False, "previewShows": names[2],
         "previewContains": ["Dimensions: 120 × 80 px"]},
        {"op": "select", "pane": 0, "names": [names[3]]},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "the next file is off again", "previewOff": True, "previewShows": ""},
        {"op": "select", "pane": 0, "names": [names[2]]},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "the one asked for still shows", "previewOff": False, "previewShows": names[2]},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["IMG01.png"]},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "a file on this Mac previews as always", "previewOff": False, "previewShows": "IMG01.png"},
        # The switch.
        {"op": "settingsShots", "pane": "browsing/networkPreviews", "name": "slow-06-settings"},
        {"op": "settingsSet", "key": "networkPreviews", "value": True},
        {"op": "settings", "expect": {"networkPreviews": True}},
        {"op": "navigate", "pane": 0, "path": P},
        {"op": "select", "pane": 0, "names": [names[3]]},
        {"op": "wait", "ms": 900},
        {"op": "expect", "label": "Settings > Browsing on: network files preview", "previewOff": False, "previewShows": names[3]},
        {"op": "command", "id": "viewThumbnails"},
        {"op": "wait", "ms": 900},
        {"op": "expect", "label": "and have thumbnails", "view": "thumbnails", "asksThumbnails": True},
        {"op": "shots", "name": "slow-07-previews-on"},
        {"op": "settingsSet", "key": "networkPreviews", "value": False},
        {"op": "wait", "ms": 700},
        {"op": "expect", "label": "and off again", "previewOff": True},
        {"op": "command", "id": "viewList"},
        {"op": "command", "id": "togglePreview"},
        {"op": "slowFolder", "clear": True},
    ]


def access_suite(fx: dict) -> list:
    """Per-folder access (SPEC 3.6, roadmap R1a): a folder macOS privacy refuses shows a calm message with Grant Access…
    and Open Privacy Settings (Files & Folders, never the Full Disk Access link macOS 27.3 removed). A grant lists it
    again and lands in state.json and Settings > General; − there forgets it. QA can't answer macOS's prompt, so
    the op folderAccess lists a fixture folder as refused and grants it without the panel."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    private = Path(A).parent / "Private Notes"
    (private / "inside").mkdir(parents=True, exist_ok=True)
    (private / "plan.txt").write_text("private\n")
    (private / "inside" / "notes.txt").write_text("inside\n")
    P = str(private)
    files_and_folders = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    return [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "folderAccess", "deny": P},
        {"op": "navigate", "pane": 0, "path": P},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "a folder macOS refuses: a calm message, not an error", "pane": 0, "refusal": "privacy",
         "messageContains": "can't see this folder yet", "visible": 0},
        {"op": "expect", "label": "no count for a refused folder: Unavailable, not 0 items", "pane": 0,
         "countContains": ["Unavailable"], "countLacks": "0 items", "statusBar": "Unavailable"},
        {"op": "expect", "label": "the message says nothing is broken and names the folder", "pane": 0,
         "messageContains": "“Private Notes” private until you allow it. Nothing is broken."},
        {"op": "expect", "label": "Grant Access… first, then Open Privacy Settings", "pane": 0,
         "messageActions": ["Grant Access…", "Open Privacy Settings"]},
        {"op": "shots", "name": "access-01-refused"},
        # The narrowest window: the 2 buttons stack inside the pane instead of running past its edges.
        {"op": "window", "width": 640, "height": 900},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "in a narrow pane the message is whole and both buttons stay inside it", "pane": 0,
         "messageFits": True, "messageButtonsInside": True},
        {"op": "shots", "name": "access-01-refused-narrow"},
        {"op": "window", "width": 1400, "height": 900},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "at full width the buttons sit side by side inside the pane", "pane": 0, "messageButtonsInside": True},
        {"op": "messageAction", "pane": 0, "index": 1},
        {"op": "expect", "label": "Open Privacy Settings opens Files & Folders, not the removed Full Disk Access link",
         "privacyURL": files_and_folders},
        {"op": "expect", "label": "the other pane is untouched", "pane": 1, "path": B, "refusal": "", "messageActions": []},
        # Grant Access… as the open panel would leave it: the folder kept, both refused and listed again.
        {"op": "folderAccess", "grant": P},
        {"op": "expect", "label": "granted: the folder lists, the message goes", "pane": 0, "path": P, "visible": 2,
         "refusal": "", "messageActions": []},
        {"op": "expect", "label": "state.json keeps the granted folder", "grants": [P]},
        {"op": "settingsShots", "pane": "general/folderGrants", "name": "access-02-settings"},
        {"op": "expect", "label": "Settings > General lists it", "settingsAccessRows": [P]},
        # − in Settings forgets it.
        {"op": "settingsSet", "key": "accessRows", "value": []},
        {"op": "expect", "label": "− in Settings > General forgets the folder", "grants": [], "settingsAccessRows": []},
        {"op": "settingsShots", "pane": "general/folderGrants", "name": "access-03-settings-empty"},
        # A subfolder of a refused protected folder shows the same calm state; a refused folder next to it doesn't spread.
        {"op": "folderAccess", "deny": P + "/inside"},
        {"op": "navigate", "pane": 0, "path": P + "/inside"},
        {"op": "wait", "ms": 200},
        {"op": "expect", "label": "a refused subfolder: the same calm message", "pane": 0, "refusal": "privacy",
         "messageActions": ["Grant Access…", "Open Privacy Settings"]},
        {"op": "folderAccess", "grant": P},
        {"op": "expect", "label": "granting the folder above covers the subfolder", "pane": 0, "refusal": "", "visible": 1,
         "messageActions": []},
        {"op": "folderAccess", "revoke": P},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "expect", "label": "an ordinary folder: no refusal", "pane": 0, "refusal": "", "grants": []},
        {"op": "expect", "label": "memory within the 125 MB budget after the access steps", "memoryBelowMB": 125},
    ]


SETTINGS_SECTIONS = ("general", "window", "sidebar", "look", "browsing", "copies", "files", "tools")


def settings_suite(fx: dict) -> list:
    """Settings (SPEC 8, items 35, 75 and 76): 8 sections, each page drawn whole in light and dark (settings-<section>-…png)
    and as the window shows it; every setting on the list has its control, its sentence and a way to it by search and by
    menu; then each kind of control driven as a click and checked against the window, settings.json and state.json. Only
    the fixture folders."""
    A, B, pics = fx["A"], fx["B"], fx["pics"]
    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        # A file from before item 35: the keys that went load without a word, and the rest still count.
        {"op": "settings", "set": {"transferHistory": False, "verifyAlgorithm": "md5", "dividerGrip": False, "sizeRefreshDelay": 2.5, "gitStatus": False},
         "label": "settings.json with settings this version no longer has"},
        {"op": "settingsControls", "want": {"gitStatus": False}, "label": "loads, and Settings shows the ones it has"},
        {"op": "settingsSet", "key": "gitStatus", "value": True},
        {"op": "settingsList", "label": "every setting: 1 control, 1 sentence, found by its name, opened and tinted by its id",
         "captions": {"sidebarVisible": "(⌘B)", "searchScope": "(⌥⌘S)", "toolbarVisible": "change its buttons."}},
    ]
    for pane in SETTINGS_SECTIONS:
        steps += [{"op": "settingsPane", "id": pane, "name": f"settings-{pane}"},
                  {"op": "settingsShots", "pane": pane, "name": f"settings-window-{pane}"}]
    steps += [
        # Window: the layout toggles run the window's own commands.
        {"op": "settingsSet", "key": "toolbarVisible", "value": False},
        {"op": "expect", "label": "Settings > Window hides the toolbar", "toolbar": False},
        {"op": "shots", "name": "settings-effect-no-toolbar"},
        {"op": "settingsSet", "key": "toolbarVisible", "value": True},
        {"op": "expect", "label": "and shows it again", "toolbar": True},
        {"op": "settingsSet", "key": "toolbarLabels", "value": True},
        {"op": "expect", "label": "Settings > Window > Words beside toolbar icons puts them beside the icons", "toolbarLabels": True},
        {"op": "settingsSet", "key": "toolbarLabels", "value": False},
        {"op": "expect", "label": "and takes them away", "toolbarLabels": False},
        {"op": "settingsSet", "key": "sidebarVisible", "value": False},
        {"op": "expect", "label": "Settings > Window hides the sidebar", "sidebar": False},
        {"op": "settingsSet", "key": "sidebarVisible", "value": True},
        {"op": "expect", "label": "and shows it again", "sidebar": True},
        {"op": "settingsSet", "key": "sidebarWidth", "value": 340},
        {"op": "expect", "label": "the sidebar width slider sets the width", "sidebarWidth": 340},
        {"op": "settingsSet", "key": "sidebarWidth", "value": 999},
        {"op": "expect", "label": "the width stops at 480", "sidebarWidth": 480},
        {"op": "settingsSet", "key": "sidebarWidth", "value": 260},
        {"op": "settingsSet", "key": "previewVisible", "value": True},
        {"op": "expect", "label": "Settings > Window shows the preview pane", "preview": True},
        {"op": "shots", "name": "settings-effect-preview"},
        {"op": "settingsSet", "key": "previewVisible", "value": False},
        {"op": "expect", "label": "and hides it", "preview": False},
        {"op": "settingsSet", "key": "dualPane", "value": False},
        {"op": "expect", "label": "Settings > Window: single pane", "dual": False},
        {"op": "settingsSet", "key": "dualPane", "value": True},
        {"op": "expect", "label": "and dual pane again", "dual": True},
        {"op": "dragDivider", "fraction": 0.3},
        {"op": "command", "id": "equalPanes"},
        # Browsing: list columns, the same list as the header's menu.
        {"op": "settingsSet", "key": "column.added", "value": True},
        {"op": "expect", "label": "a column checkbox adds the column", "columns": ["name", "size", "modified", "kind", "added"]},
        {"op": "shots", "name": "settings-effect-date-added-column"},
        {"op": "settingsSet", "key": "column.kind", "value": False},
        {"op": "expect", "label": "and another takes one away", "columns": ["name", "size", "modified", "added"]},
        {"op": "settingsSet", "key": "column.kind", "value": True},
        {"op": "settingsSet", "key": "column.added", "value": False},
        {"op": "expect", "label": "back to the defaults", "columns": ["name", "size", "modified", "kind"]},
        # Sidebar: favourites and jumps edited in their tables.
        {"op": "settingsSet", "key": "favourites", "value": [["A", A], ["B", B], ["Pictures", pics]]},
        {"op": "expect", "label": "a favourite added in Settings", "favourites": ["A", "B", "Pictures"]},
        {"op": "settingsSet", "key": "favourites", "value": [["Pictures", pics], ["A", A], ["B", B]]},
        {"op": "expect", "label": "favourites reordered", "favourites": ["Pictures", "A", "B"]},
        {"op": "settingsSet", "key": "favourites", "value": [["A", A], ["", B]]},
        {"op": "expect", "label": "a removed favourite goes, an emptied name takes the folder's", "favourites": ["A", "B"]},
        {"op": "settingsSet", "key": "jumps", "value": [["k", A], ["P", pics]]},
        {"op": "expect", "label": "jumps: letters lower-cased", "jumps": {"k": A, "p": pics}},
        {"op": "settingsSet", "key": "jumps", "value": [["k", A], ["p", pics], ["!!", B]]},
        {"op": "expect", "label": "jumps: a bad letter is refused, nothing lost", "jumps": {"k": A, "p": pics}},
        {"op": "settingsSet", "key": "jumps", "value": [["k", A], ["k", pics]]},
        {"op": "expect", "label": "jumps: a duplicate letter is refused, nothing lost", "jumps": {"k": A, "p": pics}},
        {"op": "settingsShots", "pane": "sidebar/favourites", "name": "settings-sidebar-edited"},
        {"op": "settingsSet", "key": "jumps", "value": [["k", A], ["a", B]]},
    ]
    steps += [
        # A typing mistake in settings.json: the settings in use stay, and nothing is written over the file.
        {"op": "settingsFile", "do": "break", "label": "settings.json edited by hand, with a mistake"},
        {"op": "expect", "label": "the settings in use stay, and a message says what's wrong", "favourites": ["A", "B"],
         "jumps": {"k": A, "a": B}, "statusContains": "settings.json"},
        {"op": "settingsSet", "key": "toolbarLabels", "value": True},
        {"op": "expect", "label": "a change in Settings isn't taken, and says why", "toolbarLabels": False, "statusContains": "Not saved"},
        {"op": "settingsControls", "want": {"toolbarLabels": False}, "label": "its switch goes back"},
        {"op": "settingsFile", "do": "same", "label": "the file is as it was left"},
        {"op": "settingsShots", "pane": "window", "name": "settings-with-a-mistake"},
        {"op": "settingsFile", "do": "fix", "label": "the mistake fixed"},
        {"op": "settingsSet", "key": "toolbarLabels", "value": True},
        {"op": "expect", "label": "changes are saved again, nothing lost", "toolbarLabels": True, "favourites": ["A", "B"], "jumps": {"k": A, "a": B}},
        {"op": "settingsSet", "key": "toolbarLabels", "value": False},
    ]
    steps += resizable_panels_steps(fx)
    return steps


def resizable_panels_steps(fx: dict) -> list:
    """Settings, Get Info and Batch Rename are resizable (DJ, 21st December 2026): each opens whole, scrolls instead of
    clipping, stops at a minimum, and keeps the size it was left at in state.json (panelSizes). Shot in light and dark."""
    A = fx["A"]
    return [
        # Settings: the 8 sections down the left: every one is listed and every page can be reached at the first-open size.
        {"op": "panelSize", "panel": "settings", "forget": True},
        {"op": "settingsShow", "pane": "general"},
        {"op": "settingsFit", "label": "Settings lists every section, every page whole or scrolling"},
        {"op": "settingsShots", "pane": "general", "name": "panels-settings-default", "keepOpen": True},
        # A click on a section's row shows its page, and the window takes its name.
        {"op": "settingsFind", "query": "", "listed": list(SETTINGS_SECTIONS), "click": "look", "shown": "look",
         "label": "8 sections; a click on Look shows its page"},
        # The search field finds the settings themselves, each with where it lives; the page stays until one is picked.
        {"op": "settingsFind", "query": "check copies", "first": "verifyCopies", "place": "Copies and moves › Safety", "shown": "look",
         "label": "searching \"check copies\" finds the setting and says where it is"},
        {"op": "shots", "target": "settings", "name": "panels-settings-search"},
        {"op": "settingsFind", "query": "check copies", "click": "verifyCopies", "shown": "copies", "label": "a click opens its page"},
        {"op": "settingsAt", "setting": "verifyCopies", "pane": "copies", "label": "on that setting, tinted"},
        {"op": "shots", "target": "settings", "name": "panels-settings-found"},
        {"op": "settingsFind", "query": "vim", "first": "vimKeys", "place": "Tools and keys › Keys", "return": True, "shown": "tools",
         "label": "Return opens the first one found"},
        {"op": "settingsAt", "setting": "vimKeys", "pane": "tools", "label": "scrolled to, at the end of a long page"},
        {"op": "wait", "ms": 1700},
        {"op": "settingsAt", "setting": "vimKeys", "pane": "tools", "tinted": False, "label": "the tint goes after a moment"},
        {"op": "settingsFind", "query": "spotlight", "first": "searchEngine", "label": "a word in a menu's choices or a sentence counts too"},
        {"op": "settingsFind", "query": "zip", "first": "openZipsInFilee", "label": "\"zip\" finds Open zips in Filee"},
        {"op": "settingsFind", "query": "DÁRK mode", "has": ["theme"], "label": "capitals and accents don't matter"},
        {"op": "settingsFind", "query": "no such setting", "listed": [], "shown": "tools", "label": "no match: the list says so, the page stays"},
        {"op": "shots", "target": "settings", "name": "panels-settings-no-match"},
        {"op": "settingsFind", "query": "", "listed": list(SETTINGS_SECTIONS), "label": "clearing the search lists the sections again"},
        # At its minimum the list and every pane still scroll to their last row (a 1280x800 laptop shows far more).
        {"op": "panelSize", "panel": "settings", "size": [300, 100], "expect": [700, 240],
         "label": "Settings stops at its minimum, 700 x 240"},
        {"op": "settingsFit", "label": "at the minimum the list and every pane scroll to their last row"},
        {"op": "settingsShots", "pane": "look", "name": "panels-settings-minimum", "keepOpen": True},
        # Wider and taller (sizes that fit CI's 1024 x 768 screen: AppKit keeps a window on its screen): the lists stretch, the size is kept, and every pane keeps the user's size.
        {"op": "panelSize", "panel": "settings", "size": [900, 500], "expect": [900, 500], "saved": "{900, 500}",
         "label": "Settings resizes and state.json keeps the size"},
        {"op": "settingsFit", "listsAtLeast": 600, "label": "at 900 wide the Favourites and Jumps lists stretch"},
        {"op": "settingsShots", "pane": "sidebar", "name": "panels-settings-wide-sidebar", "keepOpen": True},
        {"op": "settingsShow", "pane": "look"},
        {"op": "panelSize", "panel": "settings", "expect": [900, 500], "label": "another pane keeps the size the user chose"},
        # A closed window waits a minute, so opening it again is instant, and is then dropped; either way it opens as it was left.
        {"op": "settingsReopen", "keepFor": 60, "after": 0.5, "dropped": False, "label": "closed and opened again soon: the same window"},
        {"op": "settingsReopen", "keepFor": 1, "after": 1.6, "dropped": True, "label": "after the wait the closed window is dropped"},
        {"op": "settingsReopen", "label": "closed and opened again: a new window, same section, same size"},
        {"op": "settingsReopen", "field": "terminalApp", "typed": "Terminal", "label": "words typed and not sent are kept when Settings closes"},
        {"op": "settingsSet", "key": "terminalApp", "value": "iTerm"},
        {"op": "settingsShots", "pane": "look/locationColours", "name": "panels-settings-wide-colours"},
        {"op": "panelSize", "panel": "settings", "forget": True},
        # Get Info.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "key", "keys": "cmd+i"},  # the settings suite hides the top bar earlier
        {"op": "wait", "ms": 500},
        {"op": "panelSize", "panel": "info", "size": [600, 520], "expect": [600, 520], "saved": "{600, 520}",
         "label": "Get Info resizes and state.json keeps the size"},
        {"op": "shots", "target": "info", "name": "panels-info-wide"},
        {"op": "panelSize", "panel": "info", "size": [100, 100], "expect": [320, 240], "label": "Get Info stops at 320 x 240"},
        {"op": "infoClose"},
        {"op": "panelSize", "panel": "info", "forget": True},
        # Batch Rename: the fields stay, the list of names grows with the sheet.
        {"op": "select", "pane": 0, "names": ["IMG01.png", "IMG02.png", "IMG03.png"]},
        {"op": "key", "keys": "cmd+r"},
        {"op": "wait", "ms": 400},
        {"op": "panelSize", "panel": "rename", "size": [960, 560], "expect": [960, 560], "listAtLeast": [910, 340],
         "label": "Batch Rename resizes and its list of names grows"},
        {"op": "renameFill", "base": "YYMMDD-world-summit-ai"},
        {"op": "shots", "target": "rename", "name": "panels-rename-wide"},
        {"op": "panelSize", "panel": "rename", "size": [500, 300], "expect": [760, 400], "label": "Batch Rename stops at 760 x 400"},
        {"op": "renameCancel"},
        {"op": "wait", "ms": 300},
        {"op": "panelSize", "panel": "rename", "saved": "{760, 400}", "label": "closing Batch Rename keeps its size"},
        {"op": "panelSize", "panel": "rename", "forget": True},
        {"op": "expect", "label": "Cancel renamed nothing", "exists": [A + "/IMG01.png", A + "/IMG02.png", A + "/IMG03.png"]},
    ]


def actions_suite(fx: dict) -> list:
    """File actions (SPEC 5.1, 5.5): Delete Immediately, the Share menu and Connect to Server, each reached by mouse
    (menu bar, right-click), checked, and shot in light and dark. Deletes only fixture files; Connect to Server
    checks and remembers addresses without mounting anything (QA never touches the network)."""
    A, B = fx["A"], fx["B"]
    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        # The menu bar: each command where a mouse finds it.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "mainMenu", "menu": "File", "has": ["Move to Trash", "Delete Immediately…", "Share…"],
         "enabled": ["Delete Immediately…", "Share…"], "label": "File menu: Delete Immediately… and Share, enabled with a selection"},
        {"op": "mainMenu", "menu": "Go", "has": ["Connect to Server…"], "label": "Go menu: Connect to Server…"},
        {"op": "mainMenu", "menu": "Go", "keys": {"Connect to Server…": "cmd+k", "Command Palette…": "shift+cmd+p"},
         "label": "Connect to Server is cmd+k (as in Finder), the palette shift+cmd+p"},
        {"op": "key", "keys": "shift+cmd+p"},
        {"op": "expect", "label": "shift+cmd+p opens the command palette", "palette": True},
        {"op": "paletteKey", "keys": "shift+cmd+p"},
        {"op": "expect", "label": "and shift+cmd+p in the palette closes it", "palette": False},
        {"op": "contextPick", "pane": 0, "has": ["Move to Trash", "Delete Immediately…", "Share…"],
         "separatorBefore": ["Delete Immediately…"],
         "label": "right-click on a file: Share, and Delete Immediately… apart from Move to Trash"},
        {"op": "contextPick", "pane": 0, "empty": True, "has": ["Connect to Server…"],
         "label": "right-click on the empty area: Connect to Server…"},

        # Delete Immediately: Cancel is the default button, and Cancel keeps the file.
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "alertShot", "kind": "deleteNow", "name": "actions-01-delete-one", "defaultButton": "Cancel",
         "label": "Delete Immediately asks first; Return presses Cancel"},
        {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md", "IMG01.png"]},
        {"op": "alertShot", "kind": "deleteNow", "name": "actions-02-delete-three", "defaultButton": "Cancel",
         "label": "3 items: the question counts them"},
        {"op": "noTrash", "confirm": False},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "command", "id": "deleteNow"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "Cancel: alpha.txt stays", "exists": A + "/alpha.txt"},
        {"op": "noTrash", "confirm": True},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "contextPick", "pane": 0, "pick": "Delete Immediately…", "label": "right-click > Delete Immediately…"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "Delete: alpha.txt is gone, not in the Trash", "missing": A + "/alpha.txt",
         "statusContains": "for good"},
        {"op": "shots", "name": "actions-03-deleted"},
        {"op": "select", "pane": 0, "names": ["beta.md", "IMG01.png"]},
        {"op": "mainMenu", "menu": "File", "has": ["Delete Immediately…"]},
        {"op": "command", "id": "deleteNow"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "2 items deleted at once", "missing": [A + "/beta.md", A + "/IMG01.png"]},
        # A folder goes whole, after the same question.
        {"op": "select", "pane": 0, "names": ["sub"]},
        {"op": "command", "id": "deleteNow"},
        {"op": "wait", "ms": 800},
        {"op": "expect", "label": "a folder and what it holds", "missing": A + "/sub"},
        {"op": "noTrash"},

        # Share: the system's share menu (AirDrop, Mail, Messages…) for the selection.
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "contextPick", "pane": 0, "has": ["Share…"], "label": "right-click on an image: Share"},
        {"op": "shots", "name": "actions-04-share-selection"},

        # Connect to Server: the window, then addresses as typed. Nothing is mounted in QA.
        {"op": "alertShot", "kind": "connect", "name": "actions-05-connect-empty", "defaultButton": "Connect",
         "label": "Connect to Server: Connect is the default button"},
        {"op": "connectServer", "address": "nas.local/Projects", "recentFirst": "smb://nas.local/Projects",
         "label": "no scheme means SMB, and the address is remembered"},
        {"op": "connectServer", "address": "smb://ann:secret@studio-nas.local/Team Share",
         "recentFirst": "smb://ann@studio-nas.local/Team Share", "recentLacks": "secret",
         "label": "a password is never kept in the recent list"},
        {"op": "connectServer", "address": "ftp://archive.example.org", "recentFirst": "ftp://archive.example.org",
         "label": "FTP is handed to macOS"},
        {"op": "connectServer", "address": "sftp://deploy@web-01", "accepted": False, "recentFirst": "ftp://archive.example.org",
         "recentLacks": "sftp", "label": "SFTP: a message that it comes later, and not kept in the recent list"},
        {"op": "expect", "label": "the SFTP message says so", "statusContains": "SFTP"},
        {"op": "connectServer", "address": "gopher://old.host", "accepted": False, "recentFirst": "ftp://archive.example.org",
         "label": "an unknown scheme is refused and not remembered"},
        {"op": "expect", "label": "and says which schemes work", "statusContains": "smb://"},
        {"op": "alertShot", "kind": "connect", "name": "actions-06-connect-recent", "defaultButton": "Connect",
         "label": "Connect to Server with the recent servers listed"},

        # Settings > Files and menus: off, Delete Immediately is hidden everywhere; on, it's back.
        {"op": "settingsShots", "pane": "files/deleteImmediately", "name": "actions-07-settings-on"},
        {"op": "settingsControls", "want": {"deleteImmediately": True}, "label": "Settings > Files and menus: Delete Immediately on by default"},
        {"op": "settingsSet", "key": "deleteImmediately", "value": False},
        {"op": "select", "pane": 0, "names": ["IMG02.png"]},
        {"op": "mainMenu", "menu": "File", "has": ["Move to Trash", "Share…"], "lacks": ["Delete Immediately…"],
         "label": "switched off: File menu without Delete Immediately"},
        {"op": "contextPick", "pane": 0, "has": ["Move to Trash"], "lacks": ["Delete Immediately…"],
         "label": "and the right-click menu without it"},
        {"op": "noTrash", "confirm": True},
        {"op": "command", "id": "deleteNow"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "⌥⌘⌫ with the switch off deletes nothing, and says so", "exists": A + "/IMG02.png",
         "statusContains": "Delete Immediately is off"},
        {"op": "shots", "name": "actions-09-turned-off"},
        {"op": "toastAction"},
        {"op": "settingsAt", "setting": "deleteImmediately", "pane": "files", "label": "the message's Open Settings opens that switch"},
        {"op": "noTrash"},
        {"op": "settingsShots", "pane": "files/deleteImmediately", "name": "actions-08-settings-off"},
        {"op": "settings", "set": {"deleteImmediately": True}, "label": "settings.json turns it on again"},
        {"op": "settingsControls", "want": {"deleteImmediately": True}, "label": "and the switch shows it"},
        {"op": "mainMenu", "menu": "File", "has": ["Delete Immediately…", "Share…"], "label": "and the File menu has it again"},
        {"op": "mainMenu", "menu": "Go", "has": ["Connect to Server…"]},
    ]
    return steps


def write_recovery_journal(home: Path, fx: dict):
    """What a crash leaves (SPEC 5.6), before Filee starts: 3 transfers of a process that no longer runs.
    1: a copy stopped in its 2nd item ("04 Build", half copied into B). 2: a Replace stopped while staging its copy.
    3: a copy to a disk that isn't the one now mounted at its path."""
    src = Path(fx["A"]).parent / "crash-src"
    b = Path(fx["B"])
    (src / "04 Build").mkdir(parents=True, exist_ok=True)
    for i in range(1, 4):
        (src / "04 Build" / f"{i}.bin").write_bytes(b"\1" * 4096)
    (src / "notes.txt").write_text("notes", encoding="utf-8")
    (src / "later.txt").write_text("later", encoding="utf-8")
    (src / "photo.raw").write_text("new photo", encoding="utf-8")
    (b / "notes.txt").write_text("notes", encoding="utf-8")       # done before the crash
    (b / "04 Build").mkdir(exist_ok=True)
    (b / "04 Build" / "1.bin").write_bytes(b"\1" * 4096)          # the partial copy
    (b / "photo.raw").write_text("old photo", encoding="utf-8")
    (b / ".filee-replace-qa000001").write_text("new ph", encoding="utf-8")  # the Replace's half-staged copy
    journal = home / "run" / "journal"
    journal.mkdir(parents=True, exist_ok=True)

    def entry(n, sources, cursor, phase, target, landing, volume=None, done=0, total=0):
        plan = {"id": f"qa-{n}", "mode": "copy", "sources": [str(x) for x in sources], "destinationFolder": str(b),
                "destinationVolumeName": "DJ_SSD", "pid": 99999, "started": f"2026-12-21T06:0{n}:00Z"}
        if volume:
            plan["destinationVolume"] = volume
        state = {"cursor": cursor, "phase": phase, "target": str(target), "landing": str(landing),
                 "bytesDone": done, "bytesTotal": total, "failed": []}
        (journal / f"qa-{n}.plan.json").write_text(json.dumps(plan), encoding="utf-8")
        (journal / f"qa-{n}.state").write_bytes(json.dumps(state).encode().ljust(16384, b" "))

    entry(1, [src / "notes.txt", src / "04 Build", src / "later.txt"], 1, "copying", b / "04 Build", b / "04 Build",
          done=1_288_490_188, total=2_040_109_465)
    entry(2, [src / "photo.raw"], 0, "copying", b / "photo.raw", b / ".filee-replace-qa000001")
    entry(3, [src / "later.txt"], 0, "copying", b / "later.txt", b / "later.txt", volume="00000000-0000-0000-0000-000000000000")


def recovery_suite(fx: dict) -> list:
    """Transfers that survive a crash, and safe quit and eject (SPEC 5.6). The journal of 3 interrupted transfers is
    written before launch (write_recovery_journal); every button is clicked, every question answered without a
    dialog, with shots in light and dark. QA never quits or ejects for real."""
    A, B, pics = fx["A"], fx["B"], fx["pics"]
    src = str(Path(A).parent / "crash-src")
    sub = A + "/sub"
    return [
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "navigate", "pane": 1, "path": A},
        # The rows a crash leaves, at launch.
        {"op": "safety", "label": "3 interrupted transfers, 3 rows above the status bar", "recoveries": 3, "running": 0,
         "detailContains": "“04 Build” (2 of 3) to DJ_SSD stopped at 63% (1.20 GB of 1.90 GB). The copied part is kept aside."},
        {"op": "shots", "name": "recovery-01-rows"},
        {"op": "expect", "label": "nothing changed on disk before a click", "exists": [B + "/04 Build/1.bin", B + "/.filee-replace-qa000001"]},
        # 3: another disk at the destination's path: only Forget; ✕ (Later) keeps the record for the next launch.
        {"op": "safety", "label": "another disk at its path: the row says so, only Forget", "detailContains": "Another disk is mounted where DJ_SSD was"},
        {"op": "recovery", "index": 2, "press": "Later", "label": "✕ is Later"},
        {"op": "safety", "label": "Later: the row goes, its record stays", "recoveries": 2, "journalFiles": 6},
        # 2: a Replace stopped while staging: Remove Partial Copy keeps the old photo.
        {"op": "recovery", "index": 1, "press": "Remove Partial Copy", "label": "Remove Partial Copy"},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "the half-staged copy went to the Trash, the old photo stays",
         "missing": B + "/.filee-replace-qa000001", "exists": B + "/photo.raw"},
        # 1: Resume copies the stopped item again and the one not started, not the one done.
        {"op": "recovery", "index": 0, "press": "Resume", "label": "Resume"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "Resume: the stopped folder whole, the next item copied",
         "exists": [B + "/04 Build/3.bin", B + "/later.txt", B + "/notes.txt"]},
        {"op": "expect", "label": "and the item done before the crash isn't copied twice", "missing": B + "/notes 2.txt"},
        {"op": "safety", "label": "only the record kept for later is left", "recoveries": 0, "journalFiles": 2},
        {"op": "shots", "name": "recovery-02-after"},

        # A running copy writes its record, and removes it when it ends.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt", A + "/beta.md", A + "/IMG01.png"], "into": pics, "pauseMs": 1200},
        {"op": "wait", "ms": 400},
        {"op": "safety", "label": "a running copy has its record in run/journal", "running": 1, "journalFiles": 4, "journalContains": '"cursor"'},
        {"op": "alertShot", "kind": "quit", "name": "recovery-03-quit", "defaultButton": "Wait, Then Quit",
         "label": "quit while copying asks; Return waits"},
        {"op": "quitAsk", "answer": "keep", "reply": "cancel", "label": "Don't Quit: Filee stays"},
        {"op": "safety", "label": "and the copy goes on", "running": 1, "wouldQuit": False},
        {"op": "quitAsk", "answer": "wait", "reply": "cancel", "label": "Wait, Then Quit: Filee stays until it's done"},
        {"op": "safety", "label": "not yet quitting", "wouldQuit": False},
        {"op": "waitTransfers"},
        {"op": "safety", "label": "the copy finished, then the quit goes through, record gone", "wouldQuit": True, "running": 0, "journalFiles": 2},
        {"op": "expect", "label": "all 3 copied", "exists": [pics + "/alpha.txt", pics + "/beta.md", pics + "/IMG01.png"]},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt", A + "/beta.md", A + "/IMG02.png"], "into": sub, "pauseMs": 1500},
        {"op": "wait", "ms": 400},
        {"op": "quitAsk", "answer": "cancel", "reply": "cancel", "label": "Cancel Copies"},
        {"op": "waitTransfers"},
        {"op": "safety", "label": "cancelled cleanly, then the quit goes through, record gone", "wouldQuit": True, "running": 0, "journalFiles": 2},
        {"op": "expect", "label": "the cancelled copy left nothing half-done", "missing": [sub + "/alpha.txt", sub + "/IMG02.png"]},

        # Eject: a disk a copy uses asks first.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png", A + "/IMG03.png"], "into": B, "pauseMs": 3000},  # long enough for a slow Mac to draw the question
        {"op": "wait", "ms": 400},
        {"op": "alertShot", "kind": "eject", "volume": "B", "name": "recovery-04-eject", "defaultButton": "Wait, Then Eject",
         "label": "eject during a copy asks; Return waits"},
        {"op": "ejectAsk", "root": pics, "answer": "keep", "label": "another disk ejects at once"},
        {"op": "safety", "label": "no copy uses it: ejected at once", "ejected": True},
        {"op": "ejectAsk", "root": B, "answer": "keep", "label": "Don't Eject"},
        {"op": "safety", "label": "Don't Eject: the disk stays, the copy goes on", "ejected": False, "running": 1},
        {"op": "ejectAsk", "root": B, "answer": "wait", "label": "Wait, Then Eject"},
        {"op": "safety", "label": "not yet", "ejected": False},
        {"op": "waitTransfers"},
        {"op": "safety", "label": "the copy finished, then the eject goes ahead", "ejected": True, "running": 0},
        {"op": "expect", "label": "both copied", "exists": [B + "/IMG02.png", B + "/IMG03.png"]},

    ]


def attach_verify_disk(base: Path) -> str:
    """A 64 MB APFS disk image attached under the suite's folder (never in Finder): the other disk that a move to
    another volume needs (SPEC 5.9). Detached by detach_verify_disk."""
    image, mount = base / "verify-disk.dmg", base / "verify-disk"
    detach_verify_disk(base)
    image.unlink(missing_ok=True)
    mount.mkdir(parents=True, exist_ok=True)
    subprocess.run(["hdiutil", "create", "-quiet", "-size", "64m", "-fs", "APFS", "-volname", "FILEE_QA_DISK",
                    "-layout", "NONE", str(image)], check=True)
    subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-noverify", "-noautoopen", "-mountpoint", str(mount),
                    str(image)], check=True)
    return str(mount)


def detach_verify_disk(base: Path):
    mount = base / "verify-disk"
    if mount.is_dir() and os.path.ismount(mount):
        subprocess.run(["hdiutil", "detach", "-quiet", "-force", str(mount)], check=False)


def verify_suite(fx: dict) -> list:
    """Copy verification (SPEC 5.9): each mode in Settings > Copies and moves, a copy that matches, and copies made to differ
    (a byte flipped just before the check) for a plain copy, a Replace and a move to another disk (a disk image).
    The original always stays; shots in light and dark."""
    A, B, pics, disk = fx["A"], fx["B"], fx["pics"], fx.get("disk", "")
    return [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "navigate", "pane": 1, "path": disk},
        {"op": "settingsControls", "want": {"verifyCopies": "off"}, "label": "Settings > Copies and moves: Check copies is off by default"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": pics},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Copied", "lacks": "verified", "label": "off: a copy isn't checked"},

        # Every copy and move, chosen in Settings as a click would.
        {"op": "settingsSet", "key": "verifyCopies", "value": "all", "label": "Check copies: Every copy and move"},
        {"op": "settingsShots", "pane": "copies/verifyCopies", "name": "verify-01-settings"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/beta.md", A + "/sub", A + "/IMG01.png"], "into": pics, "pauseMs": 400},
        {"op": "wait", "ms": 200},
        {"op": "shots", "name": "verify-02-running"},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Copied 3 items", "label": "all 3 copied and checked: the row says verified"},
        {"op": "transferRow", "contains": ", verified"},
        {"op": "expect", "label": "the copies are there", "exists": [pics + "/beta.md", pics + "/sub", pics + "/IMG01.png"]},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png"], "into": B, "corruptCopy": True},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "not verified", "label": "a copy that differs: the row says so"},
        {"op": "transferRow", "contains": "kept the original"},
        {"op": "shots", "name": "verify-03-mismatch"},
        {"op": "expect", "label": "the bad copy is removed, the original stays", "missing": B + "/IMG02.png", "exists": A + "/IMG02.png"},

        # Moves and replaces.
        {"op": "settings", "set": {"verifyCopies": "moves"}, "label": "settings.json: moves"},
        {"op": "settingsControls", "want": {"verifyCopies": "moves"}, "label": "the picker follows settings.json"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG03.png"], "into": B},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Copied", "lacks": "verified", "label": "moves: a plain copy isn't checked"},
        {"op": "autoConflict", "set": "replace"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/note.txt"], "into": pics, "corruptCopy": True},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "not verified", "label": "a Replace whose copy differs"},
        {"op": "expect", "label": "keeps the old item", "fileText": {pics + "/note.txt": "old note"}},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/note.txt"], "into": pics},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": ", verified", "label": "a Replace that matches"},
        {"op": "expect", "label": "replaces it", "fileText": {pics + "/note.txt": "new note"}},
        {"op": "autoConflict", "set": "keepBoth"},
        {"op": "startTransfer", "mode": "move", "paths": [A + "/IMG02.png"], "into": disk, "corruptCopy": True},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "not verified", "label": "a move to another disk whose copy differs"},
        {"op": "expect", "label": "keeps the original, removes the copy", "exists": A + "/IMG02.png", "missing": disk + "/IMG02.png"},
        {"op": "startTransfer", "mode": "move", "paths": [A + "/IMG02.png", A + "/sub"], "into": disk},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Moved 2 items", "label": "a move that matches"},
        {"op": "transferRow", "contains": ", verified"},
        {"op": "expect", "label": "lets the originals go", "exists": [disk + "/IMG02.png", disk + "/sub"],
         "missing": [A + "/IMG02.png", A + "/sub"]},
        {"op": "settingsShots", "pane": "copies/verifyCopies", "name": "verify-04-settings-moves"},

        # Off again, from the picker.
        {"op": "settingsSet", "key": "verifyCopies", "value": "off"},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG03.png"], "into": disk, "corruptCopy": True},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Copied", "lacks": "verified", "label": "off: nothing is checked, even a copy that differs"},

        # Bug 47: Undo and Redo of a move between 2 disks are jobs of the queue, with progress and Cancel.
        {"op": "startTransfer", "mode": "move", "paths": [A + "/alpha.txt", A + "/beta.md"], "into": disk},
        {"op": "waitTransfers"},
        {"op": "command", "id": "undo", "pauseMs": 1200, "label": "Undo of a move between 2 disks"},
        {"op": "queue", "label": "goes on in the queue, the app doesn't wait for it", "jobs": 1, "states": ["running"], "anyTitle": "Undo Move 2 Items"},
        {"op": "command", "id": "undo", "label": "Undo again meanwhile"},
        {"op": "queue", "label": "doesn't start another one", "jobs": 1},
        {"op": "shots", "name": "verify-05-undo-running"},
        {"op": "waitTransfers"},
        {"op": "transferRow", "contains": "Undid: Move 2 Items", "label": "its row says it's done"},
        {"op": "expect", "label": "both are back", "exists": [A + "/alpha.txt", A + "/beta.md"], "missing": [disk + "/alpha.txt", disk + "/beta.md"]},
        {"op": "command", "id": "redo", "pauseMs": 1200, "label": "Redo"},
        {"op": "queue", "label": "is a job too", "jobs": 1, "anyTitle": "Redo Move 2 Items"},
        {"op": "queue", "awayRow": True, "label": "its row goes to another window"},
        {"op": "waitTransfers"},
        {"op": "queue", "awayText": "Redid: Move 2 Items", "label": "and ends there"},
        {"op": "expect", "label": "moved again", "exists": [disk + "/alpha.txt", disk + "/beta.md"], "missing": [A + "/alpha.txt", A + "/beta.md"]},
        {"op": "command", "id": "undo", "pauseMs": 1200},
        {"op": "wait", "ms": 300},
        {"op": "queue", "cancel": 0, "label": "Undo, cancelled on its row"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "nothing moved", "exists": [disk + "/alpha.txt", disk + "/beta.md"], "missing": [A + "/alpha.txt", A + "/beta.md"]},
        {"op": "command", "id": "undo", "label": "Undo once more"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "does all of it", "exists": [A + "/alpha.txt", A + "/beta.md"], "missing": [disk + "/alpha.txt", disk + "/beta.md"]},

        # Bug 48: New Folder with Selection for items on another disk.
        {"op": "newFolderWith", "paths": [A + "/alpha.txt", A + "/beta.md"], "into": disk, "pauseMs": 800, "later": True,
         "label": "New Folder with Selection between 2 disks doesn't hold up the app"},
        {"op": "queue", "label": "it's a job of the queue", "jobs": 1, "anyTitle": "New Folder With Items"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "the items are in the new folder", "missing": [A + "/alpha.txt", A + "/beta.md"],
         "exists": [disk + "/New Folder With Items/alpha.txt", disk + "/New Folder With Items/beta.md"]},
        {"op": "command", "id": "undo", "label": "Undo puts them back"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "and the folder goes", "exists": [A + "/alpha.txt", A + "/beta.md"], "missing": disk + "/New Folder With Items"},
        {"op": "newFolderWith", "paths": [A + "/alpha.txt"], "into": A, "label": "on 1 disk it's made at once"},
        {"op": "command", "id": "undo"},
        {"op": "navigate", "pane": 1, "path": disk},
        {"op": "command", "id": "newFromTemplate", "args": A + "/note.txt", "pauseMs": 800, "label": "New from a template on another disk"},
        {"op": "queue", "label": "is a job too", "jobs": 1, "anyTitle": "New “note.txt”"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "the new file is there", "exists": disk + "/note.txt"},

        # Bug 55: ended jobs leave the memory once their rows are gone.
        {"op": "wait", "ms": 6500},
        {"op": "queue", "label": "no ended transfer stays in memory", "jobs": 0, "alive": 0},
    ]


def quick_suite(fx: dict) -> list:
    """Quick Actions (SPEC 5.10, roadmap R17): each action shows only for the files it works on (mixed selections: only
    what works for all), each makes a new file next to the original, and Make Video Smaller runs in the transfer queue
    with Pause and Resume. The app makes the fixtures (PDFs of scans, photos with a location, an H.264 video)."""
    A = fx["A"]
    if not A:
        return []
    # Outside A and B: the other suites count A's files.
    Q = str(Path(A).parent / "Quick")
    qa_menu = lambda label, names, has=None, lacks=None: [
        {"op": "select", "pane": 0, "names": names},
        {"op": "expect", "label": label, **({"menuContains": has} if has else {}), **({"menuExcludes": lacks} if lacks else {})},
    ]
    pdf_only = ["Resize Images", "Remove Photo Location", "Convert to JPEG", "Make Video Smaller", "Create PDF from Selection"]
    return [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "quick", "fixtures": Q, "pane": 0},
        {"op": "navigate", "pane": 0, "path": Q},
        *qa_menu("a PDF: Shrink PDF only", ["scan.pdf"], ["Quick Actions", "Shrink PDF"], pdf_only + ["Combine into One PDF"]),
        *qa_menu("2 PDFs: Combine into One PDF too", ["scan.pdf", "letter.pdf"], ["Shrink PDF", "Combine into One PDF"], pdf_only),
        *qa_menu("a JPEG: Resize, Remove Location, Create PDF; no Convert to JPEG", ["photo.jpg"],
                 ["Resize Images", "Medium (1600 px)", "Remove Photo Location", "Create PDF from Selection"],
                 ["Convert to JPEG", "Shrink PDF", "Make Video Smaller"]),
        *qa_menu("a PNG and a JPEG: Convert to JPEG for both", ["photo.jpg", "pic.png"], ["Convert to JPEG (2 files)", "Resize Images"]),
        *qa_menu("a video: Make Video Smaller only", ["clip.mov"], ["Make Video Smaller"],
                 ["Shrink PDF", "Resize Images", "Convert to JPEG"]),
        *qa_menu("a PDF and a photo together: no Quick Actions", ["scan.pdf", "photo.jpg"], None, ["Quick Actions"]),
        *qa_menu("a video and a PDF together: no Quick Actions", ["clip.mov", "letter.pdf"], None, ["Quick Actions"]),
        *qa_menu("a text file: no Quick Actions", ["notes.txt"], None, ["Quick Actions"]),
        {"op": "select", "pane": 0, "names": ["clip.mov"]},
        {"op": "quick", "label": "Make Video Smaller's sizes, each with its estimate (1080p is already the size)",
         "videoTitles": ["1080p · already 1080p or smaller", "720p · about ", "480p · about "]},

        {"op": "select", "pane": 0, "names": ["scan.pdf"]},
        {"op": "quick", "run": "quick.shrinkPDF", "said": "Shrank 1 item"},
        {"op": "quick", "label": "Shrink PDF writes scan (smaller).pdf, both pages", "file": Q + "/scan (smaller).pdf", "pages": 2},
        {"op": "select", "pane": 0, "names": ["plain.pdf"]},
        {"op": "quick", "run": "quick.shrinkPDF", "said": "plain.pdf is already as small as it gets",
         "label": "a PDF without images gains nothing: skipped, with why"},
        {"op": "expect", "label": "no smaller copy of it", "missing": Q + "/plain (smaller).pdf"},
        {"op": "select", "pane": 0, "names": ["scan.pdf", "letter.pdf"]},
        {"op": "quick", "run": "quick.combinePDFs", "said": "Combined"},
        {"op": "quick", "label": "Combine into One PDF: 3 pages", "file": Q + "/Combined.pdf", "pages": 3},
        {"op": "select", "pane": 0, "names": ["photo.jpg"]},
        {"op": "quick", "run": "quick.resizeImages", "args": "640", "said": "Resized 1 item"},
        {"op": "quick", "label": "Resize to Tiny: 640 x 320, keeps the metadata", "file": Q + "/photo (640 px).jpg",
         "pixels": [640, 320], "location": True},
        {"op": "select", "pane": 0, "names": ["photo.jpg", "pic.png"]},
        {"op": "quick", "run": "quick.resizeImages", "args": "1024", "said": "pic.png is already 1024 px or smaller",
         "label": "Resize skips an image already that small, and says so"},
        {"op": "select", "pane": 0, "names": ["photo.jpg", "pic.png"]},
        {"op": "quick", "run": "quick.removeLocation", "said": "Removed the location from 2 items"},
        {"op": "quick", "label": "Remove Photo Location: the JPEG copy has none", "file": Q + "/photo (no location).jpg",
         "location": False, "pixels": [2000, 1000]},
        {"op": "quick", "label": "Remove Photo Location: the PNG copy has none", "file": Q + "/pic (no location).png", "location": False},
        {"op": "quick", "label": "the originals keep their location", "file": Q + "/photo.jpg", "location": True},
        {"op": "command", "id": "undo"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "Undo takes the 2 new files away", "missing": [Q + "/photo (no location).jpg", Q + "/pic (no location).png"],
         "exists": [Q + "/photo.jpg", Q + "/pic.png"]},
        {"op": "shots", "name": "quick-01-new-files"},

        # Make Video Smaller: in the transfer queue, with Pause and Resume.
        {"op": "select", "pane": 0, "names": ["clip.mov"]},
        {"op": "quick", "run": "quick.makeVideoSmaller", "args": "720", "pauseMs": 8000},
        {"op": "queue", "label": "Make Video Smaller runs in the queue", "states": ["running"],
         "titles": ["Make Video Smaller"], "actions": ["Pause"]},
        {"op": "shots", "name": "quick-02-video-running"},
        {"op": "queue", "press": "Pause", "row": 0, "label": "Pause", "states": ["paused"],
         "titles": ["Paused · Make Video Smaller: “clip.mov”"], "actions": ["Resume"]},
        {"op": "shots", "name": "quick-03-video-paused"},
        {"op": "queue", "press": "Resume", "row": 0, "label": "Resume", "states": ["running"]},
        {"op": "waitTransfers", "ms": 90000},
        {"op": "quick", "label": "clip (720p).mov: 1280 x 720", "file": Q + "/clip (720p).mov", "pixels": [1280, 720]},
        {"op": "queue", "label": "the row says it's done", "titles": ["✅ Make Video Smaller: made 1 item"]},
        {"op": "shots", "name": "quick-04-video-done"},
        {"op": "queue", "header": "History", "label": "History keeps it, without a copy Retry", "showingHistory": True,
         "historyTitle": "Make Video Smaller: “clip.mov” done", "historyRetry": False},
        {"op": "shots", "name": "quick-05-history"},
        {"op": "queue", "header": "Queue", "showingHistory": False},
        {"op": "select", "pane": 0, "names": ["clip (720p).mov"]},
        {"op": "quick", "label": "the 720p copy: 720p is now already the size",
         "videoTitles": ["1080p · already", "720p · already", "480p · about "]},
        # Cancelled before the 1st video: nothing was done, and History says so (bug 28).
        {"op": "select", "pane": 0, "names": ["clip.mov"]},
        {"op": "quick", "run": "quick.makeVideoSmaller", "args": "480", "pauseMs": 3000},
        {"op": "queue", "cancel": 0, "label": "Cancel at once"},
        {"op": "waitTransfers", "ms": 90000},
        {"op": "queue", "label": "a cancelled video job counts 0 bytes done", "historyBytes": 0},
        {"op": "wait", "ms": 5500},
        # 1 made, 1 skipped: the row stays with its note until dismissed, and still offers its own Undo.
        {"op": "select", "pane": 0, "names": ["clip.mov", "clip (720p).mov"]},
        {"op": "quick", "run": "quick.makeVideoSmaller", "args": "720"},
        {"op": "waitTransfers", "ms": 90000},
        {"op": "wait", "ms": 5500},
        {"op": "queue", "label": "a row that stays (1 video was skipped) offers Undo too", "rows": 1,
         "titles": ["made 1 item · clip (720p).mov is already 720p"], "actions": ["Undo"]},
        {"op": "expect", "label": "the 2nd 720p copy is there", "exists": Q + "/clip (720p) 2.mov"},
        {"op": "queue", "press": "Undo", "row": 0, "label": "a click on its Undo"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "takes the new video away, and the row", "missing": Q + "/clip (720p) 2.mov",
         "exists": Q + "/clip (720p).mov", "transferRows": 0},

        # Settings > Files and menus: Quick Actions off hides the submenu; Convert to JPEG and Create PDF go back to Tools.
        {"op": "settings", "set": {"quickActions": False}},
        {"op": "wait", "ms": 600},
        *qa_menu("Quick Actions off: no submenu", ["scan.pdf"], None, ["Quick Actions", "Shrink PDF"]),
        *qa_menu("Quick Actions off: an image still has Convert to JPEG in Tools", ["pic.png"],
                 ["Tools", "Convert to JPEG", "Create PDF from Selection"], ["Quick Actions"]),
        {"op": "select", "pane": 0, "names": ["scan.pdf"]},
        {"op": "quick", "run": "quick.shrinkPDF", "said": "Quick Actions are off", "label": "the command says where to turn it on"},
        {"op": "settingsControls", "want": {"quickActions": False}, "label": "the switch follows settings.json"},
        {"op": "settingsShots", "pane": "files/quickActions", "name": "quick-06-settings-off"},
        {"op": "settings", "set": {"quickActions": True}},
        {"op": "wait", "ms": 600},
        {"op": "settingsControls", "want": {"quickActions": True}, "label": "Settings > Files and menus: Quick Actions on by default"},
        {"op": "settingsShots", "pane": "files/quickActions", "name": "quick-07-settings"},
        {"op": "expect", "label": "memory stays in budget", "memoryBelowMB": 125},
    ]


def progress_suite(fx: dict) -> list:
    """Roadmap item 25: a copy's bar glides between reports and never runs ahead of them, a paused or failed one stops at
    once, Done holds, then the panel slides away. Under Reduce motion, all of it at once. Measured on screen every 10 ms."""
    A, B = fx["A"], fx["B"]
    return [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "reduceMotion", "value": False},
        {"op": "progressGlide", "motion": True, "label": "the bar glides, stops, holds; the panel slides in and out, and turns round"},
        {"op": "reduceMotion", "value": True},
        {"op": "progressGlide", "motion": False, "label": "Reduce motion: the same, without the glide and the slide"},
        {"op": "reduceMotion", "value": False},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "key", "keys": "f5"},
        {"op": "waitIdle"},
        {"op": "expect", "label": "a real copy: its row shows Done", "exists": B + "/alpha.txt", "transferRows": 1},
        {"op": "wait", "ms": 600},
        {"op": "shots", "name": "progress-01-done"},
        {"op": "wait", "ms": 5500},
        {"op": "expect", "label": "the row and the panel are gone", "transferRows": 0, "transfersShown": False},
        {"op": "transferDemo", "keep": True, "file": "Hero loop.mp4"},
        {"op": "wait", "ms": 600},
        {"op": "shots", "name": "progress-02-halfway"},
        {"op": "reduceMotion"},
    ]


def spine_suite(fx: dict) -> list:
    """The line between the panes (SPEC 3, The Spine; roadmap items 27 and 28): Copy and Move open on it while files are
    selected and point at the other pane; a copy from one pane to the other fills it, top to bottom."""
    A, B = fx["A"], fx["B"]
    if not A:
        return []
    # Outside the shared fixtures: every suite's folders are made on every run, and the sizes suite adds up that folder.
    root = Path(A).parent.parent / "spine-fixture"
    shutil.rmtree(root, ignore_errors=True)
    C = root / "Spine"
    C.mkdir(parents=True)
    # 6 files of the same size: each is 1/6 of the line.
    big = root / "Spine source"
    big.mkdir()
    six = [str(big / f"Reel {n}.mov") for n in range(1, 7)]
    for f in six:
        Path(f).write_bytes(b"0" * 1_000_000)
    three = [A + "/alpha.txt", A + "/beta.md", A + "/IMG01.png"]
    return [
        {"op": "settings", "set": {"dividerButtons": True}},
        {"op": "reduceMotion", "value": False},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": []},
        {"op": "spine", "label": "nothing selected: only the line and its grip", "offered": False, "flow": False},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "spine", "label": "a file selected: Copy and Move around the grip, naming the other pane's folder", "offered": True,
         "toLeft": False, "copyTip": "Copy to “B” in the other pane", "moveTip": "Move to “B” in the other pane", "canMove": True, "placed": True},
        {"op": "wait", "ms": 400},
        {"op": "shots", "name": "spine-01-buttons"},
        # The largest File list text size: the buttons keep their size and their place around the grip.
        {"op": "settingsSet", "key": "fontSize", "value": 28},
        {"op": "wait", "ms": 600},
        {"op": "spine", "label": "at the largest text size they stay around the grip", "offered": True, "placed": True},
        {"op": "shots", "name": "spine-06-large-text"},
        {"op": "settingsSet", "key": "fontSize", "value": 14},
        {"op": "wait", "ms": 400},
    ] + audited("Copy and Move on the divider") + [
        {"op": "dragDivider", "fraction": 0.3},
        {"op": "spine", "label": "they follow the dragged divider", "placed": True},
        {"op": "dividerGrip", "doubleClick": True},
        {"op": "spine", "label": "and the double-click for equal halves", "placed": True},

        # A click copies; the files keep the keyboard and the selection.
        {"op": "spine", "label": "a click on Copy", "press": "copy"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "copied to the other pane, the original stays", "exists": [A + "/alpha.txt", B + "/alpha.txt"]},
        {"op": "spine", "label": "a copy that is done at once fills the line to the bottom", "flow": True, "atLeast": 0.99, "ms": 1000},
        {"op": "spine", "label": "then the line is itself again", "flow": False, "ms": 3000},

        # From the other pane they point left, and Move moves.
        {"op": "navigate", "pane": 0, "path": str(C)},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "select", "pane": 1, "names": ["alpha.txt"]},
        {"op": "spine", "label": "the right pane active: they point left", "offered": True, "toLeft": True, "copyTip": "“Spine”"},
        {"op": "wait", "ms": 400},
        {"op": "shots", "name": "spine-02-pointing-left"},
        {"op": "spine", "label": "a click on Move", "press": "move"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "moved to the left pane", "exists": str(C / "alpha.txt"), "missing": B + "/alpha.txt"},

        # The same folder in both panes, 1 pane, the switch off: no buttons.
        {"op": "navigate", "pane": 1, "path": A},
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "spine", "label": "both panes show the same folder: nowhere to copy to", "offered": False},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "select", "pane": 0, "names": ["alpha.txt"]},
        {"op": "spine", "label": "the other pane went elsewhere: they come back", "offered": True, "ms": 1000},
        {"op": "key", "keys": "cmd+1"},
        {"op": "spine", "label": "1 pane: no buttons", "offered": False},
        {"op": "key", "keys": "cmd+2"},
        {"op": "spine", "label": "2 panes again", "offered": True, "placed": True},
        {"op": "settingsShots", "pane": "window/dividerButtons", "name": "spine-03-settings"},
        {"op": "settingsSet", "key": "dividerButtons", "value": False},
        {"op": "spine", "label": "Settings > Window: off", "offered": False},
        {"op": "startTransfer", "mode": "copy", "paths": three, "into": B, "pauseMs": 1500},
        {"op": "spine", "label": "off: a copy still flows across", "flow": True, "ms": 1000},
        {"op": "waitTransfers"},
        {"op": "settingsSet", "key": "dividerButtons", "value": True},
        {"op": "spine", "label": "on again", "offered": True},
        {"op": "spine", "flow": False, "ms": 3000},

        # A slow copy: the line fills with it, stands still in grey while it's paused, and ends full. The finished copy's
        # row stays 5 s with its Undo: wait for it to go, so that row 0 is the slow copy's.
        {"op": "wait", "ms": 5500},
        {"op": "expect", "label": "the finished copies' rows are gone", "transferRows": 0},
        {"op": "navigate", "pane": 0, "path": str(big)},
        {"op": "startTransfer", "mode": "copy", "paths": six, "into": B, "pauseMs": 2000},
        {"op": "spine", "label": "a copy runs: the line has begun to fill", "flow": True, "below": 0.1, "held": False, "ms": 1000},
        {"op": "spine", "label": "part of the way down with the first files done", "flow": True, "atLeast": 0.15, "below": 0.6, "ms": 7000},
        {"op": "queue", "press": "Pause", "label": "Pause"},
        {"op": "spine", "label": "paused: it stands still, in grey", "flow": True, "held": True, "ms": 1000},
        {"op": "shots", "name": "spine-04-paused"},
        {"op": "queue", "press": "Resume", "label": "Resume"},
        {"op": "spine", "label": "resumed: the accent again", "flow": True, "held": False, "ms": 1000},
        {"op": "shots", "name": "spine-05-flowing"},
        {"op": "navigate", "pane": 1, "path": str(C)},
        {"op": "spine", "label": "the other pane left the folder it goes to: no line", "flow": False, "ms": 1000},
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "spine", "label": "back there: the line again", "flow": True, "ms": 1000},
        {"op": "waitTransfers", "ms": 30000},
        {"op": "spine", "flow": True, "label": "done: full", "atLeast": 0.99, "ms": 1000},
        {"op": "spine", "flow": False, "label": "then gone", "ms": 3000},

        # A copy to somewhere else, and a cancelled one.
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "startTransfer", "mode": "copy", "paths": three, "into": str(C), "pauseMs": 1000},
        {"op": "wait", "ms": 300},
        {"op": "spine", "label": "a copy to a folder no pane shows: only its row", "flow": False},
        {"op": "waitTransfers"},
        {"op": "startTransfer", "mode": "copy", "paths": three, "into": B, "pauseMs": 3000},
        {"op": "spine", "flow": True, "ms": 1000},
        {"op": "queue", "cancel": 0, "label": "Cancel"},
        {"op": "waitTransfers"},
        {"op": "spine", "label": "cancelled: the line empties at once, it never looks done", "flow": False, "ms": 200},

        # Reduce motion: no glide and no fade, the same ends.
        {"op": "reduceMotion", "value": True},
        {"op": "select", "pane": 0, "names": []},
        {"op": "spine", "offered": False},
        {"op": "select", "pane": 0, "names": ["beta.md"]},
        {"op": "spine", "label": "Reduce motion: the buttons are there at once", "offered": True, "placed": True},
        {"op": "spine", "press": "copy"},
        {"op": "waitTransfers"},
        {"op": "spine", "label": "and the line fills at once", "flow": True, "atLeast": 0.99, "ms": 500},
        {"op": "spine", "flow": False, "ms": 3000},
        {"op": "reduceMotion"},
        {"op": "expect", "label": "memory stays in budget", "memoryBelowMB": 125},
    ]


def queue_suite(fx: dict) -> list:
    """The transfer queue (SPEC 5.7, roadmap R5b): 1 copy per disk at a time, Pause, Resume, Move Up, Pause All, Retry,
    History, the queue off, and a quit that waits for a paused copy. QA has 1 disk, so the op queue's "disks" makes
    fixture folders stand for 4 disks. Each item waits pauseMs first, so the steps find the copies running."""
    A, B, pics = fx["A"], fx["B"], fx["pics"]
    if not A:
        return []
    # Outside A and B: every suite's steps are built up front, and the other suites count A's files.
    C = str(Path(A).parent / "C")
    Path(C).mkdir(exist_ok=True)
    (Path(A).parent / "Locked").mkdir(exist_ok=True)
    locked = Path(A).parent / "Locked" / "locked.bin"
    locked.write_bytes(b"locked")
    locked.chmod(0)
    ms = 4000
    return [
        {"op": "navigate", "pane": 0, "path": B},
        {"op": "navigate", "pane": 1, "path": A},
        {"op": "queue", "disks": {A: "SSD-A", B: "SSD-B", pics: "SSD-P", C: "SSD-C"}, "jobs": 0, "headerShown": False},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt", A + "/beta.md", A + "/IMG01.png"], "into": B, "pauseMs": ms},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png", A + "/IMG03.png"], "into": B, "pauseMs": ms},
        {"op": "startTransfer", "mode": "copy", "paths": [pics + "/photo-0.png", pics + "/photo-1.png"], "into": C, "pauseMs": 2 * ms},
        {"op": "wait", "ms": 200},
        {"op": "queue", "label": "1 copy per disk: the 2nd to B waits, the copy to another disk runs",
         "states": ["running", "waiting", "running"], "rows": 3,
         "titles": ["Copying 1 of 3 to B", "Waiting · Copy 2 items to B", "Copying 1 of 2 to C"], "looks": ["filled"] * 3, "details": ["", "waiting for Copy 3 items to B", ""],
         "actions": ["Pause", "", "Pause"], "headerShown": True, "tabs": ["Queue · 3", "History · 0"]},
        {"op": "queue", "label": "a running row's right-click menu", "menu": ["Pause", "Cancel", "Show History"]},
        {"op": "shots", "name": "queue-01-waiting"},
        {"op": "queue", "press": "Pause", "row": 0, "label": "Pause: the paused copy gives up its disk, the next one starts",
         "states": ["paused", "running", "running"], "titles": ["Paused · Copy 3 items to B"], "details": ["paused by you"],
         "actions": ["Resume", "Pause", "Pause"], "resumeAll": True},
        {"op": "shots", "name": "queue-02-paused"},
        {"op": "wait", "ms": 1500},
        {"op": "queue", "label": "the pause isn't work: it doesn't lower the speed", "workedStill": True},
        {"op": "queue", "press": "Resume", "row": 0, "label": "Resume: it waits for its disk again",
         "states": ["waiting", "running", "running"], "titles": ["Resuming · Copy 3 items to B"],
         "details": ["waiting for Copy 2 items to B"]},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/sub"], "into": B, "pauseMs": ms},
        {"op": "queue", "move": [3, 0], "label": "Move to Top: the new copy goes first among the waiting ones",
         "states": ["waiting", "waiting", "running", "running"], "titles": ["Waiting · Copy “sub” to B", "Resuming"],
         "actions": ["", "Move Up", "Pause", "Pause"], "menu": ["Pause", "Move to Top", "Move Down", "Cancel", "Show History"]},
        {"op": "shots", "name": "queue-03-reordered"},
        {"op": "queue", "press": "Move Up", "row": 1, "label": "Move Up puts the resumed copy first again",
         "titles": ["Resuming", "Waiting · Copy “sub” to B"], "actions": ["", "Move Up", "Pause", "Pause"]},
        {"op": "queue", "header": "Pause All", "label": "Pause All pauses every job", "states": ["paused"] * 4,
         "pauseAll": False, "resumeAll": True},
        {"op": "expect", "label": "nothing was copied twice or left half-done", "missing": [B + "/alpha 2.txt"]},
        {"op": "queue", "header": "Resume All", "label": "Resume All: none left paused", "resumeAll": False},
        {"op": "waitTransfers", "ms": 60000},
        {"op": "expect", "label": "every queued copy landed",
         "exists": [B + "/alpha.txt", B + "/beta.md", B + "/IMG01.png", B + "/IMG02.png", B + "/IMG03.png", B + "/sub/inner.txt",
                    C + "/photo-0.png", C + "/photo-1.png"]},
        {"op": "queue", "label": "4 jobs in History", "jobs": 0, "history": 4},
        {"op": "queue", "header": "History", "label": "History lists them, newest first", "showingHistory": True,
         "historyTitle": "Copied", "historyRetry": False, "headerShown": True},
        {"op": "shots", "name": "queue-04-history"},

        # A copy that fails part way: Retry copies only the item that wasn't done.
        {"op": "queue", "header": "Queue", "showingHistory": False},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/beta.md", str(locked)], "into": C},
        {"op": "waitTransfers"},
        {"op": "queue", "label": "the failed row: what and where to, an empty track, the reason and Retry",
         "titles": ["Copy of 2 items to C failed: 1 of 2 done"], "details": ["locked.bin: "], "looks": ["failed"],
         "actions": ["Retry"], "history": 5},
        {"op": "shots", "name": "queue-05-failed"},
        {"op": "queue", "header": "History", "label": "History says what failed, with Retry",
         "historyTitle": "Copy of 2 items to C failed: 1 of 2 done", "historyRetry": True},
        {"op": "queue", "retry": 0, "label": "Retry"},
        {"op": "waitTransfers"},
        {"op": "queue", "label": "Retry copied only the item that wasn't done (it fails again: it can't be read)",
         "history": 6, "historyTitle": "Copy of “locked.bin” to C failed: 0 of 1 done"},
        {"op": "expect", "label": "the item done the first time isn't copied again", "missing": C + "/beta 2.md"},
        {"op": "queue", "header": "Clear History", "label": "Clear History", "history": 0, "clearHistory": False},
        {"op": "queue", "header": "Queue"},

        # A quit that waits resumes a paused copy (else it would wait for ever).
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": C, "pauseMs": 1500},
        # Rows 0 and 1 are the 2 failed copies, which stay until their ✕ is clicked.
        {"op": "queue", "press": "Pause", "row": 2, "states": ["paused"]},
        {"op": "quitAsk", "answer": "wait", "reply": "cancel", "label": "Wait, Then Quit with a paused copy"},
        {"op": "queue", "label": "the paused copy was resumed", "states": ["running"]},
        {"op": "waitTransfers"},
        {"op": "safety", "label": "it finished, then the quit went through", "wouldQuit": True, "running": 0},

        # The finished copy's row goes first (2 s, or 5 s with an Undo on it): the next step reads every row.
        {"op": "wait", "ms": 5600},
        # A disk ejected outside Filee: the running copy and the waiting one both say so, and look failed.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG01.png", A + "/IMG02.png"], "into": pics, "pauseMs": ms},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": pics, "pauseMs": ms},
        {"op": "wait", "ms": 200},
        {"op": "volumeGone", "path": pics},
        {"op": "waitTransfers"},
        # The waiting one ends first; its row keeps its place under the 2 failed copies and the running one.
        {"op": "queue", "label": "ejected: both rows name the disk, the reason and Retry, with an empty track",
         "titles": ["Copy of", "Copy of", "Copy of 2 items to pics stopped: 0 of 2 done", "Copy of “alpha.txt” to pics stopped: 0 of 1 done"],
         "details": ["locked.bin", "locked.bin", "pics was ejected", "pics was ejected"], "looks": ["failed"] * 4,
         "actions": ["Retry"] * 4},
        {"op": "shots", "name": "queue-08-ejected"},
        {"op": "expect", "label": "nothing half-copied stays", "missing": [pics + "/IMG01.png", pics + "/alpha.txt"]},

        # Cancelled by hand isn't a failure: an empty track, no warning.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG01.png"], "into": C, "pauseMs": ms},
        {"op": "queue", "cancel": 0},
        {"op": "waitTransfers"},
        {"op": "queue", "label": "cancelled: an empty track without a warning", "looks": ["failed"] * 4 + ["empty"]},

        # The queue off: every copy starts at once.
        {"op": "settings", "set": {"transferQueue": False}},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG01.png"], "into": C, "pauseMs": ms},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png"], "into": C, "pauseMs": ms},
        {"op": "queue", "label": "Queue copies off: both run at once", "states": ["running", "running"]},
        {"op": "waitTransfers"},
        {"op": "settingsControls", "want": {"transferQueue": False}, "label": "Settings > Copies and moves follows settings.json"},
        {"op": "settings", "set": {"transferQueue": True}},
        {"op": "wait", "ms": 800},
        {"op": "settingsControls", "want": {"transferQueue": True}, "label": "and back on"},
        # The panel's gear opens Settings on the queue (item 76).
        {"op": "queue", "header": "Settings"},
        {"op": "settingsAt", "setting": "transferQueue", "pane": "copies", "label": "the Transfers panel's gear opens Settings > Copies and moves"},
        {"op": "shots", "target": "settings", "name": "queue-07-settings"},
    ]


def menubar_suite(fx: dict) -> list:
    """The menu bar icon of copies and moves (SPEC 5.7, item 66): there after 1 s, gone with the last transfer; its menu
    with 1 transfer and with several, Pause, Resume, Cancel, Pause All, Show in Filee, and the switch off. The menu is
    read and clicked without opening on screen. The icon itself is a real one, for the seconds this suite takes."""
    A, B, pics = fx["A"], fx["B"], fx["pics"]
    if not A:
        return []
    C = str(Path(A).parent / "C")
    Path(C).mkdir(exist_ok=True)
    long = Path(A).parent / ("A very long name " * 8 + "end.txt")
    long.write_text("long", encoding="utf-8")
    ms = 6000
    return [
        {"op": "navigate", "pane": 0, "path": A},
        {"op": "queue", "disks": {A: "SSD-A", B: "SSD-B", pics: "SSD-P", C: "SSD-C"}, "jobs": 0},
        {"op": "menuBar", "allow": True, "label": "nothing runs: no icon", "shown": False},
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/alpha.txt"], "into": B},
        {"op": "menuBar", "label": "a quick copy doesn't flash the icon", "shown": False},
        {"op": "waitTransfers"},
        {"op": "wait", "ms": 1300},
        {"op": "menuBar", "label": "nor after it ended", "shown": False},

        # 1 transfer: its commands sit right under it.
        {"op": "startTransfer", "mode": "copy", "paths": [A + "/IMG02.png", A + "/IMG03.png"], "into": B, "pauseMs": ms},
        {"op": "wait", "ms": 1700},
        {"op": "menuBar", "open": True, "label": "a longer copy shows it, with its commands", "shown": True, "paused": False,
         "words": "Filee: 1 transfer, 0% done", "titles": ["Copy 2 items to B", "Pause", "Cancel", "Show in Filee", "Menu Bar Icon Settings…"],
         "details": ["0%"], "icons": True, "shot": "menubar-01-one"},
        {"op": "menuBar", "press": ["Pause"], "label": "Pause: the open menu follows", "paused": True,
         "titles": ["Copy 2 items to B", "Resume", "Cancel", "Show in Filee", "Menu Bar Icon Settings…"], "details": ["Paused at 0%"]},
        {"op": "queue", "label": "its row is paused too", "states": ["paused"]},
        {"op": "wait", "ms": 700},
        {"op": "menuBar", "label": "the icon says so", "words": "Filee: 1 transfer paused at 0%", "shot": "menubar-02-paused"},
        {"op": "menuBar", "press": ["Resume"], "label": "Resume", "paused": False},
        {"op": "queue", "states": ["running"], "label": "it runs again"},
        # 2 files of the same size: the ring is half full once the 1st is there.
        {"op": "wait", "ms": 4800},
        {"op": "menuBar", "label": "half way: the ring and the line say 50%", "words": "Filee: 1 transfer, 50% done",
         "details": ["50% · 156 B of 312 B"], "shot": "menubar-02b-half"},

        # Several: a submenu each, then Pause All.
        {"op": "startTransfer", "mode": "copy", "paths": [str(long)], "into": B, "pauseMs": ms},
        {"op": "startTransfer", "mode": "copy", "paths": [pics + "/photo-0.png", pics + "/photo-1.png"], "into": C, "pauseMs": ms},
        {"op": "menuBar", "label": "3 transfers: a line and a submenu each", "words": "Filee: 3 transfers",
         "titles": ["Copy 2 items to B", "Copy “A very long name", "Copy 2 items to C", "Pause All", "Menu Bar Icon Settings…"],
         "sub": ["Pause", "Cancel", "Show in Filee"], "details": ["%", "Waiting for its turn", "0%"], "icons": True,
         "shot": "menubar-03-several"},
        {"op": "menuBar", "press": ["Pause All"], "label": "Pause All", "paused": True,
         "titles": ["Copy 2 items to B", "Copy “A very long name", "Copy 2 items to C", "Resume All", "Menu Bar Icon Settings…"]},
        # While all are paused, so that the 1st can't finish meanwhile on a slow Mac.
        {"op": "menuBar", "press": ["Copy “A very long name", "Cancel"], "label": "Cancel 1 of them, from its submenu"},
        # It had started (while the 1st was paused), so it stops on its own thread; the open menu follows.
        {"op": "wait", "ms": 1200},
        {"op": "menuBar", "label": "its line goes from the open menu", "paused": True,
         "titles": ["Copy 2 items to B", "Copy 2 items to C", "Resume All", "Menu Bar Icon Settings…"]},
        {"op": "menuBar", "press": ["Resume All"], "label": "Resume All", "paused": False,
         "titles": ["Copy 2 items to B", "Copy 2 items to C", "Pause All", "Menu Bar Icon Settings…"]},
        {"op": "waitTransfers", "ms": 60000},
        {"op": "menuBar", "close": True, "label": "all done: the icon goes", "shown": False},
        {"op": "expect", "label": "the others landed, the cancelled one didn't",
         "exists": [B + "/IMG02.png", B + "/IMG03.png", C + "/photo-0.png", C + "/photo-1.png"], "missing": [B + "/" + long.name]},

        # The window a copy started from is closed: Show in Filee puts its row in the one that's open.
        {"op": "wait", "ms": 5600},
        {"op": "menuBar", "orphan": {"paths": [A + "/IMG02.png"], "into": C, "pauseMs": 3 * ms}, "label": "a copy without a window"},
        {"op": "queue", "label": "no row for it", "rows": 0, "jobs": 1},
        {"op": "wait", "ms": 1700},
        {"op": "menuBar", "open": True, "press": ["Show in Filee"], "close": True, "shown": True,
         "label": "Show in Filee: its row is in this window", "rowTitles": ["Copying 1 of 1 to C"]},
        {"op": "shots", "name": "menubar-04-show-in-filee"},
        {"op": "queue", "press": "Pause", "row": 0, "label": "and its button works", "states": ["paused"]},
        {"op": "queue", "press": "Resume", "row": 0, "states": ["running"]},

        # Settings > Copies and moves: off, the icon goes at once; on, it's back.
        {"op": "settings", "set": {"menuBarTransfers": False}},
        {"op": "menuBar", "label": "switched off: no icon while a copy runs", "shown": False},
        {"op": "settingsControls", "want": {"menuBarTransfers": False}, "label": "the switch follows settings.json"},
        {"op": "settings", "set": {"menuBarTransfers": True}},
        {"op": "menuBar", "label": "switched on: it's back", "shown": True},
        {"op": "settingsShots", "pane": "copies/menuBarTransfers", "name": "menubar-05-settings"},
        # The copy is held for 18 s (above).
        {"op": "waitTransfers", "ms": 30000},
        {"op": "menuBar", "allow": False, "label": "gone at the end", "shown": False},
        {"op": "expect", "label": "the copy without a window landed", "exists": [C + "/IMG02.png"]},
    ]


def zip_suite(fx: dict) -> list:
    """Zip checks, extraction and read-only browsing on build_zip_fixtures, never real folders or external apps."""
    Z = fx.get("zips", "")
    parent = str(Path(Z).parent) if Z else ""
    steps = [{"op": "navigate", "pane": 0, "path": Z}]
    cases = [
        ("traversal.zip", "would be extracted outside the folder", "zip-01-traversal", [parent + "/evil.txt", Z + "/traversal"]),
        ("link-escape.zip", "would be written through a link", "zip-02-link", [parent + "/evil.txt", Z + "/link-escape"]),
        ("bomb.zip", "zip bomb", "zip-03-bomb", [Z + "/bomb"]),
    ]
    for name, message, shot, missing in cases:
        steps += [
            {"op": "select", "pane": 0, "names": [name]},
            {"op": "command", "id": "extract"},
            {"op": "wait", "ms": 1200},
            {"op": "expect", "label": f"{name} is refused with a reason", "statusContains": message},
        ]
        steps += [{"op": "expect", "label": f"{name}: nothing written at {Path(m).name}", "missing": m} for m in missing]
        steps.append({"op": "shots", "name": shot})
    steps += [
        # Opening (double-click, Return) takes the same checks as Extract Here.
        {"op": "archive", "action": "cacheMark"},
        {"op": "select", "pane": 0, "names": ["traversal.zip"]},
        {"op": "command", "id": "open"},
        {"op": "wait", "ms": 1200},
        {"op": "expect", "label": "opening traversal.zip is refused too", "statusContains": "outside the folder",
         "missing": parent + "/evil.txt"},
        {"op": "archive", "action": "cacheUnchanged"},
        {"op": "select", "pane": 0, "names": ["link-escape.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "expect", "label": "Open as Folder refuses writes through links", "statusContains": "would be written through a link",
         "missing": parent + "/evil.txt"},
        {"op": "archive", "action": "cacheUnchanged"},
        {"op": "select", "pane": 0, "names": ["bomb.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "expect", "label": "Open as Folder refuses a zip bomb", "statusContains": "zip bomb"},
        {"op": "archive", "action": "cacheUnchanged"},
        {"op": "select", "pane": 0, "names": ["secret.zip"]},
        {"op": "command", "id": "open"},
        {"op": "wait", "ms": 1200},
        {"op": "expect", "label": "a zip with a password goes to Archive Utility, which asks for it",
         "statusContains": "has a password", "missing": Z + "/secret"},
        {"op": "shots", "name": "zip-04-password"},
        {"op": "select", "pane": 0, "names": ["fine.zip"]},
        {"op": "command", "id": "extract"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "a plain zip still extracts through Extract Here", "exists": Z + "/fine/readme.txt", "statusContains": "Extracted"},
        {"op": "shots", "name": "zip-05-fine"},
        # The Settings switch (Files and menus): off, opening a zip leaves it to Archive Utility. Only the setting is checked:
        # QA never opens another app.
        {"op": "settings", "set": {"openZipsInFilee": False}},
        {"op": "settingsShots", "pane": "files/openZipsInFilee", "name": "zip-06-settings-off"},
        {"op": "settingsControls", "want": {"openZipsInFilee": False},
         "label": "Settings > Files and menus shows Open zips in Filee off"},
        {"op": "settings", "set": {"openZipsInFilee": True}},
        {"op": "settingsShots", "pane": "files/openZipsInFilee", "name": "zip-07-settings-on"},
        {"op": "settingsControls", "want": {"openZipsInFilee": True},
         "label": "Settings > Files and menus shows Open zips in Filee on"},
    ]
    return steps + zip_browse_steps(fx)


def zip_browse_steps(fx: dict) -> list:
    """Opening is asynchronous; wait on its tab request rather than guessing an extraction delay."""
    Z, A, B = fx.get("zips", ""), fx.get("A", ""), fx.get("B", "")
    quarantine = "0083;abcdef01;Filee QA;ARCHIVE-QA"
    steps = [
        {"op": "navigate", "pane": 1, "path": B},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["fine.zip"]},
        {"op": "command", "id": "open"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "path": Z + "/fine.zip", "bar": "fine.zip · Read-only", "tab": "fine.zip",
         "contains": ["fine"], "inside": True, "noTemporaryPaths": True,
         "label": "Open shows the zip path, tab and read-only bar"},
        {"op": "expect", "crumbsEnd": ["zips", "fine.zip"]},
        {"op": "shots", "name": "zip-08-bar-wide"},
        {"op": "dragDivider", "at": 320},
        {"op": "archive", "bar": "fine.zip · Read-only", "label": "Extract All fits a 320-point pane"},
        {"op": "shots", "name": "zip-09-bar-narrow"},
    ] + audited("read-only archive bar") + [
        {"op": "command", "id": "equalPanes"},
        {"op": "select", "pane": 0, "names": ["fine"]},
        {"op": "command", "id": "quickLook"},
        {"op": "expect", "label": "Quick Look never hands Finder a folder of the temporary copy", "statusContains": "Extract it first"},
        {"op": "command", "id": "open"},
        {"op": "archive", "path": Z + "/fine.zip/fine", "contains": ["readme.txt", "second.txt", "x.zip"]},
        {"op": "select", "pane": 0, "names": ["readme.txt"]},
        {"op": "command", "id": "copyPath"},
        {"op": "expect", "label": "Copy Path uses the zip path", "clipboard": Z + "/fine.zip/fine/readme.txt"},
        {"op": "archive", "action": "openCopy", "label": "external opening prepares a separate locked copy without launching an app"},
    ]
    for view in ("viewThumbnails", "viewColumns", "viewSizes", "viewList"):
        steps.append({"op": "command", "id": view})
        if view == "viewSizes":
            steps.append({"op": "waitSizeWalk"})
        steps.append({"op": "archive", "path": Z + "/fine.zip/fine", "bar": "fine.zip · Read-only",
                      "contains": ["readme.txt", "second.txt", "x.zip"], "label": f"the archive works in {view}"})
    steps.append({"op": "select", "pane": 0, "names": ["readme.txt"]})
    for command in ("rename", "trash", "newFolder", "paste", "cut", "duplicate", "compress", "findDuplicates"):
        steps.append({"op": "archive", "action": "refuse", "id": command,
                      "label": f"{command} is refused with files and undo records unchanged"})
    steps += [
        {"op": "archive", "action": "directRename", "label": "OperationCenter refuses a direct rename"},
        {"op": "archive", "action": "drop", "paths": [A + "/alpha.txt"], "label": "a drop into an archive is refused"},
        {"op": "select", "pane": 0, "names": ["readme.txt"]},
        {"op": "command", "id": "copyToOther"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "F5 copies out", "fileText": {B + "/readme.txt": "fine"}},
        {"op": "select", "pane": 0, "names": ["second.txt"]},
        {"op": "command", "id": "moveToOther"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "F6 copies out too", "fileText": {B + "/second.txt": "second"}},
        {"op": "archive", "fileText": {"second.txt": "second"}, "label": "F6 leaves the source intact"},
        {"op": "command", "id": "up"},
        {"op": "archive", "path": Z + "/fine.zip"},
        {"op": "command", "id": "up"},
        {"op": "archive", "path": Z, "inside": False, "selected": ["fine.zip"], "label": "Up crosses the edge and selects the zip"},
        {"op": "command", "id": "back"},
        {"op": "archive", "path": Z + "/fine.zip", "inside": True},
        {"op": "command", "id": "forward"},
        {"op": "archive", "path": Z, "inside": False, "label": "Back and Forward cross the archive edge"},
        {"op": "command", "id": "back"},
        {"op": "archive", "action": "extractBar"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "label": "the bar extracts the real zip next to itself",
         "exists": Z + "/fine 2/readme.txt", "statusContains": "Extracted"},
        {"op": "command", "id": "undo"},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "Undo of Extract All works from inside the zip", "missing": Z + "/fine 2"},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["nested.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "select", "pane": 0, "names": ["inner.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "path": Z + "/nested.zip/inner.zip", "tab": "inner.zip", "contains": ["nested.txt"],
         "label": "nested zips chain their display paths"},
        {"op": "command", "id": "up"},
        {"op": "archive", "path": Z + "/nested.zip", "selected": ["inner.zip"]},
        {"op": "command", "id": "extract"},
        {"op": "wait", "ms": 1500},
        {"op": "expect", "exists": Z + "/nested/inner.zip", "label": "Extract Here on a nested zip extracts the outermost real zip"},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["links-only.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "select", "pane": 0, "names": ["outside"]},
        {"op": "command", "id": "openInNewTab"},
        {"op": "archive", "path": Z + "/links-only.zip", "tab": "links-only.zip", "label": "Open in New Tab doesn't follow a link out either"},
        {"op": "command", "id": "open"},
        {"op": "archive", "path": Z + "/links-only.zip", "inside": True, "label": "a link out is not followed"},
        {"op": "expect", "statusContains": "is a link to somewhere outside links-only.zip"},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["quarantine.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "select", "pane": 0, "names": ["download.txt"]},
        {"op": "archive", "action": "openCopy", "quarantine": quarantine, "label": "the locked opening copy keeps quarantine"},
        {"op": "command", "id": "copyToOther"},
        {"op": "waitTransfers"},
        {"op": "archive", "action": "quarantine", "path": B + "/download.txt", "value": quarantine,
         "label": "copying out keeps the exact quarantine"},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["changed.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "contains": ["old.txt"]},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "archive", "action": "replace", "path": Z + "/changed.zip", "source": Z + "/changed-new.zip"},
        {"op": "select", "pane": 0, "names": ["changed.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "contains": ["new.txt"], "fileText": {"new.txt": "new contents"},
         "label": "a changed zip shows its new content"},
        {"op": "archive", "action": "state", "label": "state.json holds no filee-archives paths"},
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "typePath", "text": Z + "/fine.zip"},
        {"op": "pathKey", "key": "return"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "path": Z + "/fine.zip", "label": "typing the zip display path opens its folder"},
        {"op": "typePath", "text": Z + "/fine.zip/fine/second.txt"},
        {"op": "pathKey", "key": "return"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "path": Z + "/fine.zip/fine", "selected": ["second.txt"],
         "label": "a typed path to a file in the zip opens its folder and selects it"},
        {"op": "archive", "action": "crumb", "title": "fine.zip"},
        {"op": "archive", "path": Z + "/fine.zip", "selected": ["fine"], "label": "a crumb inside the zip selects the folder it came from"},
        {"op": "archive", "action": "crumb", "title": "zips"},
        {"op": "archive", "path": Z, "inside": False, "selected": ["fine.zip"], "label": "the real folder's crumb selects the zip"},
        {"op": "archive", "action": "cancel", "path": Z + "/fine.zip"},
        {"op": "wait", "ms": 500},
        {"op": "archive", "path": Z, "inside": False, "label": "a late result cannot replace subsequent navigation"},
        {"op": "settings", "set": {"openZipsInFilee": False}},
        {"op": "select", "pane": 0, "names": ["fine.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "archive", "path": Z + "/fine.zip", "inside": True, "label": "Open as Folder works with the switch off"},
        {"op": "settings", "set": {"openZipsInFilee": True}},
        # Rows are used again while a zip scrolls, as in any folder: each keeps its own name, icon and file to drag.
        {"op": "navigate", "pane": 0, "path": Z},
        {"op": "select", "pane": 0, "names": ["many.zip"]},
        {"op": "command", "id": "openArchive"},
        {"op": "archive", "action": "wait"},
        {"op": "select", "pane": 0, "names": ["file-000.txt", "file-001.pdf"]},
        {"op": "scrollRows", "pane": 0, "notches": 120, "label": "900 files in a zip scrolled: no old rows kept, none mixed up"},
        {"op": "shots", "name": "zip-many"},
        {"op": "command", "id": "copyToOther"},
        {"op": "waitTransfers"},
        {"op": "expect", "label": "the 2 selected files copy out after the scroll", "fileText": {B + "/file-000.txt": "file 0", B + "/file-001.pdf": "file 1"}},
        {"op": "archive", "fileText": {"file-000.txt": "file 0"}, "label": "and stay in the zip"},
    ]
    return steps


# Worst-case data pass (~/ai/.claude/skills/appee/references/worst-case.md). Every name is invented; the limits are
# the file system's (255 bytes a name, APFS sparse files, 1970 and 2040 dates). Only inside $TMPDIR/filee-qa/worst.
HUGE_FILES = 50_000  # Nic's largest real folder holds 21,361 files (CLAUDE.md, Facts): about 2.3 times headroom.
DEEP = ["Clients", "Example Corp", "2026", "Q3", "Contracts", "Signed", "Legal review", "Round 2", "Annexes", "Annex B",
        "Pricing", "Regional", "EMEA", "DACH", "Germany", "Bavaria", "Munich office", "Facilities", "Archive", "Old scans"]


def name_of_bytes(text: str, ext: str, limit: int = 255) -> str:
    """The longest prefix of `text` that, with `ext`, fits `limit` UTF-8 bytes: a name at the file system's limit."""
    out = ""
    for ch in text:
        if len((out + ch + ext).encode("utf-8")) > limit:
            break
        out += ch
    return out.rstrip() + ext


def remove_tree(path: Path):
    """rmtree that also removes the folders QA locked (chmod 000)."""
    if not path.exists():
        return
    for d, dirs, _ in os.walk(path):
        for x in dirs:
            try:
                os.chmod(os.path.join(d, x), 0o755)
            except OSError:
                pass
    subprocess.run(["chmod", "-R", "u+rwx", str(path)], capture_output=True)
    shutil.rmtree(path)


def build_worst_fixtures(base: Path) -> dict:
    """The worst-case folder (W), a 20-folder path, Empty, One and Huge (50,000 files)."""
    remove_tree(base)
    w = base / "W"
    w.mkdir(parents=True)
    long_pdf = name_of_bytes("Quarterly business review for the regional sales leadership team, with the pipeline forecast, "
                             "territory plan, hiring plan and partner programme - draft for comments from finance, legal and "
                             "the executive committee - Q3 Board Deck - FINAL (revised) v12 [approved by legal]", ".pdf")
    long_cjk = name_of_bytes("王秀英的第三季度区域销售团队业务回顾包括管道预测区域计划招聘计划和合作伙伴计划财务法务和执行委员会征求意见稿最终修订版第十二版法务已批准" * 2, ".md")
    nfd = unicodedata.normalize("NFD", "Café résumé - Ólafur Darri Ólafsson.txt")
    files = {
        # Row 1 onwards (name order): the long name, the emoji, the 1-letter name, the newline, right to left.
        long_pdf: b"%PDF-1.4\n",
        long_cjk: "# 报告".encode("utf-8"),
        "🦊 Fox - 👩🏽‍💻 Priya pairing notes.md": b"# notes",
        "J": b"",
        "first line\nsecond line.txt": b"newline in the name",
        "تقرير الربع الثالث - نور الهدى عبد الرحمن.pdf": b"%PDF-1.4\n",
        "Đặng Thị Ngọc Hân - hợp đồng.docx": b"docx",
        nfd: b"NFD name",
        "Crème brûlée recipe.txt": b"NFC name",
        "10:30 meeting - agenda.txt": b"colon in the name",
        " Sam   Lee  - leading spaces.txt": b"",
        "trailing space .txt": b"",
        "README": b"no extension",
        "Makefile": b"all:\n",
        "archive.tar.gz": b"\x1f\x8b",
        "invoice-2026-0042.pdf.zip": b"PK",
        "IMG_20250914_183022_HDR_portrait_edited_edited.HEIC": b"",
        "Benachrichtigungseinstellungen.xlsx": b"xlsx",
        "<script>alert(1) &amp; **bold** <b>x.html": b"<p>literal</p>",
        "9f8e7d6c-5b4a-4c3d-8e2f-1a0b9c8d7e6f.json": b"{}",
        "empty-0-bytes.txt": b"",
        ".env.example": b"KEY=example",
        ".Quarterly report.pdf.icloud": b"bplist00",  # the iCloud placeholder name of macOS 13 and older
    }
    for name, data in files.items():
        (w / name).write_bytes(data)
    # 2 TB, sparse: APFS stores no blocks for it.
    with open(w / "vm-disk-2tb.img", "wb") as f:
        f.truncate(2 * 1024 ** 4)
    os.utime(w / "README", (1, 1))  # 1970-01-01 00:00:01 UTC
    os.utime(w / "Makefile", (2_222_222_222, 2_222_222_222))  # 2040-06-02
    os.symlink("loop-b", w / "loop-a")
    os.symlink("loop-a", w / "loop-b")
    os.symlink("does-not-exist.txt", w / "broken link.txt")
    for folder in ["Aleksandra Wiśniewska-Kowalczyk - Projects 2026 and the archive of every signed contract",
                   "🦊 Fox", "مجلد المشاريع", "王秀英", "Locked Folder", "deep"]:
        (w / folder).mkdir()
    os.symlink(str(w / "deep"), w / "link to deep")
    app = w / "Fake Tool.app" / "Contents"
    app.mkdir(parents=True)
    (app / "Info.plist").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
                                    "<key>CFBundleIdentifier</key><string>test.example.faketool</string>"
                                    "<key>CFBundleName</key><string>Fake Tool</string></dict></plist>\n", encoding="utf-8")
    (w / "Family Photos.photoslibrary" / "database").mkdir(parents=True)
    (w / "Locked Folder" / "secret.txt").write_text("x", encoding="utf-8")
    os.chmod(w / "Locked Folder", 0)
    leaf = w / "deep"
    for d in DEEP:
        leaf = leaf / d
    leaf.mkdir(parents=True)
    (leaf / "Scan 0001 - lease agreement.pdf").write_bytes(b"%PDF-1.4\n")
    empty, one, one_folder, huge = base / "Empty", base / "One", base / "One Folder", base / "Huge"
    for d in (empty, one, one_folder / "Only child", huge):
        d.mkdir(parents=True)
    (one / "only-file.txt").write_text("1", encoding="utf-8")
    patterns = ["IMG_2026{0:04d}_{0:06d}.HEIC", "Invoice {0:05d} - Example Supplier GmbH.pdf", "meeting-notes-{0}.md",
                "export_{0:05d}.csv", "Re: Weekly sync {0} - action items.eml", "screen recording {0}.mov"]
    for i in range(HUGE_FILES):
        (huge / patterns[i % len(patterns)].format(i)).touch()
    return {"W": str(w), "leaf": str(leaf), "deep": str(w / "deep"), "empty": str(empty), "one": str(one),
            "oneFolder": str(one_folder), "huge": str(huge), "locked": str(w / "Locked Folder"), "longPdf": long_pdf,
            "nfd": nfd, "fox": str(w / "🦊 Fox"), "arabic": str(w / "مجلد المشاريع"),
            "longFolder": str(w / "Aleksandra Wiśniewska-Kowalczyk - Projects 2026 and the archive of every signed contract")}


def write_worst_home(home: Path, fx: dict):
    """Config home with worst-case favourites, tabs, recent folders and a drop stack."""
    home.mkdir(parents=True, exist_ok=True)
    settings = {"newTabPath": fx["W"], "jumps": {"k": fx["W"]},
                "favourites": [{"name": "Aleksandra Wiśniewska-Kowalczyk - Projects 2026 and the archive", "path": fx["longFolder"]},
                               {"name": "🦊 Fox", "path": fx["fox"]}, {"name": "مجلد المشاريع", "path": fx["arabic"]},
                               {"name": "W", "path": fx["W"]}, {"name": "Old scans", "path": fx["leaf"]}]}
    (home / "settings.json").write_text(json.dumps(settings, indent=2, ensure_ascii=False), encoding="utf-8")
    (home / "actions.json").write_text("[]", encoding="utf-8")
    w = fx["W"]
    # Pane 2 has 15 tabs, 1 per folder of the 20-folder path: more tabs than the pane has room for.
    chain = [fx["deep"] + "/" + "/".join(DEEP[:i]) for i in range(6, 20)]
    state = {"panes": [{"tabs": [{"path": w}, {"path": fx["longFolder"]}, {"path": fx["fox"]}, {"path": fx["arabic"]}], "activeTab": 0},
                       {"tabs": [{"path": p} for p in chain] + [{"path": fx["leaf"]}], "activeTab": 14}],
             "dualPane": True, "activePane": 0, "frame": "{{80, 80}, {1400, 900}}",
             "recent": [fx["leaf"], fx["longFolder"], fx["arabic"], fx["fox"], fx["huge"]],
             "dropStack": [w + "/" + fx["longPdf"], w + "/first line\nsecond line.txt", w + "/🦊 Fox - 👩🏽‍💻 Priya pairing notes.md"]}
    (home / "state.json").write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")


WORST_SIZES = [("default", 1400, 900), ("prompter", 1024, 600), ("dell-portrait", 2160, 3815)]


def worst_suite(fx: dict) -> list:
    W, leaf, huge = fx["W"], fx["leaf"], fx["huge"]
    visible_w = 34  # 23 files + 2 TB file + 3 symlinks + 6 folders + 2 packages + "link to deep", hidden files out
    steps = [
        # Made-up volumes, so Nic's own never show in a snapshot; worst-case names and sizes among them.
        {"op": "demoVolumes", "volumes": [
            {"name": "Macintosh HD", "path": "/", "free": "303 GB", "internal": True},
            {"name": "Samsung T7 Shield - Project Archive 2026 (do not unplug)", "free": "1.82 TB"},
            {"name": "Untitled 2", "free": "0 B"},
            {"name": "王秀英的备份", "free": "931.5 GB"},
            {"name": "NAS-Backup-Share-Example-Corp-Long-Name", "free": "12.4 TB", "local": False}]},
        {"op": "theme", "theme": "light"},
        {"op": "navigate", "pane": 1, "path": leaf},
        {"op": "navigate", "pane": 0, "path": W},
        {"op": "wait", "ms": 400},
        {"op": "expect", "label": "W lists every worst-case name, hidden files out", "visible": visible_w},
        {"op": "query", "text": "cafe"},
        {"op": "expect", "label": "filter: 'cafe' finds the NFD name", "visible": 1},
        {"op": "query", "text": "café"},
        {"op": "expect", "label": "filter: NFC 'café' finds the NFD name", "visible": 1},
        {"op": "query", "text": "王秀英"},
        {"op": "expect", "label": "filter: CJK finds the CJK folder and file", "visible": 2},
        {"op": "query", "text": "zzqx"},
        {"op": "expect", "label": "filter with no match says so, and the status bar drops the old selection",
         "visible": 0, "messageContains": "No match", "statusBar": "items"},
        {"op": "screenshot", "name": "w-filter-none-light"},
        {"op": "query", "text": ""},
        {"op": "select", "pane": 0, "names": ["vm-disk-2tb.img"]},
        {"op": "expect", "label": "status bar: the 2 TB file's size", "statusBar": "2.00 TB"},
        {"op": "key", "keys": "cmd+i"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "Get Info: 2 TB, and on disk almost nothing (sparse)", "infoContains": ["2.00 TB"]},
        {"op": "select", "pane": 0, "names": [fx["longPdf"]]},
        {"op": "key", "keys": "cmd+i"},
        {"op": "wait", "ms": 600},
        {"op": "screenshot", "name": "w-info-255-bytes", "target": "info"},
        {"op": "select", "pane": 0, "names": ["README"]},
        {"op": "key", "keys": "cmd+i"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "Get Info: a 1970 date", "infoContains": ["1970-01-01"]},
        {"op": "select", "pane": 0, "names": ["Makefile"]},
        {"op": "key", "keys": "cmd+i"},
        {"op": "wait", "ms": 600},
        {"op": "expect", "label": "Get Info: a 2040 date", "infoContains": ["2040-"]},
        {"op": "infoClose"},
        {"op": "select", "pane": 0, "names": ["first line\nsecond line.txt"]},
        {"op": "expect", "label": "a line break in a name shows as ⏎ on 1 line", "statusBar": "first line⏎second line.txt"},
        {"op": "screenshot", "name": "w-newline-selected-light"},
        {"op": "selectAll", "pane": 0},
        {"op": "expect", "label": "select all: the count in the status bar", "statusBar": f"{visible_w} selected"},
        {"op": "navigate", "pane": 0, "path": fx["locked"]},
        {"op": "wait", "ms": 300},
        {"op": "expect", "label": "an unreadable folder (chmod 000) blames its permissions, not macOS privacy",
         "messageContains": "permission", "statusBar": "Unavailable", "countContains": ["Unavailable"], "countLacks": "0 items", "refusal": "permissions", "messageActions": []},
        {"op": "screenshot", "name": "w-locked-light"},
        {"op": "navigate", "pane": 0, "path": fx["empty"]},
        {"op": "expect", "label": "Empty: 0 items and the empty state", "visible": 0, "countContains": ["0 items"], "messageContains": "folder is empty"},
        {"op": "screenshot", "name": "w-empty-light"},
        {"op": "navigate", "pane": 0, "path": fx["one"]},
        {"op": "expect", "label": "One: '1 file', never '1 files'", "visible": 1, "countContains": ["1 file"], "countLacks": "1 files"},
        {"op": "navigate", "pane": 0, "path": fx["oneFolder"]},
        {"op": "expect", "label": "One folder: '1 folder'", "countContains": ["1 folder"], "countLacks": "1 folders"},
        {"op": "navigate", "pane": 0, "path": W},
        {"op": "key", "keys": "shift+cmd+i"},
        {"op": "expect", "label": "invisibles shown: the dot files and the iCloud placeholder", "visible": visible_w + 2},
        {"op": "screenshot", "name": "w-invisibles-light"},
        {"op": "key", "keys": "shift+cmd+i"},
        {"op": "navigate", "pane": 1, "path": leaf},
        {"op": "select", "pane": 1, "names": ["Scan 0001 - lease agreement.pdf"]},
        {"op": "key", "keys": "shift+cmd+d"},
        {"op": "expect", "label": "the copied 20-folder path shows in the toast", "pane": 1, "statusContains": "Copied path"},
        {"op": "screenshot", "name": "w-toast-deep-path-light"},
        {"op": "navigate", "pane": 0, "path": W},
        {"op": "select", "pane": 0, "names": [fx["longPdf"]]},
    ]
    # Huge first, before the large window sizes leave their layers behind: the hot-path budgets. SPEC 1.3 sets them for 10,000 files; at 50,000 the list and open budgets scale by 5.
    steps += [
        # The listing alone has the SPEC budget scaled by 5 (750 ms, the measure below); open to rows on screen adds the view
        # (nodes, column sizes): measured 510-760 ms, guarded at 1 s.
        {"op": "measureOpen", "pane": 0, "path": huge, "budgetMs": budget(1000)},
        {"op": "measure", "pane": 0, "query": "inv9"},
        {"op": "expect", "label": f"{HUGE_FILES:,} files listed", "visible": HUGE_FILES},
        {"op": "measureScroll", "pane": 0, "pages": 200},
        {"op": "measureScroll", "pane": 0, "pages": 300, "rowsPerFrame": 3, "budgetMs": budget(16)},
        {"op": "query", "text": "invoice 4"},
        {"op": "expect", "label": "the filter count has thousands separators", "countContains": [f"of {HUGE_FILES:,}"]},
        {"op": "screenshot", "name": "huge-filter-light"},
        {"op": "query", "text": ""},
        {"op": "selectAll", "pane": 0},
        {"op": "expect", "label": "select all in Huge: the count has thousands separators", "statusBar": f"{HUGE_FILES:,} selected"},
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "name": "huge-select-all-dark"},
        {"op": "theme", "theme": "light"},
        {"op": "measure", "pane": 0, "query": "", "label": "memory after Select All in the list, 50,000 files"},
        # Size Browser (SPEC 3.5): the walk of the 50,000-file folder never blocks the main thread and ends within
        # its budget; leaving the view drops the tree, so the memory check below covers the footprint after it.
        {"op": "key", "keys": "cmd+6"},
        {"op": "wait", "ms": 200},
        {"op": "waitSizeWalk", "label": f"the Size Browser walks {HUGE_FILES:,} files within budget", "budgetMs": budget(1000)},
        {"op": "expect", "label": f"the Size Browser counts {HUGE_FILES:,} files", "view": "sizes",
         "sizeStatusContains": [f"{HUGE_FILES:,} files"]},
        {"op": "screenshot", "name": "huge-sizes-light"},
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "name": "huge-sizes-dark"},
        {"op": "theme", "theme": "light"},
        # No filter keystroke here ("query": ""): a filter that hides selected rows deselects them, in every view.
        {"op": "measure", "pane": 0, "query": "", "label": "memory in the Size Browser, 50,000 files"},
        {"op": "key", "keys": "cmd+5"},
        {"op": "wait", "ms": 500},
        {"op": "expect", "label": "leaving the Size Browser drops it and its tree, and keeps the whole selection",
         "view": "list", "sizeViewsAlive": 0, "statusBar": f"{HUGE_FILES:,} selected"},
        # A reload with 50,000 rows selected: the selection comes back in 1 pass (row(forItem:) per path took 77 s).
        # Measured 3.4-3.8 s, nearly all in AppKit's selection of 50,000 rows and what follows it: the guard is for the 77 s.
        {"op": "measure", "pane": 0, "label": "memory after leaving the Size Browser, 50,000 files", "budgetMs": budget(5000)},
        {"op": "navigate", "pane": 0, "path": W},
        {"op": "key", "keys": "cmd+6"},
        {"op": "wait", "ms": 200},
        {"op": "waitSizeWalk", "label": "the Size Browser walks the worst-case names, loops and the locked folder", "budgetMs": budget(1000)},
        {"op": "expect", "label": "the locked folder counts as unreadable; the symlink loops aren't followed",
         "view": "sizes", "sizeStatusContains": ["unreadable"]},
        {"op": "screenshot", "name": "w-sizes-light"},
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "name": "w-sizes-dark"},
        {"op": "theme", "theme": "light"},
        {"op": "key", "keys": "cmd+5"},
        {"op": "wait", "ms": 300},
        {"op": "measure", "pane": 0, "label": "memory after the worst-case Size Browser"},
        {"op": "measureOpen", "pane": 0, "path": W, "budgetMs": budget(150)},
        {"op": "wait", "ms": 3000},  # the app's own memory relief runs 2 s after a folder change
        {"op": "measure", "pane": 0},
        # SPEC 1.3 sets 125 MB for 2 panes and 4 tabs; this home has 19 tabs and just selected 50,000 files (about 120 MB).
        # 180, not 150: malloc_zone_pressure_relief doesn't always return freed memory (CLAUDE.md's measured fact,
        # 112-190 MB range) — 150 flaked run to run for a known allocator quirk, not a leak.
        {"op": "expect", "label": "memory under 180 MB after the 50,000-file folder and its size walk, 19 tabs", "memoryBelowMB": 180},
    ]
    # Tab overflow: pane 2 holds 15 tabs, then 40. The chevron lists the hidden tabs; choosing one selects it and scrolls it into view.
    steps += [
        {"op": "expect", "label": "4 tabs fit: no chevron", "pane": 0, "overflow": False},
        {"op": "expect", "label": "15 tabs: the chevron shows and the active (last) tab is in view", "pane": 1,
         "overflow": True, "activeTab": 14, "activeTabInView": True},
        {"op": "addTabs", "pane": 1, "count": 25},
        {"op": "expect", "label": "40 tabs: the new last tab is active and in view", "pane": 1,
         "tabs": 40, "overflow": True, "activeTab": 39, "activeTabInView": True},
        {"op": "tabOverflow", "pane": 1, "label": "the chevron's menu lists exactly the hidden tabs, not the active one"},
        {"op": "tabOverflow", "pane": 1, "choose": "first", "label": "choosing the 1st hidden tab selects tab 1 and scrolls it into view"},
        {"op": "expect", "label": "tab 1 active and in view", "pane": 1, "activeTab": 0, "activeTabInView": True},
        {"op": "screenshot", "name": "tabs-40-first-light"},
        {"op": "tabOverflow", "pane": 1, "choose": "last", "label": "choosing the last hidden tab selects tab 40 and scrolls it into view"},
        {"op": "expect", "label": "tab 40 active and in view", "pane": 1, "activeTab": 39, "activeTabInView": True},
        {"op": "theme", "theme": "dark"},
        {"op": "screenshot", "name": "tabs-40-last-dark"},
        {"op": "theme", "theme": "light"},
    ]
    for size, width, height in WORST_SIZES:
        steps.append({"op": "window", "width": width, "height": height})
        for theme in ("light", "dark"):
            steps += [{"op": "theme", "theme": theme}, {"op": "key", "keys": "cmd+5"},
                      {"op": "screenshot", "name": f"{size}-list-{theme}"}]
            if size == "default":
                steps += [{"op": "select", "pane": 0, "names": ["deep"]}, {"op": "key", "keys": "cmd+4"},
                          {"op": "key", "keys": "right"}, {"op": "key", "keys": "right"}, {"op": "key", "keys": "right"},
                          {"op": "screenshot", "name": f"{size}-columns-{theme}"},
                          {"op": "key", "keys": "cmd+3"}, {"op": "wait", "ms": 800},
                          {"op": "screenshot", "name": f"{size}-thumbnails-{theme}"},
                          {"op": "key", "keys": "cmd+5"}, {"op": "select", "pane": 0, "names": [fx["longPdf"]]}]
    # The largest zoom step (8 presses of cmd+=, Theme.zoomRange) at the default size.
    steps.append({"op": "window", "width": 1400, "height": 900})
    steps += [{"op": "key", "keys": "cmd+="}] * 9
    steps.append({"op": "expect", "label": "zoom stops at the largest step", "zoom": 8})
    for theme in ("light", "dark"):
        steps += [{"op": "theme", "theme": theme}, {"op": "key", "keys": "cmd+5"}, {"op": "screenshot", "name": f"zoom-max-list-{theme}"},
                  {"op": "key", "keys": "cmd+3"}, {"op": "wait", "ms": 800}, {"op": "screenshot", "name": f"zoom-max-thumbnails-{theme}"},
                  {"op": "key", "keys": "cmd+5"}]
    steps += [{"op": "key", "keys": "cmd+0"},
              {"op": "window", "width": 640, "height": 360}, {"op": "theme", "theme": "light"},
              {"op": "screenshot", "name": "min-size-list-light"},
              {"op": "window", "width": 1400, "height": 900}]
    return steps


# window id, png: the window as macOS composites it over the other windows of its own app (the glass suite's backdrop), and
# no other app's. `screencapture -l` takes a window alone: its glass then has nothing behind it, and paints a grey patch.
COMPOSITE_SOURCE = """
import AppKit
import ScreenCaptureKit

@main struct Composite {
    static func main() async throws {
        guard CGPreflightScreenCaptureAccess(), let id = CGWindowID(CommandLine.arguments[1]) else { exit(1) }
        _ = await MainActor.run { NSApplication.shared }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }), let app = window.owningApplication,
              let display = content.displays.first(where: { $0.frame.contains(window.frame) }) else { exit(1) }
        // The backdrop has no title: Settings, open over the window, stays out.
        let own = content.windows.filter { $0.windowID == id || $0.owningApplication?.processID == app.processID && ($0.title ?? "").isEmpty }
        let shot = SCStreamConfiguration()
        shot.sourceRect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        shot.width = Int(window.frame.width * 2)
        shot.height = Int(window.frame.height * 2)
        shot.showsCursor = false
        let image: CGImage = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: own), configuration: shot)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
}
"""


def composite_tool(folder: Path) -> list:
    """The command that runs COMPOSITE_SOURCE, compiled once. Empty without a Swift compiler: then no picture, not a false one."""
    tool = folder / f"composite-{hashlib.sha1(COMPOSITE_SOURCE.encode()).hexdigest()[:8]}"
    if not tool.exists():
        source = tool.with_suffix(".swift")
        source.write_text(COMPOSITE_SOURCE, encoding="utf-8")
        try:
            subprocess.run(["swiftc", "-parse-as-library", str(source), "-o", str(tool)], check=True, capture_output=True, timeout=120)
        except (OSError, subprocess.SubprocessError):
            return []
    return [str(tool)]


def window_shots(out: Path, stop: threading.Event, tool: "list | None" = None):
    """The windowShot op: macOS's own picture of the window (the toolbar's glass, the traffic lights), which the app's
    cacheDisplay can't draw. The app writes <name>.capture with its window number; this writes <name>.png and removes
    the request. "tool": what takes the picture, instead of screencapture. Without Screen Recording permission, or with the
    screen locked, no picture comes and the step reports captured: false."""
    tool = ["screencapture", "-x", "-o", "-l"] if tool is None else tool
    while not stop.is_set():
        for req in out.glob("*.capture"):
            try:
                wid = req.read_text(encoding="utf-8").strip()
                png = req.with_suffix(".png")
                if tool:
                    subprocess.run([*tool, wid, str(png)], timeout=10, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.TimeoutExpired):
                pass
            req.unlink(missing_ok=True)
        stop.wait(0.1)


# Extra environment for a suite. macos27-fallback: Filee acts as on macOS 27.4, a release the square-corner override
# isn't tested on (QA only: MacOSCompat.current reads FILEE_QA_MACOS only under FILEE_QA).
# glass: its window is on screen in every space, for the pictures.
SUITE_ENV = {"macos27-fallback": {"FILEE_QA_MACOS": "27.4"}, "customactions-readonly": {"FILEE_READONLY": "1"},
             "glass": {"FILEE_QA_EVERY_SPACE": "1"}, "textsize": {"FILEE_QA_EVERY_SPACE": "1"}}


def run_suite(name: str, steps: list, home: Path, out: Path, fx: dict) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    script = out / "steps.json"
    script.write_text(json.dumps(steps, indent=2), encoding="utf-8")
    env = dict(os.environ)
    env.update({"FILEE_HOME": str(home), "FILEE_QA": str(script), "FILEE_QA_OUT": str(out), "FILEE_QA_CONFLICT": "keepBoth"})
    env.update(SUITE_ENV.get(name, {}))
    env.pop("PYTHONPATH", None)
    start = time.time()
    stop = threading.Event()
    tool = composite_tool(home) if name == "glass" else None
    shooter = threading.Thread(target=window_shots, args=(out, stop, tool), daemon=True)
    shooter.start()
    try:
        # No saved window state: after a crash, AppKit's "reopen windows?" alert would wait for a click and stall the suite.
        subprocess.run([str(APP), "-ApplePersistenceIgnoreState", "YES"], env=env, timeout={"worst": 600, "a11y": 600, "ux": 300, "settings": 300, "glass": 300}.get(name, 180),
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return {"suite": name, "error": "timeout"}
    finally:
        stop.set()
    report_path = out / "report.json"
    if not report_path.exists():
        return {"suite": name, "error": "no report"}
    report = json.loads(report_path.read_text(encoding="utf-8"))
    closed = report["steps"][-1].get("error") if report["steps"] else None
    if closed and "window was closed" in closed:
        return {"suite": name, "error": closed}
    if len(report["steps"]) < len(steps):
        # The report is written step by step: a short one means Filee stopped (a crash) mid-suite.
        last = steps[len(report["steps"])]
        return {"suite": name, "error": f"Filee stopped at step {len(report['steps']) + 1} of {len(steps)} ({last.get('op')}): "
                                        "see ~/Library/Logs/DiagnosticReports/Filee-*.ips"}
    report["suite"] = name
    report["seconds"] = round(time.time() - start, 1)
    return report


FAKE_OPEN = r"""#!/usr/bin/env python3
# Stands in for /usr/bin/open in the cli suite: answers a filee:// URL the way the app does, in live.json.
import json, os, sys, urllib.parse
url = urllib.parse.urlparse(sys.argv[-1])
q = urllib.parse.parse_qs(url.query)
live = os.path.join(os.environ["FILEE_HOME"], "run", "live.json")
with open(live, encoding="utf-8") as f:
    state = json.load(f)
state["last_action"] = {"name": url.netloc, "rid": q.get("rid", [""])[0], "ok": os.environ.get("FAKE_OK", "1") == "1"}
if url.netloc == "stack-add":
    state["stack"] = state.get("stack", []) + q.get("path", [])
if url.netloc == "reveal":
    state["active_path"] = q["path"][0]
with open(live + ".tmp", "w", encoding="utf-8") as f:
    json.dump(state, f)
os.replace(live + ".tmp", live)
"""


def suite_cli() -> int:
    """The agent interface contract (~/ai/.claude/skills/appee/references/agent-interface.md) on a scratch home.

    Never sends a real filee:// URL: LaunchServices would hand it to Nic's running Filee. Writes run against a
    fake `open` (FILEE_OPEN_TOOL), and the app's own echo runs through the QA harness `url` op.
    """
    import re
    import select
    import threading
    fails = 0
    checks = 0

    def ok(cond, label):
        nonlocal fails, checks
        checks += 1
        fails += not cond
        if not cond:
            print(f"   ❌ {label}", file=sys.stderr)

    base = BASE / "cli"
    fx = build_fixtures(base / "fixtures")
    home = base / "home"
    if home.exists():
        shutil.rmtree(home)
    write_home(home, fx)
    a, b = Path(fx["A"]), Path(fx["B"])
    saved = json.loads((home / "state.json").read_text(encoding="utf-8"))
    saved["dropStack"] = [str(a / "alpha.txt")]
    (home / "state.json").write_text(json.dumps(saved), encoding="utf-8")
    fake = base / "fake-open.py"
    fake.write_text(FAKE_OPEN, encoding="utf-8")
    fake.chmod(0o755)
    cli = [sys.executable, str(ROOT / "filee.py")]
    env = dict(os.environ, FILEE_HOME=str(home), FILEE_OPEN_TOOL=str(fake))
    env.pop("PYTHONPATH", None)

    def j(args: list, e: dict = env):
        r = subprocess.run(cli + args + ["--json"], env=e, capture_output=True, text=True)
        try:
            return r.returncode, json.loads(r.stdout)
        except json.JSONDecodeError:
            return r.returncode, None

    rc, d = j(["describe"])
    names = {x["name"] for x in (d or {}).get("commands", [])}
    helptext = subprocess.run(cli + ["--help"], capture_output=True, text=True).stdout
    parsed = set(re.search(r"\{([a-z,\-]+)\}", helptext).group(1).split(","))
    ok(rc == 0 and d and d["app"] == "filee", "describe --json")
    ok(names == parsed, f"describe lists every subcommand ({sorted(parsed - names)} missing)")
    ok(d and all(x["effect"] in ("read", "write", "destructive") for x in d["commands"]), "each command has an effect")
    rc, s = j(["status"])
    ok(rc == 0 and s and s["running"] is False and s["pid"] is None and s["stack"] == 1, "status --json without the app")
    r = subprocess.run(cli + ["--json", "status"], env=env, capture_output=True, text=True)
    ok(r.returncode == 0 and r.stdout.startswith("{") and json.loads(r.stdout)["running"] is False, "--json before the command counts too")
    rc, s = j(["stack"])
    ok(rc == 0 and s and s["count"] == 1 and s["paths"] == [str(a / "alpha.txt")], "stack --json reads state.json without the app")
    rc, s = j(["selection"])
    ok(rc == 4 and s and s["ok"] is False, "selection without the app exits 4")
    rc, s = j(["reveal", str(a)])
    ok(rc == 4 and s and s["ok"] is False, "a write without the app exits 4")
    rc, s = j(["reveal", str(a / "missing.txt")])
    ok(rc == 1 and s and s["ok"] is False, "reveal refuses a missing path")
    rc, s = j(["new-tab", str(a / "alpha.txt")])
    ok(rc == 1 and s and s["ok"] is False, "new-tab refuses a file")
    r = subprocess.run(cli + ["no-such-command", "--json"], env=env, capture_output=True, text=True)
    ok(r.returncode == 2, "an unknown command is a usage error")

    # A live state with this process as the app: the CLI's half of a confirmed write.
    live = home / "run" / "live.json"
    live.parent.mkdir(parents=True, exist_ok=True)
    live.write_text(json.dumps({"pid": os.getpid(), "version": "qa", "windows": 1, "transfers": 0, "stack": [],
                                "active_path": str(a), "selection": [str(a / "alpha.txt"), str(a / "beta.md")],
                                "selection_count": 2, "active_pane": 0, "dual_pane": True,
                                "panes": [{"tabs": [str(a)], "active_tab": 0}, {"tabs": [str(b)], "active_tab": 0}]}), encoding="utf-8")
    rc, s = j(["status"])
    ok(rc == 0 and s and s["running"] and s["selection_count"] == 2 and s["active_path"] == str(a), "status --json reads live.json")
    rc, s = j(["selection", "-n", "1"])
    ok(rc == 0 and s and s["count"] == 2 and len(s["paths"]) == 1 and s["more"] is True, "selection -n 1 --json is bounded")
    rc, s = j(["tabs"])
    ok(rc == 0 and s and len(s["panes"]) == 2, "tabs --json")
    # A name with terminal codes: shown as text in a terminal, given as it is to a script.
    was, odd = live.read_text(encoding="utf-8"), str(a / "x\x1b]0;hi\x07\x9b31m.txt")
    live.write_text(json.dumps(dict(json.loads(was), selection=[odd], stack=[odd], panes=[{"tabs": [odd], "active_tab": 0}])), encoding="utf-8")
    for command in (["selection"], ["stack"], ["tabs"], ["selection", "--json"], ["reveal", odd]):
        main_end, term = os.openpty()
        r = subprocess.Popen(cli + command, env=env, stdout=term, stderr=term)
        shown = b""
        # Read while our own end stays open: macOS drops what nobody read once the last one closes.
        while True:
            over = r.poll() is not None
            if select.select([main_end], [], [], 0.05)[0]:
                shown += os.read(main_end, 4096)
            elif over:
                break
        os.close(term)
        os.close(main_end)
        text = shown.decode("utf-8")
        ok("hi" in text and not any(ord(c) < 32 and c not in "\r\n" or 127 <= ord(c) < 160 for c in text), f"{' '.join(command[:1])}: no terminal codes from a name")
    ok(subprocess.run(cli + ["selection"], env=env, capture_output=True).stdout.decode("utf-8") == odd + "\n", "a pipe gets the name as it is")
    rc, s = j(["selection"])
    ok(s and s["paths"] == [odd], "--json gives the name as it is")
    live.write_text(was, encoding="utf-8")
    rc, s = j(["stack-add", str(a / "beta.md")])
    ok(rc == 0 and s and s["confirmed"] and s["stack"] == 1, "stack-add --json is confirmed and changes status")
    rc, s = j(["reveal", str(b)])
    ok(rc == 0 and s and s["confirmed"] and s["active_path"] == str(b.resolve()), "reveal --json is confirmed")
    rc, s = j(["stack-clear"], dict(env, FAKE_OK="0"))
    ok(rc == 1 and s and s["ok"] is False, "an action the app reports as failed exits 1")
    live.write_text(json.dumps({"pid": 999_999}), encoding="utf-8")
    rc, s = j(["status"])
    ok(rc == 0 and s and s["running"] is False, "a dead pid in live.json means not running")

    # The app's half: the running QA instance publishes live.json and echoes request ids.
    live.unlink()
    steps = [{"op": "navigate", "pane": 0, "path": str(a)},
             {"op": "select", "pane": 0, "names": ["alpha.txt", "beta.md"]},
             {"op": "wait", "ms": 1500},
             {"op": "url", "url": f"filee://reveal?path={b}&rid=qarid1"},
             {"op": "url", "url": f"filee://stack-add?path={a / 'beta.md'}&rid=qarid2"},
             {"op": "wait", "ms": 3000}]
    out = BASE / "reports" / datetime.now().strftime("%y%m%d-%H%M%S") / "cli-app"
    t = threading.Thread(target=run_suite, args=("cli-app", steps, home, out, fx))
    t.start()
    seen_selection = False
    s, state = None, {}
    for _ in range(120):
        time.sleep(0.1)
        rc, s = j(["status"])
        if s and s.get("selection_count") == 2:
            rc2, sel = j(["selection"])
            # A read can land mid-write of live.json: 1 good read is enough, a later bad one doesn't undo it.
            seen_selection = seen_selection or bool(sel and [Path(p).name for p in sel["paths"]] == ["alpha.txt", "beta.md"])
        try:
            state = json.loads(live.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            state = {}
        if (state.get("last_action") or {}).get("rid") == "qarid2":
            break
    rc, s = j(["status"])  # after the echo: status read in the loop can predate the last write
    ok(seen_selection, "selection --json reads the running app's selection")
    ok(s and s["running"] and s["pid"] and s["windows"] == 1, "status --json reads the running app's live.json")
    ok(os.path.realpath(str(s and s.get("active_path"))) == os.path.realpath(b), "reveal moved the active pane")
    last = state.get("last_action") or {}
    ok(last.get("rid") == "qarid2" and last.get("ok") is True and last.get("name") == "stack-add", "the app echoes the request id")
    ok(s and s["stack"] == 2, "stack-add changed the drop stack")
    ok(str(state.get("bundle_path", "")).endswith("Filee.app"), "live.json names the app copy, for open -a")
    t.join()
    rc, s = j(["status"])
    ok(s and s["running"] is False, "status --json after the app quit")
    print(f"{'✅' if not fails else '❌'} cli: {checks - fails}/{checks} checks passed")
    return fails


def suite_appicon() -> int:
    """The layered app icon (Icon Composer, app_icon.py) made it into the built app, in every appearance.

    Reads build/Filee.app only: no launch. With Icon Composer's ictool installed, also renders Default, Dark, Tinted
    and Clear (light and dark) to the report folder as evidence.
    """
    import plistlib
    fails = 0
    checks = 0

    def ok(cond, label):
        nonlocal fails, checks
        checks += 1
        fails += not cond
        print(f"   {'✅' if cond else '❌'} {label}", file=sys.stdout if cond else sys.stderr)

    root = ROOT
    bundle = ROOT / "build/Filee.app"
    ok(subprocess.run([sys.executable, str(root / "app_icon.py"), "--check"], capture_output=True).returncode == 0,
       "AppIcon.icon matches assets/AppIcon.svg and AppIcon-dark.svg")
    res = bundle / "Contents/Resources"
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    ok(info.get("CFBundleIconName") == "AppIcon", "Info.plist names the asset-catalog icon (CFBundleIconName AppIcon)")
    ok((res / f"{info.get('CFBundleIconFile', 'AppIcon')}.icns").is_file() or (res / "AppIcon.icns").is_file(),
       "AppIcon.icns fallback compiled from the .icon")
    car = res / "Assets.car"
    ok(car.is_file(), "Assets.car in the app")
    if car.is_file():
        r = subprocess.run(["xcrun", "assetutil", "--info", str(car)], capture_output=True, text=True)
        try:
            entries = json.loads(r.stdout or "[]")
        except json.JSONDecodeError:
            entries = []
        names = [e for e in entries if e.get("Name") == "AppIcon" or e.get("AssetType") in ("Icon Image", "IconImage")]
        ok(bool(names), f"Assets.car holds the AppIcon ({len(names)} renditions)")
        blob = json.dumps(entries)
        ok("dark" in blob.lower(), "Assets.car has a dark rendition")
        tinted = any(k in blob.lower() for k in ("tinted", "tintable", "luminance"))
        ok(tinted, "Assets.car has a tinted or clear rendition")
    ictool = next((p for p in [Path("/Applications/Icon Composer.app/Contents/Executables/ictool"),
                               Path("/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool")]
                   if p.exists()), None)
    if ictool:
        out = BASE / "reports" / datetime.now().strftime("%y%m%d-%H%M%S") / "appicon"
        out.mkdir(parents=True, exist_ok=True)
        for rendition in ["Default", "Dark", "TintedLight", "TintedDark", "ClearLight", "ClearDark"]:
            png = out / f"AppIcon-{rendition}.png"
            r = subprocess.run([str(ictool), str(root / "FileeMac/Resources/AppIcon.icon"), "--export-image", "--output-file",
                                str(png), "--platform", "macOS", "--rendition", rendition, "--width", "512", "--height",
                                "512", "--scale", "2"], capture_output=True, text=True)
            ok(r.returncode == 0 and png.is_file() and png.stat().st_size > 1000, f"ictool renders {rendition}")
        print(f"   📁 {out}")
    else:
        print("   ⏭ ictool (Icon Composer) not installed: no renders")
    print(f"{'✅' if not fails else '❌'} appicon: {checks - fails}/{checks} checks passed")
    return fails


def main():
    ap = argparse.ArgumentParser(description="Filee end-to-end QA")
    ap.add_argument("--only", help="run 1 suite")
    ap.add_argument("--list", action="store_true")
    args = ap.parse_args()

    if not APP.exists():
        print("❌ build/Filee.app missing: run ./build.sh", file=sys.stderr)
        sys.exit(1)
    names = list(suites({"A": "", "B": "", "big": "", "pics": ""}).keys()) + ["worst", "cli", "appicon"]
    if args.list:
        print("\n".join(names))
        return
    chosen = [args.only] if args.only else names
    total_fail = 0
    stamp = datetime.now().strftime("%y%m%d-%H%M%S")
    for name in chosen:
        if name == "cli":
            print("▶ cli (agent interface)…", flush=True)
            total_fail += suite_cli()
            continue
        if name == "appicon":
            print("▶ appicon (layered app icon)…", flush=True)
            total_fail += suite_appicon()
            continue
        base = BASE / name
        home = base / "home"
        if home.exists():
            shutil.rmtree(home)
        if name == "worst":
            print(f"▶ worst: building the worst-case fixtures ({HUGE_FILES:,} files)…", flush=True)
            fx = build_worst_fixtures(base / "fixtures")
            write_worst_home(home, fx)
            steps = worst_suite(fx)
        else:
            fx = build_fixtures(base / "fixtures")
            write_home(home, fx)
            if name == "recovery":
                write_recovery_journal(home, fx)
            if name == "verify":
                fx["disk"] = attach_verify_disk(base)
                Path(fx["A"], "note.txt").write_text("new note", encoding="utf-8")
                Path(fx["pics"], "note.txt").write_text("old note", encoding="utf-8")
            if name == "preview":
                fx["D"] = build_preview_fixtures(base / "fixtures")
            if name == "details":
                fx["E"] = build_details_fixtures(base / "fixtures")
            if name == "newfiles":
                write_templates(home)
            if name == "groups":
                fx["G"] = build_group_fixtures(base / "fixtures")
            if name == "leftovers":
                fx["leftovers"] = build_leftovers_fixtures(base / "fixtures")
                write_leftovers_state(home, fx["leftovers"])
            if name == "workspaces":
                write_workspace_state(home, fx)
            if name in ("compare", "a11y"):
                fx["CL"], fx["CR"] = build_compare_fixtures(base / "fixtures")
            if name == "ticks":
                fx["CL"], fx["CR"] = build_compare_fixtures(base / "fixtures")
                fx.update(build_ticks_fixtures(base / "fixtures"))
                for root in (fx["CL"], fx["CR"]):
                    for i in range(8):
                        Path(root, "Shared", f"child-{i}.txt").write_text("child", encoding="utf-8")
            if name == "duplicates":
                fx["duplicates"] = build_duplicate_fixtures(base / "fixtures")
            if name == "textsize":
                fx["names"] = build_name_fixtures(base / "fixtures")
            if name == "sorts":
                fx["S"] = build_sort_fixtures(base / "fixtures")
            steps = suites(fx)[name]
        out = BASE / "reports" / stamp / name
        print(f"▶ {name} ({len(steps)} steps)…", flush=True)
        try:
            r = run_suite(name, steps, home, out, fx)
        finally:
            if name == "verify":
                detach_verify_disk(base)
        if "error" in r:
            print(f"❌ {name}: {r['error']}", file=sys.stderr)
            total_fail += 1
            continue
        fails = [s for s in r["steps"] if not s.get("ok")]
        total_fail += len(fails)
        # A labelled step is a check too (mainMenu, contextPick, alertShot…), as are expect steps and budgets.
        checks = [s for s in r["steps"] if s.get("op") == "expect" or s.get("budget_ms") or s.get("label") or not s.get("ok")]
        print(f"{'✅' if not fails else '❌'} {name}: {len([c for c in checks if c.get('ok')])}/{len(checks)} checks passed in {r['seconds']}s (launch {r.get('launch_ms')} ms)")
        for f in fails:
            print(f"   ❌ {f.get('op')} {f.get('label', '')}: {json.dumps({k: v for k, v in f.items() if k not in ('op', 'label', 'ok')})}", file=sys.stderr)
        for s in r["steps"]:
            if s.get("op") == "measure":
                print(f"   📏 {s.get('items')} items: list {s.get('list_ms')} ms (syscalls {s.get('lister_ms')} ms), filter {s.get('filter_ms')} ms, memory {s.get('memory_mb')} MB, launch {s.get('launch_ms')} ms")
            if s.get("op") == "measureOpen":
                print(f"   📏 open {s.get('items')} items to rows on screen: {s.get('open_ms')} ms (budget {s.get('budget_ms')} ms)")
            if s.get("op") == "measureScroll":
                print(f"   📏 scroll {s.get('rows')} rows, {s.get('pages')} frames of {s.get('rows_per_frame')} rows: p50 {s.get('p50_ms')} ms, p95 {s.get('p95_ms')} ms, max {s.get('max_ms')} ms")
        print(f"   📁 {out}")
    print(f"\n{'✅ All suites passed' if total_fail == 0 else f'❌ {total_fail:,} failure' + ('' if total_fail == 1 else 's')}")
    sys.exit(1 if total_fail else 0)


if __name__ == "__main__":
    main()
