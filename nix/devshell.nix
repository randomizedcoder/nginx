# nix develop: build dependencies plus every analysis and fuzzing tool.
#
{ pkgs, nginx }:

pkgs.mkShell {
  name = "nginx-analysis";

  inputsFrom = [ nginx.full ];

  packages = with pkgs; [
    # analysers
    clang-tools
    cppcheck
    flawfinder
    semgrep
    shellcheck
    gcc

    # fuzzing and sanitizers
    clang
    llvm

    # helpers
    python3
    jq
  ];

  # The cc-wrapper adds dependency include paths; auto/lib/libxslt/conf
  # still wants libxml2's subdirectory spelled out.
  NIX_CFLAGS_COMPILE = nginx.depCflags;

  SEMGREP_ENABLE_VERSION_CHECK = "0";
  SEMGREP_SEND_METRICS = "off";

  shellHook = ''
    echo "nginx analysis shell. Targets: see the header of flake.nix."
    echo "  ./auto/configure ... && make     build in-tree as usual"
  '';
}
