# ubsan-config — configuration-time regression tests under UBSan.
#
# Each case is a small nginx.conf checked with the ASan + UBSan build
# (`nginx -t`), with UBSan set to halt on the first report.  A case passes
# when the outcome matches `expected`:
#
#   clean   nginx -t succeeds and no sanitizer report is printed
#
# Unlike analysis-sanitizers (which counts reports and never fails), this
# derivation fails the build on any mismatch, so it can be a flake check.
#
{ pkgs, lib, nginx }:

let
  events = "events { worker_connections 16; }";

  http = value: ''
    http { server { listen 127.0.0.1:18080;
      location / { return 200 "${value}"; } } }
  '';

  stream = value: ''
    stream { server { listen 127.0.0.1:18081;
      return "${value}"; } }
  '';

  # A complex value's codes array is sized from its length plus a fixed
  # allowance per variable.  Each literal part is padded to a word, so
  # short literals around a short variable name outgrow it and the array
  # is reallocated by the final ngx_*_script_add_code() in
  # ngx_*_script_done(), with sc->main NULL.
  cases = [
    {
      name = "http-var-literal";
      description = "http: one literal after the variable, fits";
      conf = http "$uri\\n";
      expected = "clean";
    }
    {
      name = "http-literal-var";
      description = "http: one literal before the variable, fits";
      conf = http "a$uri";
      expected = "clean";
    }
    {
      name = "http-literal-var-literal";
      description = "http: literals both sides of a short variable, codes array reallocated";
      conf = http "a$uri\\n";
      expected = "clean";
    }
    {
      name = "http-literal2-var-literal";
      description = "http: longer leading literal, codes array reallocated";
      conf = http "ab$uri\\n";
      expected = "clean";
    }
    {
      name = "http-rewrite";
      description = "http: rewrite, sc->main is the regex code and must still move";
      conf = ''
        http { server { listen 127.0.0.1:18080;
          rewrite ^/(.*)$ /a$1\n last; } }
      '';
      expected = "clean";
    }
    {
      name = "stream-long-var-name";
      description = "stream: literals both sides of a long variable name, fits";
      conf = stream "a$remote_addr\\n";
      expected = "clean";
    }
    {
      name = "stream-literal-var-literal";
      description = "stream: literals both sides of a short variable, codes array reallocated";
      conf = stream "a$pid\\n";
      expected = "clean";
    }
    {
      name = "stream-literal-msec-literal";
      description = "stream: same with $msec";
      conf = stream "a$msec\\n";
      expected = "clean";
    }
  ];

  runCase = c: ''
    run_case ${lib.escapeShellArg c.name} ${lib.escapeShellArg c.expected} \
      ${lib.escapeShellArg c.description} ${pkgs.writeText "${c.name}.conf" ''
        ${events}
        ${c.conf}
      ''}
  '';
in
pkgs.runCommand "regress-ubsan-config" { } ''
  nginx=${nginx.asan}/sbin/nginx
  export ASAN_OPTIONS="detect_leaks=0"
  export UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1"
  export ASAN_SYMBOLIZER_PATH=${pkgs.llvm}/bin/llvm-symbolizer

  mkdir -p $out/logs
  failed=0

  run_case() {
    name=$1 expected=$2 description=$3 conf=$4
    work=$PWD/work/$name
    mkdir -p $work/conf $work/logs
    cp $conf $work/conf/nginx.conf

    if $nginx -p $work/ -c conf/nginx.conf -e stderr -t \
         > $out/logs/$name.log 2>&1 \
       && ! grep -q -E 'runtime error:|ERROR: AddressSanitizer' $out/logs/$name.log
    then
      got=clean
    else
      got=error
    fi

    if [ "$got" = "$expected" ]; then
      result=PASS
    else
      result=FAIL
      failed=$((failed + 1))
    fi
    printf '%-4s %-28s expected=%-5s got=%-5s %s\n' \
      $result "$name" "$expected" "$got" "$description" | tee -a $out/report.txt
    if [ $result = FAIL ]; then
      grep -E 'runtime error:|ERROR: AddressSanitizer|emerg' $out/logs/$name.log \
        | sed 's/^/     /' | tee -a $out/report.txt || true
    fi
  }

  ${lib.concatMapStrings runCase cases}

  echo "$failed" > $out/count.txt
  [ "$failed" -eq 0 ]
''
