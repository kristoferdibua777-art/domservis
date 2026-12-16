#!/usr/bin/env bash
# Keep scanner diagnostics off public CI logs, even if redaction fails.
set -euo pipefail
log="$(mktemp)"
trap 'rm -f -- "$log"' EXIT

result=0
gitleaks git --config .gitleaks.toml --log-opts="--all" --redact=100 --no-banner --exit-code=42 . >"$log" 2>&1 || result=$?
case "$result" in
  0) echo "Secret scan passed." ;;
  42) echo "::error::Potential secrets detected. Review privately and rotate confirmed credentials."; exit 42 ;;
  *) echo "::error::Secret scanner failed. Check the scanner configuration privately."; exit 1 ;;
esac
