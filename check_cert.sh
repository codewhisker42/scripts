#!/bin/bash
#
set -euo pipefail

root_domain="loulax.fr"
cert_dir="/root/.acme.sh/${root_domain}_ecc"
src_cert="${cert_dir}/fullchain.cer"
src_key="${cert_dir}/${root_domain}.key"
dst_cert="/etc/nginx/${root_domain}/fullchain.cer"
dst_key="/etc/nginx/${root_domain}/${root_domain}.key"

if [[ ! -d "$cert_dir" ]] || [[ ! -f "$src_cert" ]] || [[ ! -f "$src_key" ]]; then
        echo "[-] fichiers certificats introuvables dans ${cert_dir}"
        exit 1
fi

src_hash=$(sha256sum "$src_cert" | awk '{print $1}')
dst_hash=$( [[ -f "$dst_cert" ]] && sha256sum "$dst_cert" | awk '{print $1}' || echo "" )

if [[ "$src_hash" == "$dst_hash" ]]; then
        echo "[=] Certificat déjà à jour, rien à faire"
        exit 0
fi

cp "$src_cert" "$dst_cert"
cp "$src_key" "$dst_key"
echo "[+] Certificats mis à jour ($(date '+%Y-%m-%d %H:%M:%S'))"

systemctl reload nginx

exit 0
