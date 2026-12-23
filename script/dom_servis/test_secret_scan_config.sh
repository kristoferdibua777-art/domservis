#!/usr/bin/env bash
# Exercise the real detector with generated, nonfunctional canaries.
set -euo pipefail
config="$PWD/.gitleaks.toml"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
cd "$temp"
mkdir -p svib-site spec app
canary="$(printf 'scanner-control-%s' "$RANDOM" | sha256sum | cut -c1-32)"

check() {
  local result=0
  gitleaks dir --config "$config" --redact=100 --no-banner --exit-code=42 . >/dev/null 2>&1 || result=$?
  if [[ "$result" != "$1" ]]; then
    echo "Scanner control failed: $2"
    exit 1
  fi
}

printf 'request_source_token=%s"\n' "$canary" > svib-site/example.html
printf 'MAX_TOKEN_LIFETIME = %s\n' '25.minutes.to_i' > app/example.rb
check 0 'public routing parameter and duration'
printf 'api_key="%s"\n' "$canary" >> svib-site/example.html
check 42 'unrelated key in HTML'
: > svib-site/example.html
printf "'auth_key' => '%s'\n" "$canary" > spec/example_spec.rb
check 42 'different fixture value'
: > spec/example_spec.rb
printf 'request_source_token=%s"\n' "$canary" > app/example.rb
check 42 'routing parameter outside static site'
