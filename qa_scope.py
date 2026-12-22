#!/usr/bin/env python3
"""Which QA suites a change needs (CI: .github/workflows/test.yml; CLAUDE.md, "GitHub checks").

    python3 qa_scope.py                    # this branch against origin/main
    python3 qa_scope.py --base A --head B  # 2 commits
    python3 qa_scope.py --all              # every suite CI runs

qa_map.json maps files to suites. Whatever it can't place runs every suite:
- a file that isn't in the map (shared code, or a new file nobody mapped yet);
- a file the change maps or remaps itself: the base's entry counts too, so a PR can't shrink its own checks.
qa.py is compared suite by suite (its syntax tree), so new or edited steps run their own suite only.
QAHarness.swift with added lines only runs nothing extra: a new QA op is used by the suites that changed with it.
"""

import argparse
import ast
import json
import os
import subprocess
import sys
from fnmatch import fnmatchcase

MAP = "qa_map.json"
HARNESS = "FileeMac/Sources/QAHarness.swift"
# qa.py's suites that are functions of their own, not entries of suites().
OWN_FUNCTION = {"suite_cli": "cli", "suite_appicon": "appicon", "worst_suite": "worst"}


def lookup(table: dict, path: str):
    """The suites of a file, None when the map doesn't list it. `*` matches folders too."""
    hits = [suites for pattern, suites in table["files"].items() if fnmatchcase(path, pattern)]
    return set().union(*hits) if hits else None


def no_build(table: dict, path: str) -> bool:
    return any(fnmatchcase(path, pattern) for pattern in table["no_build"])


class SuiteBranches(ast.NodeTransformer):
    """Takes `if name == "x": ...` out of main(): that code belongs to suite x."""

    def __init__(self):
        self.found = {}

    def visit_If(self, node):
        self.generic_visit(node)
        t = node.test
        if (isinstance(t, ast.Compare) and isinstance(t.left, ast.Name) and t.left.id == "name" and len(t.ops) == 1
                and isinstance(t.ops[0], ast.Eq) and isinstance(t.comparators[0], ast.Constant)):
            self.found.setdefault(t.comparators[0].value, []).extend(node.body)
            return node.orelse or None
        return node


def qa_parts(source: str) -> tuple:
    """qa.py as (named top-level parts, suites): each a dict of name -> list of syntax nodes."""
    parts, suites = {}, {}
    for node in ast.parse(source).body:
        if isinstance(node, ast.FunctionDef):
            if node.name == "suites":
                table = node.body[-1]
                if not (isinstance(table, ast.Return) and isinstance(table.value, ast.Dict)
                        and all(isinstance(k, ast.Constant) for k in table.value.keys)):
                    raise ValueError("suites() doesn't end in a plain dictionary")
                for k, v in zip(table.value.keys, table.value.values):
                    suites.setdefault(k.value, []).append(v)
                node.body = node.body[:-1]
            if node.name == "main":
                branches = SuiteBranches()
                node = branches.visit(node)
                for name, body in branches.found.items():
                    suites.setdefault(name, []).extend(body)
            parts.setdefault(node.name, []).append(node)
        elif isinstance(node, ast.Assign) and all(isinstance(t, ast.Name) for t in node.targets):
            for t in node.targets:
                parts.setdefault(t.id, []).append(node)
        else:
            parts.setdefault("", []).append(node)
    for function, name in OWN_FUNCTION.items():
        if function in parts:
            suites.setdefault(name, []).extend(parts.pop(function))
    return parts, suites


def dump(nodes) -> str:
    return "\n".join(ast.dump(n) for n in nodes or [])


def reach(nodes, parts: dict) -> set:
    """Every top-level name the nodes use, directly or through another."""
    seen, todo = set(), list(nodes)
    while todo:
        for n in ast.walk(todo.pop()):
            if isinstance(n, ast.Name) and n.id in parts and n.id not in seen:
                seen.add(n.id)
                todo.extend(parts[n.id])
    return seen


def qa_changes(old: str, new: str):
    """The suites whose steps or helpers differ between 2 versions of qa.py. None: the shared runner changed."""
    (old_parts, old_suites), (new_parts, new_suites) = qa_parts(old), qa_parts(new)
    changed = {n for n in {*old_parts, *new_parts} if dump(old_parts.get(n)) != dump(new_parts.get(n))}
    hit = {s for s in new_suites if dump(old_suites.get(s)) != dump(new_suites[s])}
    for parts, suites in ((old_parts, old_suites), (new_parts, new_suites)):
        # What every run goes through: main (without its per-suite branches), suites()'s own lines, imports.
        shared = {"", "main", "suites"} | reach([n for k in ("", "main", "suites") for n in parts.get(k, [])], parts)
        if changed & shared:
            return None
        hit |= {s for s, nodes in suites.items() if changed & reach(nodes, parts)}
    return hit & set(new_suites)


def choose(changes: list, old_map, new_map: dict, qa_old: str = "", qa_new: str = "") -> dict:
    """changes: (path, in the base, in the head, lines removed). old_map: the base's map, None when it had none."""
    everything, picked, why = False, set(), []
    code = [c for c in changes if not (no_build(new_map, c[0]) and (old_map is None or no_build(old_map, c[0])))]
    if changes and not code:
        return {"build": False, "suites": [], "mac": [], "why": ["Only docs changed: no build, no tests."]}
    if not changes:
        everything = True
        why.append("no changed files found: everything")
    for path, in_old, in_new, removed in code:
        if path == MAP:
            if old_map is None:
                suites, note = None, "the first map"
            else:
                suites = set(new_map["full"]) - set(old_map["full"])
                note = "suites new to CI"
        elif path == "qa.py" and in_old and in_new:
            try:
                suites, note = qa_changes(qa_old, qa_new), "the suites that changed"
            except (SyntaxError, ValueError) as e:
                suites, note = None, str(e)
            if suites is None:
                note = "its shared part changed"
        elif path == HARNESS and in_old and in_new and removed == 0:
            suites, note = set(), "only new QA ops"
        else:
            note = ""
            found = []
            if in_old:
                found.append(lookup(old_map, path) if old_map else None)
            if in_new:
                found.append(lookup(new_map, path))
            suites = None if None in found or not found else set().union(*found)
            if suites is None:
                note = f"not in {MAP}"
        if suites is None:
            everything = True
        else:
            picked |= suites
        why.append(f"{path}: {'everything' if suites is None else ', '.join(sorted(suites)) or 'nothing extra'}"
                   + (f" ({note})" if note else ""))
    full = new_map["full"]
    chosen = full if everything else [s for s in full if s in picked or s in new_map["always"]]
    return {"build": True, "suites": list(chosen), "mac": [s for s in new_map["mac_only"] if s in picked], "why": why}


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True, encoding="utf-8").stdout


def show(commit: str, path: str) -> str:
    return git("show", f"{commit}:{path}")


def from_git(base: str, head: str) -> dict:
    base = git("merge-base", base, head).strip()
    # No renames: a file moved to docs/ still counts at its old path.
    fields = [f for f in git("diff", "--no-renames", "--numstat", "-z", base, head).split("\0") if f]
    status = git("diff", "--no-renames", "--name-status", "-z", base, head).split("\0")
    kinds = dict(zip(status[1::2], status[0::2]))
    changes = []
    for f in fields:
        _, removed, path = f.split("\t", 2)
        changes.append((path, kinds[path] != "A", kinds[path] != "D", int(removed) if removed != "-" else 1))
    had_map = bool(git("ls-tree", "--name-only", base, "--", MAP).strip())
    qa = kinds.get("qa.py") == "M"
    return choose(changes, json.loads(show(base, MAP)) if had_map else None, json.loads(show(head, MAP)),
                  show(base, "qa.py") if qa else "", show(head, "qa.py") if qa else "")


def main():
    ap = argparse.ArgumentParser(description="Which QA suites a change needs")
    ap.add_argument("--base", default="origin/main")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--all", action="store_true", help="every suite CI runs, whatever changed")
    args = ap.parse_args()
    if args.all:
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), MAP), encoding="utf-8") as f:
            r = {"build": True, "suites": json.load(f)["full"], "mac": [], "why": ["Everything runs."]}
    else:
        r = from_git(args.base, args.head)

    lines = [f"- {w}" for w in r["why"]]
    if r["build"]:
        lines.append(f"\n**Suites ({len(r['suites'])}):** {' '.join(r['suites'])}")
    if r["mac"]:
        lines.append(f"\n**Not on GitHub, run on a Mac:** {' '.join(r['mac'])}")
    print("\n".join(lines))
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"build={str(r['build']).lower()}\nsuites={' '.join(r['suites'])}\n")
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write("### Tests for this change\n\n" + "\n".join(lines) + "\n")


if __name__ == "__main__":
    sys.exit(main())
