# Shared helpers for analysis derivations.
#
# Every report derivation writes at least:
#   $out/report.txt   human-readable findings
#   $out/count.txt    one integer, read by the composite summaries
#
{ pkgs, lib, src }:

{
  # Tool that scans raw source. Runner receives: <source-dir> <output-dir>
  mkSourceReport =
    name: runner:
    pkgs.runCommand "analysis-${name}" { nativeBuildInputs = [ runner ]; } ''
      mkdir -p $out
      ${lib.getExe runner} ${src} $out
    '';

  # Tool that needs compile_commands.json.
  # Runner receives: <compile-db-dir> <output-dir>
  mkCompileDbReport =
    name: runner: compileDb:
    pkgs.runCommand "analysis-${name}" { nativeBuildInputs = [ runner ]; } ''
      mkdir -p $out
      ${lib.getExe runner} ${compileDb} $out
    '';

  # Runner snippet: count unique "file:line:col: warning|error" lines in
  # report.txt. Headers are compiled once per TU, so raw counts overstate.
  countUnique = ''
    grep -E ': (warning|error): ' "$output_dir/report.txt" \
      | sort -u > "$output_dir/unique.txt" || true
    wc -l < "$output_dir/unique.txt" | tr -d ' ' > "$output_dir/count.txt"
  '';

  # Extra GCC warnings for analysis-gcc-warnings, on top of nginx's own
  # -W -Wall -Wpointer-arith -Wno-unused-parameter.
  gccWarningFlags = [
    "-Wextra"
    "-Wformat=2"
    "-Wformat-overflow=2"
    "-Wformat-truncation=2"
    "-Wformat-signedness"
    "-Wshadow"
    "-Wcast-qual"
    "-Wcast-align=strict"
    "-Wwrite-strings"
    "-Wconversion"
    "-Wsign-conversion"
    "-Wduplicated-cond"
    "-Wduplicated-branches"
    "-Wlogical-op"
    "-Wnull-dereference"
    "-Wdouble-promotion"
    "-Wfloat-equal"
    "-Walloca"
    "-Wvla"
    "-Wswitch-enum"
    "-Wimplicit-fallthrough=3"
    "-Wundef"
    "-Wstrict-overflow=4"
    "-Wstringop-overflow=4"
    "-Wstringop-truncation"
    "-Warray-bounds=2"
    "-Wtrampolines"
    "-Wstrict-prototypes"
    "-Wmissing-prototypes"
    "-Wold-style-definition"
    "-Wbad-function-cast"
    "-Wjump-misses-init"
    "-Wunused-macros"
  ];
}
