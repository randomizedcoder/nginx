# Analysis entry point. Exports a flat attrset of analysis-* targets:
#
#   analysis-<tool>        one report (see tools/)
#   analysis-compile-db    the compile_commands.json the DB tools share
#   analysis-{quick,standard,deep}  composites (composites.nix)
#
{
  pkgs,
  lib,
  src,
  nginx,
  fuzz,
}:

let
  analysisLib = import ./lib.nix { inherit pkgs lib src; };

  compileDb = import ./compile-db.nix { inherit pkgs lib nginx; };

  withSource = { inherit pkgs analysisLib; };
  withDb = withSource // { inherit compileDb; };

  tools = {
    flawfinder = import ./tools/flawfinder.nix withSource;
    semgrep = import ./tools/semgrep.nix withSource;
    shellcheck = import ./tools/shellcheck.nix withSource;

    cppcheck = import ./tools/cppcheck.nix withDb;
    clang-tidy = import ./tools/clang-tidy.nix withDb;
    clang-analyzer = import ./tools/clang-analyzer.nix withDb;
    gcc-analyzer = import ./tools/gcc-analyzer.nix withDb;

    gcc-warnings = import ./tools/gcc-warnings.nix { inherit pkgs lib analysisLib nginx; };
    sanitizers = import ./tools/sanitizers.nix { inherit pkgs nginx; };
  };

  composites = import ./composites.nix {
    inherit pkgs lib;
    reports = tools // {
      inherit (fuzz) fuzz-run;
    };
  };

  # Rewrites baseline/<tool>.txt from a fresh run of one tier (default:
  # deep). Run from the repo root; review and commit the diff.
  updateBaseline = pkgs.writeShellApplication {
    name = "analysis-update-baseline";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      tier="''${1:-deep}"
      if [ ! -f flake.nix ] || [ ! -d nix/analysis ]; then
        echo "run this from the nginx repo root" >&2
        exit 1
      fi

      out=$(nix build ".#analysis-$tier" --no-link --print-out-paths)

      for d in "$out"/*/; do
        t=$(basename "$d")
        [ "$t" = new ] && continue
        {
          echo "# Known $t findings. Refresh: nix run .#analysis-update-baseline"
          python3 ${./drivers/baseline.py} keys "$t" "$d"
        } > "nix/analysis/baseline/$t.txt"
        echo "$t: $(($(wc -l < "nix/analysis/baseline/$t.txt") - 1)) known findings"
      done
    '';
  };
in
{
  inherit updateBaseline;

  targets =
    lib.mapAttrs' (name: value: lib.nameValuePair "analysis-${name}" value) (tools // composites)
    // {
      analysis-compile-db = compileDb;
    };
}
