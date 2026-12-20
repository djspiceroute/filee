"""Features: every menu item of each app, read through Accessibility, matched against features.json. Each found
feature keeps the menu item that proves it."""

from __future__ import annotations

import json
import re
import time
from pathlib import Path

from .common import HERE, Session, ax, front, write_json


def load() -> list[dict]:
    return json.loads((HERE / "features.json").read_text(encoding="utf-8"))["features"]


SORT_MENU = re.compile(r"\b((sort|group|arrange|clean up)(ed)? by|show columns)\b", re.I)


def match(features: list[dict], items: list[dict]) -> dict:
    # The Window menu lists open windows by folder, and Go lists places (Dropbox, iCloud Drive): those titles are
    # names, not commands, so they prove nothing.
    # Recent-places lists hold folder paths, and Sort By / Group By submenus hold column names (Permissions, Size):
    # those prove a sort option, not the command, so only the sort feature may match them.
    paths = [(" > ".join(i["path"]), i) for i in items
             if not ("filee-compare" in i["path"][-1] or i["path"][-1].startswith(("/", "~"))
                     or (i["path"][0] == "Window" and "/" in i["path"][-1])
                     # The app menu's Services come from other apps (Keka, Terminal, Finder), not this one.
                     or (len(i["path"]) > 2 and i["path"][1] == "Services"))]
    found = {}
    for f in features:
        pats = [re.compile(p, re.I) for p in f["patterns"]]
        pool = paths if f["id"] == "sort" else [(p, i) for p, i in paths if not SORT_MENU.search(p)]
        hit = next((p for p, _ in pool if any(r.search(p.lower()) for r in pats)), None)
        found[f["id"]] = hit
    return found


def run(apps: list[dict], evidence: Path, folder: Path) -> dict:
    features = load()
    session = Session()
    out = {}
    try:
        for app in apps:
            print(f"🧭 {app['name']}")
            session.launch(app, folder)
            front(app)
            time.sleep(1)
            menus = ax("menus", app["bundle"], timeout=90)
            items = menus.get("items") or []
            write_json(evidence / app["slug"] / "menus.json", menus)
            session.close(app, [folder])
            found = match(features, items)
            got = sum(f["weight"] for f in features if found[f["id"]])
            total = sum(f["weight"] for f in features)
            shortcuts = sum(1 for i in items if i.get("key"))
            out[app["name"]] = {"found": found, "menu_items": len(items), "with_shortcut": shortcuts,
                                "error": None if menus.get("ok") else menus.get("error"),
                                "score": round(100 * got / total) if items else None}
    finally:
        session.cleanup()
    return {"features": [{k: f[k] for k in ("id", "name", "area", "weight")} for f in features], "apps": out}
