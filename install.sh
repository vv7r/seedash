#!/usr/bin/env bash
# install.sh — Installation automatique de SeeDash sur Ultra.cc
set -euo pipefail

# ─── Couleurs ────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

ok()   { echo -e "${GREEN}✓${NC}  $*"; }
warn() { echo -e "${YELLOW}⚠${NC}  $*"; }
err()  { echo -e "${RED}✗${NC}  $*" >&2; exit 1; }
info() { echo -e "${CYAN}→${NC}  $*"; }
ask()  { echo -e "${BOLD}?${NC}  $*"; }
sep()  { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo ""
echo -e "${CYAN}${BOLD}╔════════════════════════════════════════╗${NC}"
echo -e "${CYAN}${BOLD}║   SeeDash — Installation automatique   ║${NC}"
echo -e "${CYAN}${BOLD}╚════════════════════════════════════════╝${NC}"
echo ""

# ─── 1. Prérequis ────────────────────────────────────────────────────────────
sep "Vérification des prérequis"
if ! command -v node >/dev/null 2>&1; then
  info "Node.js introuvable — installation via le script Ultra.cc..."
  echo "1" | bash <(wget -qO- https://scripts.ultra.cc/util-v2/LanguageInstaller/Node-Installer/main.sh) \
    || err "Échec de l'installation de Node.js"
  # Charge NVM dans la session courante sans reconnexion SSH
  export NVM_DIR="$HOME/.nvm"
  [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
  command -v node >/dev/null 2>&1 || err "node toujours introuvable après installation — reconnectez-vous en SSH et relancez"
  ok "Node.js installé : $(node -v)"
fi
command -v npm  >/dev/null 2>&1 || err "npm introuvable"
command -v curl >/dev/null 2>&1 || err "curl introuvable"
if ! command -v pm2 >/dev/null 2>&1; then
  info "PM2 introuvable — installation..."
  npm install -g pm2 --silent || err "Échec installation PM2"
  ok "PM2 installé"
fi
ok "Node $(node -v), npm $(npm -v), pm2 $(pm2 -v 2>/dev/null | head -1)"

# ─── 2. Dépendances npm ──────────────────────────────────────────────────────
sep "Installation des dépendances"
npm install --omit=dev --silent
ok "Dépendances installées"

# ─── 3. Port ─────────────────────────────────────────────────────────────────
sep "Configuration du port"
FREE_PORT=""
port_is_free() { node -e "const n=require('net').createServer().listen(+process.argv[1],()=>n.close());process.exit(0)" "$1" 2>/dev/null; }
if command -v app-ports >/dev/null 2>&1; then
  while IFS= read -r candidate; do
    [[ "$candidate" =~ ^[0-9]{4,5}$ ]] || continue
    if port_is_free "$candidate"; then
      FREE_PORT="$candidate"
      info "Port détecté automatiquement : $FREE_PORT"
      break
    else
      info "Port $candidate déjà utilisé — essai suivant..."
    fi
  done < <(app-ports free 2>/dev/null | grep -oE '[0-9]{4,5}')
fi
if [ -z "$FREE_PORT" ]; then
  ask "Port à utiliser (consultez : app-ports free) :"
  read -r FREE_PORT
  port_is_free "$FREE_PORT" || warn "Port $FREE_PORT semble déjà utilisé — continuez à vos risques"
fi
[[ "$FREE_PORT" =~ ^[0-9]+$ ]] || err "Port invalide : $FREE_PORT"
ok "Port : $FREE_PORT"

# ─── 4. Base URL ─────────────────────────────────────────────────────────────
ask "Base URL [/seedash] :"
read -r BASEURL
BASEURL="${BASEURL:-/seedash}"
ok "Base URL : $BASEURL"

# ─── 5. config.json ──────────────────────────────────────────────────────────
sep "Mise à jour de config.json"
PORT="$FREE_PORT" BURL="$BASEURL" node -e "
  const fs  = require('fs');
  const cfg = JSON.parse(fs.readFileSync('config.json', 'utf8'));
  cfg.port    = parseInt(process.env.PORT);
  cfg.baseurl = process.env.BURL;
  fs.writeFileSync('config.json', JSON.stringify(cfg, null, 2));
"
ok "config.json mis à jour (port=$FREE_PORT, baseurl=$BASEURL)"

# ─── 6. Démarrage PM2 ────────────────────────────────────────────────────────
sep "Démarrage via PM2"
pm2 delete seedash 2>/dev/null || true
pm2 start server.js --name seedash
pm2 save --force
ok "SeeDash démarré"

# ─── 7. Attente du serveur ───────────────────────────────────────────────────
BASE="http://127.0.0.1:${FREE_PORT}${BASEURL}"
info "Attente du serveur ($BASE)..."
for i in $(seq 1 20); do
  STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/setup/status" 2>/dev/null || true)
  if [ "$STATUS" = "200" ]; then
    ok "Serveur prêt (${i}s)"
    break
  fi
  if [ "$i" = "20" ]; then
    err "Serveur non accessible après 20s — vérifiez : pm2 logs seedash"
  fi
  sleep 1
done

# ─── 8. Détection des connexions ─────────────────────────────────────────────
sep "Détection des connexions"

# ── Ultra.cc : installation du script Ultra API si absent ────────────────────
UC_DB="$HOME/scripts/Ultra-API/auth_tokens.db"
UC_DIR="$HOME/scripts/Ultra-API"
if [ ! -f "$UC_DB" ]; then
  info "Installation du script Ultra API..."
  echo "1" | bash <(wget -qO- https://scripts.ultra.cc/util-v2/Ultra-API/main.sh)
  ok "Script Ultra API installé"
fi
# Confier le service Ultra API à PM2 plutôt qu'à un screen : un screen ne
# redémarre pas le process après un crash ni après un reboot, ce qui laisse le
# service à l'arrêt sans que rien ne le signale.
if [ -f "$UC_DB" ] && ! pm2 describe ultra-api >/dev/null 2>&1; then
  info "Service Ultra API non géré par PM2 — configuration..."
  # Chemin canonique obligatoire : sur Ultra.cc, $HOME est un lien symbolique
  # vers un volume numéroté propre au compte. Traversé via le lien, Python ne
  # reconnaît plus son venv et retombe sur les paquets système, d'où un
  # ModuleNotFoundError sur flask. readlink -f résout le volume réel quel qu'il
  # soit — ne jamais coder un chemin de volume en dur.
  UC_REAL="$(readlink -f "$UC_DIR")"
  if [ -x "$UC_REAL/bin/python" ]; then
    cat > "$UC_REAL/ecosystem.config.js" <<PM2EOF
module.exports = {
  apps: [{
    name: 'ultra-api',
    script: 'stats_request.py',
    interpreter: '$UC_REAL/bin/python',
    cwd: '$UC_REAL',
    log_date_format: 'DD-MM-YYYY HH:mm:ss'
  }]
};
PM2EOF
    pm2 start "$UC_REAL/ecosystem.config.js" >/dev/null 2>&1 \
      && { pm2 save --force >/dev/null 2>&1; ok "Service Ultra API démarré via PM2"; } \
      || warn "Échec du démarrage PM2 — vérifiez : pm2 logs ultra-api"
  else
    warn "Interpréteur $UC_REAL/bin/python introuvable — service Ultra API non démarré"
  fi
fi
# Le venv du script Ultra API est construit pour la version de Python présente à
# l'installation ; une mise à jour du Python système le rend muet (paquets sous
# lib/pythonX.Y devenus invisibles). On le signale plutôt que de laisser
# l'utilisateur face à un 502 sans explication.
if [ -x "$UC_DIR/bin/python" ] && ! "$UC_DIR/bin/python" -c "import flask" >/dev/null 2>&1; then
  warn "Le venv Ultra API ne trouve pas flask — Python système probablement mis à jour depuis l'installation"
  warn "Réparation : cd $UC_DIR && python3 -m venv . && ./bin/pip install flask flask-limiter requests"
fi

# ── Ultra.cc : token depuis SQLite ───────────────────────────────────────────
UC_TOKEN=""
if [ -f "$UC_DB" ] && command -v sqlite3 >/dev/null 2>&1; then
  UC_TOKEN=$(sqlite3 "$UC_DB" "SELECT auth_token FROM tokens LIMIT 1;" 2>/dev/null | tr -d '[:space:]' || true)
  [ -n "$UC_TOKEN" ] && ok "Token Ultra.cc récupéré"
fi

# ── Ultra.cc : URL depuis hostname ───────────────────────────────────────────
# Le nom de la route varie selon la version du script Ultra-API : la doc annonce
# `total_stats`, mais les installations existantes servent `total-stats`.
# On interroge le service plutôt que de deviner.
UC_URL=""
DETECTED_HOST=$(hostname -f 2>/dev/null || hostname 2>/dev/null || echo "")
if echo "$DETECTED_HOST" | grep -qi "usbx.me"; then
  UC_BASE="https://${USER}.${DETECTED_HOST}/ultra-api"
  for candidate in total-stats total_stats; do
    CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
      -H "Authorization: Bearer ${UC_TOKEN}" "${UC_BASE}/${candidate}" 2>/dev/null || echo "000")
    if [ "$CODE" = "200" ]; then
      UC_URL="${UC_BASE}/${candidate}"
      ok "URL Ultra.cc : $UC_URL"
      break
    fi
    info "Route /${candidate} → HTTP ${CODE}"
  done
  if [ -z "$UC_URL" ]; then
    UC_URL="${UC_BASE}/total-stats"
    warn "Aucune route n'a répondu 200 — valeur par défaut : $UC_URL"
    warn "Vérifiez que le service tourne (pm2 status ultra-api), puis corrigez l'URL dans Configuration → Connexions & API"
  fi
fi

# ── qBittorrent : port + username depuis le fichier de config ────────────────
QBIT_CONF="$HOME/.config/qBittorrent/qBittorrent.conf"
QBIT_PORT=""; QBIT_USER=""; QBIT_URL=""
if [ -f "$QBIT_CONF" ]; then
  QBIT_PORT=$(grep -oP '(?<=WebUI\\Port=)\d+' "$QBIT_CONF" 2>/dev/null || true)
  QBIT_USER=$(grep -oP '(?<=WebUI\\Username=).+' "$QBIT_CONF" 2>/dev/null || true)
  [ -n "$QBIT_PORT" ] && QBIT_URL="http://127.0.0.1:${QBIT_PORT}" && ok "qBittorrent : $QBIT_URL (user: ${QBIT_USER:-admin})"
else
  warn "qBittorrent non détecté — installez-le via https://cp.ultra.cc"
fi

# ─── 9. Écriture directe dans connections.json ───────────────────────────────
sep "Enregistrement des connexions"
echo "{\"qbit_url\":\"$QBIT_URL\",\"qbit_user\":\"$QBIT_USER\",\"uc_url\":\"$UC_URL\",\"uc_token\":\"$UC_TOKEN\"}" | node -e "
  const fs = require('fs');
  const { encrypt } = require('./crypto-config');

  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', d => raw += d);
  process.stdin.on('end', () => {
    const c = JSON.parse(raw);
    const conn = JSON.parse(fs.readFileSync('connections.json', 'utf8'));
    const key  = conn.auth?.jwt_secret;
    if (!key) { console.error('jwt_secret absent'); process.exit(1); }
    const enc = v => v ? encrypt(v, key) : undefined;
    if (c.qbit_url)  conn.qbittorrent.url      = c.qbit_url;
    if (c.qbit_user) conn.qbittorrent.username  = enc(c.qbit_user);
    if (c.uc_url)    conn.ultracc_api.url        = c.uc_url;
    if (c.uc_token)  conn.ultracc_api.token      = enc(c.uc_token);
    fs.writeFileSync('connections.json', JSON.stringify(conn, null, 2), { mode: 0o600 });
    console.log('ok');
  });
" && ok "Connexions écrites dans connections.json" || warn "Erreur écriture connexions"

pm2 reload seedash --silent

# ─── 9b. Watchdog (cron toutes les 5 min) ─────────────────────────────────────
sep "Installation du watchdog"
WATCHDOG_SRC="$SCRIPT_DIR/watchdog.sh"
WATCHDOG_DST="$HOME/seedash/watchdog.sh"
if [ -f "$WATCHDOG_SRC" ]; then
  cp "$WATCHDOG_SRC" "$WATCHDOG_DST"
  chmod +x "$WATCHDOG_DST"
  # Supprime l'ancien @reboot nohup s'il existe
  crontab -l 2>/dev/null | grep -v 'ultra-api.*nohup\|nohup.*python.*stats_request' | crontab -
  # Ajoute le cron watchdog s'il n'existe pas déjà
  if ! crontab -l 2>/dev/null | grep -q 'watchdog.sh'; then
    (crontab -l 2>/dev/null; echo "*/5 * * * * $WATCHDOG_DST >> $HOME/seedash/logs/watchdog.log 2>&1") | crontab -
    ok "Watchdog installé (cron toutes les 5 min)"
  else
    ok "Watchdog déjà dans le crontab"
  fi
else
  warn "watchdog.sh introuvable dans $SCRIPT_DIR — ignorez ou créez-le manuellement"
fi

# ─── 9c. Service systemd utilisateur pour PM2 ────────────────────────────────
sep "Service systemd PM2"
if systemctl --user show-environment >/dev/null 2>&1; then
  NODE_BIN="$(command -v node)"
  PM2_JS="$(readlink -f "$(command -v pm2)")"
  UNIT_DIR="$HOME/.config/systemd/user"
  mkdir -p "$UNIT_DIR"
  cat > "$UNIT_DIR/pm2.service" <<UNIT
[Unit]
Description=PM2 process manager (user)
Documentation=https://pm2.keymetrics.io/
After=network.target

[Service]
Type=forking
LimitNOFILE=infinity
LimitNPROC=infinity
LimitCORE=infinity
Environment=PATH=$(dirname "$NODE_BIN"):/usr/local/bin:/usr/bin:/bin
Environment=PM2_HOME=$HOME/.pm2
PIDFile=$HOME/.pm2/pm2.pid
Restart=always
RestartSec=5
KillMode=mixed

ExecStart=$NODE_BIN $PM2_JS resurrect
ExecReload=$NODE_BIN $PM2_JS reload all
ExecStop=$NODE_BIN $PM2_JS kill

[Install]
WantedBy=default.target
UNIT
  systemctl --user daemon-reload
  pm2 kill >/dev/null 2>&1 || true
  if systemctl --user enable --now pm2 >/dev/null 2>&1; then
    sleep 3
    if systemctl --user is-active pm2 >/dev/null 2>&1; then
      ok "PM2 supervisé par systemd (survit aux fins de session)"
    else
      warn "Service pm2 créé mais inactif — vérifiez : systemctl --user status pm2"
    fi
  else
    warn "Activation du service pm2 impossible — pm2 reste lancé manuellement"
    pm2 resurrect >/dev/null 2>&1 || true
  fi
else
  warn "systemd utilisateur indisponible — pm2 reste lancé manuellement"
fi

# ─── 10. Proxy Nginx ─────────────────────────────────────────────────────────
sep "Configuration du proxy Nginx"
NGINX_PROXY_DIR="$HOME/.apps/nginx/proxy.d"
PROXY_NAME="${BASEURL#/}"   # supprime le slash initial → ex: "seedash"
NGINX_CONF="$NGINX_PROXY_DIR/${PROXY_NAME}.conf"
NGINX_OK=false

if [ -d "$NGINX_PROXY_DIR" ]; then
  cat > "$NGINX_CONF" <<NGINXEOF
location ${BASEURL}/ {
    proxy_pass http://127.0.0.1:${FREE_PORT};
    proxy_http_version 1.1;
    proxy_set_header X-Forwarded-Host \$http_host;
}
NGINXEOF
  ok "Fichier proxy créé : $NGINX_CONF"
  if command -v app-nginx >/dev/null 2>&1; then
    app-nginx restart >/dev/null 2>&1 && ok "Nginx redémarré" || warn "app-nginx restart a échoué — redémarrez manuellement"
    NGINX_OK=true
  else
    warn "app-nginx introuvable — rechargez Nginx manuellement"
  fi
else
  warn "Dossier $NGINX_PROXY_DIR absent — proxy Nginx non configuré automatiquement"
fi

# ─── 11. Résumé ──────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}╔════════════════════════════════════════╗${NC}"
echo -e "${GREEN}${BOLD}║       Installation terminée !          ║${NC}"
echo -e "${GREEN}${BOLD}╚════════════════════════════════════════╝${NC}"
echo ""
if [ "$NGINX_OK" = true ]; then
  echo -e "  ${BOLD}Ouvrez l'application dans votre navigateur :${NC}"
  echo -e "    ${CYAN}https://${USER}.${DETECTED_HOST}${BASEURL}${NC}"
else
  echo -e "  ${BOLD}Ouvrez l'application dans votre navigateur :${NC}"
  echo -e "    http://127.0.0.1:${FREE_PORT}${BASEURL}"
fi
echo ""
echo -e "  ${BOLD}Page de premier démarrage — créez votre compte, puis dans Configuration → Connexions & API :${NC}"
echo -e "    Clé API C411             →  ${YELLOW}à saisir manuellement${NC}"
echo -e "    Mot de passe qBittorrent →  ${YELLOW}à saisir manuellement${NC}"
if [ -z "$QBIT_URL" ]; then
  echo -e "    qBittorrent              →  ${YELLOW}non détecté — installez-le sur https://cp.ultra.cc${NC}"
fi
echo ""
echo -e "  ${BOLD}Commandes utiles :${NC}"
echo -e "    pm2 logs seedash       # logs en temps réel"
echo -e "    pm2 reload seedash     # rechargement après mise à jour"
echo -e "    pm2 status             # état du processus"
echo ""
