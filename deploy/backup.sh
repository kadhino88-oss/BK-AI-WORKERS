#!/bin/bash
# Sauvegarde des volumes de donnees (application et agents) et rotation.
# Variables : BK_BACKUP_DIR, BK_BACKUP_KEEP (jours), BK_VOLUME, BK_PORTFOLIO_VOLUME.
set -eu
umask 077

DIR="${BK_BACKUP_DIR:-/var/backups/bk-ai-workers}"
KEEP="${BK_BACKUP_KEEP:-14}"
VOLUME="${BK_VOLUME:-bk-ai-workers_bkdata}"
PORTFOLIO_VOLUME="${BK_PORTFOLIO_VOLUME:-bk-ai-workers_portfolio_state}"
STAMP="$(date -u +%Y-%m-%d_%H%M%SZ)"

case "$KEEP" in
  ''|*[!0-9]*) echo "BK_BACKUP_KEEP invalide" >&2; exit 2 ;;
esac
# docker run -v creerait silencieusement un volume vide si son nom est incorrect.
if ! docker volume inspect "$VOLUME" >/dev/null 2>&1; then
  echo "Volume application non accessible : $VOLUME" >&2
  exit 3
fi
# Lister via le daemon permet de distinguer un volume optionnel absent d'une panne.
if ! VOLUMES="$(docker volume ls --format '{{.Name}}')"; then
  echo "Impossible de verifier les volumes Docker" >&2
  exit 3
fi
HAS_PORTFOLIO=0
if grep -Fxq -- "$PORTFOLIO_VOLUME" <<< "$VOLUMES"; then HAS_PORTFOLIO=1; fi

mkdir -p -- "$DIR"
chmod 700 -- "$DIR"
WORK="$(mktemp -d "${DIR%/}/.bk-backup.XXXXXXXX")"
trap 'rm -f -- "$WORK/app.tgz" "$WORK/portfolio.tgz" "$WORK/entries"; rmdir -- "$WORK"' EXIT

creer_archive() {
  local volume="$1" nom="$2"
  docker run --rm -v "$volume":/data:ro -v "$WORK":/backup alpine \
    tar czf "/backup/$nom.tgz" -C /data .
  test -s "$WORK/$nom.tgz"
  gzip -t -- "$WORK/$nom.tgz"
  tar tzf "$WORK/$nom.tgz" > "$WORK/entries"
  awk '$0 != "./" && $0 != "." && length($0) { found=1 } END { exit !found }' "$WORK/entries"
  chmod 600 -- "$WORK/$nom.tgz"
}
creer_archive "$VOLUME" app
if [ "$HAS_PORTFOLIO" -eq 1 ]; then
  creer_archive "$PORTFOLIO_VOLUME" portfolio
else
  echo "Volume optionnel des agents absent : $PORTFOLIO_VOLUME"
fi

# Toutes les archives de ce cycle sont verifiees avant publication ou rotation.
APP="$DIR/bk-backup-$STAMP-${WORK##*.}.tgz"
ln -- "$WORK/app.tgz" "$APP"
if [ "$HAS_PORTFOLIO" -eq 1 ]; then
  AGENTS="$DIR/bk-backup-portfolio-$STAMP-${WORK##*.}.tgz"
  if ! ln -- "$WORK/portfolio.tgz" "$AGENTS"; then
    # APP was created by this run; don't leave an apparent app-only success.
    # Never remove AGENTS: the link might have failed because it already exists.
    rm -- "$APP"
    echo "Publication des deux sauvegardes annulee" >&2
    exit 4
  fi
  printf 'Sauvegarde agents verifiee : %s\n' "$AGENTS"
fi
printf 'Sauvegarde verifiee : %s\n' "$APP"
find "$DIR" -maxdepth 1 -type f -name 'bk-backup-*.tgz' -mtime +"$KEEP" -delete
