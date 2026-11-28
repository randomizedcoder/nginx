# clang-tidy — bug-finding check families (../configs/clang-tidy.yaml).
#
{ pkgs, analysisLib, compileDb }:

let
  config = ../configs/clang-tidy.yaml;

  runner = pkgs.writeShellApplication {
    name = "run-clang-tidy";
    runtimeInputs = with pkgs; [ clang-tools coreutils findutils gnugrep jq ];
    text = ''
      compile_db="$1"
      output_dir="$2"

      jq -r '.[] | select(.file | startswith("src/")) | .file' \
        "$compile_db/compile_commands.json" > "$output_dir/files.txt"

      cd "$compile_db/tree"
      xargs -a "$output_dir/files.txt" -P "''${NIX_BUILD_CORES:-4}" -n 4 \
        clang-tidy -p "$compile_db" --config-file=${config} --quiet \
        > "$output_dir/report.txt" 2> "$output_dir/stderr.txt" || true

      ${analysisLib.countUnique}
      grep -oE '\[[a-z0-9.,-]+\]$' "$output_dir/unique.txt" | sort | uniq -c \
        | sort -rn > "$output_dir/by-check.txt" || true
      echo "clang-tidy: $(cat "$output_dir/count.txt") unique findings"
    '';
  };
in
analysisLib.mkCompileDbReport "clang-tidy" runner compileDb
