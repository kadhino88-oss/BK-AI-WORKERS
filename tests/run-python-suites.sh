#!/usr/bin/env bash
# Lance toutes les suites Python du depot (un dossier tests/<nom>/ = une suite).
# Usage : bash tests/run-python-suites.sh        (depuis la racine du depot)
# Certaines suites (connect-guides, phone-agent) appellent PowerShell 7 (`pwsh`) :
# sans lui elles echouent, ce qui est signale ci-dessous plutot que cache.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BK_ROOT="$ROOT"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
failed=()
for dir in $(cd "$ROOT" && git ls-files 'tests/*/test_*.py' | sed -E 's#/[^/]*$##' | sort -u | grep -v '^tests/hire-ui$'); do
  name="$(basename "$dir")"
  suite_timeout=300
  # These suites run multiple PowerShell subprocesses. Keep the suite deadline
  # longer than the per-case deadline so unittest can report the exact slow or
  # failing test instead of being killed mid-case. The job itself is capped at
  # 30 minutes.
  case "$name" in
    projects) suite_timeout=1200 ;;
    adapter-review) suite_timeout=900 ;;
    chloe-delegation) suite_timeout=1500 ;;
    client-memory|hire) suite_timeout=600 ;;
  esac
  if (cd "$ROOT/$dir" && timeout "$suite_timeout" python3 -m unittest discover -s . -p 'test_*.py' -v >"/tmp/bk-suite-$name.log" 2>&1); then
    echo "OK    $name"
  else
    echo "ECHEC $name  (voir /tmp/bk-suite-$name.log)"
    tail -n 15 "/tmp/bk-suite-$name.log" | sed 's/^/      /'
    failed+=("$name")
  fi
done
# hire-ui : scripts de verification (test_static.py sort en erreur sous unittest), lances par leur propre runner.
if (cd "$ROOT/tests/hire-ui" && timeout 300 python3 run_all.py >/tmp/bk-suite-hire-ui-runner.log 2>&1); then
  echo "OK    hire-ui (run_all.py)"
else
  echo "ECHEC hire-ui (run_all.py)  (voir /tmp/bk-suite-hire-ui-runner.log)"
  failed+=("hire-ui")
fi
if [ "${#failed[@]}" -gt 0 ]; then
  echo "Suites en echec : ${failed[*]}"
  exit 1
fi
echo "Toutes les suites Python passent."
