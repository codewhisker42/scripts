#!/bin/bash

date=$(date '+%Y-%m-%d')
root_domain="loulax.fr"

if [ -f /root/.loulax.fr_api.ini ]; then
    echo "[+] Sourcing api key..."
    source "/root/.loulax.fr.ini"
fi

if [ -f /root/acme.sh/acme.sh ]; then
    bash /root/acme.sh/acme.sh --issue --dns dns_cf -d "loulax.fr" -d "*.loulax.fr" --force --debug
fi

if [ -f /root/.acme.sh/${root_domain}_ecc/fullchain.cer ]; then

    last_modified=$(date -r /root/.acme.sh/${root_domain}_ecc/fullchain.cer '+%Y-%m-%d')

    if [ "$last_modified" == "$date" ]; then

        echo "[+] Pushing certificates on hosts..."
        scp -P 1112 -i /root/.ssh/ansible .acme.sh/${root_domain}_ecc/fullchain.cer ansible@10.15.0.2:~/certificats/iRedMail.cer
        scp -P 1112 -i /root/.ssh/ansible .acme.sh/${root_domain}_ecc/loulax.fr.key ansible@10.15.0.2:~/certificats/iRedMail.key

        cp /root/.acme.sh/${root_domain}_ecc/fullchain.cer /etc/ssl/certs/
        cp /root/.acme.sh/${root_domain}_ecc/loulax.fr.key /etc/ssl/private/

        unset CF_Token
        unset CF_Account_ID
        unset CF_Zone_ID
        echo "[+] Certificates updated"
    fi

fi
