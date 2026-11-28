# compile_commands.json for the full nginx module set.
#
# Configures with the same flags as nginx.full, then asks make to print
# (not run) the build with `make -n`. nginx's generated Makefile echoes
# every compile, so the commands are exact; bear's LD_PRELOAD is unreliable
# in the sandbox and is not needed.
#
# Output:
#   $out/tree/                   the configured source tree (objs/ headers
#                                included), which every entry points into
#   $out/compile_commands.json   gcc commands + -isystem for each dependency
#
{ pkgs, lib, nginx }:

pkgs.stdenv.mkDerivation {
  name = "nginx-compile-db";
  src = nginx.full.src;

  nativeBuildInputs = [
    pkgs.perl
    pkgs.python3
  ];
  buildInputs = nginx.deps;

  configurePhase = ''
    runHook preConfigure
    ${nginx.configureScript { cc = "gcc"; }}
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    make -n -f objs/Makefile > make-n.log
    runHook postBuild
  '';

  installPhase = ''
    mkdir -p $out/tree
    cp -r auto src objs $out/tree/
    python3 ${./drivers/gen-compile-db.py} \
      make-n.log "$out/tree" "$out/compile_commands.json" \
      ${lib.concatMapStringsSep " " (d: "-isystem ${d}") nginx.depIncludes}
  '';

  dontFixup = true;
}
