# libFuzzer harnesses for nginx's untrusted-input parsers.
#
#   fuzz        nginx objects built with clang + ASan + UBSan + fuzzer
#               coverage, each harness linked against them, seed corpora,
#               dictionary and bin/run-fuzzers. Does not run anything.
#   fuzz-seeds  replay every seed once (a cheap `nix flake check` gate that
#               the harnesses link and the seeds do not crash)
#   fuzz-run    bounded run (runSeconds per harness); collects crash inputs
#               and a symbolised repro for each. Never fails on a crash: the
#               crashes are the report.
#
# Harnesses (harness/*.c) link every object of a normal build, with main()
# in nginx.o renamed, so they exercise the production code unchanged.
#
{
  pkgs,
  lib,
  nginx,
}:

let
  harnesses = [
    "http_request"
    "http_chunked"
    "http_response"
    "parse_url"
    "proxy_protocol"
    "core_string"
    "http2_hpack"
  ];

  seeds = import ./seeds.nix { inherit lib; };

  runSeconds = 30;

  symbolizer = "${lib.getBin pkgs.llvm}/bin/llvm-symbolizer";

  # UBSan is fatal here so undefined behaviour becomes a crash input.
  fuzzCflags = "-g -O1 ${nginx.sanitizeFlags} -fno-sanitize-recover=undefined";

  writeSeeds =
    name:
    lib.concatImapStringsSep "\n" (
      i: s: "printf ${lib.escapeShellArg s} > $out/corpus/${name}/seed-${toString i}"
    ) seeds.${name};

  runFuzzers = pkgs.writeShellApplication {
    name = "run-fuzzers";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
    ];
    text = ''
      # usage: run-fuzzers [SECONDS]
      #   FUZZ_WORKDIR  corpus + crashes (default ./fuzz-work; kept between runs)
      #   FUZZ_ONLY     space-separated harness names (default: all)
      #   FUZZ_JOBS     harnesses run in parallel (default: nproc)
      root="$(cd "$(dirname "$0")/.." && pwd)"
      seconds="''${1:-''${FUZZ_TIME:-60}}"
      workdir="''${FUZZ_WORKDIR:-$PWD/fuzz-work}"
      only="''${FUZZ_ONLY:-${lib.concatStringsSep " " harnesses}}"
      jobs="''${FUZZ_JOBS:-$(nproc)}"

      export ASAN_SYMBOLIZER_PATH="${symbolizer}"
      export ASAN_OPTIONS="''${ASAN_OPTIONS:-abort_on_error=0:symbolize=1:detect_leaks=1}"
      export UBSAN_OPTIONS="''${UBSAN_OPTIONS:-print_stacktrace=1:symbolize=1}"

      echo "fuzzing $only for ''${seconds}s each, $jobs at a time; workdir=$workdir"

      run_one() {
        name="$1"
        mkdir -p "$workdir/$name/corpus" "$workdir/$name/crashes"
        "$root/bin/fuzz_$name" \
          -max_total_time="$seconds" \
          -timeout=10 \
          -dict="$root/share/http.dict" \
          -artifact_prefix="$workdir/$name/crashes/" \
          -print_final_stats=1 \
          "$workdir/$name/corpus" "$root/corpus/$name" \
          > "$workdir/$name.log" 2>&1 || true
        n=$(find "$workdir/$name/crashes" -type f | wc -l)
        echo "  $name: $n crash input(s), log $workdir/$name.log"
      }

      running=0
      for name in $only; do
        run_one "$name" &
        running=$((running + 1))
        if [ "$running" -ge "$jobs" ]; then
          wait -n
          running=$((running - 1))
        fi
      done
      wait
    '';
  };

  fuzz = nginx.mkNginx {
    pname = "nginx-fuzzers";
    stdenv = pkgs.clangStdenv;
    cc = "clang";
    # fuzzer-no-link: coverage instrumentation without libFuzzer's main().
    ccOpt = "${fuzzCflags} -fsanitize=fuzzer-no-link -Wno-error";
    ldOpt = nginx.sanitizeFlags;

    # The full module set: ngx_modules.o references every module, and more
    # linked code costs nothing at run time.
    nativeBuildInputs = [
      pkgs.perl
      pkgs.llvm
    ];

    hardeningDisable = [ "all" ];
    dontStrip = true;

    # With NGX_HAVE_NONALIGNED, ngx_str6cmp and friends load whole words
    # past the token (e.g. 8 bytes for "UNLOCK"), relying on slack in the
    # 1k+ header buffer. The harnesses use exact-size buffers to catch real
    # over-reads, so compile the byte-wise comparisons instead.
    postConfigure = ''
      sed -i '/NGX_HAVE_NONALIGNED/,/#endif/d' objs/ngx_auto_config.h
      ! grep -q NGX_HAVE_NONALIGNED objs/ngx_auto_config.h
    '';

    postBuild = ''
      # main() would clash with libFuzzer's.
      llvm-objcopy --redefine-sym main=ngx_fuzz_unused_main objs/src/core/nginx.o

      objs=$(find objs -name '*.o' | sort)
      libs=$(sed -n '/^\t$(LINK) -o objs\/nginx /,/^$/p' objs/Makefile | grep -oE '(-l|-L|-Wl,)[^ \\]+' | tr '\n' ' ')
      incs=$(printf 'include objs/Makefile\nprint-incs:\n\t@echo $(ALL_INCS)\n' | make -s -f - print-incs)

      mkdir -p fuzzers
      for name in ${lib.concatStringsSep " " harnesses}; do
        echo "linking fuzz_$name"
        # shellcheck disable=SC2086
        clang ${fuzzCflags} -fsanitize=fuzzer $incs -I ${./harness} \
          ${nginx.depCflags} \
          ${./harness}/fuzz_$name.c $objs $libs -o fuzzers/fuzz_$name
      done
    '';

    installPhase = ''
      mkdir -p $out/bin $out/share $out/corpus
      cp fuzzers/* $out/bin/
      install -m755 ${lib.getExe runFuzzers} $out/bin/run-fuzzers
      cp ${./http.dict} $out/share/http.dict
      ${lib.concatMapStringsSep "\n" (n: ''
        mkdir -p $out/corpus/${n}
        ${writeSeeds n}
      '') harnesses}
    '';

    dontFixup = true;
  };

  fuzzEnv = ''
    export ASAN_SYMBOLIZER_PATH="${symbolizer}"
    export ASAN_OPTIONS="abort_on_error=0:symbolize=1:detect_leaks=1"
    export UBSAN_OPTIONS="print_stacktrace=1:symbolize=1"
  '';

  fuzz-seeds = pkgs.runCommand "nginx-fuzz-seeds" { } ''
    ${fuzzEnv}
    mkdir -p $out
    for name in ${lib.concatStringsSep " " harnesses}; do
      echo "replaying seeds: $name"
      ${fuzz}/bin/fuzz_$name -timeout=10 ${fuzz}/corpus/$name/* > $out/$name.log 2>&1 \
        || { cat $out/$name.log; exit 1; }
    done
  '';

  fuzz-run = pkgs.runCommand "nginx-fuzz-run" { } ''
    ${fuzzEnv}
    export FUZZ_WORKDIR=$PWD/work
    ${fuzz}/bin/run-fuzzers ${toString runSeconds}

    mkdir -p $out
    total=0
    {
      echo "=== libFuzzer run (${toString runSeconds}s per harness) ==="
      for name in ${lib.concatStringsSep " " harnesses}; do
        cp work/$name.log $out/$name.log
        n=$(find work/$name/crashes -type f | wc -l)
        total=$((total + n))
        printf '  %-16s %s crash input(s), %s corpus entries\n' \
          "$name" "$n" "$(find work/$name/corpus -type f | wc -l)"
        grep -E '^stat::(number_of_executed_units|peak_rss_mb)' work/$name.log \
          | sed 's/^/      /' || true
        if [ "$n" -gt 0 ]; then
          mkdir -p $out/crashes/$name
          cp work/$name/crashes/* $out/crashes/$name/
          first=$(find work/$name/crashes -type f | sort | head -1)
          ${fuzz}/bin/fuzz_$name "$first" > $out/crashes/$name/repro.txt 2>&1 || true
        fi
      done
      echo ""
      echo "total crash inputs: $total (inputs + repro under crashes/<harness>/)"
    } > $out/report.txt
    echo "$total" > $out/count.txt
    cat $out/report.txt
  '';
in
{
  inherit fuzz fuzz-seeds fuzz-run;
}
