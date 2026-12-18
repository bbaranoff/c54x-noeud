// noeud.js - LA PORTE DE c54x.org, SUR UN NŒUD À SOI, SANS CLOUDFLARE.
//
// Le code de la connexion est celui du Worker de c54x.org, tel quel (index.js, pris dans le dépôt
// public bbaranoff/c54x.org-site, worker/src/index.js, à un commit épinglé). Il tourne ici dans workerd,
// le moteur open source des Workers, derrière Apache. Ce module ne fait que l'adapter au nœud :
//   - le magasin des comptes (KV « USERS ») : un Durable Object SQLite sur le disque du nœud (classe Kv) ;
//   - l'origine : ce que le Worker demande à https://c54x.org (son serveur) va au vhost interne d'Apache
//     (127.0.0.1:8090, qui mène à osmo-web), le reste (Google, GitHub) sort sur Internet ;
//   - les réponses du Worker : le domaine c54x.org de ses cookies et de ses liens devient celui du nœud
//     (et « Secure » tombe quand le nœud est servi en http, sur un réseau local) ;
//   - l'inscription sans mail (par défaut) : le mot de passe que le Worker « envoie par mail » est montré
//     à l'écran, pour un compte NOUVEAU seulement (un compte existant : l'administrateur du nœud le refait,
//     `sudo c54x-noeud mdp ADRESSE`). Avec --mail à l'installation, il part par le sendmail de la machine.
// Une seconde entrée (« gestion », 127.0.0.1:8788, jeton de /etc/c54x-noeud) sert la commande c54x-noeud.
import { DurableObject, WorkerEntrypoint } from "cloudflare:workers";
import { AsyncLocalStorage } from "node:async_hooks";
import worker from "./index.js";

const C54X = "https://c54x.org", MOBILE = "https://m.c54x.org";
const INTERNE = "http://127.0.0.1:8090";
const MARQUE = "X-Noeud-Origine";          // posé sur les réponses d'osmo-web : elles passent telles quelles

// ── le KV des comptes : un Durable Object, une table SQLite ─────────────────────────────────────────
export class Kv extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL, exp INTEGER)");
  }
  get(k) {
    const r = this.sql.exec("SELECT v, exp FROM kv WHERE k = ?", k).toArray()[0];
    if (!r) return null;
    if (r.exp && r.exp < Date.now()) { this.sql.exec("DELETE FROM kv WHERE k = ?", k); return null; }
    return r.v;
  }
  put(k, v, ttl) {
    this.sql.exec("INSERT OR REPLACE INTO kv (k, v, exp) VALUES (?, ?, ?)", k, String(v), ttl ? Date.now() + ttl * 1000 : null);
    if (Math.random() < 0.02) this.sql.exec("DELETE FROM kv WHERE exp IS NOT NULL AND exp < ?", Date.now());
  }
  delete(k) { this.sql.exec("DELETE FROM kv WHERE k = ?", k); }
  list(prefix, after, limit) {
    return this.sql.exec("SELECT k FROM kv WHERE k >= ? AND k < ? AND k > ? AND (exp IS NULL OR exp >= ?) ORDER BY k LIMIT ?",
      prefix, prefix + "￿", after || "", Date.now(), limit).toArray().map(r => r.k);
  }
}

// l'interface du KV de Cloudflare que le Worker utilise : get(k[, "json"]), put(k, v[, {expirationTtl}]), delete, list
function kvDe(ns) {
  const o = () => ns.get(ns.idFromName("users"));
  return {
    async get(k, t) {
      const v = await o().get(k);
      if (v === null || v === undefined) return null;
      return (t === "json" || (t && t.type === "json")) ? JSON.parse(v) : v;
    },
    async put(k, v, opt) { await o().put(k, String(v), (opt && opt.expirationTtl) || 0); },
    async delete(k) { await o().delete(k); },
    async list(opt = {}) {
      const n = 1000, keys = await o().list(opt.prefix || "", opt.cursor || "", n);
      return { keys: keys.map(name => ({ name })), list_complete: keys.length < n, cursor: keys.length ? keys[keys.length - 1] : "" };
    },
  };
}

// ── ce que le Worker va chercher : son origine (c54x.org) devient le vhost interne du nœud ──────────
const vraiFetch = globalThis.fetch.bind(globalThis);
const ALS = new AsyncLocalStorage();     // { env, O, hote, kv } de la requête en cours (le nom par lequel on est venu)

async function boite(rq, ICI) {
  // « le mail » des identifiants : gardé 5 minutes pour la page qui suit (inscription locale, sans mail)
  let d = {};
  try { d = await rq.json(); } catch (e) {}
  const to = String(d.to || "").trim().toLowerCase(), pw = String(d.password || "");
  if (!to || !/^[a-z0-9]{8,40}$/.test(pw)) return new Response('{"erreur":"invalide"}', { status: 400 });
  await ICI.kv.put("m:" + to, pw, { expirationTtl: 300 });
  return new Response('{"ok":true}', { headers: { "Content-Type": "application/json" } });
}

globalThis.fetch = async function (input, init) {
  const rq = new Request(input, init);
  const u = new URL(rq.url);
  const ICI = ALS.getStore();
  if (!ICI || (u.origin !== C54X && u.origin !== ICI.O)) return vraiFetch(rq);
  if (u.pathname === "/web/api/mail-identifiants" && ICI.env.NOEUD_MAIL !== "sendmail") return boite(rq, ICI);
  const h = new Headers(rq.headers);
  h.set("X-Noeud-Hote", ICI.hote);                       // Apache (vhost interne) en fait le Host vu par osmo-web
  h.set("X-Forwarded-Proto", ICI.O.split(":")[0]);
  if (h.get("Origin") === C54X || h.get("Origin") === MOBILE) h.set("Origin", ICI.O);
  const r = await ICI.env.ORIGINE.fetch(new Request(INTERNE + u.pathname + u.search,
    { method: rq.method, headers: h, body: rq.body, redirect: "manual" }));
  if (r.webSocket || r.status === 101) return r;
  const o = new Response(r.body, r);
  o.headers.set(MARQUE, "1");
  return o;
};

// ── les réponses du Worker lui-même : cookies, liens et redirections vers le nœud ───────────────────
const vers = (s, O) => s.split(MOBILE).join(O).split(C54X).join(O);
function cookie(c, https) {
  c = c.replace(/;\s*Domain=c54x\.org/i, "");
  return https ? c : c.replace(/;\s*Secure/i, "");
}
async function adapter(r, O, extra) {
  if (r.webSocket || r.status === 101) return r;
  const h = new Headers(r.headers);
  if (h.get(MARQUE)) { h.delete(MARQUE); return new Response(r.body, { status: r.status, statusText: r.statusText, headers: h }); }
  const https = O.startsWith("https:");
  const cs = r.headers.getSetCookie();
  h.delete("Set-Cookie");
  for (const c of cs) h.append("Set-Cookie", cookie(c, https));
  if (h.get("Location")) h.set("Location", vers(h.get("Location"), O));
  const ct = h.get("Content-Type") || "";
  let body = r.body;
  if (/^(text\/html|application\/json)/.test(ct) && r.body) {
    let t = nettoyer(vers(await r.text(), O));
    if (extra) t = extra(t);
    body = t; h.delete("Content-Length");
  }
  return new Response(body, { status: r.status, statusText: r.statusText, headers: h });
}

// ce qui, dans les pages du Worker, ne vaut que pour c54x.org
function nettoyer(t) {
  const { env } = ALS.getStore();
  if (!env.GOOGLE_CLIENT_ID || !env.GOOGLE_CLIENT_SECRET) {        // pas de client OAuth Google sur ce nœud
    t = t.replace(/<a class="t[^"]*" href="\/web\/_auth\/google">[\s\S]*?<\/a>/g, "").replace('"google":true', '"google":false');
  }
  return t.replace(" The site is served through Cloudflare, which counts visits on its side, without any cookie.", "");
}

const esc = s => String(s).replace(/[&<>"']/g, c => "&#" + c.charCodeAt(0) + ";");
function page(titre, corps, status = 200) {
  return new Response(`<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>${esc(titre)}</title><link rel="stylesheet" href="/fonts/fonts.css">
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#001300;color:#ebedf0;font:17px/1.5 Hack,monospace}
main{width:min(720px,92vw)}h1{font:400 56px/1 "Jersey 10",Hack,monospace;color:#75b44b}a{color:#75b44b}section{border:2px solid #75b44b;padding:22px}</style>
<main><h1>${esc(titre)}</h1><section>${corps}</section></main></html>`, { status, headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
}

async function porte(req, env, ctx) {
  const hotes = String(env.NOEUD_HOTES || "").toLowerCase().split(",").map(s => s.trim()).filter(Boolean);
  const hote = (req.headers.get("Host") || "").toLowerCase();
  if (!hotes.includes(hote)) return new Response("c54x-noeud : nom inconnu (" + hote + ")\n", { status: 421 });
  const https = req.headers.get("X-Forwarded-Proto") === "https";
  const O = (https ? "https://" : "http://") + hote;
  const { kv, env: env2 } = ALS.getStore();
  const u = new URL(req.url);
  const h = new Headers(req.headers);
  for (const k of ["X-Web-Gate", "X-Auth-Email", "X-Auth-Name", "X-Mail-Key", MARQUE, "X-Noeud-Hote"]) h.delete(k);
  // pas de m.c54x.org ici : la console d'un téléphone est la même console (le Worker y renverrait les mobiles)
  h.set("Cookie", (h.get("Cookie") ? h.get("Cookie") + "; " : "") + "g_desk=1");
  const r2 = new Request(O + u.pathname + u.search, { method: req.method, headers: h, body: req.body, redirect: "manual" });

  // L'INSCRIPTION SANS MAIL (par défaut) : un compte nouveau voit son mot de passe à l'écran
  const A = "/web/_auth/", api = u.pathname === A + "api/signup";
  if (env.NOEUD_MAIL !== "sendmail" && req.method === "POST" && (api || u.pathname === A + "mail")) {
    let email = "";
    try {
      const c = r2.clone();
      email = api ? String((await c.json()).email || "") : String((await c.formData()).get("email") || "");
    } catch (e) {}
    email = email.trim().toLowerCase();
    const rec = email ? await kv.get("u:" + email, "json") : null;
    if (rec && !rec.pending) {
      const msg = "Ce compte existe déjà sur ce nœud. Mot de passe perdu : l'administrateur du nœud en tire un nouveau (sudo c54x-noeud mdp " + email + ").";
      if (api) return new Response(JSON.stringify({ ok: false, error: msg }), { status: 409, headers: { "Content-Type": "application/json" } });
      return page("compte existant", `<p>${esc(msg)}</p><p><a href="${A}">&larr; se connecter</a></p>`, 409);
    }
    const r = await worker.fetch(r2, env2, ctx);
    const pw = r.status === 200 && email ? await kv.get("m:" + email) : null;
    if (pw) await kv.delete("m:" + email);
    return adapter(r, O, !pw ? null : t => {
      if (api) { try { const o = JSON.parse(t); o.password = pw; o.local = true; return JSON.stringify(o); } catch (e) { return t; } }
      return t.replace("<h1>check your mail</h1>", "<h1>inscrit</h1>").replace(/<p class="k">Your login and password were sent to[\s\S]*?<\/p>/,
        `<p class="k">Inscription sur ce nœud (sans mail) : note bien ton identifiant et ton mot de passe, ils ne seront plus montrés.</p>
<dl><dt>identifiant</dt><dd class="pw">${esc(email)}</dd><dt>mot de passe</dt><dd class="pw">${esc(pw)}</dd></dl>`);
    });
  }
  return adapter(await worker.fetch(r2, env2, ctx), O);
}

export default {
  fetch(req, env, ctx) {
    const hote = (req.headers.get("Host") || "").toLowerCase(), https = req.headers.get("X-Forwarded-Proto") === "https";
    const kv = kvDe(env.USERS_DO);
    return ALS.run({ env: { ...env, USERS: kv }, O: (https ? "https://" : "http://") + hote, hote, kv }, () => porte(req, env, ctx));
  },
};

// ── la gestion (127.0.0.1:8788, pour la commande c54x-noeud) : le KV, derrière un jeton ────────────
export class Gestion extends WorkerEntrypoint {
  async fetch(req) {
    const env = this.env, u = new URL(req.url);
    const t = req.headers.get("Authorization") || "";
    if (!env.GESTION_JETON || t !== "Bearer " + env.GESTION_JETON) return new Response("refusé\n", { status: 403 });
    const kv = kvDe(env.USERS_DO);
    if (u.pathname === "/kv" && req.method === "GET") {
      const p = u.searchParams.get("prefix") || "";
      let out = [], cur = "", l;
      do { l = await kv.list({ prefix: p, cursor: cur }); out = out.concat(l.keys.map(k => k.name)); cur = l.cursor; } while (!l.list_complete);
      return Response.json(out);
    }
    const m = u.pathname.match(/^\/kv\/(.+)$/);
    if (!m) return new Response("?\n", { status: 404 });
    const k = decodeURIComponent(m[1]);
    if (req.method === "GET") { const v = await kv.get(k); return v === null ? new Response("", { status: 404 }) : new Response(v); }
    if (req.method === "PUT") { await kv.put(k, await req.text()); return new Response("ok\n"); }
    if (req.method === "DELETE") { await kv.delete(k); return new Response("ok\n"); }
    return new Response("?\n", { status: 405 });
  }
}
