"""Re-drive a path-sensitive analyser over every TU in compile_commands.json.

usage: analyzer-driver.py {clang|gcc} COMPILE_DB_DIR OUTPUT_DIR

Each entry's -I/-D/-isystem/-std/-include flags are kept and the rest of
the gcc command is replaced by the analyser invocation, run from the entry's
directory so nginx's relative include paths resolve.

Writes report.txt (grouped by TU), unique.txt (deduplicated diagnostics:
header findings repeat per TU), count.txt and coverage.txt.
"""

import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

ANALYZERS = {
    "clang": [
        "clang", "--analyze", "-ferror-limit=0",
        "-Xanalyzer", "-analyzer-output=text",
        "-Xanalyzer", "-analyzer-checker=core,deadcode,security,unix,"
        "nullability,optin.portability,optin.taint,"
        "alpha.core,alpha.security,alpha.unix",
        # Noise on nginx: memcpy everywhere, sockaddr/ngx_*_t casts,
        # NGX_CONF_UNSET_PTR (-1) constants, and conversions that
        # analysis-gcc-warnings already reports.
        "-Xanalyzer", "-analyzer-disable-checker="
        "security.insecureAPI.DeprecatedOrUnsafeBufferHandling,"
        "alpha.core.CastToStruct,alpha.core.FixedAddr,alpha.core.Conversion",
        "-Xanalyzer", "-analyzer-config",
        "-Xanalyzer", "aggressive-binary-operation-simplification=true",
        "-o", "/dev/null",
    ],
    "gcc": [
        "gcc", "-c", "-o", "/dev/null",
        "-fanalyzer", "-fdiagnostics-plain-output", "-fmax-errors=0",
        "-Wno-analyzer-too-complex",
    ],
}

# Which output lines count as findings.
FINDING = {
    "clang": re.compile(r":\d+:\d+: warning: "),
    "gcc": re.compile(r"\[-Wanalyzer-"),
}

KEEP = ("-I", "-isystem", "-D", "-std", "-include")
TAKES_ARG = ("-I", "-isystem", "-D", "-include")
TIMEOUT = 600


def flags_of(args):
    out = []
    i = 0
    while i < len(args):
        t = args[i]
        if t.startswith(KEEP):
            out.append(t)
            if t in TAKES_ARG and i + 1 < len(args):
                out.append(args[i + 1])
                i += 1
        i += 1
    return out


def main():
    tool, db_dir, output_dir = sys.argv[1:4]
    base = ANALYZERS[tool]
    finding = FINDING[tool]

    with open(os.path.join(db_dir, "compile_commands.json")) as fh:
        db = json.load(fh)

    # Analyse nginx's own sources only (skip objs/ngx_modules.c).
    units = [e for e in db if e["file"].startswith("src/")]

    def analyze(e):
        cmd = base + flags_of(e["arguments"]) + [e["file"]]
        try:
            p = subprocess.run(cmd, cwd=e["directory"], capture_output=True,
                               text=True, timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            return e["file"], "timeout", ""
        status = "ok" if p.returncode == 0 or finding.search(p.stderr) \
            else f"exit {p.returncode}"
        return e["file"], status, p.stderr

    jobs = int(os.environ.get("NIX_BUILD_CORES") or 0) or os.cpu_count() or 4
    unique = set()
    failed = []
    with open(os.path.join(output_dir, "report.txt"), "w") as report, \
            ThreadPoolExecutor(max_workers=jobs) as pool:
        for path, status, err in pool.map(analyze, units):
            if status != "ok":
                failed.append(f"{path}: {status}")
            hits = [ln for ln in err.splitlines() if finding.search(ln)]
            if hits or status != "ok":
                report.write(f"== {path} ({status}) ==\n{err}\n")
            unique.update(hits)

    with open(os.path.join(output_dir, "unique.txt"), "w") as fh:
        fh.writelines(h + "\n" for h in sorted(unique))
    with open(os.path.join(output_dir, "count.txt"), "w") as fh:
        fh.write(f"{len(unique)}\n")
    with open(os.path.join(output_dir, "coverage.txt"), "w") as fh:
        fh.write(f"units={len(units)} failed={len(failed)} "
                 f"findings={len(unique)}\n")
        fh.writelines(f + "\n" for f in failed)

    print(f"{tool}-analyzer: {len(unique)} unique findings, "
          f"{len(units)} TUs, {len(failed)} failed")


if __name__ == "__main__":
    main()
