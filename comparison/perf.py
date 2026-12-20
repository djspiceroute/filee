"""Performance: benchmark.py's launch, open and memory rounds, plus a 50,000-file folder, CPU at idle and memory with
10 folders open. Times come from the screen (ScreenCaptureKit + OCR, benchmark.py's probe), so nothing slows the apps."""

from __future__ import annotations

import statistics
import sys
import time
from pathlib import Path

from .common import ROOT, Session, sh, write_json

sys.path.insert(0, str(ROOT))
import benchmark  # noqa: E402

BIG = 50_000
SMALL_FOLDERS = 10
METRICS = [  # key, label, unit; lower is better for all
    ("launch_ms", "Launch with a 10,000-file folder", "ms"),
    ("open_ms", "Open a 10,000-file folder", "ms"),
    ("big_open_ms", "Open a 50,000-file folder", "ms"),
    ("memory_mb", "Memory with 1 folder open", "MB"),
    ("memory_10_mb", "Memory with 10 more folders opened", "MB"),
    ("idle_cpu_pct", "CPU at idle (10 s)", "%"),
    ("size_mb", "App size on disk", "MB"),
]


def build_extra_folders() -> tuple[Path, list[Path]]:
    big = benchmark.WORK / "bench-c"
    if not big.exists() or sum(1 for _ in big.iterdir()) != BIG:
        sh(["rm", "-rf", str(big)])
        big.mkdir(parents=True)
        for i in range(BIG):
            (big / f"c-file-{i:05d}.txt").touch()
    small = []
    for n in range(SMALL_FOLDERS):
        d = benchmark.WORK / f"bench-d{n}"
        if not d.exists():
            d.mkdir(parents=True)
            for i in range(200):
                (d / f"d{n}-file-{i:03d}.txt").touch()
        small.append(d)
    return big, small


def cpu_seconds(pid: int) -> float | None:
    out = sh(["ps", "-o", "time=", "-p", str(pid)]).stdout.strip()
    if not out:
        return None
    parts = out.replace("-", ":").split(":")
    total = 0.0
    for p in parts:
        total = total * 60 + float(p)
    return total


def idle_cpu(pid: int, seconds: float = 10) -> float | None:
    a = cpu_seconds(pid)
    time.sleep(seconds)
    b = cpu_seconds(pid)
    return None if a is None or b is None else round((b - a) / seconds * 100, 2)


def extras(app: dict, probe: Path, session: Session, a: Path, big: Path, small: list[Path]) -> dict:
    r = {"big_open_ms": None, "idle_cpu_pct": None, "memory_10_mb": None}
    pid = session.launch(app, a)
    time.sleep(1.5)
    res = benchmark.probe_run(probe, app, "c-file-0", ["/usr/bin/open", "-a", app["path"], str(big)], timeout=60)
    r["big_open_ms"] = res.get("content_ms")
    pid = res.get("pid") or pid
    time.sleep(3)
    if pid:
        r["idle_cpu_pct"] = idle_cpu(pid)
    for d in small:
        sh(["/usr/bin/open", "-a", app["path"], str(d)])
        time.sleep(1)
    time.sleep(4)
    if pid:
        r["memory_10_mb"] = benchmark.footprint_mb(pid)
    session.close(app, [a, big] + small)
    time.sleep(1)
    return r


def run(apps: list[dict], runs: int, evidence: Path) -> dict:
    benchmark.WORK.mkdir(parents=True, exist_ok=True)
    probe = benchmark.build_probe()
    a, b = benchmark.build_folders()
    big, small = build_extra_folders()
    session = Session()
    rounds: dict[str, list[dict]] = {x["name"]: [] for x in apps}
    try:
        for i in range(runs + 1):
            label = "warm-up" if i == 0 else f"run {i} of {runs}"
            for app in apps:
                r = benchmark.measure(app, probe, a, b)
                r.update(extras(app, probe, session, a, big, small))
                if i > 0:
                    rounds[app["name"]].append(r)
                print(f"⏱  {label:12} {app['name']:14} " + ", ".join(f"{k} {v}" for k, v in r.items()))
    finally:
        session.cleanup()

    def median(name: str, key: str):
        vals = [r[key] for r in rounds[name] if r.get(key) is not None]
        return round(statistics.median(vals), 1) if vals else None

    results = {}
    for app in apps:
        m = {k: median(app["name"], k) for k, _, _ in METRICS if k != "size_mb"}
        m["size_mb"] = app["size_mb"]
        if app["name"] == "Finder":
            m["launch_ms"] = None  # always running
        results[app["name"]] = {"metrics": m, "rounds": rounds[app["name"]]}
    write_json(evidence / "perf" / "rounds.json", results)
    return {"metrics": [{"key": k, "label": l, "unit": u} for k, l, u in METRICS], "runs": runs,
            "files": {"normal": benchmark.FILES, "big": BIG}, "apps": results, "scores": scores(results)}


def scores(results: dict) -> dict:
    """Per metric: 100 for the best app, the others in proportion (best / value). The area score is their mean."""
    out = {}
    for name in results:
        out[name] = {"by_metric": {}}
    for key, _, _ in METRICS:
        vals = {n: r["metrics"].get(key) for n, r in results.items() if r["metrics"].get(key) is not None}
        if not vals:
            continue
        floor = 1.0 if key == "idle_cpu_pct" else 0.1  # under 1 % of a core counts as idle
        best = max(min(vals.values()), floor)
        for n, v in vals.items():
            out[n]["by_metric"][key] = round(100 * best / max(v, floor))
    for n, s in out.items():
        vals = list(s["by_metric"].values())
        # Without a single timing (launch or open), memory, CPU and size alone would flatter the app: no verdict.
        timed = any(k in s["by_metric"] for k in ("launch_ms", "open_ms", "big_open_ms"))
        s["score"] = round(statistics.mean(vals)) if vals and timed else None
    return out
