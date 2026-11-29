# Composite tiers. Each links its reports under $out/<tool> and writes
# summary.txt with the count from every report.
#
# Each report is also compared with baseline/<tool>.txt (known findings,
# see ../drivers/baseline.py). Findings not in the baseline go to
# $out/new/<tool>.txt; summary.txt shows both counts.
#
{ pkgs, lib, reports }:

let
  # A missing baseline means every finding is new.
  baselineFile =
    t:
    let
      f = ./baseline + "/${t}.txt";
    in
    if builtins.pathExists f then f else "/dev/null";

  mkComposite =
    name: description: names:
    let
      drvs = lib.getAttrs names reports;
    in
    pkgs.runCommand "analysis-${name}" { nativeBuildInputs = [ pkgs.python3 ]; } ''
      mkdir -p $out/new
      ${lib.concatMapStringsSep "\n" (t: ''
        ln -s ${drvs.${t}} $out/${t}
        python3 ${./drivers/baseline.py} diff ${t} ${drvs.${t}} \
          ${baselineFile t} $out/new/${t}
      '') names}
      {
        echo "=== nginx analysis: ${name} ==="
        echo "${description}"
        echo ""
        printf '%-16s %8s %8s\n' tool total new
        ${lib.concatMapStringsSep "\n" (
          t:
          ''printf '%-16s %8s %8s\n' "${t}" "$(cat ${drvs.${t}}/count.txt 2>/dev/null || echo n/a)" "$(cat $out/new/${t}-count.txt)"''
        ) names}
        echo ""
        echo "Reports:      result/<tool>/report.txt"
        echo "New findings: result/new/<tool>.txt (not in nix/analysis/baseline/)"
      } > $out/summary.txt
      cat $out/summary.txt
    '';

  quick = [
    "flawfinder"
    "semgrep"
    "shellcheck"
  ];
  standard = quick ++ [
    "cppcheck"
    "clang-tidy"
    "gcc-warnings"
  ];
  deep = standard ++ [
    "clang-analyzer"
    "gcc-analyzer"
    "sanitizers"
    "fuzz-run"
  ];
in
{
  quick = mkComposite "quick" "Source scanners, no build." quick;
  standard = mkComposite "standard" "Plus compile-DB linters and a wide-warning gcc build." standard;
  deep = mkComposite "deep" "Plus path-sensitive analysers, ASan/UBSan run and fuzzing." deep;
}
