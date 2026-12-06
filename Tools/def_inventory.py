#!/usr/bin/env python3
"""Definition-inventory diff between two revisions of the MQL5 sources.

Why this exists
---------------
A refactor once deleted two entire functions (Detect, WarmUp) from
GoldBattleEngine.mq5 with no other trace. Brace/paren/bracket balance still
reported 0/0/0, because deleting a *complete* function leaves every counter
balanced. The compiler caught it; nothing in the local checks did.

This is the check that would have caught it: compare the set of definitions
(functions, structs/classes, enums, inputs, #defines) between a base revision and
HEAD, and fail if anything disappeared.

Usage
-----
    python3 Tools/def_inventory.py <base-rev> [head-rev]

Exit code is 0 when nothing was lost, 1 otherwise. Removed definitions are not
inherently wrong -- deletions are sometimes the point -- so treat a failure as
"prove each one was intended", not as "revert".
"""
import re
import subprocess
import sys

TYPES = r'void|int|bool|double|string|long|ulong|datetime|uchar|uint|short|char|float'


def show(rev, path):
    r = subprocess.run(["git", "show", f"{rev}:{path}"],
                       capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


def inventory(src):
    """Names of things that must not vanish silently."""
    out = set()
    out |= {"fn:" + m.group(1)
            for m in re.finditer(rf'^\s*(?:{TYPES})\s+(\w+)\s*\(', src, re.M)}
    out |= {"type:" + m.group(1)
            for m in re.finditer(r'^\s*(?:struct|class)\s+(\w+)', src, re.M)}
    out |= {"enum:" + m.group(1)
            for m in re.finditer(r'^\s*enum\s+(\w+)', src, re.M)}
    out |= {"input:" + m.group(1)
            for m in re.finditer(r'^\s*input\s+\w+\s+(\w+)', src, re.M)}
    out |= {"define:" + m.group(1)
            for m in re.finditer(r'^\s*#define\s+(\w+)', src, re.M)}
    return out


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    base = sys.argv[1]
    head = sys.argv[2] if len(sys.argv) > 2 else "HEAD"

    files = subprocess.run(["git", "ls-files", "*.mq5", "*.mqh"],
                           capture_output=True, text=True).stdout.split()
    lost_total = 0
    for f in files:
        b, h = show(base, f), show(head, f)
        if not b or not h:
            continue                      # added or deleted file: out of scope
        lost = inventory(b) - inventory(h)
        if lost:
            lost_total += len(lost)
            print(f"{f}: LOST {sorted(lost)}")

    print(f"RESULT: lost={lost_total}")
    return 0 if lost_total == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
