#!/usr/bin/env python3
"""The design rules (SPEC 3) hold in the code: python3 design_test.py (CI runs it on Linux, before the Mac).

A view takes its text sizes, corners, motion and stack spacing from FileeMac/Sources/Design.swift. A number typed by hand
fails here, with the file and line. Drawings (icons, badges, dots) and sizes worked out from a setting are not numbers
typed by hand, so they pass."""

import re
import unittest
from pathlib import Path

SOURCES = Path(__file__).resolve().parent / "FileeMac" / "Sources"
# QAHarness draws only for QA; Design.swift is where the numbers live.
SKIP = {"Design.swift", "QAHarness.swift"}

NUMBER = r"-?\d+(?:\.\d+)?"
RULES = [
    ("text size: use Theme.TextSize", re.compile(rf"\blabel\([^\n]*\bsize: {NUMBER}\b")),
    ("text size: use Theme.ui(.body) and the like", re.compile(rf"\bTheme\.(?:ui|mono|system)\((?:points: )?{NUMBER}")),
    ("text size: use Theme.system(.caption) and the like",
     re.compile(rf"font\s*[=:]\s*(?:NSFont)?\.?(?:bold|monospaced)?[sS]ystemFont\(ofSize: (?:{NUMBER}|NSFont\.)")),
    ("corner radius: use Theme.radius(.small), .medium or .large", re.compile(rf"\bTheme\.radius\({NUMBER}")),
    ("motion: use Theme.animate or Theme.Motion", re.compile(rf"\.duration = {NUMBER}|setAnimationDuration\({NUMBER}")),
    ("spacing: use Theme.Space", re.compile(rf"(?:\.spacing|LineSpacing|InteritemSpacing|paragraphSpacing) = {NUMBER}")),
]


def problems(name: str, text: str) -> list:
    out = []
    for n, line in enumerate(text.split("\n"), 1):
        code = line.split("//")[0]
        out += [f"{name}:{n}: {why}: {line.strip()[:110]}" for why, rule in RULES if rule.search(code)]
    return out


class DesignTest(unittest.TestCase):
    def test_no_numbers_typed_by_hand(self):
        found = [p for f in sorted(SOURCES.glob("*.swift")) if f.name not in SKIP
                 for p in problems(f.name, f.read_text(encoding="utf-8"))]
        self.assertEqual(found, [], "\n" + "\n".join(found))

    def test_the_rules_catch_what_they_should(self):
        for bad in ['let a = label("", size: 11.5, color: x)', "b.font = Theme.ui(13, weight: .bold)", "c.font = .systemFont(ofSize: 11)",
                    "d.layer?.cornerRadius = Theme.radius(6)", "ctx.duration = 0.3", "stack.spacing = 6"]:
            self.assertEqual(len(problems("x", bad)), 1, bad)
        for good in ['let a = label("", size: .caption, color: x)', "b.font = Theme.ui(.control)", "stack.spacing = Theme.Space.s",
                     'let l = label(t, points: (f * 0.78).rounded())', "ctx.duration = duration(kind)"]:
            self.assertEqual(problems("x", good), [], good)

    def test_the_values(self):
        text = (SOURCES / "Design.swift").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r"static let \w+: CGFloat = (\d+)", text), ["4", "8", "12", "16", "24"])
        self.assertEqual(re.findall(r"case \w+ = ([\d.]+)", text),
                         ["11", "12", "13", "14", "16", "4", "6", "10", "0", "0.1", "0.15", "0.18", "0.22"])


if __name__ == "__main__":
    unittest.main()
