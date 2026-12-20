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


def rescore(results: dict, evidence: Path):
    """Apply scoring fixes to a finished run without measuring again: security and features are scored from the
    evidence they saved (codesign, bundle, network, CVEs; the menu dump)."""
    from comparison import features, security
    areas = results.get("areas", {})
    by_name = {a["name"]: a for a in results["apps"]}
    sec = areas.get("security", {}).get("apps", {})
    for name, r in sec.items():
        ev = security.evaluate(by_name[name], r["codesign"], r["permissions_asked"], r["bundle"], r["updates"],
                               r["idle_network"], r["cves"])
        r.update(ev)
    feat = areas.get("features")
    if feat:
        fs = features.load()
        feat["features"] = [{k: f[k] for k in ("id", "name", "area", "weight")} for f in fs]
        for name, r in feat["apps"].items():
            menus = evidence / by_name[name]["slug"] / "menus.json"
            items = (json.loads(menus.read_text(encoding="utf-8")).get("items") or []) if menus.exists() else []
            if not items:
                continue
            r["found"] = features.match(fs, items)
            got = sum(f["weight"] for f in fs if r["found"][f["id"]])
            r["score"] = round(100 * got / sum(f["weight"] for f in fs))
    perf = areas.get("performance")
    if perf and perf.get("apps"):
        from comparison import perf as perf_area
        perf["scores"] = perf_area.scores(perf["apps"])
    func = areas.get("functionality", {}).get("apps", {})
    for r in func.values():
        u = (r.get("checks") or {}).get("undo")
        # Older runs failed an Undo that worked when the press answered with a title but not ok.
        if u and u["ok"] is False and u["detail"].endswith("the pasted folder is gone") and not u["detail"].startswith("None"):
            u["ok"] = True
        if r.get("checks"):
            from comparison import function
            function.no_paste(r)
        checks = [c["ok"] for c in (r.get("checks") or {}).values() if c["ok"] is not None]
        if "score" in r:
            r["score"] = round(100 * sum(checks) / len(checks)) if checks else None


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
        # A mean over fewer areas isn't comparable with the others' (a missing area can't pull it down): no overall.
        row["overall"] = round(statistics.mean(scores)) if len(scores) == len(AREAS) else None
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
    ap.add_argument("--rescore", action="store_true", help="score security and features again from the saved evidence, then export")
    args = ap.parse_args()
    args.judges = [] if args.judges == "none" else [j.strip() for j in args.judges.split(",") if j.strip()]
    out = args.out or default_out()
    out.mkdir(parents=True, exist_ok=True)
    results_file = out / "results.json"
    previous = json.loads(results_file.read_text(encoding="utf-8")) if results_file.exists() else {}
    if args.rescore:
        rescore(previous, out / "evidence")
        results_file.write_text(json.dumps(previous, indent=2, ensure_ascii=False), encoding="utf-8")
    if args.export_only or args.rescore:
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
    if previous.get("apps") and [a["name"] for a in previous["apps"]] != [a["name"] for a in apps]:
        # Areas are only comparable across the same apps: a different app list would replace this folder's results.
        print(f"❌ {out} holds results for {', '.join(a['name'] for a in previous['apps'])}: pick another --out for these apps")
        return 2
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
