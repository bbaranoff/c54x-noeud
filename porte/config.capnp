# workerd : la porte de c54x.org (connexion, inscription) sur ce nœud. Écrit par c54x-noeud.sh dans
# /opt/c54x-noeud/porte ; les secrets viennent de l'environnement (/etc/c54x-noeud/porte.env, mode 600).
using Workerd = import "/workerd/workerd.capnp";

const config :Workerd.Config = (
  services = [
    (name = "porte", worker = .porte),
    # Google, GitHub : Internet public seulement
    (name = "internet", network = (allow = ["public"], tlsOptions = (trustBrowserCas = true))),
    # le vhost interne d'Apache (127.0.0.1:8090), vers osmo-web
    (name = "origine", network = (allow = ["local"])),
    (name = "disque", disk = (path = "/var/lib/c54x-noeud/kv", writable = true)),
  ],
  sockets = [
    (name = "http", address = "127.0.0.1:8787", http = (), service = "porte"),
    (name = "gestion", address = "127.0.0.1:8788", http = (), service = (name = "porte", entrypoint = "Gestion")),
  ],
);

const porte :Workerd.Worker = (
  modules = [
    (name = "noeud.js", esModule = embed "noeud.js"),
    (name = "index.js", esModule = embed "index.js"),
  ],
  compatibilityDate = "2026-12-01",
  compatibilityFlags = ["nodejs_als"],
  globalOutbound = "internet",
  durableObjectNamespaces = [ (className = "Kv", uniqueKey = "c54x-noeud-kv", enableSql = true) ],
  durableObjectStorage = (localDisk = "disque"),
  bindings = [
    (name = "USERS_DO", durableObjectNamespace = "Kv"),
    (name = "ORIGINE", service = "origine"),
    (name = "SESSION_SECRET", fromEnvironment = "SESSION_SECRET"),
    (name = "ORIGIN_SECRET", fromEnvironment = "ORIGIN_SECRET"),
    (name = "MAIL_KEY", fromEnvironment = "MAIL_KEY"),
    (name = "GESTION_JETON", fromEnvironment = "GESTION_JETON"),
    (name = "GOOGLE_CLIENT_ID", fromEnvironment = "GOOGLE_CLIENT_ID"),
    (name = "GOOGLE_CLIENT_SECRET", fromEnvironment = "GOOGLE_CLIENT_SECRET"),
    (name = "GITHUB_CLIENT_ID", fromEnvironment = "GITHUB_CLIENT_ID"),
    (name = "GITHUB_CLIENT_SECRET", fromEnvironment = "GITHUB_CLIENT_SECRET"),
    (name = "NOEUD_HOTES", fromEnvironment = "NOEUD_HOTES"),
    (name = "NOEUD_MAIL", fromEnvironment = "NOEUD_MAIL"),
    (name = "ALLOWED", fromEnvironment = "ALLOWED"),
    (name = "MAIL_ON", text = "1"),
    (name = "MAIL_FROM", fromEnvironment = "MAIL_FROM"),
  ],
);
