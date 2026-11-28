# Source sets. Narrow filesets keep edits under nix/ (or docs) from
# rebuilding nginx and re-running every analyser.
#
#   build — what auto/configure and make need
#   code  — the C sources and configure scripts the analysers scan
#
{ lib, root }:

let
  fs = lib.fileset;
in
{
  build = fs.toSource {
    inherit root;
    fileset = fs.unions [
      (root + "/auto")
      (root + "/src")
      (root + "/conf")
      (root + "/docs")
    ];
  };

  code = fs.toSource {
    inherit root;
    fileset = fs.unions [
      (root + "/auto")
      (root + "/src")
    ];
  };
}
