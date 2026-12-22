#!/usr/bin/env python3
"""Tests of qa_scope.py and qa_map.json: python3 qa_scope_test.py (CI runs it before it picks the suites)."""

import copy
import json
import subprocess
import unittest
from fnmatch import fnmatchcase
from pathlib import Path

import qa_scope

ROOT = Path(__file__).resolve().parent
MAP = json.loads((ROOT / "qa_map.json").read_text(encoding="utf-8"))
QA = (ROOT / "qa.py").read_text(encoding="utf-8")
CLASH = "FileeMac/Sources/ClashSheet.swift"


def edit(path, removed=1):
    return (path, True, True, removed)


def pick(*changes, old=MAP, new=MAP, qa_old="", qa_new=""):
    return qa_scope.choose(list(changes), old, new, qa_old, qa_new)


class MapTest(unittest.TestCase):
    """The map says what's in the repo: a typo, a renamed file or a forgotten suite fails here."""

    def test_every_suite_is_placed_once(self):
        placed = MAP["full"] + MAP["mac_only"]
        self.assertEqual(len(placed), len(set(placed)))
        self.assertEqual(set(placed), set(qa_scope.qa_parts(QA)[1]),
                         "a suite of qa.py belongs in qa_map.json's `full` or `mac_only`")

    def test_only_known_suites(self):
        for path, suites in MAP["files"].items():
            self.assertLessEqual(set(suites), set(MAP["full"] + MAP["mac_only"]), path)
        self.assertLessEqual(set(MAP["always"]), set(MAP["full"]))

    def test_every_pattern_matches_a_file(self):
        files = subprocess.run(["git", "ls-files"], cwd=ROOT, check=True, capture_output=True, text=True).stdout.split("\n")
        for pattern in [*MAP["files"], *MAP["no_build"]]:
            self.assertTrue(any(fnmatchcase(f, pattern) for f in files), f"{pattern} matches no file")

    def test_shared_code_is_not_mapped(self):
        for name in ["Pane", "BrowserWindow", "AppDelegate", "Operations", "Theme", "Commands", "ListView", "FolderModel"]:
            self.assertIsNone(qa_scope.lookup(MAP, f"FileeMac/Sources/{name}.swift"), name)
        for name in ["Config", "Transfer", "FileOperations", "DirectoryLister", "FileItem"]:
            self.assertIsNone(qa_scope.lookup(MAP, f"FileeCore/Sources/FileeCore/{name}.swift"), name)


class ChooseTest(unittest.TestCase):
    def test_docs_only(self):
        r = pick(edit("README.md"), edit("docs/a/b.txt"))
        self.assertFalse(r["build"])

    def test_code_moved_into_docs_still_runs(self):
        r = pick(("FileeMac/Sources/Pane.swift", True, False, 9), ("docs/Pane.swift", False, True, 0))
        self.assertEqual(r["suites"], MAP["full"])

    def test_one_feature(self):
        r = pick(edit(CLASH), edit("CHANGELOG.md"))
        self.assertEqual(r["suites"], ["filter", "budgets", "clash", "a11y"])

    def test_shared_code_runs_everything(self):
        self.assertEqual(pick(edit(CLASH), edit("FileeMac/Sources/Pane.swift"))["suites"], MAP["full"])

    def test_new_unmapped_file_runs_everything(self):
        self.assertEqual(pick(("FileeMac/Sources/Spine.swift", False, True, 0))["suites"], MAP["full"])

    def test_workflow_and_picker_run_everything(self):
        for path in [".github/workflows/test.yml", "qa_scope.py", "build.sh", "project.yml"]:
            self.assertEqual(pick(edit(path))["suites"], MAP["full"], path)

    def test_no_changes_runs_everything(self):
        self.assertEqual(pick()["suites"], MAP["full"])

    def test_first_map_runs_everything(self):
        self.assertEqual(pick(edit("qa_map.json"), old=None)["suites"], MAP["full"])

    def test_new_feature_with_its_own_suite(self):
        new = copy.deepcopy(MAP)
        new["full"].append("spine")
        new["files"]["FileeMac/Sources/Spine.swift"] = ["spine"]
        r = pick(("FileeMac/Sources/Spine.swift", False, True, 0), edit("qa_map.json"), new=new)
        self.assertEqual(r["suites"], ["filter", "budgets", "spine"])

    def test_a_pr_cannot_shrink_its_own_checks(self):
        new = copy.deepcopy(MAP)
        new["files"][CLASH] = []
        new["files"]["FileeMac/Sources/Pane.swift"] = []
        new["no_build"].append("FileeMac/Sources/Theme.swift")
        self.assertIn("clash", pick(edit(CLASH), new=new)["suites"])
        self.assertEqual(pick(edit("FileeMac/Sources/Pane.swift"), new=new)["suites"], MAP["full"])
        self.assertEqual(pick(edit("FileeMac/Sources/Theme.swift"), new=new)["suites"], MAP["full"])

    def test_deleted_feature_runs_its_suites(self):
        new = copy.deepcopy(MAP)
        del new["files"][CLASH]
        self.assertIn("clash", pick((CLASH, True, False, 300), new=new)["suites"])

    def test_harness(self):
        self.assertEqual(pick(edit(qa_scope.HARNESS, removed=0))["suites"], ["filter", "budgets"])
        self.assertEqual(pick(edit(qa_scope.HARNESS, removed=1))["suites"], MAP["full"])

    def test_mac_only_suites_are_named(self):
        self.assertEqual(pick(edit("FileeMac/Sources/SelectPatternSheet.swift"))["mac"], ["select"])


class QATest(unittest.TestCase):
    """qa.py itself: edited steps run their suite, the runner runs everything."""

    def changed(self, old, new, count=1):
        self.assertIn(old, QA)
        return qa_scope.qa_changes(QA, QA.replace(old, new, count))

    def test_nothing(self):
        self.assertEqual(qa_scope.qa_changes(QA, QA), set())
        self.assertEqual(qa_scope.qa_changes(QA, QA + "\n# a comment\n"), set())

    def test_a_suite_function(self):
        self.assertEqual(self.changed("def clash_suite(fx: dict) -> list:", "def clash_suite(fx: dict) -> list:\n    x = 1"),
                         {"clash"})

    def test_a_suite_in_the_dictionary(self):
        self.assertEqual(self.changed('        "filter": [', '        "filter": [\n            {"op": "wait"},'), {"filter"})

    def test_a_suites_own_fixtures(self):
        self.assertEqual(self.changed("def build_sort_fixtures(base: Path) -> str:",
                                      "def build_sort_fixtures(base: Path) -> str:\n    x = 1"), {"sorts"})

    def test_a_suites_branch_in_main(self):
        self.assertEqual(self.changed('            if name == "sorts":', '            if name == "sorts":\n                x = 1'),
                         {"sorts"})

    def test_a_new_suite(self):
        new = QA.replace('        "menuicons": menuicons_suite(fx),',
                         '        "menuicons": menuicons_suite(fx),\n        "spine": spine_suite(fx),')
        new = new.replace("def clash_suite(", "def spine_suite(fx):\n    return []\n\n\ndef clash_suite(")
        self.assertEqual(qa_scope.qa_changes(QA, new), {"spine"})

    def test_cli(self):
        self.assertEqual(self.changed('FAKE_OPEN = r"""', 'FAKE_OPEN = r"""\n'), {"cli"})

    def test_the_runner(self):
        for line in ["def run_suite(name: str, steps: list, home: Path, out: Path, fx: dict) -> dict:",
                     "def build_fixtures(base: Path) -> dict:", "def main():", "def suites(fx: dict) -> dict:"]:
            self.assertIsNone(self.changed(line, line + "\n    x = 1"), line)


if __name__ == "__main__":
    unittest.main()
