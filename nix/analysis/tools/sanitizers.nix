# sanitizers — run the ASan + UBSan nginx (nginx.asan) against
# ../configs/smoke.conf and push well-formed and malformed traffic through
# it (../drivers/smoke-client.py): HTTP/1.x, h2 garbage, PROXY v1/v2,
# chunked bodies, DAV, proxy cache, slice, SSI, sub_filter, stream.
#
# count.txt is the number of sanitizer reports (ASan, LSan, UBSan) across
# master and workers; each report is kept under reports/.
#
{ pkgs, nginx }:

pkgs.runCommand "analysis-sanitizers"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.coreutils
      pkgs.gnugrep
    ];
  }
  ''
    mkdir -p $out/reports work/{conf,logs,tmp,html/dav}
    work=$PWD/work
    cp ${../configs/smoke.conf} work/conf/nginx.conf
    printf '<!--# echo var="uri" -->hello index\n' > work/html/index.html
    printf 'footer\n' > work/html/footer.txt

    export ASAN_OPTIONS="log_path=$work/logs/san:detect_leaks=1:abort_on_error=0"
    export UBSAN_OPTIONS="log_path=$work/logs/san:print_stacktrace=1:halt_on_error=0"
    export ASAN_SYMBOLIZER_PATH=${pkgs.llvm}/bin/llvm-symbolizer

    nginx=${nginx.asan}/sbin/nginx

    # -t exits without freeing its cycle; leaks there are by design.
    ASAN_OPTIONS="$ASAN_OPTIONS:detect_leaks=0" \
      $nginx -p "$work/" -c conf/nginx.conf -e stderr -t > $out/config-test.txt 2>&1 \
      || { cat $out/config-test.txt; exit 1; }

    $nginx -p "$work/" -c conf/nginx.conf -e "$work/logs/stderr.log" &
    master=$!

    status=0
    python3 ${../drivers/smoke-client.py} $out/responses.txt || status=$?

    # Graceful stop runs the exit paths (and LSan) in every process.
    kill -QUIT "$master" 2>/dev/null || true
    wait "$master" || true

    cp work/logs/error.log work/logs/stderr.log $out/ 2>/dev/null || true
    cp work/logs/san.* $out/reports/ 2>/dev/null || true

    {
      echo "=== ASan + UBSan smoke run ==="
      echo "client exit: $status (non-zero: nginx stopped accepting)"
      echo ""
      grep -h -E 'ERROR: (Address|Leak)Sanitizer|runtime error:' \
        $out/reports/* 2>/dev/null | sort | uniq -c | sort -rn || true
    } > $out/report.txt

    n=$(cat $out/reports/* 2>/dev/null \
      | grep -c -E 'ERROR: (Address|Leak)Sanitizer|runtime error:' || true)
    [ "$status" -eq 0 ] || n=$((n + 1))
    echo "$n" > $out/count.txt

    cat $out/report.txt
  ''
