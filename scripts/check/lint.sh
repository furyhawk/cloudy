#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

status=0

run_if_available() {
  local tool="$1"
  shift
  if command -v "$tool" >/dev/null 2>&1; then
    "$tool" "$@" || status=1
  else
    echo "$tool not installed; skipped."
  fi
}

if command -v yamllint >/dev/null 2>&1; then
  yamllint . || status=1
else
  echo "yamllint not installed; skipped."
fi

if command -v shellcheck >/dev/null 2>&1; then
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    shellcheck -S warning -x "$file" || status=1
  done < <(find scripts ansible/rke2 -type f -name '*.sh' -not -path 'scripts/check/*' | sort)
else
  echo "shellcheck not installed; skipped."
fi

run_if_available ruff check webhook src

if command -v pytest >/dev/null 2>&1; then
  pytest -q webhook/tests || status=1
else
  echo "pytest not installed; skipped."
fi

exit "$status"
