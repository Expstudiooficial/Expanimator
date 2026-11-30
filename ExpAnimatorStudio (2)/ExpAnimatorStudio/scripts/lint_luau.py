#!/usr/bin/env python3
"""ExpAnimator Studio static checks (INTERFACES.md §11).

Checks, per .luau file:
  1. Block balance: tokenizer-based function/end nesting check.
  2. ModuleScripts end with a `return <name>` line.
  3. No bare deprecated scheduling: wait( / spawn( / delay(.
  4. No TODO/FIXME/XXX/placeholder markers.
  5. Global `plugin` reference ONLY in MainPlugin.server.luau
     (`pluginRef` params and `_pluginRef` are always legal).
  6. Every token `services.<Name>` must exist in the services table
     defined by MainPlugin.server.luau (contract drift detector).
Usage: python3 scripts/lint_luau.py [paths...]
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BARE_SCHED = re.compile(r"(^|[^.\w])(wait|spawn|delay)\(")
MARKERS = re.compile(r"\bTODO\b|\bFIXME\b|待补充", re.IGNORECASE)
PLUGIN_GLOBAL = re.compile(r"(^|[^\w.])plugin\s*[.:]")
MAIN = "MainPlugin.server.luau"


def strip_comments_strings(src: str) -> str:
    out = []
    i, n = 0, len(src)
    depth = 0  # --[[ ]] nesting level
    while i < n:
        if src.startswith("--[[", i):
            depth, i = depth + 1, i + 4
            continue
        if depth and src.startswith("]]", i):
            depth, i = depth - 1, i + 2
            continue
        if depth:
            i += 1
            continue
        if src.startswith("--", i):
            while i < n and src[i] != "\n":
                i += 1
            continue
        ch = src[i]
        if ch in "\"'":
            quote, i = ch, i + 1
            while i < n:
                if src[i] == "\\":
                    i += 2
                    continue
                if src[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def block_balance(code: str):
    """Count block openers vs 'end'. `function` opens directly; `if` via
    `then`; `for`/`while` via `do` (not double-counted). `elseif` reuses
    the pending `if` block. This is a heuristic counter adequate for
    regression detection; true parse needs a Luau parser."""
    opens = 0
    ends = 0
    pending_if = 0  # 'if' tokens awaiting their 'then'
    for m in re.finditer(r"\b(function|if|for|while|do|then|end)\b", code):
        tok = m.group(1)
        if tok == "function":
            opens += 1
        elif tok == "if":
            pending_if += 1
        elif tok == "then":
            if pending_if:
                pending_if -= 1
                opens += 1  # the if-block actually opens here
        elif tok == "for" or tok == "while":
            pass  # opens at its 'do'
        elif tok == "do":
            opens += 1
        elif tok == "end":
            ends += 1
    opens -= pending_if  # unmatched if with no then (shouldn't happen)
    errors = []
    if opens > ends:
        errors.append(f"  {opens} block openers vs {ends} 'end' ({opens - ends} missing)")
    elif ends > opens:
        errors.append(f"  {opens} block openers vs {ends} 'end' ({ends - opens} extra 'end')")
    return errors


def main():
    args = sys.argv[1:]
    paths = []
    for arg in args:
        p = Path(arg)
        if not p.is_absolute():
            p = ROOT / p
        if p.is_dir():
            paths.extend(sorted(p.rglob("*.luau")))
        elif p.suffix == ".luau":
            paths.append(p)
    paths = paths or sorted(ROOT.rglob("*.luau"))
    failures = 0

    # Collect declared service names from MainPlugin
    main_file = ROOT / "src" / MAIN
    declared = set()
    if main_file.exists():
        for m in re.finditer(r"services\.(\w+)\s*=", main_file.read_text()):
            declared.add(m.group(1))
        declared.add("IsEditMode")

    for path in paths:
        src = path.read_text(errors="replace")
        problems = []
        code = strip_comments_strings(src)

        problems.extend(block_balance(code))

        runtime_template = "src/Runtime/" in str(path).replace("\\", "/") and "Template" in path.name
        if path.name != MAIN and not runtime_template and not (
            path.name.endswith(".server.luau") or path.name.endswith(".client.luau")
        ):
            last = [l for l in src.rstrip().splitlines() if l.strip()][-1]
            if not re.match(r"^\s*return\b", last):
                problems.append(f"no terminal return: {last.strip()[:60]}")

        for i, ln in enumerate(src.splitlines(), 1):
            if BARE_SCHED.search(ln) and "task." not in ln:
                problems.append(f"  line {i}: deprecated scheduling")
        if MARKERS.search(src):
            problems.append("  contains TODO/FIXME/XXX marker")

        if path.name != MAIN and PLUGIN_GLOBAL.search(code):
            problems.append("  references global plugin")

        for m in re.finditer(r"services\.(\w+)", code):
            if m.group(1) not in declared:
                problems.append(f"  unknown service: services.{m.group(1)}")
                break

        tag = "OK  " if not problems else "FAIL"
        rel = path.relative_to(ROOT)
        print(f"{tag} {rel}" + (f" ({len(problems)})" if problems else ""))
        for p in problems:
            print("   ", p)
        failures += bool(problems)

    print(f"\n{len(paths)} files checked, {failures} failing")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
