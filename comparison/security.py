"""Security: what each app's bundle says about it (signature, notarisation, hardened runtime, sandbox, entitlements,
permissions it asks for, helpers, telemetry SDKs, updater), what it connects to at idle, and known CVEs (NVD)."""

from __future__ import annotations

import json
import plistlib
import re
import time
import urllib.parse
import urllib.request
from pathlib import Path

from .common import Session, sh, write_json

RISKY_ENTITLEMENTS = {
    "com.apple.security.cs.disable-library-validation": "loads code not signed by its own team",
    "com.apple.security.cs.allow-unsigned-executable-memory": "allows unsigned executable memory",
    "com.apple.security.cs.allow-dyld-environment-variables": "honours DYLD_ environment variables (code injection)",
    "com.apple.security.cs.allow-jit": "allows JIT code",
    "com.apple.security.get-task-allow": "debuggable by other processes",
    "com.apple.security.cs.disable-executable-page-protection": "no executable page protection",
}
TELEMETRY = {  # SDK -> names found in frameworks or the main binary
    "Sentry": ["Sentry"], "Firebase / Crashlytics": ["Crashlytics", "FirebaseCore", "FirebaseAnalytics"],
    "App Center": ["AppCenter"], "Bugsnag": ["Bugsnag"], "Mixpanel": ["Mixpanel"], "Amplitude": ["Amplitude"],
    "TelemetryDeck": ["TelemetryDeck", "TelemetryClient"], "Countly": ["Countly"], "PostHog": ["PostHog"],
    "Segment": ["Segment", "Analytics.framework"], "Datadog": ["Datadog"],
}
CVE_TERMS = {"Finder": "Finder", "Path Finder": "Path Finder", "ForkLift": "ForkLift", "Commander One": "Commander One",
             "DCommander": "DCommander", "Marta": "Marta file manager", "QSpace": "QSpace", "Filee": "Filee"}
# Check id, label, weight. The score is the share of applicable weight passed.
CHECKS = [
    ("signed", "Signed by an identified developer (Developer ID, App Store or Apple)", 15),
    ("notarised", "Notarised by Apple or from the App Store", 15),
    ("hardened", "Hardened runtime", 15),
    ("sandbox", "App Sandbox", 10),
    ("no_risky_entitlements", "No risky code-signing exceptions", 15),
    ("no_helpers", "No privileged helper, system or kernel extension", 10),
    ("no_telemetry", "No third-party analytics or crash SDK in the bundle", 10),
    ("quiet_idle", "No network connections while idle (30 s)", 10),
    ("secure_updates", "Updates over HTTPS with signed archives", 5),
    ("no_recent_cves", "No CVE published in the last 5 years", 5),
]


def codesign(app: dict) -> dict:
    r = sh(["codesign", "-dv", "--verbose=4", app["path"]])
    text = r.stderr
    authorities = re.findall(r"^Authority=(.+)$", text, re.M)
    flags = re.search(r"flags=0x[0-9a-f]+\(([^)]*)\)", text)
    team = re.search(r"^TeamIdentifier=(.+)$", text, re.M)
    verify = sh(["codesign", "--verify", "--deep", "--strict", app["path"]], timeout=300)
    spctl = sh(["spctl", "-a", "-vv", "-t", "exec", app["path"]], timeout=120)
    staple = sh(["xcrun", "stapler", "validate", app["path"]], timeout=60)
    ents = sh(["codesign", "-d", "--entitlements", "-", "--xml", app["path"]])
    try:
        entitlements = plistlib.loads(ents.stdout.encode()) if ents.stdout.strip().startswith("<?xml") else {}
    except Exception:
        entitlements = {}
    return {"authorities": authorities, "team": team.group(1).strip() if team else None,
            "flags": flags.group(1).split(",") if flags else [], "valid": verify.returncode == 0,
            "verify_error": verify.stderr.strip()[-300:] if verify.returncode else "",
            "gatekeeper": (spctl.stderr + spctl.stdout).strip(), "stapled": staple.returncode == 0,
            "entitlements": {k: v for k, v in entitlements.items() if not isinstance(v, (bytes, dict))}}


def usage_descriptions(app: dict) -> dict:
    with open(Path(app["path"]) / "Contents/Info.plist", "rb") as f:
        info = plistlib.load(f)
    return {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")}, info


def bundle_parts(app: dict) -> dict:
    c = Path(app["path"]) / "Contents"
    def names(sub: str, pattern: str = "*") -> list[str]:
        d = c / sub
        return sorted(p.name for p in d.glob(pattern)) if d.exists() else []
    frameworks = names("Frameworks")
    plugins = names("PlugIns")
    helpers = names("Library/LaunchServices") + names("Library/LaunchDaemons")
    sysext = names("Library/SystemExtensions")
    login = names("Library/LoginItems")
    installed = []
    for d in ["/Library/PrivilegedHelperTools", "/Library/LaunchDaemons"]:
        stem = ".".join(app["bundle"].split(".")[:2]).lower()
        installed += [f"{d}/{p.name}" for p in Path(d).glob("*") if stem and stem in p.name.lower()] if Path(d).exists() else []
    binary = c / "MacOS" / app["executable"]
    blob = ""
    if binary.exists():
        blob = sh(["strings", "-n", "6", str(binary)], timeout=120).stdout
    sdks = sorted({sdk for sdk, keys in TELEMETRY.items()
                   if any(k.lower() in " ".join(frameworks).lower() for k in keys)
                   or any(re.search(rf"\b{re.escape(k)}(SDK|Options|SentrySDK|\.framework)", blob) for k in keys)})
    return {"frameworks": frameworks, "plugins": plugins, "helpers": helpers + installed, "system_extensions": sysext,
            "login_items": login, "telemetry_sdks": sdks, "kexts": names("Library/Extensions", "*.kext")}


def updater(app: dict, info: dict, parts: dict) -> dict:
    if app["name"] == "Finder":
        return {"kind": "macOS updates", "secure": True}
    if app["app_store"]:
        return {"kind": "Mac App Store", "secure": True}
    if app["setapp"]:
        return {"kind": "Setapp", "secure": True}
    if any(f.startswith("Sparkle") for f in parts["frameworks"]):
        feed = info.get("SUFeedURL", "")
        ed = bool(info.get("SUPublicEDKey"))
        dsa = bool(info.get("SUPublicDSAKeyFile"))
        return {"kind": "Sparkle", "feed": feed, "signed": ed or dsa, "secure": feed.startswith("https://") and (ed or dsa)}
    return {"kind": "none found", "secure": None}


def idle_network(app: dict, folder: Path, session: Session, seconds: int = 30) -> dict:
    pid = session.launch(app, folder)
    remotes: set[str] = set()
    if pid:
        end = time.time() + seconds
        while time.time() < end:
            out = sh(["lsof", "-nP", "-a", "-p", str(pid), "-i"]).stdout
            for m in re.finditer(r"->(\S+?):(\d+)", out):
                host = m.group(1).strip("[]")
                if not host.startswith(("127.", "::1", "localhost")):
                    remotes.add(f"{host}:{m.group(2)}")
            time.sleep(2)
    session.close(app, [folder])
    named = []
    for r in sorted(remotes):
        ip = r.rsplit(":", 1)[0]
        ptr = sh(["host", ip], timeout=5).stdout.strip().split()[-1].rstrip(".") if ip else ""
        named.append({"endpoint": r, "name": ptr if "NXDOMAIN" not in ptr and ptr != ip else ""})
    return {"pid": pid, "seconds": seconds, "connections": named}


def cves(app: dict) -> dict:
    term = CVE_TERMS.get(app["name"], app["name"])
    url = "https://services.nvd.nist.gov/rest/json/cves/2.0?" + urllib.parse.urlencode({"keywordSearch": term}) + ("&keywordExactMatch" if " " in term else "")
    data, error = None, ""
    for attempt in range(4):  # NVD often times out or answers 503 for a moment
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "filee-compare"}), timeout=60) as resp:
                data = json.load(resp)
            break
        except Exception as e:
            error = str(e)[:200]
            time.sleep(10 * (attempt + 1))
    if data is None:
        return {"ok": False, "error": error, "term": term, "items": []}
    items = []
    name = app["name"].lower()
    for v in data.get("vulnerabilities", []):
        c = v["cve"]
        desc = next((d["value"] for d in c.get("descriptions", []) if d["lang"] == "en"), "")
        low = desc.lower()
        # Finder: only Apple's own; other names: the app named with macOS or Mac in the text.
        if app["name"] == "Finder":
            # Apple writes every fix as "This issue is fixed in macOS ...": other products that run on a Mac don't.
            if not re.search(r"\bfinder\b", low) or not re.search(r"fixed in (macos|os x|mac os)", low):
                continue
        elif name not in low or not any(w in low for w in ("macos", "mac ", "os x", "apple")):
            continue
        metric = (c.get("metrics", {}).get("cvssMetricV31") or c.get("metrics", {}).get("cvssMetricV30") or [{}])[0]
        items.append({"id": c["id"], "published": c.get("published", "")[:10], "score": metric.get("cvssData", {}).get("baseScore"),
                      "summary": desc[:240], "url": f"https://nvd.nist.gov/vuln/detail/{c['id']}"})
    items.sort(key=lambda x: x["published"], reverse=True)
    return {"ok": True, "term": term, "items": items}


def evaluate(app: dict, sig: dict, perms: dict, parts: dict, upd: dict, net: dict | None, cve: dict) -> dict:
    gk = sig["gatekeeper"].lower()
    gk_ok = ": accepted" in gk
    apple = any("Software Signing" in a or a.startswith("Apple Mac OS Application Signing") for a in sig["authorities"])
    ents = sig["entitlements"]
    risky = [k for k in RISKY_ENTITLEMENTS if ents.get(k)]
    cutoff = time.strftime("%Y-%m-%d", time.gmtime(time.time() - 5 * 365.25 * 86400))
    recent = [c for c in cve["items"] if c["published"] >= cutoff]
    checks = {
        # A strict deep verify can fail on a bundle that Gatekeeper accepts (Setapp apps): Gatekeeper's verdict counts too.
        "signed": (sig["valid"] or gk_ok) and (apple or any(a.startswith(("Developer ID Application", "Apple Mac OS")) for a in sig["authorities"])),
        "notarised": apple or app["app_store"] or "notarized" in gk,
        "hardened": "runtime" in sig["flags"] or apple,
        "sandbox": bool(ents.get("com.apple.security.app-sandbox")),
        "no_risky_entitlements": not risky,
        "no_helpers": not (parts["helpers"] or parts["system_extensions"] or parts["kexts"]),
        "no_telemetry": not parts["telemetry_sdks"],
        "quiet_idle": None if net is None else not net["connections"],
        "secure_updates": upd.get("secure"),
        "no_recent_cves": None if not cve["ok"] else not recent,
    }
    got = sum(w for k, _, w in CHECKS if checks[k] is True)
    total = sum(w for k, _, w in CHECKS if checks[k] is not None)
    notes = {"risky_entitlements": {k: RISKY_ENTITLEMENTS[k] for k in risky}}
    return {"checks": checks, "score": round(100 * got / total) if total else None, **notes}


def run(apps: list[dict], evidence: Path, folder: Path, network: bool = True) -> dict:
    session = Session()
    out = {}
    try:
        for app in apps:
            print(f"🔒 {app['name']}")
            sig = codesign(app)
            perms, info = usage_descriptions(app)
            parts = bundle_parts(app)
            upd = updater(app, info, parts)
            net = idle_network(app, folder, session) if network else None
            cve = cves(app)
            ev = evaluate(app, sig, perms, parts, upd, net, cve)
            record = {"codesign": sig, "permissions_asked": perms, "bundle": parts, "updates": upd, "idle_network": net,
                      "cves": cve, **ev}
            write_json(evidence / app["slug"] / "security.json", record)
            out[app["name"]] = record
            time.sleep(6)  # NVD allows 5 requests in 30 s without a key
    finally:
        session.cleanup()
    return {"checks": [{"id": k, "label": l, "weight": w} for k, l, w in CHECKS], "apps": out}
