# shellcheck — the auto/ configure scripts (POSIX sh, sourced fragments).
#
# Severity "warning" and up; style notes on 20-year-old sh are noise.
# SC2034/SC2154 (unused / unassigned variable) are excluded: each fragment
# sets or reads variables that another sourced fragment owns.
#
{ pkgs, analysisLib }:

let
  runner = pkgs.writeShellApplication {
    name = "run-shellcheck";
    runtimeInputs = with pkgs; [ shellcheck coreutils findutils gnugrep ];
    text = ''
      source_dir="$1"
      output_dir="$2"
      cd "$source_dir"

      # auto/ is sh fragments without shebangs; makefile.* are for
      # Windows compilers.
      find auto -type f ! -name 'makefile.*' | sort > "$output_dir/files.txt"

      xargs -a "$output_dir/files.txt" \
        shellcheck --shell=sh --severity=warning --exclude=SC2034,SC2154 --format=gcc \
        > "$output_dir/report.txt" 2>&1 || true

      grep -c ': \(warning\|error\):' "$output_dir/report.txt" \
        > "$output_dir/count.txt" || echo 0 > "$output_dir/count.txt"
      echo "shellcheck: $(cat "$output_dir/count.txt") findings in $(wc -l < "$output_dir/files.txt") files"
    '';
  };
in
analysisLib.mkSourceReport "shellcheck" runner
