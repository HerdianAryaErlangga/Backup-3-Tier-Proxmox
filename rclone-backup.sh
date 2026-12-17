#!/bin/bash
# Sinkronisasi backup Proxmox (daily / weekly) ke Google Drive
# Pemakaian: rclone-backup.sh daily|weekly

TIER="$1"

if [[ "$TIER" != "daily" && "$TIER" != "weekly" ]]; then
  echo "Pemakaian: $0 daily|weekly"
  exit 1
fi

LOCAL="/backup/${TIER}/dump"
REMOTE="gdrive:proxmox-backup/${TIER}"
LOG="/var/log/rclone-backup-${TIER}.log"
LOCK="/var/lock/rclone-backup-${TIER}.lock"

# Cegah dua proses berjalan bersamaan
exec 9>"$LOCK"
flock -n 9 || { echo "$(date) Masih ada proses lain berjalan" >> "$LOG"; exit 1; }

echo "===== $(date '+%F %T') Mulai sync ${TIER} =====" >> "$LOG"

rclone sync "$LOCAL" "$REMOTE" \
  --include "vzdump-lxc-100-*" \
  --transfers 2 \
  --drive-chunk-size 64M \
  --retries 3 \
  --log-file "$LOG" \
  --log-level INFO

STATUS=$?
echo "===== $(date '+%F %T') Selesai (exit code: ${STATUS}) =====" >> "$LOG"
exit $STATUS
