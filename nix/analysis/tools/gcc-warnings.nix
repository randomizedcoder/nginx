# gcc-warnings — full gcc build with a wide -W set (lib.nix gccWarningFlags).
#
# -Wno-error overrides nginx's -Werror (--with-cc-opt lands after it) and
# make -k keeps going, so the report covers every TU. by-flag.txt ranks the
# warning kinds, which is the useful view: -Wconversion alone is noisy.
#
{ pkgs, lib, analysisLib, nginx }:

nginx.mkNginx {
  pname = "analysis-gcc-warnings";
  cc = "gcc";
  ccOpt = "${lib.concatStringsSep " " analysisLib.gccWarningFlags} -Wno-error";

  nativeBuildInputs = [ pkgs.perl ];

  buildPhase = ''
    runHook preBuild
    make -k -j "$NIX_BUILD_CORES" -f objs/Makefile 2> build.log || true
    runHook postBuild
  '';

  installPhase = ''
    mkdir -p $out
    output_dir=$out
    grep -E ': (warning|error): ' build.log > $out/report.txt || true
    ${analysisLib.countUnique}
    grep -oE '\[-W[a-z0-9=-]+\]$' $out/unique.txt | sort | uniq -c | sort -rn \
      > $out/by-flag.txt || true
    cp build.log $out/build.log
    echo "gcc-warnings: $(cat $out/count.txt) unique warnings"
  '';

  dontFixup = true;
}
