"""Filee against the other Mac file managers, in 5 areas, with evidence for every cell.

    python3 compare.py                         # every area, every installed app (about 40 minutes)
    python3 compare.py --areas security,features
    python3 compare.py --apps filee,finder,path-finder --runs 1
    python3 compare.py --judges claude,codex,gemini
    python3 compare.py --export-only           # rewrite the CSVs from results.json

Areas (comparison/<area>.py says how each is measured):

- performance: launch, open 10,000 and 50,000 files, memory with 1 and 11 folders, CPU at idle, app size (screen OCR)
- security: signature, notarisation, hardened runtime, sandbox, entitlements, helpers, telemetry SDKs, updater,
  network at idle, CVEs from NVD
- features: 56 features looked for in every menu item, read through Accessibility (comparison/features.json)
- functionality: the same copy jobs in each app (Edit > Paste on a disk image), checked on disk
- polish: Light and Dark screenshots, Dark mode, Accessibility labels, UI toolkit, and AI reviews kept apart

Apps: Filee, Finder, Path Finder, ForkLift, Commander One, DCommander, Marta and QSpace, the ones installed.

Writes to --out (default ~/Dropbox/Filee/test-evidence/<date>/compare, else .private/compare/<date>): results.json,
1 CSV per area for the scorecard page, and evidence/<app>/ (menus, security, screenshots, copy results). Screenshots
of other apps can show their sidebars (your favourites and disks), so this folder is never in the public repo.

While it runs the apps open, take the focus and quit; a running Filee quits and opens again at the end; the system
appearance switches to Light and Dark and back; the pasteboard is saved and put back. The app that runs it needs
Screen Recording and Accessibility access, and Automation for System Events. Nothing is written outside $TMPDIR and --out.
"""

from __future__ import annotations

import argparse
import csv
import json
import statistics
import sys
from datetime import date, datetime, timezone
from pathlib import Path

from comparison import common

AREAS = ["security", "features", "performance", "functionality", "polish"]


def default_out() -> Path:
    dropbox = Path.home() / "Dropbox/Filee/test-evidence"
    base = dropbox if dropbox.exists() else common.ROOT / ".private/compare"
    return base / date.today().isoformat() / ("compare" if dropbox.exists() else "")


def run_area(area: str, apps: list[dict], args, evidence: Path) -> dict:
    folder = common.WORK / "plain"
    folder.mkdir(parents=True, exist_ok=True)
    for i in range(20):
        (folder / f"plain-{i:02d}.txt").touch()
    if area == "performance":
        from comparison import perf
        return perf.run(apps, args.runs, evidence)
    if area == "security":
        from comparison import security
        return security.run(apps, evidence, folder, network=not args.no_network)
    if area == "features":
        from comparison import features
        return features.run(apps, evidence, folder)
    if area == "functionality":
        from comparison import function
        return function.run(apps, evidence)
    if area == "polish":
        from comparison import polish
        return polish.run(apps, evidence, args.judges)
    raise ValueError(area)


def summary(results: dict) -> list[dict]:
    rows = []
    for app in results["apps"]:
        row = {"app": app["name"], "version": app["version"]}
        scores = []
        for area in AREAS:
            a = results["areas"].get(area, {})
            s = (a.get("scores", {}).get(app["name"], {}).get("score") if area == "performance"
                 else a.get("apps", {}).get(app["name"], {}).get("score"))
            row[area] = s
            if s is not None:
                scores.append(s)
        row["overall"] = round(statistics.mean(scores)) if scores else None
        rows.append(row)
    return rows


def write_csv(path: Path, rows: list[dict]):
    if not rows:
        return
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)


def tick(v) -> str:
    return "yes" if v is True else "no" if v is False else "n/a"


def export(results: dict, out: Path):
    write_csv(out / "scores.csv", summary(results))
    a = results["areas"]
    if "performance" in a:
        p = a["performance"]
        write_csv(out / "performance.csv", [
            {"app": n, "metric": m["label"], "key": m["key"], "value": r["metrics"].get(m["key"]), "unit": m["unit"],
             "score": p["scores"][n]["by_metric"].get(m["key"])}
            for n, r in p["apps"].items() for m in p["metrics"]])
    if "security" in a:
        s = a["security"]
        write_csv(out / "security.csv", [
            {"app": n, "check": c["label"], "weight": c["weight"], "result": tick(r["checks"][c["id"]])}
            for n, r in s["apps"].items() for c in s["checks"]])
    if "features" in a:
        f = a["features"]
        write_csv(out / "features.csv", [
            {"app": n, "feature": x["name"], "area": x["area"], "weight": x["weight"],
             "found": "yes" if r["found"].get(x["id"]) else "no", "menu_item": r["found"].get(x["id"]) or ""}
            for n, r in f["apps"].items() for x in f["features"]])
    if "functionality" in a:
        fn = a["functionality"]
        write_csv(out / "functionality.csv", [
            {"app": n, "check": c["label"], "result": tick(r["checks"].get(c["id"], {}).get("ok")),
             "detail": r["checks"].get(c["id"], {}).get("detail", r.get("error", ""))}
            for n, r in fn["apps"].items() for c in fn["checks"]])
    if "polish" in a:
        write_csv(out / "polish.csv", [
            {"app": n, "follows_dark_mode": tick(r["follows_dark_mode"]), "labelled_controls_pct": r["labelled_pct"],
             "controls": r["audit"].get("controls"), "toolkit": r["toolkit"], "measured_score": r["measured_score"],
             "ai_review_mean": r["review_mean"], "score": r["score"]}
            for n, r in a["polish"]["apps"].items()])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--areas", default=",".join(AREAS), help="comma-separated: " + ", ".join(AREAS))
    ap.add_argument("--apps", default="", help="comma-separated slugs, such as filee,finder,path-finder")
    ap.add_argument("--runs", type=int, default=3, help="measured performance rounds (default 3)")
    ap.add_argument("--judges", default="claude", help="AI reviewers for polish: claude, codex, gemini, or none")
    ap.add_argument("--no-network", action="store_true", help="skip the 30 s idle network check per app")
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument("--export-only", action="store_true")
    args = ap.parse_args()
    args.judges = [] if args.judges == "none" else [j.strip() for j in args.judges.split(",") if j.strip()]
    out = args.out or default_out()
    out.mkdir(parents=True, exist_ok=True)
    results_file = out / "results.json"
    previous = json.loads(results_file.read_text(encoding="utf-8")) if results_file.exists() else {}
    if args.export_only:
        export(previous, out)
        return 0

    problems = common.env_ok()
    if problems:
        print("❌ " + "\n❌ ".join(problems))
        return 2
    areas = [x.strip() for x in args.areas.split(",") if x.strip()]
    unknown = [x for x in areas if x not in AREAS]
    if unknown:
        print(f"❌ unknown areas: {unknown}")
        return 2
    apps, missing = common.find_apps([x.strip() for x in args.apps.split(",") if x.strip()] or None)
    print("📦 " + ", ".join(f"{a['name']} {a['version']}" for a in apps) + (f" · not installed: {', '.join(missing)}" if missing else ""))
    common.ensure_setapp(apps)
    filee = next((a for a in apps if a["bundle"] == common.FILEE_ID), None)
    filee_was_running = bool(filee and common.running(filee))
    if filee_was_running:
        common.quit_app(filee)
    results = {"date": date.today().isoformat(), "machine": common.machine(), "apps": apps, "not_installed": missing,
               "areas": previous.get("areas", {}) if previous.get("apps") and [a["name"] for a in previous["apps"]] == [a["name"] for a in apps] else {}}
    evidence = out / "evidence"
    try:
        for area in areas:
            print(f"\n▶ {area}")
            started = datetime.now(timezone.utc)
            results["areas"][area] = run_area(area, apps, args, evidence)
            results["areas"][area]["measured_at"] = started.isoformat(timespec="seconds")
            common.write_json(results_file, results)
    finally:
        if not common.sh(["pgrep", "-x", "Finder"]).stdout.strip():
            common.sh(["open", "-g", "-a", "Finder"])  # Finder quit during the run (it shouldn't): bring it back
        if filee_was_running:
            common.sh(["open", "-g", "-a", filee["path"]])
    export(results, out)
    print(f"\n✅ {results_file}")
    for row in summary(results):
        print("   " + " · ".join(f"{k} {v}" for k, v in row.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
