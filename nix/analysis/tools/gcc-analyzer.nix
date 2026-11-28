# gcc-analyzer — GCC -fanalyzer interprocedural analysis (leaks, UAF, NULL, taint).
#
# Path-sensitive and slow: one process per TU, in parallel, via
# ../drivers/analyzer-driver.py. See coverage.txt for TUs that failed.
#
{ pkgs, analysisLib, compileDb }:

let
  runner = pkgs.writeShellApplication {
    name = "run-gcc-analyzer";
    runtimeInputs = with pkgs; [ gcc python3 ];
    text = ''
      python3 ${../drivers/analyzer-driver.py} gcc "$1" "$2"
    '';
  };
in
analysisLib.mkCompileDbReport "gcc-analyzer" runner compileDb
