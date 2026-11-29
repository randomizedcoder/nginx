# nix/

Static analysis and fuzzing for nginx. `flake.nix` at the repo root is a
thin wrapper; its header lists the targets to run.

```
nix/
  default.nix          per-system aggregator (packages, apps, checks, devShells)
  source.nix           filesets: what the build and the scanners see
  nginx.nix            mkNginx + the full / asan variants; shared configure flags
  devshell.nix
  analysis/
    default.nix        analysis-<tool> targets and tiers
    lib.nix            report helpers, gcc warning set
    compile-db.nix     compile_commands.json via `make -n`
    composites.nix     quick / standard / deep
    tools/             one file per tool
    drivers/           python: compile-db generator, analyser driver, smoke client
    configs/           clang-tidy.yaml, smoke.conf (sanitizer run)
    rules/             semgrep-nginx.yaml
  fuzz/
    default.nix        fuzz, fuzz-seeds, fuzz-run
    harness/           libFuzzer harnesses (C, nginx style)
    seeds.nix          seed corpora as printf strings
    http.dict          libFuzzer dictionary
```

## Reports

Every `analysis-<tool>` output has `report.txt` and `count.txt`; most also
have a ranked breakdown (`by-check.txt`, `by-flag.txt`, `by-rule.txt`) and
the compile-DB tools a deduplicated `unique.txt`. Composites link each tool
under `result/<tool>` and print `summary.txt`. Findings never fail a build.

## Fuzz harnesses

| harness          | code under test                                               |
|------------------|---------------------------------------------------------------|
| `http_request`   | request line, complex URI, args, headers, cookies, unsafe URI |
| `http_chunked`   | `ngx_http_parse_chunked`, input split across reads            |
| `http_response`  | upstream status line and headers                              |
| `parse_url`      | `ngx_parse_url`, `ngx_parse_addr_port`, `ngx_ptocidr`         |
| `proxy_protocol` | PROXY v1/v2 and TLV lookups                                   |
| `core_string`    | number/time parsers, base64, URI/HTML/JSON escaping, UTF-8    |
| `http3_parse`    | HTTP/3 frames and QPACK: headers, body, control/encoder/decoder streams, dynamic table |

Each harness links every object of a real build (only `main` is renamed),
so it runs production code. Besides ASan/UBSan/LSan, harnesses assert
parser invariants (returned pointers inside the input, escape sizing equal
to the bytes written, URI-component escaping round-trips).

Longer runs keep their corpus in `./fuzz-work`:

```
nix run .#fuzz -- 3600
FUZZ_ONLY="http_request http_chunked" FUZZ_JOBS=2 nix run .#fuzz -- 600
```

Reproduce a crash: `nix build .#fuzz && ./result/bin/fuzz_<harness> <crash-file>`.

## Adding a harness

1. `fuzz/harness/fuzz_<name>.c` with `LLVMFuzzerTestOneInput`, using
   `fuzz_common.h` for the pool/connection/request setup.
2. Add `<name>` to `harnesses` in `fuzz/default.nix` and seeds to `seeds.nix`.
3. `nix build .#fuzz-seeds`.
