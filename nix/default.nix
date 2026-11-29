# Per-system aggregator: wires the nginx build, analysis and fuzzing modules
# into the flake's packages, apps, checks and devShells.
#
{ pkgs, lib, root }:

let
  source = import ./source.nix { inherit lib root; };

  nginx = import ./nginx.nix {
    inherit pkgs lib;
    src = source.build;
  };

  fuzz = import ./fuzz {
    inherit pkgs lib nginx;
  };

  analysis = import ./analysis {
    inherit pkgs lib nginx fuzz;
    src = source.code;
  };
in
{
  packages = analysis.targets // {
    default = nginx.full;
    nginx = nginx.full;
    nginx-asan = nginx.asan;
    inherit (fuzz) fuzz fuzz-seeds fuzz-run;
  };

  apps.fuzz = {
    type = "app";
    program = "${fuzz.fuzz}/bin/run-fuzzers";
  };

  apps.analysis-update-baseline = {
    type = "app";
    program = lib.getExe analysis.updateBaseline;
  };

  # Cheap enough for `nix flake check`; the heavy tiers stay opt-in.
  checks = {
    nginx = nginx.full;
    analysis-quick = analysis.targets.analysis-quick;
    fuzz-seeds = fuzz.fuzz-seeds;
  };

  devShells.default = import ./devshell.nix {
    inherit pkgs nginx;
  };
}
