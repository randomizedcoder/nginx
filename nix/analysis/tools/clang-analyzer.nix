# clang-analyzer — Clang Static Analyzer (clang --analyze), incl. alpha.security/unix.
#
# Path-sensitive and slow: one process per TU, in parallel, via
# ../drivers/analyzer-driver.py. See coverage.txt for TUs that failed.
#
{ pkgs, analysisLib, compileDb }:

let
  runner = pkgs.writeShellApplication {
    name = "run-clang-analyzer";
    runtimeInputs = with pkgs; [ clang python3 ];
    text = ''
      python3 ${../drivers/analyzer-driver.py} clang "$1" "$2"
    '';
  };
in
analysisLib.mkCompileDbReport "clang-analyzer" runner compileDb
