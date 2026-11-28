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
in
{
  targets =
    lib.mapAttrs' (name: value: lib.nameValuePair "analysis-${name}" value) (tools // composites)
    // {
      analysis-compile-db = compileDb;
    };
}
