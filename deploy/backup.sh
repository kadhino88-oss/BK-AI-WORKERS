#!/bin/bash
# Sauvegarde des volumes de donnees (application et agents) et rotation.
# Usage : bash deploy/backup.sh            (a planifier en cron, voir DEPLOIEMENT-VPS.md)
# Variables : BK_BACKUP_DIR (defaut /var/backups/bk-ai-workers), BK_BACKUP_KEEP (jours, defaut 14),
#              BK_VOLUME (volume application), BK_PORTFOLIO_VOLUME (volume des agents)
set -eu

DIR="${BK_BACKUP_DIR:-/var/backups/bk-ai-workers}"
KEEP="${BK_BACKUP_KEEP:-14}"
VOLUME="${BK_VOLUME:-bk-ai-workers_bkdata}"
PORTFOLIO_VOLUME="${BK_PORTFOLIO_VOLUME:-bk-ai-workers_portfolio_state}"
STAMP="$(date +%F_%H%M)"

mkdir -p "$DIR"
chmod 700 "$DIR"

docker run --rm -v "$VOLUME":/data:ro -v "$DIR":/backup alpine \
  tar czf "/backup/bk-backup-$STAMP.tgz" -C /data .
echo "Sauvegarde : $DIR/bk-backup-$STAMP.tgz"

# Le volume des agents est optionnel jusqu'a l'installation du profil portfolio.
if docker volume inspect "$PORTFOLIO_VOLUME" >/dev/null 2>&1; then
  docker run --rm -v "$PORTFOLIO_VOLUME":/data:ro -v "$DIR":/backup alpine \
    tar czf "/backup/bk-backup-portfolio-$STAMP.tgz" -C /data .
  echo "Sauvegarde : $DIR/bk-backup-portfolio-$STAMP.tgz"
else
  echo "Volume des agents absent, sauvegarde ignoree : $PORTFOLIO_VOLUME"
fi

# Rotation : supprime les sauvegardes de plus de $KEEP jours
find "$DIR" -name 'bk-backup-*.tgz' -mtime +"$KEEP" -delete

ls -lh "$DIR" | tail -n 5
