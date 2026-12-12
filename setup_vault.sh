#!/bin/bash
set -euo pipefail

RED='\033[0;31m'
NC='\033[0m'

data_dir="/root/vault"
domain="vault.mydomain.tld"


isRoot() {
	if [ "${EUID}" -ne 0 ]; then
		echo "You need to run this script as root"
		exit 1
	fi
}

setup() {
	export DEBIAN_FRONTEND=noninteractive
	apt update && apt -y full-upgrade
	apt -y install nginx iptables

	if [ ! -f setup_docker.sh ]; then
		echo -e "${RED}L'installation ne peut pas être faite sans docker.${NC}"
		exit 1
	fi
	chmod +x setup_docker.sh && ./setup_docker.sh

	mkdir -p "$data_dir"
	[ -f db.sqlite3 ] && cp db.sqlite3 "$data_dir/"

	# Admin token saved to a root-only file
	token=$(openssl rand -base64 48)
	umask 077
	echo "$token" > /root/.vaultwarden_admin_token
	umask 022

	docker pull vaultwarden/server:latest
	docker run -d --name vault \
		-e ADMIN_TOKEN="$token" \
		--restart unless-stopped \
		-v "$data_dir":/data \
		-p 127.0.0.1:8080:80 \
		vaultwarden/server:latest

	cat > /etc/nginx/sites-enabled/$domain.conf <<'EOF'
server {
    listen 80;
    server_name $domain;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl http2;
    server_name $domain;

    ssl_certificate /root/$domain/fullchain.cer;
    ssl_certificate_key /root/$domain/$domain.key;

    add_header Strict-Transport-Security "max-age=31536000" always;

    location / {
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_pass http://127.0.0.1:8080;
    }
}
EOF
	nginx -t && systemctl restart nginx

	# Firewall: only touches INPUT, Docker manages the rest
	cat > /usr/local/sbin/fw_on.sh <<EOF
#!/bin/bash
iptables -F INPUT
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -p icmp -j ACCEPT
iptables -A INPUT -p tcp --dport $ssh_port -j ACCEPT
iptables -A INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT
iptables -P INPUT DROP
EOF

	cat > /usr/local/sbin/fw_off.sh <<'EOF'
#!/bin/bash
iptables -P INPUT ACCEPT
iptables -F INPUT
EOF
	chmod +x /usr/local/sbin/fw_*.sh

	cat > /etc/systemd/system/firewall.service <<'EOF'
[Unit]
Description=Iptables firewall
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/fw_on.sh
ExecStop=/usr/local/sbin/fw_off.sh

[Install]
WantedBy=multi-user.target
EOF

	systemctl daemon-reload
	echo "Vérifie que ton port SSH ($ssh_port) est bien ouvert, puis : systemctl enable --now firewall"
}

isRoot
setup