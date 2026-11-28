# nginx builds shared by the analysis and fuzz modules.
#
# mkNginx configures with auto/configure (the repo has no top-level
# ./configure) and builds objs/nginx. Every variant goes through it so the
# module set and dependency wiring live in one place.
#
#   full   gcc, every bundled module that needs no deprecated library
#   asan   clang, ASan + UBSan, same modules (used by analysis-sanitizers)
#
{ pkgs, lib, src }:

let
  # Libraries the full module set links against.
  deps = with pkgs; [
    openssl
    pcre2
    zlib
    libxml2
    libxslt
    gd
  ];

  # auto/lib/libxslt/conf only probes /usr/include/libxml2.
  depCflags = "-I${lib.getDev pkgs.libxml2}/include/libxml2";

  # Header search paths for tools that do not go through the cc-wrapper
  # (clang-tidy, cppcheck, the analyser drivers).
  # libxcrypt is glibc-adjacent, so the wrapper finds crypt.h but a bare
  # compiler invocation does not.
  depIncludes = map (d: "${lib.getDev d}/include") (deps ++ [ pkgs.libxcrypt ]) ++ [
    "${lib.getDev pkgs.libxml2}/include/libxml2"
  ];

  # Every bundled module except geoip (libGeoIP is deprecated) and perl
  # (embeds libperl, adds nothing for analysis). --with-debug compiles the
  # ngx_log_debug paths so analysers and fuzzers see them too.
  fullFlags = [
    "--with-debug"
    "--with-compat"
    "--with-threads"
    "--with-file-aio"
    "--with-http_ssl_module"
    "--with-http_v2_module"
    "--with-http_v3_module"
    "--with-http_realip_module"
    "--with-http_addition_module"
    "--with-http_xslt_module"
    "--with-http_image_filter_module"
    "--with-http_sub_module"
    "--with-http_dav_module"
    "--with-http_flv_module"
    "--with-http_mp4_module"
    "--with-http_gunzip_module"
    "--with-http_gzip_static_module"
    "--with-http_auth_request_module"
    "--with-http_random_index_module"
    "--with-http_secure_link_module"
    "--with-http_degradation_module"
    "--with-http_slice_module"
    "--with-http_json_module"
    "--with-http_stub_status_module"
    "--with-mail"
    "--with-mail_ssl_module"
    "--with-stream"
    "--with-stream_ssl_module"
    "--with-stream_realip_module"
    "--with-stream_ssl_preread_module"
  ];

  # Shell fragment that runs auto/configure. Shared with compile-db.nix,
  # which configures but never compiles.
  configureScript =
    {
      cc ? "cc",
      ccOpt ? "",
      ldOpt ? "",
      flags ? fullFlags,
      prefix ? "$out",
    }:
    ''
      ./auto/configure \
        --prefix="${prefix}" \
        --with-cc=${cc} \
        --with-cc-opt=${lib.escapeShellArg "${depCflags} ${ccOpt}"} \
        ${lib.optionalString (ldOpt != "") "--with-ld-opt=${lib.escapeShellArg ldOpt}"} \
        ${lib.concatStringsSep " " flags}
    '';

  mkNginx =
    {
      pname,
      stdenv ? pkgs.stdenv,
      cc ? "cc",
      ccOpt ? "",
      ldOpt ? "",
      flags ? fullFlags,
      ...
    }@args:
    stdenv.mkDerivation (
      {
        inherit pname src;
        version = "git";

        nativeBuildInputs = [ pkgs.perl ];
        buildInputs = deps;

        configurePhase = ''
          runHook preConfigure
          ${configureScript { inherit cc ccOpt ldOpt flags; }}
          runHook postConfigure
        '';

        enableParallelBuilding = true;
      }
      // removeAttrs args [
        "pname"
        "stdenv"
        "cc"
        "ccOpt"
        "ldOpt"
        "flags"
      ]
    );

  # Sanitizer flags for the clang builds. Alignment is left out on purpose:
  # with NGX_HAVE_NONALIGNED nginx compares method names and header words
  # with unaligned 32/64-bit loads (ngx_str4cmp and friends), which is
  # intended on x86/arm64 and would drown every other report.
  # -fsanitize=function is off too: output and body filters are stored as
  # ngx_output_chain_filter_pt (void *ctx) and called with the request, a
  # cast nginx relies on throughout.
  sanitizeFlags = "-fsanitize=address,undefined -fno-sanitize=alignment,function -fno-omit-frame-pointer";
in
{
  inherit
    deps
    depCflags
    depIncludes
    fullFlags
    configureScript
    mkNginx
    sanitizeFlags
    ;

  full = mkNginx {
    pname = "nginx";
  };

  asan = mkNginx {
    pname = "nginx-asan";
    stdenv = pkgs.clangStdenv;
    cc = "clang";
    ccOpt = "-g -O1 -Wno-error ${sanitizeFlags}";
    ldOpt = sanitizeFlags;
    hardeningDisable = [ "all" ];
    dontStrip = true;
  };
}
