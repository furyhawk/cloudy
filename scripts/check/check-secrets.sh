#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
tmp_scan="$(mktemp)"
trap 'rm -f "$tmp_scan"' EXIT

list_files() {
  if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git ls-files
  else
    find . -type f -not -path './.git/*' -not -path './archive/*' -not -path './config/*' -not -path './swarm/nodepad/*' -not -path './swarm/grafana/dashboards/*' | sed 's#^\./##'
  fi
}

while IFS= read -r path; do
  [ -n "$path" ] || continue
  case "$path" in
    archive/*|config/*|swarm/nodepad/*|swarm/grafana/dashboards/*|*.example|*.example.*)
      continue
      ;;
  esac
  case "$(basename "$path")" in
    .env|*.env|acme.json|*.pem|*.key|*.crt|*keyring*|*credentials*|.bash_history|.zsh_history)
      echo "ERROR: tracked secret-like path: $path" >&2
      fail=1
      ;;
  esac
done < <(list_files)

secret_pattern='-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----|AKIA[0-9A-Z]{16}|postgres(ql)?://[^[:space:]]+:[^[:space:]@]+@'
while IFS= read -r path; do
  [ -n "$path" ] || continue
  case "$path" in
    archive/*|config/*|swarm/nodepad/*|swarm/grafana/dashboards/*|*.md|*.example|*.example.*|*package-lock.json)
      continue
      ;;
  esac
  [ -f "$path" ] || continue
  if grep -nEI -- "$secret_pattern" "$path" >"$tmp_scan" 2>/dev/null; then
    if grep -v '\${' "$tmp_scan" >"$tmp_scan.filtered"; then
      echo "ERROR: possible secret material in $path:" >&2
      sed "s#^#  $path:#" "$tmp_scan.filtered" >&2
      fail=1
    fi
    rm -f "$tmp_scan.filtered"
  fi
done < <(list_files)

if command -v gitleaks >/dev/null 2>&1; then
  gitleaks detect --no-git --source . --config .gitleaks.toml --redact --verbose || fail=1
else
  echo "gitleaks not installed; skipped full secret scan (CI installs it)."
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "secret scan OK"
