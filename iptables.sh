#!/bin/bash

ip_outside=$(ip route get 8.8.8.8 | head -n1 | awk '{print $7}')
wan_if=$(ip route get 8.8.8.8 | head -n1 | awk '{print $5}')

function create_service {

if [ -f "/lib/systemd/system/firewall.service" ]; then

    echo "Le service firewall est déjà présent dans le système, aucune action n'ont donc était effectuées"

else

    echo -e "[+] Creating firewall services"
    cat > /lib/systemd/system/firewall.service <<FIREWALL
#!/bin/bash

[Unit]
Description=Firewall
Requires=network-online.target
After=Network-online.target

[Service]
User=root
Type=oneshot
RemainAfterExit=yes
ExecStart=/etc/init.d/fw_on.sh
ExecStop=/etc/init.d/fw_off.sh

[Install]
WantedBy=multi-user.target

FIREWALL
fi
}

function rules {

rm /etc/init.d/fw_*.sh
rm /lib/systemd/system/firewall.service
systemctl daemon-reload


    iptables="/usr/sbin/iptables"
    fw_on_file="/etc/init.d/fw_on.sh"
    fw_off_file="/etc/init.d/fw_off.sh"

    ssh_port=$(grep -E "^Port\s*" "/etc/ssh/sshd_config" |awk '{print $2}')
    iptables="/usr/sbin/iptables"

    cat > $fw_off_file <<IPTABLES_OFF
#!/bin/bash
${iptables} -P INPUT ACCEPT
${iptables} -P OUTPUT ACCEPT
${iptables} -P FORWARD ACCEPT
${iptables} -t filter -F
${iptables} -t filter -X
${iptables} -t nat -F
${iptables} -t nat -X
IPTABLES_OFF

    cat > $fw_on_file <<IPTABLES_ON
#!/bin/bash


/bin/bash $fw_off_file
${iptables} -P INPUT DROP
${iptables} -P OUTPUT DROP
${iptables} -P FORWARD DROP

# CREATION DES CHAÎNES
$iptables -N fin
$iptables -N fout
$iptables -N redirect
$iptables -t nat -N pre_route
$iptables -t nat -N post_route

#REDIRECTION DES REGLES
$iptables -A INPUT -j fin
$iptables -A OUTPUT -j fout
$iptables -A FORWARD -j redirect
$iptables -t nat -A POSTROUTING -j post_route
$iptables -t nat -A PREROUTING -j pre_route

# LOGGING RULES
$iptables -A INPUT -m limit --limit 50/sec -j LOG --log-level 4 --log-prefix "INPUT DROP: "
$iptables -A OUTPUT -m limit --limit 50/sec -j LOG --log-level 4 --log-prefix "OUTPUT DROP: "
$iptables -A FORWARD -m limit --limit 50/sec -j LOG --log-level 4 --log-prefix "FORWARD DROP: "

# AUTORISE LES REQUETES HTTP,HTTPS,DNS vers l'extérieur
$iptables -A fin -i $wan_if -p tcp -m multiport --sports 80,443 -m conntrack --ctstate ESTABLISHED -m comment --comment "HTTP TRAFFIC SOURCE IN" -j ACCEPT
$iptables -A fout -o $wan_if -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "HTTP TRAFFIC SOURCE OUT" -j ACCEPT
$iptables -A fin -i $wan_if -p udp --sport 53 -m conntrack --ctstate ESTABLISHED -m comment --comment "DNS TRAFFIC SOURCE IN" -j ACCEPT
$iptables -A fout -o $wan_if -p udp --dport 53 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "DNS SOURCE OUT" -j ACCEPT

# AUTORISE LE SSH EN INTERNE
$iptables -A fin -i $wan_if -p tcp --dport $ssh_port -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "SSH VERS LOCAL"  -j ACCEPT
$iptables -A fout -o $wan_if -p tcp --sport $ssh_port -m conntrack --ctstate ESTABLISHED -m comment --comment "SSH TRAFFIC LOCAL" -j ACCEPT

IPTABLES_ON

# DETECT DHCP CLIENT
if cat /etc/network/interfaces |grep -e "iface $wan_if inet dhcp"; then

    cat >> $fw_on_file <<DHCP_CLIENT

$iptables -A fin -p udp -m multiport --sports 67,68 -m conntrack --ctstate ESTABLISHED -m comment --comment "DHCP CLIENT IN" -j ACCEPT
$iptables -A fout -p udp -m multiport --dports 67,68 -m conntrack --ctstate NEW,ESTABLISHED -m comment --commennt "DHCP CLIENT OUT" -j ACCEPT
DHCP_CLIENT

    ## Detect running services
    if ss -4 src :80 &>/dev/null || ss -4 src :443 &>/dev/null; then

    cat >> $fw_on_file <<NGINX
# NGINX
$iptables -A fin -i $wan_if -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "NGINX IN" -j ACCEPT
$iptables -A fout -o $wan_if -p tcp -m multiport --sports 80,443 -m conntrack --ctstate ESTABLISHED -m comment --comment "NGINX OUT" -j ACCEPT

NGINX
    fi

    if ls /lib/systemd/system/lxc.service; then

cat >> $fw_on_file <<LXD
#LXD
$iptables -A fin -i lxdbr0 -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
$iptables -A fout -o lxdbr0 -p tcp -m multiport --sports 80,443 -m conntrack --ctstate ESTABLISHED -j ACCEPT
$iptables -A fin -i lxdbr0 -p udp --dport 53 -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
$iptables -A fout -o lxdbr0 -p udp --sport 53 -m conntrack --ctstate ESTABLISHED -j ACCEPT
$iptables -A fw -i lxdbr0 -o $wan_if -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
$iptables -A fw -i $wan_if -o lxdbr0 -m conntack --ctstate NEW,ESTABLISHED -j ACCEPT

LXD

    fi

    if systemctl is-active bind9 &>/dev/null; then

    cat >> $fw_on_file <<BIND
# BIND
$iptables -A fin -i $wan_if -p udp --dport 53 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "BIND IN" -j ACCEPT
$iptables -A fout -o $wan_if -p udp --sport 53 -m conntrack --ctstate ESTABLISHED -m comment --comment "BIND OUT" -j ACCEPT
BIND
    fi

   if ls /lib/systemd/system/wg-quick@.service; then

wireguard_port=$(grep -E "^ListenPort\s*" "/etc/wireguard/wg0.conf" |awk '{print $3}')

  cat >> $fw_on_file <<WIREGUARD

#Wireguard
$iptables -A fin -i $wan_if -p udp --dport 51820 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "WIREGUARD IN" -j ACCEPT
$iptables -A fout -o $wan_if -p udp --sport 51820 -m conntrack --ctstate ESTABLISHED -m comment --comment "WIREGUARD OUT" -j ACCEPT
$iptables -A fw -i $wan_if -o wg0 -p udp --dport 51820 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "WIREGUARD FW" -j ACCEPT
$iptables -A fw -i wg0 -o $wan_if -p udp --sport 51820 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "WIREGUARD FW" -j ACCEPT
$iptables -A fw -i $wan_if -o wg0 -p tcp -m multiport --sports 80,443 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "HTTP TO WAN"-j ACCEPT
$iptables -A fw -i wg0 -o $wan_if -p tcp -m multiport --dports 80,443 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "HTTP TO WAN" -j ACCEPT
$iptables -A fw -i $wan_if -o wg0 -p udp --sport 53 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "DNS TO WAN" -j ACCEPT
$iptables -A fw -i wg0 -o $wan_if -p udp --dport 53 -m conntrack --ctstate NEW,ESTABLISHED -m comment --comment "DNS TO WAN" -j ACCEPT
$iptables -t nat -A post_route -o $wan_if -s 10.66.66.0/24 -j MASQUERADE
$iptables -t nat -A pre_route -d $ip_outside -p udp --dport 51820 -j DNAT --to-destination 10.66.66.1:51820

WIREGUARD
fi
}

function run {

    rules
    chmod +x $fw_off_file
    chmod +x $fw_on_file
    create_service
    systemctl daemon-reload
    systemctl restart firewall

}

run
