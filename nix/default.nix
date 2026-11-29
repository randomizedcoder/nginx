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

  regress-ubsan-config = import ./regress/ubsan-config.nix {
    inherit pkgs lib nginx;
  };
in
{
  packages = analysis.targets // {
    default = nginx.full;
    nginx = nginx.full;
    nginx-asan = nginx.asan;
    inherit (fuzz) fuzz fuzz-seeds fuzz-run;
    inherit regress-ubsan-config;
  };

  apps.fuzz = {
    type = "app";
    program = "${fuzz.fuzz}/bin/run-fuzzers";
  };

  # Cheap enough for `nix flake check`; the heavy tiers stay opt-in.
  checks = {
    nginx = nginx.full;
    analysis-quick = analysis.targets.analysis-quick;
    fuzz-seeds = fuzz.fuzz-seeds;
    inherit regress-ubsan-config;
  };

  devShells.default = import ./devshell.nix {
    inherit pkgs nginx;
  };
}
