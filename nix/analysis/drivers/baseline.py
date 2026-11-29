"""Compare analysis findings against a checked-in baseline.

usage:
  baseline.py keys TOOL REPORT_DIR
      print the finding keys of one report, one per line
  baseline.py diff TOOL REPORT_DIR BASELINE_FILE OUT_PREFIX
      write OUT_PREFIX.txt (keys not in the baseline) and
      OUT_PREFIX-count.txt (how many)

A key is a finding without line and column numbers and without /nix/store
prefixes, so edits elsewhere in a file do not make old findings look new:

  src/core/ngx_slab.c: warning: ... [alpha.core.PointerArithm]

Keys are compared as a multiset: if a file has two copies of a warning
and the baseline has one, one copy is new.
"""

import collections
import json
import os
import re
import sys

STORE = re.compile(r"/nix/store/[a-z0-9]{32}-[^/]*/(tree/)?")
LINE_COL = re.compile(r"^(\S+?):\d+(?::\d+)?:")
FINDING = re.compile(r"^\S+:\d+(?::\d+)?: ")


def normalize(line):
    line = STORE.sub("", line.strip())
    return LINE_COL.sub(r"\1:", line)


def lines_of(path):
    try:
        with open(path, errors="replace") as fh:
            return fh.read().splitlines()
    except FileNotFoundError:
        return []


def keys(tool, d):
    if tool == "semgrep":
        try:
            with open(os.path.join(d, "report.json")) as fh:
                results = json.load(fh)["results"]
        except (FileNotFoundError, KeyError, ValueError):
            return []
        seen = set()
        out = []
        for r in results:
            rule = r["check_id"].split(".")[-1]
            where = (rule, r["path"], r["start"]["line"])
            if where not in seen:
                seen.add(where)
                out.append(f"{r['path']}: {rule}")
        return out

    if tool == "sanitizers":
        # report.txt: "<count> <file:line:col: runtime error: ...>";
        # the count depends on how many processes hit it, so drop it.
        out = []
        for ln in lines_of(os.path.join(d, "report.txt")):
            m = re.match(r"^\s*\d+\s+(.*(runtime error:|Sanitizer).*)$", ln)
            if m:
                out.append(normalize(m.group(1)))
        return out

    if tool == "fuzz-run":
        out = []
        for ln in lines_of(os.path.join(d, "report.txt")):
            m = re.match(r"^\s+(\S+)\s+(\d+) crash input", ln)
            if m:
                out += [f"{m.group(1)}: crash"] * int(m.group(2))
        return out

    # Tools that already deduplicate keep unique.txt; the others write
    # "file:line:col: message" lines into report.txt.
    src = os.path.join(d, "unique.txt")
    if not os.path.exists(src):
        src = os.path.join(d, "report.txt")
    out = []
    for ln in lines_of(src):
        ln = STORE.sub("", ln.strip())
        if FINDING.match(ln):
            out.append(LINE_COL.sub(r"\1:", ln))
    return out


def main():
    cmd, tool, d = sys.argv[1:4]
    found = keys(tool, d)

    if cmd == "keys":
        sys.stdout.writelines(k + "\n" for k in sorted(found))
        return

    baseline_file, prefix = sys.argv[4:6]
    base = collections.Counter(
        ln for ln in lines_of(baseline_file) if ln and not ln.startswith("#"))
    new = collections.Counter(found) - base

    out = sorted(new.elements())
    with open(prefix + ".txt", "w") as fh:
        fh.writelines(k + "\n" for k in out)
    with open(prefix + "-count.txt", "w") as fh:
        fh.write(f"{len(out)}\n")


if __name__ == "__main__":
    main()
