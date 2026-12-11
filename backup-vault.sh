#!/bin/bash

# ========================
# Colors
# ========================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ========================
#  Vars
# ========================
backup_dir="/root/backup"
today=$(date +%Y-%m-%d)
YEAR=$(date +'%Y')
MONTH=$(date +'%m')
DAY=$(date +'%d')
endpoint="https://s3.gra.io.cloud.ovh.net/"
WEBHOOK_URL="https://discord.com/api/webhooks/XXXXX"

banner()
{
  echo -e "${CYAN}"
  echo "+------------------------------------------+"
  printf "| %-40s |\n" "`date`"
  echo "|                                          |"
  printf "|`tput bold` %-40s `tput sgr0`|\n" "$@"
  echo -e "${CYAN}+------------------------------------------+"
  echo -e "${NC}"
}

banner "Starting backup"

mkdir -p "$backup_dir/vault"

echo "[+] Creating archive"
zip -r "$backup_dir/vault/vault-${today}.zip" /root/vault > /dev/null

echo "[+] Uploading to S3"
aws s3 cp "$backup_dir/vault/vault-${today}.zip" \
  s3://backup-vault/ \
  --endpoint-url="$endpoint" > /dev/null

echo "[+] Uploading to NAS"
scp -P 2046 -i /root/nas-lx -O \
  "$backup_dir/vault/vault-${today}.zip" \
  loulax@192.168.100.251:~/backup/vault/

weekday=$(date +%u)

if [ "$weekday" -eq 7 ]; then
  echo "[+] Rotation (keep last 2)"

  # Local rotation
  local_archive=$(ls -1t "$backup_dir/vault"/*.zip 2>/dev/null || true)
  to_delete=$(echo "$local_archive" | tail -n +3)
  [ -n "$to_delete" ] && rm -f $to_delete

  # S3 rotation
  bucket="backup-vault"
  s3_files=$(aws s3 ls "s3://$bucket/" --endpoint-url="$endpoint" \
              | awk '{print $4}' | grep "\.zip$" | sort -r)

  files_to_delete=$(echo "$s3_files" | tail -n +3)

  if [ -n "$files_to_delete" ]; then
    echo "$files_to_delete" | while read -r file; do
      aws s3 rm "s3://$bucket/$file" --endpoint-url="$endpoint"
    done
  fi
fi

# ========================
# Discord notification
# ========================
total_files=$(find "$backup_dir" -name "*.zip" | wc -l)
total_size=$(du -sh "$backup_dir" | awk '{print $1}')

details=$(find "$backup_dir" -name "*.zip" -exec ls -lh {} \; \
          | awk '{printf "%s : %s\n", $9, $5}')

discord_message="Backup vault finished

Total backup files: $total_files
Total size on disk: $total_size

$details"

payload=$(jq -n --arg msg "$discord_message" '{content: $msg}')

curl -s -H "Content-Type: application/json" \
     -X POST \
     -d "$payload" \
     "$WEBHOOK_URL"
