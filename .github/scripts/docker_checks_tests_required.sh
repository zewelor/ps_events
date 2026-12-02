#!/usr/bin/env bash
set -euo pipefail

has_changes=false

while IFS= read -r -d '' path; do
  [[ -z "$path" ]] && continue
  has_changes=true

  case "$path" in
    AGENTS.md|README*|docs/*) continue ;;
    events.csv|events_listing/*|e2e/*) continue ;;
    .github/workflows/frontend_checks.yml|.github/workflows/README.md|.github/renovate.json5) continue ;;
    test/*_test.js) [[ "${path#test/}" == */* ]] || continue ;;
  esac

  echo true
  exit 0
done

# Fail safe when change detection returns no paths: do not skip verification.
if [[ "$has_changes" == true ]]; then
  echo false
else
  echo true
fi
