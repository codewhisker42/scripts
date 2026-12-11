#!/usr/bin/env python3
"""
ovh_hosting_ssl.py — (Re)génère ou importe les certificats SSL d'un hébergement web OVH via l'API.

Deux modèles coexistent chez OVH :
  * ancien  : un seul certificat par hébergement   -> /hosting/web/{svc}/ssl
  * nouveau : un certificat par domaine du multisite -> /hosting/web/{svc}/attachedDomain/{domain}/ssl
    (l'ancienne route renvoie alors « Web has multiple SSLs »)
Avec -d/--domain, le script utilise les routes par domaine ; sans, la route globale.

Modes :
  status       état SSL (bascule automatiquement sur le détail par domaine si besoin)
  letsencrypt  crée (POST) ou régénère (POST …/regenerate) le Let's Encrypt
  custom       importe certificat + clé + chaîne via POST /hosting/web/{svc}/ssl
               (seule route d'import de l'API ; le PUT par domaine ne fait que regenerate)
               - avec -d : suit le statut par domaine ; --replace supprime d'abord leur certificat
               - sans -d : modèle historique, DELETE puis POST

Prérequis :
  pip install ovh
  ~/.ovh.conf :
      [default]
      endpoint=ovh-eu
      [ovh-eu]
      application_key=...
      application_secret=...
      consumer_key=...
  Droits du token : GET/POST/PUT/DELETE /hosting/web/<serviceName>/*
                    (+ GET /hosting/web pour lister les hébergements)

Exemples :
  ./ovh_hosting_ssl.py status -s farmerw.cluster030.hosting.ovh.net
  ./ovh_hosting_ssl.py letsencrypt -s SVC -d farmerpools.com -d www.farmerpools.com
  ./ovh_hosting_ssl.py custom -s SVC -d farmerpools.com --acme farmerpools.com --renew
  ./ovh_hosting_ssl.py custom -s SVC -d farmerpools.com --cert c.pem --key k.pem --chain ca.pem
"""
import argparse
import configparser
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import ovh
from ovh.exceptions import APIError, HTTPError, ResourceNotFoundError

POLL = 15  # secondes entre deux vérifications


def log(msg: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {msg}", flush=True)


# ---------------------------------------------------------------- API helpers
def ssl_path(svc, domain=None):
    return (f"/hosting/web/{svc}/attachedDomain/{domain}/ssl" if domain
            else f"/hosting/web/{svc}/ssl")


def get_ssl(c, svc, domain=None):
    try:
        return c.get(ssl_path(svc, domain))
    except ResourceNotFoundError:
        return None


def in_progress(ssl):
    st = str((ssl or {}).get("status", "")).lower()
    return st.endswith("ing") or st in ("pending", "todo")


def wait_ssl(c, svc, domain=None, *, absent=False, timeout=900):
    """Attend la fin d'une opération (statut non transitoire), ou la disparition si absent=True."""
    deadline = time.time() + timeout
    time.sleep(5)
    while time.time() < deadline:
        ssl = get_ssl(c, svc, domain)
        if absent and ssl is None:
            return None
        if not absent and ssl and not in_progress(ssl):
            return ssl
        log(f"  statut SSL{f' ({domain})' if domain else ''} : "
            f"{ssl.get('status') if ssl else 'absent'} …")
        time.sleep(POLL)
    sys.exit(f"Timeout ({timeout}s) sur {domain or svc}")


def wait_new_task(c, svc, domain, old_task, timeout):
    """Attend qu'une nouvelle tâche (taskId différent) soit passée sur le domaine et terminée."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(POLL)
        ssl = get_ssl(c, svc, domain)
        st = ssl.get("status") if ssl else "absent"
        if ssl and ssl.get("taskId") != old_task and not in_progress(ssl):
            return ssl
        log(f"  {domain} : {st} (taskId {ssl.get('taskId') if ssl else '-'}) …")
    sys.exit(f"Timeout ({timeout}s) : aucune nouvelle tâche terminée sur {domain}. "
             "Vérifie l'onglet SSL du manager : l'import a peut-être été rattaché à un autre domaine.")


def show(ssl, indent="  "):
    for k, v in sorted(ssl.items()):
        if k in ("certificate", "key", "chain"):
            continue  # ne jamais afficher la clé ni les PEM
        print(f"{indent}{k:15} {v}")


def check_attached(c, svc, domains):
    attached = set(c.get(f"/hosting/web/{svc}/attachedDomain"))
    missing = [d for d in domains if d not in attached]
    if missing:
        sys.exit(f"Pas dans le multisite de {svc} : {missing}\nDomaines attachés : {sorted(attached)}")


def enable_ssl_flag(c, svc, domain):
    info = c.get(f"/hosting/web/{svc}/attachedDomain/{domain}")
    if not info.get("ssl"):
        c.put(f"/hosting/web/{svc}/attachedDomain/{domain}", ssl=True)
        log(f"  {domain} : option SSL activée dans le multisite")


# ---------------------------------------------------------------- commandes
def cmd_status(c, args):
    services = [args.service] if args.service else c.get("/hosting/web")
    for svc in services:
        print(f"\n== {svc}")
        domains = args.domain
        if not domains:
            try:
                ssl = c.get(ssl_path(svc))
                show(ssl)
                continue
            except ResourceNotFoundError:
                print("  aucun certificat SSL global")
                continue
            except APIError as e:
                if "multiple ssl" not in str(e).lower():
                    raise
                print("  certificats par domaine :")
                domains = c.get(f"/hosting/web/{svc}/attachedDomain")
        for d in sorted(domains):
            ssl = get_ssl(c, svc, d)
            print(f"\n  - {d}")
            if ssl is None:
                print("      aucun certificat")
            else:
                show(ssl, indent="      ")


def cmd_letsencrypt(c, args):
    svc = args.service
    targets = args.domain or [None]
    if args.domain:
        check_attached(c, svc, args.domain)

    for d in targets:
        label = d or svc
        if d:
            enable_ssl_flag(c, svc, d)
        ssl = get_ssl(c, svc, d)
        if ssl is None:
            log(f"{label} : aucun certificat, création du Let's Encrypt")
            c.post(ssl_path(svc, d))
        else:
            prov = str(ssl.get("provider", "")).lower()
            if prov and "letsencrypt" not in prov.replace("_", "").replace("'", ""):
                log(f"{label} : certificat {ssl.get('provider')} en place, regenerate ignoré "
                    "(utilise le mode custom)")
                continue
            log(f"{label} : régénération du Let's Encrypt")
            c.post(ssl_path(svc, d) + "/regenerate")
        ssl = wait_ssl(c, svc, d, timeout=args.timeout)
        log(f"{label} : OK")
        show(ssl)


def acme_env(args):
    """Transmet à acme.sh (hook dns_ovh) les identifiants lus dans ovh.conf."""
    cfg = configparser.ConfigParser()
    cfg.read([args.config] if args.config else
             ["/etc/ovh.conf", str(Path("~/.ovh.conf").expanduser()), "ovh.conf"])
    env = os.environ.copy()
    endpoint = env.get("OVH_ENDPOINT") or cfg.get("default", "endpoint", fallback="ovh-eu")
    sec = cfg[endpoint] if cfg.has_section(endpoint) else {}
    for var, key in (("OVH_AK", "application_key"), ("OVH_AS", "application_secret"),
                     ("OVH_CK", "consumer_key")):
        if not env.get(var) and sec.get(key):
            env[var] = sec[key]
    env.setdefault("OVH_END_POINT", endpoint)
    return env


def resolve_custom_files(args):
    if args.acme:
        home = Path(args.acme_home).expanduser()
        d = home / f"{args.acme}_ecc" if args.ecc else home / args.acme
        if args.renew:
            acme_bin = args.acme_bin or shutil.which("acme.sh") or str(home / "acme.sh")
            if not Path(acme_bin).is_file():
                sys.exit(f"acme.sh introuvable ({acme_bin}) : précise --acme-bin /chemin/acme.sh")
            cmd = [acme_bin, "--renew", "-d", args.acme, "--force"]
            if args.ecc:
                cmd.append("--ecc")
            log(f"Renouvellement acme.sh : {' '.join(cmd)}")
            if subprocess.run(cmd, env=acme_env(args)).returncode not in (0, 2):  # 2 = rien à faire
                sys.exit("Échec du renouvellement acme.sh : aucun import vers OVH effectué.")
        return d / f"{args.acme}.cer", d / f"{args.acme}.key", d / "ca.cer"
    if not (args.cert and args.key):
        sys.exit("Mode custom : --acme DOMAINE ou --cert + --key (+ --chain) requis")
    return Path(args.cert), Path(args.key), Path(args.chain) if args.chain else None


def post_import(c, svc, domains, payload, before, attempts=2, grace=180):
    """POST de l'import. OVH coupe parfois la connexion tout en traitant la requête :
    dans ce cas on vérifie si une nouvelle tâche est apparue avant de renvoyer."""
    for attempt in range(1, attempts + 1):
        log(f"Import du certificat (POST /hosting/web/{svc}/ssl), essai {attempt}/{attempts}")
        try:
            c.post(ssl_path(svc), **payload)
            return
        except HTTPError as e:  # coupure réseau : résultat inconnu
            log(f"  connexion interrompue ({e.args[0]}) : vérification côté OVH …")
        except APIError as e:   # refus explicite d'OVH
            sys.exit(f"Import refusé par OVH : {e}\n"
                     "Si OVH refuse parce qu'un certificat est déjà présent, relance avec --replace.")
        deadline = time.time() + grace
        while time.time() < deadline:
            time.sleep(POLL)
            states = {d: get_ssl(c, svc, d) for d in domains}
            if any(s and s.get("taskId") != before[d] for d, s in states.items()):
                log("  l'import a bien été pris en compte malgré la coupure")
                return
            log("  " + ", ".join(f"{d}: {s.get('status') if s else 'absent'}"
                                 for d, s in states.items()))
    sys.exit("Import non confirmé après coupure réseau : vérifie avec `status` avant de relancer.")


def cmd_custom(c, args):
    svc = args.service
    cert_p, key_p, chain_p = resolve_custom_files(args)
    for p in (cert_p, key_p, chain_p):
        if p and not p.is_file():
            sys.exit(f"Fichier introuvable : {p}")

    cert = cert_p.read_text().strip()
    key = key_p.read_text().strip()
    chain = chain_p.read_text().strip() if chain_p else None

    if "ENCRYPTED" in key:
        sys.exit("La clé privée est chiffrée : OVH refuse les clés avec passphrase.")
    if "BEGIN EC PRIVATE KEY" in key:
        log("ATTENTION : clé ECC détectée. La doc OVH n'accepte que des certificats RSA "
            "pour l'import : réémets avec acme.sh --keylength 2048 (sans --ecc).")

    payload = {"certificate": cert, "key": key}
    if chain:
        payload["chain"] = chain

    if args.dry_run:
        log(f"[dry-run] {cert_p} / {key_p} / {chain_p} -> {svc} {args.domain or '(global)'}")
        return

    if args.domain:
        # L'API n'a pas d'import par domaine : le seul point d'entrée qui accepte
        # certificate/key/chain est POST /hosting/web/{svc}/ssl (hosting.web.SSLInput).
        # OVH rattache ensuite le certificat aux domaines du multisite qu'il couvre.
        check_attached(c, svc, args.domain)
        for d in args.domain:
            enable_ssl_flag(c, svc, d)
        if args.replace:
            deleted = False
            for d in args.domain:
                if get_ssl(c, svc, d) is not None:
                    log(f"{d} : suppression du certificat actuel (--replace, coupure HTTPS)")
                    c.delete(ssl_path(svc, d))
                    wait_ssl(c, svc, d, absent=True, timeout=args.timeout)
                    deleted = True
            if deleted:
                log("  pause de 20 s pour laisser OVH finaliser la suppression")
                time.sleep(20)
        before = {d: (get_ssl(c, svc, d) or {}).get("taskId") for d in args.domain}
        post_import(c, svc, args.domain, payload, before)
        for d in args.domain:
            ssl = wait_new_task(c, svc, d, before[d], args.timeout)
            log(f"{d} : OK")
            show(ssl)
        return

    # Modèle historique : un seul certificat pour l'hébergement
    if get_ssl(c, svc) is not None:
        log("Suppression du certificat global existant (coupure HTTPS jusqu'à la fin de l'import)")
        c.delete(ssl_path(svc))
        wait_ssl(c, svc, absent=True, timeout=args.timeout)
    log("Import du certificat custom (global)")
    c.post(ssl_path(svc), **payload)
    show(wait_ssl(c, svc, timeout=args.timeout))


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser(description="Gestion SSL d'un hébergement web OVH via l'API")
    ap.add_argument("--config", help="chemin d'un ovh.conf spécifique")
    ap.add_argument("--timeout", type=int, default=900, help="attente max par opération (s)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def common(p, svc_required=True):
        p.add_argument("-s", "--service", required=svc_required)
        p.add_argument("-d", "--domain", action="append", metavar="DOMAINE",
                       help="domaine du multisite (répétable) ; active les routes par domaine")

    common(sub.add_parser("status", help="état SSL"), svc_required=False)

    le = sub.add_parser("letsencrypt", help="créer / régénérer le Let's Encrypt")
    common(le)

    cu = sub.add_parser("custom", help="importer un certificat custom")
    common(cu)
    cu.add_argument("--cert"); cu.add_argument("--key"); cu.add_argument("--chain")
    cu.add_argument("--acme", metavar="DOMAINE", help="lire les fichiers depuis acme.sh")
    cu.add_argument("--acme-home", default="~/.acme.sh", help="répertoire des certificats acme.sh")
    cu.add_argument("--acme-bin", help="chemin de acme.sh (défaut : PATH, puis ACME_HOME/acme.sh)")
    cu.add_argument("--ecc", action="store_true", help="répertoire acme.sh <domaine>_ecc")
    cu.add_argument("--renew", action="store_true", help="lancer acme.sh --renew avant l'import")
    cu.add_argument("--dry-run", action="store_true")
    cu.add_argument("--replace", action="store_true",
                    help="avec -d : supprime d'abord le certificat de ces domaines (coupure HTTPS)")

    args = ap.parse_args()
    client = ovh.Client(config_file=args.config) if args.config else ovh.Client()

    try:
        {"status": cmd_status, "letsencrypt": cmd_letsencrypt, "custom": cmd_custom}[args.cmd](client, args)
    except APIError as e:
        sys.exit(f"Erreur API OVH : {e}")


if __name__ == "__main__":
    main()
