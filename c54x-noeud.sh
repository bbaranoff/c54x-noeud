#!/usr/bin/env bash
# =============================================================================
# c54x-noeud.sh - UN NŒUD c54x COMME c54x.org, SUR UNE UBUNTU 24.04 NEUVE.
#
#   curl -fsSL https://raw.githubusercontent.com/bbaranoff/c54x-noeud/main/c54x-noeud.sh | sudo bash -s -- [options]
#
# Monte, sans rien compiler et sans Cloudflare :
#   - le banc GSM (dépôt apt de c54x.org : osmo-dsp, ou osmo-all avec --complet) : réseau Osmocom (A5/1,
#     authentification exigée), DSP C54x émulé (ROM libre), ARM Calypso (QEMU), mobile, Asterisk ;
#   - les SMS : proto-smsc-daemon (gsup-smsc-proto), le relais SMS du paquet operator, l'accueil SMS (osmo-bienvenue) ;
#   - la console osmo-web (service systemd, 127.0.0.1:8089) avec les mobiles des visiteurs ;
#   - la porte (connexion / inscription) : le MÊME code que le Worker de c54x.org (worker/src/index.js du dépôt
#     public c54x.org-site, commit épinglé), exécuté par workerd (le moteur open source des Workers), comptes
#     dans un Durable Object SQLite local ; l'administrateur par htpasswd comme sur c54x.org ;
#   - Apache : /web/ -> la porte -> (vhost interne 127.0.0.1:8090) -> osmo-web ; une page d accueil ;
#   - un pare-feu (ufw) : ssh, http(s), et les ports de l'appli du téléphone pour le réseau local seulement.
#     Pas de SIP ouvert vers Internet.
#
# Options :
#   --domaine NOM        nom public du nœud (sinon : son adresse IP sur le réseau local, en http)
#   --tls                certificat Let's Encrypt pour --domaine (certbot) ; --email-tls ADRESSE pour Let's Encrypt
#   --admin LOGIN        l'administrateur de la console (défaut : admin)
#   --sans-radio         pas de démarrage automatique du banc (ni firmware) : console, porte, comptes seulement
#   --complet            osmo-all (GNU Radio, gr-gsm) au lieu de osmo-dsp
#   --worker FICHIER|URL le code du Worker de c54x.org (worker/src/index.js) ; sa somme SHA-256 doit être celle
#                        épinglée ci-dessous (WORKER_SHA256), sauf --worker-libre
#   --sans-pare-feu      ne touche pas au pare-feu
#   --google ID:SECRET   connexion Google (un client OAuth À VOUS ; redirection : <url>/web/_auth/callback)
#   --github ID:SECRET   connexion GitHub (une OAuth App À VOUS ; redirection : <url>/web/_auth/gh-callback)
#   --mail               les identifiants partent par le sendmail de la machine (à configurer vous-même) ;
#                        sans --mail, le mot de passe d'une inscription est montré à l'écran (compte nouveau seulement)
#
# Relancer le script est sans danger : les secrets, les comptes et le mot de passe administrateur restent.
# Licence : GPL-3.0-or-later.
# =============================================================================
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8

# ── ce qui est épinglé ──────────────────────────────────────────────────────
WORKERD_VER="v1.20261216.1"
WORKERD_SHA256="01fbb9eab372addf12531c1975cca1d6c38c2b0839599f66026b356edae4e09d"     # workerd-linux-64.gz
# le Worker de c54x.org (dépôt c54x.org-site, worker/src/index.js, commit 44fbdb6) : --worker s'il est donné,
# sinon porte/index.js de ce dépôt, sinon c54x.org-site au commit épinglé, sinon celui déjà installé
WORKER_COMMIT="44fbdb617acda0099a2e9d78c81222ae385dc267"
WORKER_SHA256="d7121d089be9a3f347c15926f4d79eae08ebb0a8843b57ebad59619ac1ce92b5"
NOEUD_RAW="https://raw.githubusercontent.com/bbaranoff/c54x-noeud/${C54X_NOEUD_REF:-main}"
APT_URL="https://c54x.org/git/api/packages/c54x/debian"

PORTE_DIR=/opt/c54x-noeud
ETC=/etc/c54x-noeud
VAR=/var/lib/c54x-noeud
WWW=/var/www/c54x-noeud

dire()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
note()  { printf '    %s\n' "$*"; }
avert() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
mourir(){ printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
trap 'mourir "échec ligne $LINENO : $BASH_COMMAND"' ERR

DOMAINE="" TLS=0 EMAIL_TLS="" ADMIN="admin" RADIO=1 COMPLET=0 PAREFEU=1 GOOGLE="" GITHUB="" MAIL=0 WORKER="" WORKER_LIBRE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --domaine) DOMAINE="${2:?--domaine NOM}"; shift ;;
    --tls) TLS=1 ;;
    --email-tls) EMAIL_TLS="${2:?--email-tls ADRESSE}"; shift ;;
    --admin) ADMIN="${2:?--admin LOGIN}"; shift ;;
    --sans-radio) RADIO=0 ;;
    --complet) COMPLET=1 ;;
    --worker) WORKER="${2:?--worker FICHIER|URL}"; shift ;;
    --worker-libre) WORKER_LIBRE=1 ;;
    --sans-pare-feu) PAREFEU=0 ;;
    --google) GOOGLE="${2:?--google ID:SECRET}"; shift ;;
    --github) GITHUB="${2:?--github ID:SECRET}"; shift ;;
    --mail) MAIL=1 ;;
    -h|--help) sed -n '2,/^# =====.*$/{/^# =====/d;s/^# \{0,1\}//;p}' "$0" 2>/dev/null || true; exit 0 ;;
    *) mourir "option inconnue : $1 (--help)" ;;
  esac
  shift
done

# ── la machine ──────────────────────────────────────────────────────────────
[ "$(id -u)" = 0 ] || mourir "à lancer en root : curl ... | sudo bash -s -- [options]"
. /etc/os-release
[ "${ID:-}" = ubuntu ] && [ "${VERSION_ID:-}" = 24.04 ] || mourir "Ubuntu 24.04 attendue (ici : ${PRETTY_NAME:-inconnu})"
[ "$(dpkg --print-architecture)" = amd64 ] || mourir "amd64 seulement : le dépôt apt du banc n'a que amd64"
[[ "$ADMIN" =~ ^[a-z][a-z0-9._-]{0,31}$ ]] || mourir "--admin : un login simple (minuscules, chiffres, . _ -), sans @"
[ "$TLS" = 0 ] || [ -n "$DOMAINE" ] || mourir "--tls demande --domaine"
[ -z "$DOMAINE" ] || [[ "$DOMAINE" =~ ^[A-Za-z0-9.-]+$ ]] || mourir "--domaine : un nom DNS"
for o in "$GOOGLE" "$GITHUB"; do [ -z "$o" ] || [[ "$o" == *:* ]] || mourir "--google / --github : ID:SECRET"; done
DOMAINE="${DOMAINE,,}"
SYSTEMD=0; [ -d /run/systemd/system ] && SYSTEMD=1
[ "$SYSTEMD" = 1 ] || mourir "systemd n'est pas le PID 1 ici"

IP=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)
[ -n "$IP" ] || IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[ -n "$IP" ] || mourir "pas d'adresse IPv4 sur le réseau"
HOTES="$IP"
# les autres adresses IPv4 de la machine (pas celles du GGSN, apn0, ni des ponts de conteneurs)
for a in $(ip -4 -o addr show scope global 2>/dev/null | awk '$2 !~ /^(apn|tun|docker|br-|veth|virbr)/ {sub(/\/.*/, "", $4); print $4}'); do
  [[ ",$HOTES," != *",$a,"* ]] && HOTES="$HOTES,$a"
done
[ -z "$DOMAINE" ] || HOTES="$DOMAINE,$HOTES"
if [ -n "$DOMAINE" ]; then
  [ "$TLS" = 1 ] && URL="https://$DOMAINE" || URL="http://$DOMAINE"
else
  URL="http://$IP"
fi
dire "nœud : $URL (noms servis : $HOTES)"

# les fichiers de ce dépôt : à côté du script (clone), sinon sur GitHub
ICI=""
s="${BASH_SOURCE[0]:-}"; [ -n "$s" ] && [ -f "$s" ] && ICI=$(cd "$(dirname "$s")" && pwd)
prendre() {   # prendre CHEMIN_DU_DEPOT DESTINATION
  if [ -n "$ICI" ] && [ -f "$ICI/$1" ]; then install -m 644 "$ICI/$1" "$2"
  else curl -fsSL --retry 3 "$NOEUD_RAW/$1" -o "$2"; fi
}

# ── 1. paquets ──────────────────────────────────────────────────────────────
dire "paquets de base"
apt-get update -qq
apt-get install -y -q --no-install-recommends ca-certificates curl gnupg iproute2 apache2 apache2-utils python3 \
  openssl git rsync ufw tmux >/dev/null

dire "dépôt apt du banc ($APT_URL)"
install -d -m 755 /etc/apt/keyrings
curl -fsSL --retry 3 "$APT_URL/repository.key" -o /etc/apt/keyrings/c54x.asc
echo "deb [signed-by=/etc/apt/keyrings/c54x.asc] $APT_URL noble main" > /etc/apt/sources.list.d/c54x.list
apt-get update -qq
apt-get install -y -q osmo-banc-repo >/dev/null
apt-get update -qq
echo "wireshark-common wireshark-common/install-setuid boolean false" | debconf-set-selections
PAQ="osmo-dsp"; [ "$COMPLET" = 1 ] && PAQ="osmo-all"
dire "le banc : $PAQ, osmo-gtk (console), gsup-smsc-proto (SMSC) — quelques minutes"
apt-get install -y -q "$PAQ" osmo-gtk gsup-smsc-proto osmo-hlr osmo-msc osmo-bsc osmo-mgw osmo-stp asterisk tshark >/dev/null
command -v osmo-web >/dev/null || mourir "osmo-web absent après l'installation d'osmo-gtk"

# ── 2. le réseau : configurations, A5/1, routes SMS ─────────────────────────
dire "configurations du réseau (install_configs), A5/1, authentification exigée"
[ -s /etc/osmocom/osmo-msc.cfg ] && grep -q "sms-over-gsup" /etc/osmocom/osmo-msc.cfg || install_configs >/dev/null 2>&1 || install_configs
for f in osmo-msc.cfg osmo-bsc.cfg; do
  [ -f "/etc/osmocom/$f" ] || mourir "/etc/osmocom/$f absent après install_configs"
  sed -i -E 's/^([[:space:]]*)encryption a5 .*/\1encryption a5 1/' "/etc/osmocom/$f"
done
sed -i -E 's/^([[:space:]]*)authentication (optional|required)[[:space:]]*$/\1authentication required/' /etc/osmocom/osmo-msc.cfg
# l'accueil SMS (osmo-bienvenue) lit « New subscr » dans le journal du MSC : rr, msc et vlr en info, comme sur c54x.org
for c in rr msc vlr; do sed -i -E "0,/^([[:space:]]*)logging level $c notice[[:space:]]*\$/s//\1logging level $c info/" /etc/osmocom/osmo-msc.cfg; done
grep -qE '^[[:space:]]*encryption a5 1' /etc/osmocom/osmo-msc.cfg || avert "osmo-msc.cfg : pas de ligne « encryption a5 1 » trouvée"
if [ -f /etc/osmocom/sms-routing.conf ] && ! grep -qE '^19[[:space:]]*=' /etc/osmocom/sms-routing.conf; then
  # les numéros des visiteurs (<nœud>9<rang> : 190001...) sont de ce nœud, comme sur c54x.org
  sed -i '0,/^\[routes\]/s//[routes]\n# visiteurs de la console (c54x-noeud.sh)\n19 = 1/' /etc/osmocom/sms-routing.conf
fi
# le plan d'adresses d'un nœud seul (comme c54x.org) : l'opérateur en 127.0.0.2, GSMTAP en 127.0.0.1. Les gabarits
# rendent 192.168.2.10 / .1 (le réseau Docker de l'ISO), qu'aucune interface ne porte ici : GGSN et SGSN refusent.
CFG_NOEUD="osmo-msc.cfg osmo-bsc.cfg sms-routing.conf"
for f in /etc/osmocom/*.cfg; do
  grep -qE '^[^!]*192\.168\.2\.1' "$f" || continue
  sed -i -E 's/192\.168\.2\.10([^0-9]|$)/127.0.0.2\1/g; s/192\.168\.2\.1([^0-9]|$)/127.0.0.1\1/g' "$f"
  CFG_NOEUD="$CFG_NOEUD ${f##*/}"
done
# osmo-all rend à nouveau les gabarits à chaque démarrage, sauf les fichiers protégés
touch /etc/osmocom/.proteges
for f in $CFG_NOEUD; do grep -qxF "$f" /etc/osmocom/.proteges || echo "$f" >> /etc/osmocom/.proteges; done
# le SMSC : smsc-start.sh et sms_notify.py (paquet operator) là où osmo-all et osmo-bienvenue les cherchent
for f in smsc-start.sh sms_notify.py send-mt-sms.sh; do
  [ -e "/etc/osmocom/$f" ] || [ ! -f "/opt/GSM/operator/scripts/$f" ] || install -m 755 "/opt/GSM/operator/scripts/$f" "/etc/osmocom/$f"
done
[ -x /etc/osmocom/smsc-start.sh ] || avert "/etc/osmocom/smsc-start.sh absent : pas de SMSC"
# les journaux d'Osmocom : le dossier doit exister avant le premier démarrage d'osmo-hlr (qui tourne en osmocom)
install -d -m 755 -o osmocom -g osmocom /var/log/osmocom /var/lib/osmocom
# ── correctif : proto-smsc-daemon du dépôt lié à DEUX libosmocore (Ubuntu 1.7 et Osmocom) ───────
# Le paquet gsup-smsc-proto publié (0.1+git202612091921) a été construit contre la libosmocore d'Ubuntu ; à
# l'exécution libosmo-gsup-client (Osmocom) charge l'autre : « Assert failed osmo_fsm_register(&iuup_fsm) »,
# le SMSC ne démarre pas et aucun SMS ne passe. Tant que le paquet n'est pas refait, le démon (4 fichiers C)
# est reconstruit ici contre les bibliothèques d'Osmocom, depuis les sources du paquet (dépôt public osmo-ppa),
# et posé dans /usr/local/bin (avant /usr/bin dans le PATH). Un paquet corrigé rend ce bloc inactif.
smsc_double_lib() { ldd /usr/bin/proto-smsc-daemon 2>/dev/null | grep -c 'libosmocore\.so\.' | grep -qv '^[01]$'; }
if smsc_double_lib && ! { [ -x /usr/local/bin/proto-smsc-daemon ] && [ "$(ldd /usr/local/bin/proto-smsc-daemon | grep -c 'libosmocore\.so\.')" = 1 ]; }; then
  avert "gsup-smsc-proto du dépôt lié à deux libosmocore : proto-smsc-daemon reconstruit localement (correctif)"
  apt-get install -y -q --no-install-recommends build-essential pkg-config libosmocore-dev libosmo-gsup-client-dev libtalloc-dev >/dev/null
  t=$(mktemp -d)
  git clone -q --depth 1 --filter=blob:none --sparse https://github.com/bbaranoff/osmo-ppa "$t/p"
  git -C "$t/p" sparse-checkout set smsc/src/smsc-daemon >/dev/null
  make -s -C "$t/p/smsc/src/smsc-daemon" CFLAGS="-O2 -pthread $(pkg-config --cflags libosmo-gsup-client libosmogsm libosmocore talloc)" \
    OSMOLIB="$(pkg-config --libs libosmo-gsup-client libosmogsm libosmocore talloc)" >/dev/null 2>&1
  install -m 755 "$t/p/smsc/src/smsc-daemon/proto-smsc-daemon" /usr/local/bin/proto-smsc-daemon
  rm -rf "$t"
  [ "$(ldd /usr/local/bin/proto-smsc-daemon | grep -c 'libosmocore\.so\.')" = 1 ] || avert "proto-smsc-daemon reconstruit : toujours deux libosmocore"
fi
install -d -m 755 /root/.config/osmo-gtk
[ -s /root/.config/osmo-gtk/osmo-all ] || echo "--rom-free pbx" > /root/.config/osmo-gtk/osmo-all

if [ "$RADIO" = 1 ] && [ ! -s /opt/GSM/firmware/board/compal_e88/layer1.highram.elf ]; then
  dire "firmware layer 1 (qosmocon --dl-l1-web, depuis github.com/bbaranoff/firmware)"
  qosmocon --dl-l1-web </dev/null || avert "firmware non téléchargé : sudo qosmocon --dl-l1-web, plus tard"
fi

# ── 3. les secrets : tirés ICI, gardés ici ──────────────────────────────────
dire "secrets ($ETC, mode 600)"
install -d -m 700 "$ETC"
ENVF="$ETC/porte.env"
touch "$ENVF"; chmod 600 "$ENVF"
garde() { local v; v=$(sed -n "s/^$1=//p" "$ENVF" | tail -1); [ -n "$v" ] && printf %s "$v" || openssl rand -hex 32; }
SESSION_SECRET=$(garde SESSION_SECRET); ORIGIN_SECRET=$(garde ORIGIN_SECRET)
MAIL_KEY=$(garde MAIL_KEY); GESTION_JETON=$(garde GESTION_JETON)
ancien() { sed -n "s/^$1=//p" "$ENVF" | tail -1; }
G_ID=$(ancien GOOGLE_CLIENT_ID); G_SEC=$(ancien GOOGLE_CLIENT_SECRET); H_ID=$(ancien GITHUB_CLIENT_ID); H_SEC=$(ancien GITHUB_CLIENT_SECRET)
[ -z "$GOOGLE" ] || { G_ID="${GOOGLE%%:*}"; G_SEC="${GOOGLE#*:}"; }
[ -z "$GITHUB" ] || { H_ID="${GITHUB%%:*}"; H_SEC="${GITHUB#*:}"; }
NOEUD_MAIL=local; [ "$MAIL" = 1 ] && NOEUD_MAIL=sendmail
umask 077
cat > "$ENVF.tmp" <<EOF
# c54x-noeud : les secrets de la porte (workerd). Tirés sur cette machine ; ne jamais les copier ailleurs.
SESSION_SECRET=$SESSION_SECRET
ORIGIN_SECRET=$ORIGIN_SECRET
MAIL_KEY=$MAIL_KEY
GESTION_JETON=$GESTION_JETON
GOOGLE_CLIENT_ID=$G_ID
GOOGLE_CLIENT_SECRET=$G_SEC
GITHUB_CLIENT_ID=$H_ID
GITHUB_CLIENT_SECRET=$H_SEC
NOEUD_HOTES=$HOTES
NOEUD_MAIL=$NOEUD_MAIL
ALLOWED=
MAIL_FROM=noreply@${DOMAINE:-localhost}
EOF
mv "$ENVF.tmp" "$ENVF"
umask 022
cat > "$ETC/noeud.conf" <<EOF
# c54x-noeud : ce que l'installation a choisi (lu par la commande c54x-noeud)
URL=$URL
IP=$IP
DOMAINE=$DOMAINE
HOTES=$HOTES
ADMIN=$ADMIN
EOF
chmod 600 "$ETC/noeud.conf"
# Apache : le secret partagé avec la porte (X-Web-Gate)
install -m 600 /dev/null /etc/apache2/c54x-noeud-gate.conf
printf 'Define WEB_GATE %s\n' "$ORIGIN_SECRET" > /etc/apache2/c54x-noeud-gate.conf
# osmo-web : la clé des mails d'identifiants (utile avec --mail)
install -d -m 700 /etc/osmo-web
install -m 600 /dev/null /etc/osmo-web/mail.key.tmp; printf '%s\n' "$MAIL_KEY" > /etc/osmo-web/mail.key.tmp; mv /etc/osmo-web/mail.key.tmp /etc/osmo-web/mail.key
# l'administrateur : htpasswd (bcrypt), créé une fois ; le mot de passe n'est montré qu'à la création
HTP=/etc/apache2/c54x-noeud.htpasswd
# (gardé dans $ETC/admin.a-montrer jusqu'à la fin du script : un échec entre-temps ne le perd pas)
ADMIN_PW=""
if [ ! -s "$HTP" ] || ! cut -d: -f1 "$HTP" | grep -qxF "$ADMIN"; then
  ADMIN_PW=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
  install -m 600 /dev/null "$ETC/admin.a-montrer"; printf '%s\n' "$ADMIN_PW" > "$ETC/admin.a-montrer"
  [ -s "$HTP" ] && htpasswd -iB "$HTP" "$ADMIN" <<<"$ADMIN_PW" >/dev/null 2>&1 || htpasswd -ciB "$HTP" "$ADMIN" <<<"$ADMIN_PW" >/dev/null 2>&1
elif [ -s "$ETC/admin.a-montrer" ]; then
  ADMIN_PW=$(cat "$ETC/admin.a-montrer")
fi
chown root:www-data "$HTP"; chmod 640 "$HTP"

# ── 4. la porte : workerd + le code du Worker de c54x.org ───────────────────
dire "la porte : workerd $WORKERD_VER, Worker de c54x.org @ ${WORKER_COMMIT:0:7}"
install -d -m 755 "$PORTE_DIR/bin" "$PORTE_DIR/porte"
if ! "$PORTE_DIR/bin/workerd" --version 2>/dev/null | grep -q "${WORKERD_VER#v1.}" 2>/dev/null; then
  t=$(mktemp -d)
  curl -fsSL --retry 3 "https://github.com/cloudflare/workerd/releases/download/$WORKERD_VER/workerd-linux-64.gz" -o "$t/w.gz"
  echo "$WORKERD_SHA256  $t/w.gz" | sha256sum -c --quiet - || mourir "workerd : somme SHA-256 inattendue"
  gunzip -c "$t/w.gz" > "$t/workerd"; install -m 755 "$t/workerd" "$PORTE_DIR/bin/workerd"; rm -rf "$t"
fi
t=$(mktemp)
if [ -n "$WORKER" ] && [ -f "$WORKER" ]; then cp "$WORKER" "$t"
elif [ -n "$WORKER" ]; then curl -fsSL --retry 3 "$WORKER" -o "$t" || mourir "--worker : $WORKER injoignable"
elif ( [ -n "$ICI" ] && [ -f "$ICI/porte/index.js" ] && cp "$ICI/porte/index.js" "$t" ) || curl -fsSL "$NOEUD_RAW/porte/index.js" -o "$t" 2>/dev/null; then :
elif curl -fsSL "https://raw.githubusercontent.com/bbaranoff/c54x.org-site/$WORKER_COMMIT/worker/src/index.js" -o "$t" 2>/dev/null; then :
elif [ -s "$PORTE_DIR/porte/index.js" ]; then cp "$PORTE_DIR/porte/index.js" "$t"
else
  mourir "le code du Worker de c54x.org (worker/src/index.js) n'est pas joignable : donnez-le avec --worker FICHIER|URL"
fi
if [ "$WORKER_LIBRE" = 0 ]; then
  echo "$WORKER_SHA256  $t" | sha256sum -c --quiet - || mourir "index.js du Worker : somme SHA-256 inattendue (une autre version : --worker-libre)"
fi
install -m 644 "$t" "$PORTE_DIR/porte/index.js"; rm -f "$t"
prendre porte/noeud.js "$PORTE_DIR/porte/noeud.js"
prendre porte/config.capnp "$PORTE_DIR/porte/config.capnp"
prendre outils/c54x-noeud /usr/local/sbin/c54x-noeud; chmod 755 /usr/local/sbin/c54x-noeud
id c54x-porte >/dev/null 2>&1 || useradd --system --home-dir "$VAR" --no-create-home --shell /usr/sbin/nologin c54x-porte
install -d -m 750 -o c54x-porte -g c54x-porte "$VAR" "$VAR/kv"

cat > /etc/systemd/system/c54x-porte.service <<EOF
[Unit]
Description=c54x-noeud : la porte de /web/ (connexion, inscription) - le Worker de c54x.org dans workerd
After=network-online.target
Wants=network-online.target

[Service]
User=c54x-porte
Group=c54x-porte
EnvironmentFile=$ENVF
ExecStart=$PORTE_DIR/bin/workerd serve $PORTE_DIR/porte/config.capnp --experimental
Restart=on-failure
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$VAR/kv

[Install]
WantedBy=multi-user.target
EOF

# ── 5. la console, l'accueil SMS, le banc ───────────────────────────────────
dire "services : osmo-web (console), osmo-bienvenue (accueil SMS), c54x-banc"
HOTE_ARGS=""; IFS=, read -ra HS <<<"$HOTES"; for h in "${HS[@]}"; do HOTE_ARGS="$HOTE_ARGS --hote $h"; done
cat > /etc/systemd/system/osmo-web.service <<EOF
[Unit]
Description=osmo-web : le banc de cette machine dans un navigateur (derriere Apache et la porte, /web/)
After=network-online.target

[Service]
ExecStart=/usr/bin/osmo-web --port 8089 --bind 127.0.0.1$HOTE_ARGS --appli $IP --admin $ADMIN
Environment=HOME=/root
KillMode=process
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/osmo-bienvenue.service <<EOF
[Unit]
Description=osmo-bienvenue - SMS d'accueil et service du reseau (c54x-noeud)
After=network.target osmo-msc.service
Wants=osmo-msc.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 /opt/GSM/osmo-gtk/tools/osmo-bienvenue.py
Restart=on-failure
RestartSec=5
StateDirectory=osmo-bienvenue

[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/c54x-banc.service <<'EOF'
[Unit]
Description=c54x-noeud : le banc (osmo-all, profil de la console : ROM libre, pbx) au démarrage
After=network-online.target osmo-web.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=HOME=/root USER=root TERM=xterm-256color
ExecStart=/bin/sh -c 'exec /usr/bin/osmo-all $(cat /root/.config/osmo-gtk/osmo-all 2>/dev/null || echo --rom-free pbx)'
ExecStop=/usr/bin/osmo-all stop
TimeoutStartSec=300
KillMode=process

[Install]
WantedBy=multi-user.target
EOF

# ── 6. Apache ───────────────────────────────────────────────────────────────
dire "Apache : /web/ -> la porte -> osmo-web"
a2enmod -q proxy proxy_http headers rewrite >/dev/null
cat > /etc/apache2/c54x-noeud-web.inc <<'EOF'
    # c54x-noeud : /web/ (console et API), /app/login, assetlinks -> la porte (workerd, 127.0.0.1:8787)
    RequestHeader unset X-Web-Gate early
    RequestHeader unset X-Auth-Email early
    RequestHeader unset X-Auth-Name early
    RequestHeader unset X-Mail-Key early
    RequestHeader unset X-Noeud-Hote early
    RequestHeader unset X-Noeud-Origine early
    RequestHeader set CF-Connecting-IP "expr=%{REMOTE_ADDR}"
    RequestHeader set X-Forwarded-Proto "expr=%{REQUEST_SCHEME}"
    RedirectMatch 301 ^/web$ /web/
    ProxyPreserveHost On
    ProxyPass /web/ http://127.0.0.1:8787/web/ flushpackets=on timeout=3600 retry=0 upgrade=websocket
    ProxyPassReverse /web/ http://127.0.0.1:8787/web/
    ProxyPass /app/login http://127.0.0.1:8787/app/login retry=0
    ProxyPass /.well-known/assetlinks.json http://127.0.0.1:8787/.well-known/assetlinks.json retry=0
    <Location /web/>
        Header always set Cache-Control "no-store"
    </Location>
EOF
SN="${DOMAINE:-$IP}"; ALIAS=$(echo "$HOTES" | tr , ' ')
cat > /etc/apache2/sites-available/c54x-noeud.conf <<EOF
# c54x-noeud : le nœud ($URL). Écrit par c54x-noeud.sh.
<VirtualHost *:80>
    ServerName $SN
    ServerAlias $ALIAS
    UseCanonicalName Off
    DocumentRoot $WWW
    <Directory $WWW>
        Options FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>
    AddCharset utf-8 .md
    AddType video/mp4 .mp4
    Include /etc/apache2/c54x-noeud-web.inc
    ErrorLog \${APACHE_LOG_DIR}/c54x-noeud-error.log
    CustomLog \${APACHE_LOG_DIR}/c54x-noeud-access.log combined
</VirtualHost>
EOF
cat > /etc/apache2/sites-available/c54x-noeud-interne.conf <<'EOF'
# c54x-noeud : le vhost interne (127.0.0.1:8090), que seule la porte joint ; même garde que c54x.org (X-Web-Gate).
Listen 127.0.0.1:8090
<VirtualHost 127.0.0.1:8090>
    ServerName c54x-noeud-interne
    Include /etc/apache2/c54x-noeud-gate.conf
    # le nom par lequel le visiteur est venu (la porte le donne) : osmo-web le compare à ses --hote et à l'Origin
    RequestHeader set Host "expr=%{HTTP:X-Noeud-Hote}"
    ProxyPreserveHost On
    <Location /web/>
        <RequireAll>
            Require local
            Require expr "%{HTTP:X-Web-Gate} == '${WEB_GATE}'"
        </RequireAll>
        RequestHeader unset X-Web-Gate
        ProxyPass http://127.0.0.1:8089/ flushpackets=on timeout=3600 retry=0 upgrade=websocket
        ProxyPassReverse http://127.0.0.1:8089/
        Header always set Cache-Control "no-store"
        RequestHeader unset Authorization
    </Location>
    # l'administrateur : la porte demande ici si un login et un mot de passe sont ceux du htpasswd
    <Location /web/_admin>
        AuthType Basic
        AuthName "osmo-web"
        AuthUserFile /etc/apache2/c54x-noeud.htpasswd
        <RequireAll>
            Require local
            Require valid-user
            Require expr "%{HTTP:X-Web-Gate} == '${WEB_GATE}'"
        </RequireAll>
        ProxyPass http://127.0.0.1:8089/api/etat
        RequestHeader unset Authorization
    </Location>
    ErrorLog ${APACHE_LOG_DIR}/c54x-noeud-interne-error.log
</VirtualHost>
EOF
a2dissite -q 000-default >/dev/null 2>&1 || true
a2ensite -q c54x-noeud c54x-noeud-interne >/dev/null

# ── 7. la page d'accueil, et les polices de c54x.org (OFL, MIT) pour les pages de la porte ──────
install -d -m 755 "$WWW" "$WWW/fonts"
for f in fonts.css Jersey10-Regular.ttf hack-regular.woff2 hack-bold.woff2 hack-italic.woff2 hack-bolditalic.woff2 OFL-Jersey10.txt LICENSE-Hack.md; do
  [ -s "$WWW/fonts/$f" ] || curl -fsSL --retry 2 -A "c54x-noeud" "https://c54x.org/fonts/$f" -o "$WWW/fonts/$f" 2>/dev/null \
    || { rm -f "$WWW/fonts/$f"; avert "police $f non téléchargée (sans gravité)"; }
done
[ -f "$WWW/c3-nav.js" ] || : > "$WWW/c3-nav.js"
[ -f "$WWW/index.html" ] || cat > "$WWW/index.html" <<EOF
<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>nœud c54x</title><link rel="stylesheet" href="/fonts/fonts.css">
<body style="margin:0;min-height:100vh;display:grid;place-items:center;background:#001300;color:#ebedf0;font:17px/1.5 Hack,monospace">
<main style="width:min(720px,92vw)"><h1 style="font:400 64px/1 'Jersey 10',Hack,monospace;color:#75b44b">nœud c54x</h1>
<p>Un banc GSM émulé (Osmocom, DSP C54x, Calypso), monté comme <a style="color:#75b44b" href="https://c54x.org">c54x.org</a>.</p>
<p><a style="color:#75b44b" href="/web/">la console &rarr;</a> &nbsp; <a style="color:#75b44b" href="/web/_auth/">s'inscrire / se connecter &rarr;</a></p>
<p style="font-size:14px;opacity:.8">Pour le téléphone (appli c54x-tel « Mon nœud », appli Android) : l'adresse de cette page, $URL</p></main>
EOF

# ── 8. TLS ──────────────────────────────────────────────────────────────────
systemctl daemon-reload
apache2ctl configtest >/dev/null 2>&1 || { apache2ctl configtest; mourir "configuration Apache invalide"; }
systemctl enable -q apache2 c54x-porte osmo-web osmo-bienvenue
systemctl restart apache2
if [ "$TLS" = 1 ]; then
  dire "certificat Let's Encrypt pour $DOMAINE"
  apt-get install -y -q certbot python3-certbot-apache >/dev/null
  a2enmod -q ssl >/dev/null
  if [ -n "$EMAIL_TLS" ]; then M=(-m "$EMAIL_TLS"); else M=(--register-unsafely-without-email); fi
  certbot --apache -n --agree-tos "${M[@]}" -d "$DOMAINE" --redirect || avert "certbot a échoué : le nœud reste en http (le DNS de $DOMAINE pointe-t-il ici ?)"
fi

# ── 9. pare-feu : pas de SIP, ni de VTY, vers l'extérieur ───────────────────
if [ "$PAREFEU" = 1 ]; then
  dire "pare-feu (ufw) : ssh, http, https ; appli du téléphone (8080, 8081) pour le réseau local"
  for p in $(ss -Hltnp 2>/dev/null | awk '/sshd/ {n=split($4,a,":"); print a[n]}' | sort -u) 22; do ufw allow "$p/tcp" >/dev/null; done
  ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null
  for r in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do ufw allow from "$r" to any port 8080,8081 proto tcp >/dev/null; done
  ufw default deny incoming >/dev/null; ufw default allow outgoing >/dev/null
  ufw --force enable >/dev/null || avert "ufw n'a pas pu être activé (conteneur ?) : SIP (5060) et les VTY restent à fermer à la main"
fi

# ── 10. démarrage et vérifications ──────────────────────────────────────────
dire "démarrage"
systemctl reset-failed >/dev/null 2>&1 || true
systemctl restart osmo-stp osmo-hlr osmo-mgw osmo-msc || avert "réseau Osmocom : un service ne démarre pas (journalctl -u osmo-hlr ...)"
systemctl restart c54x-porte osmo-web
systemctl restart osmo-bienvenue || avert "osmo-bienvenue ne démarre pas (journalctl -u osmo-bienvenue)"
if [ "$RADIO" = 1 ]; then
  systemctl enable -q c54x-banc
  systemctl restart c54x-banc || avert "le banc n'a pas démarré (journalctl -u c54x-banc ; la console peut le relancer)"
else
  systemctl disable -q c54x-banc 2>/dev/null || true
fi
ok=0
for i in $(seq 1 30); do
  c=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $IP" "http://127.0.0.1/web/_auth/api/config" || true)
  [ "$c" = 200 ] && { ok=1; break; }; sleep 1
done
[ "$ok" = 1 ] || avert "la porte ne répond pas encore derrière Apache (journalctl -u c54x-porte)"
c=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $IP" http://127.0.0.1:8090/web/ || true)
[ "$c" = 403 ] || avert "le vhost interne devrait refuser sans X-Web-Gate (reçu $c)"

cat <<EOF

────────────────────────────────────────────────────────────────────────────
 NŒUD c54x PRÊT
   console          : $URL/web/
   inscription      : $URL/web/_auth/   ($( [ "$NOEUD_MAIL" = local ] && echo "sans mail : le mot de passe s'affiche à l'écran" || echo "identifiants par mail (sendmail de la machine)"))
   téléphone        : Pi (appli c54x-tel, « Mon nœud ») : $URL
                      Android (appli Network Monitor) : $URL   (réseau local : http://$IP)
   administrateur   : $ADMIN   (formulaire « sign in » de $URL/web/_auth/)
EOF
if [ -n "$ADMIN_PW" ]; then
  echo "   mot de passe     : $ADMIN_PW"
  rm -f "$ETC/admin.a-montrer"
  echo "                      affiché UNE SEULE FOIS ; un autre : sudo c54x-noeud admin-mdp"
else
  echo "   mot de passe     : inchangé (un autre : sudo c54x-noeud admin-mdp)"
fi
cat <<EOF
   comptes          : sudo c54x-noeud comptes | mdp ADRESSE | etat
   radio            : $( [ "$RADIO" = 1 ] && echo "le banc démarre avec la machine (c54x-banc) ; console : Vue d'ensemble" || echo "pas de démarrage automatique (--sans-radio)")
────────────────────────────────────────────────────────────────────────────
EOF
