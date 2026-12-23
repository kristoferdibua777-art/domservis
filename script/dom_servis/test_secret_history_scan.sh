#!/usr/bin/env bash
set -euo pipefail

temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
cat >"$temp/gitleaks" <<'STUB'
#!/usr/bin/env bash
[[ "$*" == *"--redact=100"* && "$*" == *"--all"* ]] || exit 99
echo "synthetic stdout marker"
echo "synthetic hidden marker" >&2
exit "$TEST_EXIT"
STUB
chmod 700 "$temp/gitleaks"

check() {
  local code=0 output
  output="$(PATH="$temp:$PATH" TMPDIR="$temp" TEST_EXIT="$1" bash script/dom_servis/secret_history_scan.sh 2>&1)" || code=$?
  [[ "$code" == "$2" && "$output" == *"$3"* ]]
  [[ "$output" != *"synthetic"* ]]
  [[ "$(find "$temp" -mindepth 1 -maxdepth 1 -type f -printf '%f\n')" == gitleaks ]]
}

check 0 0 'Secret scan passed'
check 42 42 'Potential secrets detected'
check 2 1 'Secret scanner failed'
check 127 1 'Secret scanner failed'
