# Composite tiers. Each links its reports under $out/<tool> and writes
# summary.txt with the count from every report.
#
{ pkgs, lib, reports }:

let
  mkComposite =
    name: description: names:
    let
      drvs = lib.getAttrs names reports;
    in
    pkgs.runCommand "analysis-${name}" { } ''
      mkdir -p $out
      ${lib.concatMapStringsSep "\n" (t: "ln -s ${drvs.${t}} $out/${t}") names}
      {
        echo "=== nginx analysis: ${name} ==="
        echo "${description}"
        echo ""
        ${lib.concatMapStringsSep "\n" (
          t: ''printf '%-16s %s\n' "${t}" "$(cat ${drvs.${t}}/count.txt 2>/dev/null || echo n/a)"''
        ) names}
        echo ""
        echo "Reports: result/<tool>/report.txt"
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
