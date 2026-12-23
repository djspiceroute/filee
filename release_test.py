#!/usr/bin/env python3
"""Tests for release.sh with fake Apple tools, so the Developer ID path is tested before there is a Developer ID.

    python3 release_test.py

Each case copies release.sh into a throwaway git repo with a fake build/Filee.app, puts stub codesign, security,
xcrun, hdiutil, ditto, spctl, plutil and shasum first on PATH, runs it, and checks the exit code, the output, the
files in build/release/ and the commands it called (in order). Nothing talks to Apple and nothing is signed.
Python standard library only (runs on Python 3.9).
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DEV_ID = "Developer ID Application: Test Person (TEAM123456)"

# Each stub logs "name args" to $STUB_LOG and behaves as the env vars below ask.
STUBS = {
    "security": r'''
echo "security $*" >> "$STUB_LOG"
echo "  1) ABCDEF \"${STUB_KEYCHAIN_IDENTITY:-none}\""
echo "     1 valid identities found"
''',
    "codesign": r'''
echo "codesign $*" >> "$STUB_LOG"
case "$*" in
  *-dvv*)
    if [ "${STUB_SIG:-}" = adhoc ]; then
      echo "Signature=adhoc" >&2; echo "CodeDirectory v=20500 size=1 flags=0x10002(adhoc,runtime) hashes=1" >&2
    elif [ "${STUB_SIG:-}" = noruntime ]; then
      echo "Signature=adhoc" >&2; echo "CodeDirectory v=20500 size=1 flags=0x2(adhoc) hashes=1" >&2
    else
      echo "CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1" >&2
      echo "Authority=$STUB_SIG" >&2; echo "Timestamp=21 Dec 2026 at 10:00:00" >&2
    fi ;;
  *--entitlements*) echo "[Key] com.apple.security.automation.apple-events" ;;
esac
exit 0
''',
    "xcrun": r'''
echo "xcrun $*" >> "$STUB_LOG"
case "$1 $2" in
  "notarytool history") [ "${STUB_PROFILE:-ok}" = ok ] || exit 1 ;;
  "notarytool submit") echo "{\"id\": \"sub-1\", \"status\": \"${STUB_NOTARY:-Accepted}\"}" ;;
  "notarytool log") for last; do :; done; echo '{"issues": []}' > "$last" ;;
esac
exit 0
''',
    "hdiutil": r'''
echo "hdiutil $*" >> "$STUB_LOG"
for last; do :; done
echo dmg > "$last"
''',
    "ditto": r'''
echo "ditto $*" >> "$STUB_LOG"
if [ "$1" = -c ]; then for last; do :; done; echo zip > "$last"; else cp -R "$1" "$2"; fi
''',
    "spctl": r'''
echo "spctl $*" >> "$STUB_LOG"
echo "$4: accepted" >&2; echo "source=Notarized Developer ID" >&2
''',
    "plutil": r'''
case "$2" in CFBundleShortVersionString) echo 1.2.3 ;; CFBundleVersion) echo 7 ;; esac
''',
    "shasum": r'''
echo "0123abcd  $3"
''',
}


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="filee-release-test-")
        self.repo = os.path.join(self.root, "repo")
        bin_dir = os.path.join(self.root, "bin")
        os.makedirs(os.path.join(self.repo, "build", "Filee.app", "Contents"))
        os.makedirs(bin_dir)
        shutil.copy(os.path.join(HERE, "release.sh"), self.repo)
        with open(os.path.join(self.repo, "build", "Filee.app", "Contents", "Info.plist"), "w") as f:
            f.write("<plist/>")
        with open(os.path.join(self.repo, ".gitignore"), "w") as f:
            f.write("build/\n")
        for name, body in STUBS.items():
            path = os.path.join(bin_dir, name)
            with open(path, "w") as f:
                f.write("#!/bin/sh\n" + body)
            os.chmod(path, 0o755)
        git = ["git", "-C", self.repo, "-c", "user.name=t", "-c", "user.email=t@example.com"]
        subprocess.run(git[:3] + ["init", "-q"], check=True)
        subprocess.run(git + ["add", "-A"], check=True)
        subprocess.run(git + ["commit", "-qm", "init"], check=True)
        self.log = os.path.join(self.root, "calls.log")
        self.env = {
            "PATH": bin_dir + os.pathsep + os.environ["PATH"],
            "HOME": self.root,
            "STUB_LOG": self.log,
        }

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def run_release(self, *args, **env):
        e = dict(self.env)
        e.update(env)
        open(self.log, "w").close()
        p = subprocess.run(["zsh", "release.sh", "--skip-build", *args], cwd=self.repo, env=e,
                           capture_output=True, text=True)
        with open(self.log) as f:
            self.calls = f.read().splitlines()
        return p

    def developer_id(self, **env):
        return dict(FILEE_SIGN_IDENTITY=DEV_ID, STUB_KEYCHAIN_IDENTITY=DEV_ID, STUB_SIG=DEV_ID, **env)

    def release_json(self):
        with open(os.path.join(self.repo, "build", "release", "release.json")) as f:
            return json.load(f)

    def called(self, prefix):
        return [c for c in self.calls if c.startswith(prefix)]

    # Ad hoc: no identity, no Apple calls, a -adhoc DMG.
    def test_adhoc(self):
        p = self.run_release(STUB_SIG="adhoc")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.repo, "build/release/Filee-1.2.3-adhoc.dmg")))
        with open(os.path.join(self.repo, "build/release/Filee-1.2.3-adhoc.dmg.sha256")) as f:
            self.assertEqual(f.read().strip(), "0123abcd  Filee-1.2.3-adhoc.dmg")
        info = self.release_json()
        self.assertEqual((info["mode"], info["notarized"], info["version"], info["build"]), ("adhoc", False, "1.2.3", "7"))
        self.assertEqual(self.called("xcrun"), [])
        self.assertEqual(self.called("security"), [])
        self.assertIn("Gatekeeper blocks it", p.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.repo, "build/release/stage")))

    def test_adhoc_needs_hardened_runtime(self):
        p = self.run_release(STUB_SIG="noruntime")
        self.assertEqual(p.returncode, 1)
        self.assertIn("hardened runtime", p.stderr)

    def test_adhoc_refuses_a_signed_app(self):
        p = self.run_release(STUB_SIG=DEV_ID)
        self.assertEqual(p.returncode, 1)
        self.assertIn("expected an ad hoc signature", p.stderr)

    # Developer ID: the whole path, in order.
    def test_developer_id_notarised(self):
        p = self.run_release(**self.developer_id())
        self.assertEqual(p.returncode, 0, p.stderr)
        info = self.release_json()
        self.assertEqual((info["mode"], info["notarized"], info["dmg"]), ("developer-id", True, "Filee-1.2.3.dmg"))
        self.assertEqual(info["gatekeeper"], "accepted (Notarized Developer ID)")
        order = [c.split(" --")[0] for c in self.calls
                 if c.startswith(("xcrun", "hdiutil", "spctl")) or c.startswith("codesign --force")]
        self.assertEqual(order, [
            "xcrun notarytool history",
            "xcrun notarytool submit build/release/Filee-notarize.zip",
            "xcrun stapler staple build/Filee.app",
            "hdiutil create -volname Filee 1.2.3 -srcfolder build/release/stage -fs HFS+ -format UDZO -ov build/release/Filee-1.2.3.dmg",
            "codesign",
            "xcrun notarytool submit build/release/Filee-1.2.3.dmg",
            "xcrun stapler staple build/release/Filee-1.2.3.dmg",
            "xcrun stapler validate build/Filee.app",
            "xcrun stapler validate build/release/Filee-1.2.3.dmg",
            "spctl -a -vv -t exec build/Filee.app",
            "spctl -a -vv -t open",
        ])
        self.assertIn(f"codesign --force --sign {DEV_ID} --timestamp build/release/Filee-1.2.3.dmg", self.calls)
        self.assertFalse(os.path.exists(os.path.join(self.repo, "build/release/Filee-notarize.zip")))

    def test_identity_not_in_keychain(self):
        p = self.run_release(**dict(self.developer_id(), STUB_KEYCHAIN_IDENTITY="Someone Else"))
        self.assertEqual(p.returncode, 1)
        self.assertIn("not in the keychain", p.stderr)

    def test_missing_profile_fails_before_anything_is_made(self):
        p = self.run_release(**self.developer_id(STUB_PROFILE="missing"))
        self.assertEqual(p.returncode, 1)
        self.assertIn("store-credentials filee", p.stderr)
        self.assertEqual(self.called("hdiutil"), [])
        self.assertFalse(os.path.exists(os.path.join(self.repo, "build/release")))

    def test_custom_profile_name(self):
        p = self.run_release(**self.developer_id(FILEE_NOTARY_PROFILE="mine"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(all("--keychain-profile mine" in c for c in self.called("xcrun notarytool")))

    def test_rejected_by_apple(self):
        p = self.run_release(**self.developer_id(STUB_NOTARY="Invalid"))
        self.assertEqual(p.returncode, 1)
        self.assertIn("Apple didn't accept the app: Invalid", p.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.repo, "build/release/notary-app-log.json")))
        self.assertEqual(self.called("hdiutil"), [])

    def test_wrong_identity_on_app(self):
        p = self.run_release(**dict(self.developer_id(), STUB_SIG="adhoc"))
        self.assertEqual(p.returncode, 1)
        self.assertIn("isn't signed with", p.stderr)

    def test_no_notarize(self):
        p = self.run_release("--no-notarize", **self.developer_id())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.called("xcrun notarytool submit"), [])
        self.assertEqual(len(self.called("codesign --force")), 1)  # the DMG is still signed
        self.assertFalse(self.release_json()["notarized"])

    def test_dirty_tree(self):
        with open(os.path.join(self.repo, "release.sh"), "a") as f:
            f.write("\n")
        p = self.run_release(**dict(self.developer_id(), STUB_KEYCHAIN_IDENTITY="Someone Else"))
        self.assertEqual(p.returncode, 1)
        self.assertIn("uncommitted changes", p.stderr)
        p = self.run_release("--allow-dirty", **self.developer_id())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(self.release_json()["dirty"])
        p = self.run_release(STUB_SIG="adhoc")  # ad hoc only warns
        self.assertEqual(p.returncode, 0, p.stderr)

    def test_untracked_source_is_dirty(self):
        with open(os.path.join(self.repo, "New.swift"), "w") as f:
            f.write("// not committed\n")
        p = self.run_release(**self.developer_id())
        self.assertEqual(p.returncode, 1)
        self.assertIn("uncommitted changes", p.stderr)

    def test_check(self):
        p = self.run_release("--check", **self.developer_id())
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("ready for a notarised release", p.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.repo, "build/release")))
        p = self.run_release("--check", **self.developer_id(STUB_PROFILE="missing"))
        self.assertIn("not ready", p.stdout)
        p = self.run_release("--check")
        self.assertIn("none (ad hoc)", p.stdout)
        self.assertIn("ad hoc DMG", p.stdout)

    def install_step(self, stays):
        """build.sh's quit_filee, as --install calls it, with a Filee that quits after 3 looks or never does."""
        source = open(os.path.join(HERE, "build.sh"), encoding="utf-8").read()
        start = source.index("quit_filee() {")
        step = source[start:source.index("\n}\n", start) + 3]
        self.assertLess(source.index("\n  quit_filee\n"), source.index("rm -rf /Applications/Filee.app"), "asked before the app goes")
        with tempfile.TemporaryDirectory() as d:
            looks = os.path.join(d, "looks")
            for name, body in {
                "pgrep": f'echo x >> "{looks}"; [ {int(stays)} = 1 ] || [ $(wc -l < "{looks}") -le 3 ]',
                "osascript": f'echo asked >> "{d}/asked"',
                "sleep": "exit 0",
            }.items():
                with open(os.path.join(d, name), "w", encoding="utf-8") as f:
                    f.write("#!/bin/bash\n" + body + "\n")
                os.chmod(os.path.join(d, name), 0o755)
            r = subprocess.run(["zsh", "-c", "set -euo pipefail\n" + step + "quit_filee\nwait\necho replaced"],
                               env=dict(os.environ, PATH=d + ":" + os.environ["PATH"]), capture_output=True, text=True)
            self.assertTrue(os.path.exists(os.path.join(d, "asked")), "Filee is asked to quit")
        return r

    def test_install_waits_for_filee_to_quit(self):
        r = self.install_step(stays=False)
        self.assertEqual((r.returncode, r.stdout), (0, "replaced\n"))

    def test_install_leaves_a_filee_that_does_not_quit(self):
        r = self.install_step(stays=True)
        self.assertEqual((r.returncode, r.stdout), (1, ""))
        self.assertIn("still running", r.stderr)

    def test_unknown_option(self):
        p = self.run_release("--publish")
        self.assertEqual(p.returncode, 2)


if __name__ == "__main__":
    if not shutil.which("zsh"):
        sys.exit("release_test.py needs zsh")
    unittest.main(verbosity=2)
