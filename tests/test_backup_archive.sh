#!/usr/bin/env bash
# Exercises gzip/tar/rotation with synthetic files, no Docker daemon access.
set -eu
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/app" "$tmp/portfolio" "$tmp/backups"
export PATH="$tmp/bin:$PATH" BK_BACKUP_DIR="$tmp/backups" BK_BACKUP_KEEP=0
export BK_VOLUME=test_app BK_PORTFOLIO_VOLUME=test_portfolio
export BK_TEST_ROOT="$tmp" BK_TEST_LOG="$tmp/docker.log"
cat > "$tmp/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$BK_TEST_LOG"
if [[ $1 == volume ]]; then
  case "$2" in
    inspect) [[ $MODE != missing ]]; exit ;;
    ls) [[ $MODE != listing_failure ]] || exit 1
        printf '%s
' test_app
        if [[ $MODE != optional_absent ]]; then printf '%s
' test_portfolio; fi
        exit ;;
  esac
fi
work= name=
for arg in "$@"; do
  case "$arg" in
    *:/backup) work=${arg%:/backup} ;;
    /backup/*.tgz) name=${arg#/backup/} ;;
  esac
done
test -n "$work" && test -n "$name"
case "$MODE:$name" in
  broken:app.tgz|bad_portfolio:portfolio.tgz) printf 'corrupt
' > "$work/$name" ;;
  empty:app.tgz) mkdir "$work/empty"; tar czf "$work/$name" -C "$work/empty" .; rmdir "$work/empty" ;;
  *) tar czf "$work/$name" -C "$BK_TEST_ROOT/${name%.tgz}" . ;;
esac
EOF
export BK_TEST_LN="$(command -v ln)"
cat > "$tmp/bin/ln" <<'EOF'
#!/usr/bin/env bash
set -eu
if [[ $MODE == publication_failure && ${2-} == */portfolio.tgz ]]; then
  exit 1
fi
exec "$BK_TEST_LN" "$@"
EOF
chmod +x "$tmp/bin/docker" "$tmp/bin/ln"
old="$BK_BACKUP_DIR/bk-backup-vieux.tgz"
printf 'previous archive' > "$old"
touch -d '2000-01-01' "$old"
printf 'mission test' > "$tmp/app/mission.txt"
printf 'agent test' > "$tmp/portfolio/agent.txt"
for MODE in missing listing_failure broken empty bad_portfolio publication_failure; do
 export MODE
 : > "$BK_TEST_LOG"
 status=0
 bash "$root/deploy/backup.sh" > "$tmp/stdout" || status=$?
 if [[ $status == 0 ]]; then echo "should fail: $MODE"; exit 1; fi
 if [[ $MODE == publication_failure ]]; then
   test "$status" -eq 4
   test ! -s "$tmp/stdout"
 fi
 test -s "$old"
 test "$(find "$BK_BACKUP_DIR" -type f | wc -l)" -eq 1
 if [[ $MODE == missing || $MODE == listing_failure ]] && grep -q '^run ' "$BK_TEST_LOG"; then
   exit 1
 fi
 echo "PASS: $MODE preserves previous archive and publishes nothing"
done
export MODE=optional_absent
bash "$root/deploy/backup.sh"
test ! -e "$old"
test "$(find "$BK_BACKUP_DIR" -type f | wc -l)" -eq 1
export MODE=ok
bash "$root/deploy/backup.sh"
test "$(find "$BK_BACKUP_DIR" -type f | wc -l)" -eq 3
for a in "$BK_BACKUP_DIR"/bk-backup-*.tgz; do
 case "$a" in
  */bk-backup-portfolio-*) test "$(tar xOzf "$a" ./agent.txt)" = 'agent test' ;;
  *) test "$(tar xOzf "$a" ./mission.txt)" = 'mission test' ;;
 esac
done
echo 'PASS: optional absent, both volumes verified, restore OK, no overwrite'
