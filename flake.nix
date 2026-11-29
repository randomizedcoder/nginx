#
# flake.nix — nginx static analysis and fuzzing
#
# Thin orchestrator: every concern lives under ./nix/ (see ./nix/README.md).
# Reports land in ./result/<tool>/{report.txt,count.txt}; composites print a
# per-tool summary. Analysis never fails the build on findings.
#
# Static analysis tiers (each includes the one above it):
#   nix build .#analysis-quick      flawfinder, semgrep, shellcheck     (~1 min)
#   nix build .#analysis-standard   + cppcheck, clang-tidy, gcc-warnings
#   nix build .#analysis-deep       + clang-analyzer, gcc-analyzer,
#                                     ASan/UBSan smoke run, fuzz-run   (~30+ min)
#
# Single tools:
#   nix build .#analysis-<tool>     flawfinder semgrep shellcheck cppcheck
#                                   clang-tidy clang-analyzer gcc-analyzer
#                                   gcc-warnings sanitizers
#   nix build .#analysis-compile-db compile_commands.json + configured tree
#
# Known findings (nix/analysis/baseline/): composites list findings that are
# not in the baseline under ./result/new/<tool>.txt, and the "new" column.
#   nix run   .#analysis-update-baseline [-- quick|standard|deep]
#
# Fuzzing (libFuzzer + ASan + UBSan, harnesses in nix/fuzz/harness/):
#   nix build .#fuzz                build harnesses, seed corpora, dictionary
#   nix build .#fuzz-run            bounded run (30s each), crashes + repros
#   nix run   .#fuzz -- 600         run every harness 600s; corpus kept in
#                                   ./fuzz-work (FUZZ_ONLY=http_request, FUZZ_JOBS)
#
# Other:
#   nix build .#nginx               nginx with every bundled module
#   nix build .#nginx-asan          same, clang ASan + UBSan
#   nix flake check                 nginx build, quick tier, fuzz seed replay
#   nix develop                     shell with every tool on PATH
#
{
  description = "nginx — static analysis and fuzzing";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" ] (
      system:
      let
        pkgs = import nixpkgs { inherit system; };
        inherit (nixpkgs) lib;

        aggregator = import ./nix {
          inherit pkgs lib;
          root = ./.;
        };
      in
      {
        inherit (aggregator)
          packages
          devShells
          checks
          apps
          ;
      }
    );
}
