"""Build compile_commands.json from `make -n -f objs/Makefile` output.

usage: gen-compile-db.py MAKE_LOG TREE OUT [EXTRA_FLAG ...]

nginx's Makefile prints each compile as

    cc -c $(CFLAGS) $(INCS) \\
        -o objs/src/core/nginx.o \\
        src/core/nginx.c

so joining continuation lines and keeping those with -c is exact.
Relative paths are kept relative and resolved against TREE ("directory").
"""

import json
import shlex
import sys


def joined_lines(path):
    buf = ""
    with open(path) as fh:
        for raw in fh:
            line = raw.rstrip("\n")
            if line.rstrip().endswith("\\"):
                buf += line.rstrip()[:-1].strip() + " "
                continue
            yield (buf + line.strip()) if buf else line.strip()
            buf = ""
    if buf:
        yield buf


def main():
    make_log, tree, out = sys.argv[1:4]
    extra = sys.argv[4:]

    entries = []
    for line in joined_lines(make_log):
        try:
            toks = shlex.split(line)
        except ValueError:
            continue
        if "-c" not in toks:
            continue
        sources = [t for t in toks if t.endswith(".c")]
        if len(sources) != 1:
            continue
        entries.append({
            "directory": tree,
            "file": sources[0],
            "arguments": toks + extra,
        })

    with open(out, "w") as fh:
        json.dump(entries, fh, indent=2)

    print(f"compile_commands.json: {len(entries)} entries")
    if not entries:
        sys.exit("no compile commands found in " + make_log)


if __name__ == "__main__":
    main()
