#!/bin/bash
set -euo pipefail

# ========================
# Colors
# ========================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# ========================
# Vars
# ========================
backup_dir="/root/backup"
today=$(date +%Y-%m-%d)
endpoint="https://s3.gra.io.cloud.ovh.net/"
bucket="bck-vault"

source /root/.backup-vault.env

banner() {
  echo -e "${CYAN}"
  echo "+------------------------------------------+"
  printf "| %-40s |\n" "$(date)"
  echo "|                                          |"
  printf "|$(tput bold) %-40s $(tput sgr0)|\n" "$*"
  echo "+------------------------------------------+"
  echo -e "${NC}"
}

discord() {
  echo "[+] Notifying on Discord"

  local total_files total_size details msg payload
  total_files=$(find "$backup_dir" -name "*.zip" | wc -l)
  total_size=$(du -sh "$backup_dir" | awk '{print $1}')
  details=$(find "$backup_dir" -name "*.zip" -printf '%f : %s bytes\n' | sort)

  msg="Backup vault finished

Total backup files: $total_files
Total size on disk: $total_size

$details"

  # Discord limit: 2000 chars
  payload=$(jq -n --arg msg "${msg:0:1900}" '{content: $msg}')

  curl -s -H "Content-Type: application/json" -X POST -d "$payload" "$WEBHOOK_URL" > /dev/null
}

backup_nas() {
  local port="$1" private_key="$2" source="$3" user="$4" remote_ip="$5" target="$6"

  echo "[+] Uploading to NAS..."
  scp -P "$port" -i "$private_key" -O "$source" "$user@$remote_ip:$target"
}

banner "Starting backup"

mkdir -p "$backup_dir/vault"
archive="$backup_dir/vault/vault-${today}.zip"

echo "[+] Creating archive"
zip -r "$archive" /opt/vaultwarden

echo "[+] Uploading to S3"
aws s3 cp "$archive" "s3://$bucket/" --endpoint-url="$endpoint" --only-show-errors

# Sunday: rotation (keep last 2)
if [ "$(date +%u)" -eq 7 ]; then
  echo "[+] Rotation (keep last 2)"

  # Local
  ls -1t "$backup_dir"/vault/*.zip 2>/dev/null | tail -n +3 | xargs -r rm -f --

  # S3
  aws s3 ls "s3://$bucket/" --endpoint-url="$endpoint" \
    | awk '{print $4}' | grep '\.zip$' | sort -r | tail -n +3 \
    | while read -r file; do
        aws s3 rm "s3://$bucket/$file" --endpoint-url="$endpoint"
      done
fi

# backup_nas 22 /root/.ssh/id_nas "$archive" user 192.168.1.10 /volume1/backup/

discord
echo -e "${GREEN}[✓] Done${NC}"