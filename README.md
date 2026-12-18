# c54x-noeud

**Un nœud c54x comme [c54x.org](https://c54x.org), monté sur une Ubuntu 24.04 neuve, en une commande.**
Le banc GSM émulé (Osmocom, DSP C54x émulé, ARM Calypso dans QEMU), la console web, l'inscription et la
connexion, les mobiles des visiteurs, les SMS et l'accueil SMS. Tout vient du dépôt apt du projet : rien n'est
compilé, à un correctif provisoire près (voir « Ce qui est installé »). Cloudflare n'est pas utilisé.

```sh
curl -fsSL https://raw.githubusercontent.com/bbaranoff/c54x-noeud/main/c54x-noeud.sh | sudo bash -s --
```

avec des options, par exemple :

```sh
# sur un réseau local : le nœud est servi en http sur l'adresse IP de la machine
curl -fsSL https://raw.githubusercontent.com/bbaranoff/c54x-noeud/main/c54x-noeud.sh | sudo bash -s -- --admin moi

# un nœud public, avec un nom et un certificat Let's Encrypt
curl -fsSL https://raw.githubusercontent.com/bbaranoff/c54x-noeud/main/c54x-noeud.sh | sudo bash -s -- --domaine noeud.exemple.org --tls --email-tls moi@exemple.org
```

À la fin, le script affiche :

- l'adresse de la console (`http://IP/web/` ou `https://NOM/web/`) ;
- l'adresse à saisir dans le téléphone : Raspberry Pi, appli **c54x-tel**, « Mon nœud » ; Android, appli
  Network Monitor ;
- le login de l'administrateur et son **mot de passe, affiché une seule fois** (tiré sur la machine).

Il faut une machine **amd64** (le dépôt apt du banc n'a que amd64) sous **Ubuntu 24.04**, en root, avec
systemd. Il faut compter 8 cœurs pour le banc et trois mobiles de visiteurs (c'est ce qu'a c54x.org).

## Options

| option | effet |
|---|---|
| `--domaine NOM` | le nom public du nœud. Sans cette option, le nœud est servi sur son adresse IP, en http |
| `--tls` | un certificat Let's Encrypt pour `--domaine` (certbot). `--email-tls ADRESSE` : l'adresse donnée à Let's Encrypt |
| `--admin LOGIN` | l'administrateur de la console, `admin` par défaut |
| `--sans-radio` | le banc ne démarre pas avec la machine, et le firmware n'est pas téléchargé : il reste la console, la porte et les comptes |
| `--complet` | `osmo-all` (GNU Radio, gr-gsm) au lieu de `osmo-dsp` |
| `--worker FICHIER\|URL` | le code du Worker de c54x.org (`worker/src/index.js`), s'il n'est ni dans ce dépôt (`porte/index.js`) ni joignable dans c54x.org-site ; sa somme SHA-256 est vérifiée (`--worker-libre` pour une autre version) |
| `--sans-pare-feu` | ne touche pas au pare-feu |
| `--google ID:SECRET` | connexion Google, avec **votre** client OAuth (redirection : `<url>/web/_auth/callback`) |
| `--github ID:SECRET` | connexion GitHub, avec **votre** OAuth App (redirection : `<url>/web/_auth/gh-callback`) |
| `--mail` | les identifiants d'une inscription partent par le `sendmail` de la machine, que vous configurez vous-même. Sans cette option, ils s'affichent à l'écran |

Vous pouvez relancer le script, par exemple pour ajouter `--google` : les secrets, les comptes et le mot de
passe de l'administrateur ne changent pas.

## Ce qui est installé

| partie | comment |
|---|---|
| le banc | le dépôt apt `https://c54x.org/git/api/packages/c54x/debian` (`noble main`), puis `osmo-banc-repo` (le dépôt d'Osmocom), puis `osmo-dsp`, `osmo-gtk`, `gsup-smsc-proto`, les services Osmocom et Asterisk. Les configurations sont générées par `install_configs`, avec **A5/1** et l'**authentification exigée** (MSC et BSC). Les fichiers sont ajoutés à `/etc/osmocom/.proteges`. Le firmware layer 1 vient de `qosmocon --dl-l1-web`. Le DSP utilise la ROM libre (`--rom-free`), si bien que la ROM TI n'est pas nécessaire |
| le démarrage du banc | `c54x-banc.service` lance `osmo-all` avec le profil de la console (`/root/.config/osmo-gtk/osmo-all`, `--rom-free pbx` par défaut). L'administrateur peut aussi l'arrêter ou le relancer depuis la console |
| le plan d'adresses | celui de c54x.org pour un nœud seul : l'opérateur en `127.0.0.2`, GSMTAP en `127.0.0.1` (les gabarits rendent `192.168.2.10`, l'adresse du réseau Docker de l'ISO, et GGSN et SGSN refuseraient de démarrer) ; le journal du MSC en `info` pour `rr`, `msc`, `vlr` (l'accueil SMS en a besoin) |
| les SMS | `proto-smsc-daemon` et le relais SMS du paquet operator, démarrés par `osmo-all` (`smsc-start.sh` et `sms_notify.py` sont posés dans `/etc/osmocom`). La route des numéros des visiteurs (`19…`) est ajoutée à `sms-routing.conf`. L'accueil SMS est assuré par `osmo-bienvenue.service`. **Correctif** : le paquet `gsup-smsc-proto` publié est lié à deux `libosmocore` (celle d'Ubuntu et celle d'Osmocom) et `proto-smsc-daemon` s'arrête au démarrage (`Assert failed osmo_fsm_register(&iuup_fsm)`). Tant que le paquet n'est pas refait, le script reconstruit ce seul démon (4 fichiers C, sources du paquet dans osmo-ppa) contre les bibliothèques d'Osmocom, dans `/usr/local/bin` |
| la console | `osmo-web.service` (`127.0.0.1:8089`, `--admin LOGIN`, `--appli IP` pour l'appli du téléphone), avec les mobiles des visiteurs (instances 4 à 6, 30 minutes chacun, 4 téléphones à la fois au plus) |
| la porte | `c54x-porte.service` : **workerd** (le moteur open source des Workers de Cloudflare, version et SHA-256 épinglés) exécute **le code du Worker de c54x.org lui-même**, `worker/src/index.js` du dépôt c54x.org-site, au commit et à la somme SHA-256 épinglés (voir « Le code du Worker »). `porte/noeud.js` l'adapte au nœud |
| Apache | `/web/`, `/app/login` → la porte (`127.0.0.1:8787`) → le vhost interne (`127.0.0.1:8090`, garde `X-Web-Gate`) → osmo-web. Une page d'accueil, et les polices de c54x.org (OFL, MIT) pour les pages de la porte |
| le pare-feu | ufw : ssh, 80 et 443 ouverts ; 8080 et 8081 (l'appli du téléphone) ouverts au réseau local seulement. Tout le reste est fermé, dont **SIP** (5060) et les VTY |

## La connexion sans Cloudflare

Sur c54x.org, la connexion est assurée par un Worker Cloudflare qui se place devant `/web/`. Ici, c'est **le
même fichier** qui tourne, dans `workerd`, derrière Apache. `porte/noeud.js` l'importe sans le modifier et
l'adapte au nœud :

- **le magasin des comptes** (le KV `USERS` du Worker) est un Durable Object SQLite, enregistré sur le disque
  du nœud (`/var/lib/c54x-noeud/kv`) ;
- **l'origine** : ce que le Worker demande à `https://c54x.org` (l'inscription dans le HLR, l'arrêt d'un
  mobile, la vérification de l'administrateur) part vers le vhost interne d'Apache. Les appels à Google et à
  GitHub, eux, sortent sur Internet ;
- **les réponses** : les cookies, les liens et les redirections qui portent le nom c54x.org reçoivent le nom
  du nœud. L'attribut `Secure` est retiré quand le nœud est servi en http, sur un réseau local. Les boutons
  Google disparaissent quand aucun client OAuth n'est configuré ;
- **l'inscription sans mail** (par défaut) : le mot de passe que le Worker « envoie par mail » s'affiche à
  l'écran, mais **pour un compte nouveau seulement**. Si le compte existe déjà, c'est l'administrateur du
  nœud qui en tire un nouveau. Sur ce type de nœud, l'adresse saisie sert d'identifiant : elle n'est pas
  vérifiée.

L'inscription d'un compte lui attribue un numéro (`190001`, `190002`…) et un IMSI dans le HLR, ainsi qu'un
mobile qu'il peut lancer, exactement comme sur c54x.org. L'administrateur se connecte avec son login et son
mot de passe dans le formulaire « sign in » : Apache les vérifie dans `/etc/apache2/c54x-noeud.htpasswd`.

### Le code du Worker

Le script prend `worker/src/index.js` (c54x.org-site, commit `44fbdb6`, SHA-256 `d7121d08…`) dans cet ordre :

1. `--worker FICHIER|URL` ;
2. `porte/index.js` de ce dépôt ;
3. `worker/src/index.js` de c54x.org-site au commit épinglé, sur GitHub ;
4. celui qu'une installation précédente a déjà posé.

Dans tous les cas, sa somme SHA-256 est vérifiée. Le dépôt c54x.org-site est privé pour l'instant : tant
que ce fichier n'est pas publié, il faut le fournir avec `--worker`.

### Les secrets

Tous sont tirés sur la machine au premier lancement. Ils ne sont jamais dans git et ne sont jamais ceux de
c54x.org :

| fichier | contenu |
|---|---|
| `/etc/c54x-noeud/porte.env` (600) | `SESSION_SECRET`, `ORIGIN_SECRET` (le `X-Web-Gate`), `MAIL_KEY`, le jeton de gestion, les identifiants OAuth éventuels |
| `/etc/apache2/c54x-noeud-gate.conf` (600) | `WEB_GATE` (le même que `ORIGIN_SECRET`) |
| `/etc/apache2/c54x-noeud.htpasswd` (640, root:www-data) | l'administrateur (bcrypt) |
| `/etc/osmo-web/mail.key` (600) | la clé des mails d'identifiants (`--mail`) |

## Administration

```sh
sudo c54x-noeud etat                # services, adresses, nombre de comptes
sudo c54x-noeud comptes             # les comptes
sudo c54x-noeud mdp alice@exemple   # un nouveau mot de passe (crée le compte s'il n'existe pas)
sudo c54x-noeud supprimer alice@exemple
sudo c54x-noeud admin-mdp           # un nouveau mot de passe pour l'administrateur
journalctl -u c54x-porte -u osmo-web -u c54x-banc -u osmo-bienvenue
```

## Limites

- Seul amd64 est pris en charge, faute de paquets arm64 dans le dépôt du banc.
- Le relais SMS est celui du paquet `osmo-banc-operator`. c54x.org utilise une version plus récente, qui
  retente les SMS MT. Il n'y a pas de maillage SMS entre nœuds.
- Les textes de l'accueil SMS et du mail d'identifiants (`--mail`) parlent de c54x.org.
- Les QR codes de l'appli Android (App Links) ne sont vérifiés que pour c54x.org : sur un nœud, il faut
  saisir l'adresse du nœud dans l'appli.
- Il n'y a ni `m.` (console mobile séparée) ni Gitea, ni Anubis.

## Licence

GPL-3.0-or-later (voir `LICENSE`), comme le reste du banc.
