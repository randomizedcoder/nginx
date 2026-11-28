# cppcheck — exhaustive value-flow and bug checks over the compile DB.
#
{ pkgs, analysisLib, compileDb }:

let
  runner = pkgs.writeShellApplication {
    name = "run-cppcheck";
    runtimeInputs = with pkgs; [ cppcheck coreutils gnugrep ];
    text = ''
      compile_db="$1"
      output_dir="$2"
      mkdir -p "$TMPDIR/cppcheck-build"

      common=(
        --project="$compile_db/compile_commands.json"
        --file-filter='*/tree/src/*'
        '--enable=warning,style,performance,portability'
        --inconclusive
        --check-level=exhaustive
        --library=posix
        --cppcheck-build-dir="$TMPDIR/cppcheck-build"
        --suppress=missingIncludeSystem
        --suppress=unmatchedSuppression
        --suppress='*:*-dev/include/*'
        -j "''${NIX_BUILD_CORES:-4}"
        --quiet
      )

      cppcheck "''${common[@]}" --xml 2> "$output_dir/report.xml" || true
      cppcheck "''${common[@]}" \
        --template='{file}:{line}:{column}: {severity}: {message} [{id}]' \
        2> "$output_dir/report.txt" || true

      grep -cE ': (error|warning|style|performance|portability): ' \
        "$output_dir/report.txt" > "$output_dir/count.txt" || echo 0 > "$output_dir/count.txt"
      grep -oE '\[[A-Za-z0-9_]+\]$' "$output_dir/report.txt" | sort | uniq -c \
        | sort -rn > "$output_dir/by-check.txt" || true
      echo "cppcheck: $(cat "$output_dir/count.txt") findings"
    '';
  };
in
analysisLib.mkCompileDbReport "cppcheck" runner compileDb
