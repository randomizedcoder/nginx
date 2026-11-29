# semgrep — nginx-specific pattern rules (../rules/semgrep-nginx.yaml).
#
# Runs offline: local rules only, no registry, no metrics.
#
# First runs `semgrep --test` on the rules (../rules/semgrep-nginx.c holds
# the ruleid/ok cases), so a rule that stops matching fails the build.
# One call can match a rule more than once (one per argument); count.txt
# counts each rule, file and line once.
#
{ pkgs, analysisLib }:

let
  rulesDir = ../rules;
  rules = "${rulesDir}/semgrep-nginx.yaml";

  runner = pkgs.writeShellApplication {
    name = "run-semgrep";
    runtimeInputs = with pkgs; [ semgrep coreutils jq ];
    text = ''
      source_dir="$1"
      output_dir="$2"

      # semgrep loads a CA bundle at start-up even when fully offline.
      export HOME="$TMPDIR" SEMGREP_ENABLE_VERSION_CHECK=0 SEMGREP_SEND_METRICS=off
      export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
      # Rule self-test, in a writable copy.
      cp -r ${rulesDir} "$TMPDIR/rules"
      chmod -R u+w "$TMPDIR/rules"
      semgrep --test --metrics=off --disable-version-check "$TMPDIR/rules" \
        | tee "$output_dir/rule-tests.txt"

      cd "$source_dir"

      semgrep scan --config ${rules} --metrics=off --disable-version-check \
        --no-git-ignore --json --output "$output_dir/report.json" src || true
      semgrep scan --config ${rules} --metrics=off --disable-version-check \
        --no-git-ignore --text --output "$output_dir/report.txt" src || true

      # A crash is not "0 findings".
      [ -s "$output_dir/report.json" ] || { echo "semgrep produced no report" >&2; exit 1; }
      jq -r '.results[] | "\(.check_id | split(".") | last)\t\(.path):\(.start.line)"' \
        "$output_dir/report.json" | sort -u > "$output_dir/unique.txt"
      wc -l < "$output_dir/unique.txt" | tr -d ' ' > "$output_dir/count.txt"
      cut -f1 "$output_dir/unique.txt" | sort | uniq -c | sort -rn \
        > "$output_dir/by-rule.txt"
      echo "semgrep: $(cat "$output_dir/count.txt") findings"
    '';
  };
in
analysisLib.mkSourceReport "semgrep" runner
