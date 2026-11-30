#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script d'automatisation des 3 étapes SDForge sur ForgeSD-Deb13 (Debian 13)
# Services :
#   - Étape 1 : website.forge.sd (Site statique via NGINX)
#   - Étape 2 : api.forge.sd     (API Python via systemd sdforge-api.service)
#   - Étape 3 : files.forge.sd   (Seafile via Docker Compose + NGINX)
# ==============================================================================

log_info() {
    echo -e "\n[INFO] $1"
}

log_ok() {
    echo -e "[OK]   $1"
}

if [[ "$EUID" -eq 0 ]]; then
    SUDO=""
else
    SUDO="sudo"
fi

# ------------------------------------------------------------------------------
# Prérequis : NGINX actif
# ------------------------------------------------------------------------------
log_info "Vérification et démarrage de NGINX..."
$SUDO apt-get update -qq
$SUDO apt-get install -y -qq nginx curl >/dev/null
$SUDO systemctl enable --now nginx
log_ok "NGINX est actif."

# ------------------------------------------------------------------------------
# Étape 1 : Site statique website.forge.sd
# ------------------------------------------------------------------------------
log_info "Étape 1/3 : Configuration du site statique website.forge.sd..."
$SUDO mkdir -p /var/www/website.forge.sd
$SUDO tee /var/www/website.forge.sd/index.html >/dev/null <<'EOF'
<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="UTF-8">
  <title>SDForge — Portail Statique (website.forge.sd)</title>
</head>
<body>
  <h1>SDForge — website.forge.sd</h1>
  <p>Environnement Debian 13 (ForgeSD-Deb13) opérationnel via NGINX.</p>
</body>
</html>
EOF

$SUDO tee /etc/nginx/sites-available/website.forge.sd >/dev/null <<'EOF'
server {
    listen 80;
    server_name website.forge.sd;

    root /var/www/website.forge.sd;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }
}
EOF

$SUDO ln -sf /etc/nginx/sites-available/website.forge.sd /etc/nginx/sites-enabled/website.forge.sd
$SUDO nginx -t
$SUDO systemctl reload nginx

HTTP_CODE_WEB=$(curl -s -o /dev/null -w "%{http_code}" -H "Host: website.forge.sd" http://127.0.0.1/)
echo "Code HTTP website.forge.sd : ${HTTP_CODE_WEB}"
[[ "${HTTP_CODE_WEB}" == "200" ]]
log_ok "Étape 1 validée (website.forge.sd -> HTTP 200)."

# ------------------------------------------------------------------------------
# Étape 2 : API Python api.forge.sd (systemd + NGINX)
# ------------------------------------------------------------------------------
log_info "Étape 2/3 : Configuration de l'API Python api.forge.sd (port 8001)..."
$SUDO mkdir -p /opt/sdforge-api
$SUDO tee /opt/sdforge-api/app.py >/dev/null <<'EOF'
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class SDForgeAPIHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            payload = json.dumps({"status": "ok", "service": "sdforge-api"}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        else:
            payload = json.dumps({"service": "sdforge-api", "endpoints": ["/health"]}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    def log_message(self, format, *args):
        return

if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 8001), SDForgeAPIHandler)
    server.serve_forever()
EOF

$SUDO tee /etc/systemd/system/sdforge-api.service >/dev/null <<'EOF'
[Unit]
Description=SDForge Python REST API Service
After=network.target

[Service]
Type=simple
User=www-data
WorkingDirectory=/opt/sdforge-api
ExecStart=/usr/bin/python3 /opt/sdforge-api/app.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

$SUDO tee /etc/nginx/sites-available/api.forge.sd >/dev/null <<'EOF'
server {
    listen 80;
    server_name api.forge.sd;

    location / {
        proxy_pass http://127.0.0.1:8001;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
EOF

$SUDO ln -sf /etc/nginx/sites-available/api.forge.sd /etc/nginx/sites-enabled/api.forge.sd
$SUDO systemctl daemon-reload
$SUDO systemctl enable --now sdforge-api.service
$SUDO nginx -t
$SUDO systemctl reload nginx

HTTP_CODE_API=$(curl -s -o /dev/null -w "%{http_code}" -H "Host: api.forge.sd" http://127.0.0.1/health)
echo "Code HTTP api.forge.sd/health : ${HTTP_CODE_API}"
[[ "${HTTP_CODE_API}" == "200" ]]
log_ok "Étape 2 validée (api.forge.sd/health -> HTTP 200)."

# ------------------------------------------------------------------------------
# Étape 3 : Seafile files.forge.sd (Docker Compose + NGINX + CORS/OPTIONS)
# ------------------------------------------------------------------------------
log_info "Étape 3/3 : Configuration de Seafile sur files.forge.sd..."
SEAFILE_DIR="/opt/seafile"
SEAHUB_SETTINGS="/opt/seafile-data/seafile/conf/seahub_settings.py"

if [[ -d "${SEAFILE_DIR}" ]]; then
    cd "${SEAFILE_DIR}"

    # Arrêt éventuel du conteneur caddy pour libérer le port 80
    $SUDO docker stop seafile-caddy 2>/dev/null || true

    # Mise à jour de SEAFILE_SERVER_HOSTNAME dans .env
    if [[ -f ".env" ]]; then
        if grep -q "^SEAFILE_SERVER_HOSTNAME=" .env; then
            $SUDO sed -i 's/^SEAFILE_SERVER_HOSTNAME=.*/SEAFILE_SERVER_HOSTNAME=files.forge.sd/' .env
        else
            echo "SEAFILE_SERVER_HOSTNAME=files.forge.sd" | $SUDO tee -a .env >/dev/null
        fi
    fi

    # Surcharge Docker Compose pour exposer seafile uniquement en local sur 127.0.0.1:8080:80
    $SUDO tee "${SEAFILE_DIR}/docker-compose.override.yml" >/dev/null <<'EOF'
services:
  seafile:
    ports:
      - "127.0.0.1:8080:80"
EOF

    # Mise à jour de seahub_settings.py si présent
    if [[ -f "${SEAHUB_SETTINGS}" ]]; then
        $SUDO cp -n "${SEAHUB_SETTINGS}" "${SEAHUB_SETTINGS}.bak" || true
        for key in SERVICE_URL FILE_SERVER_ROOT CSRF_TRUSTED_ORIGINS; do
            $SUDO sed -i "/^${key}[[:space:]]*=/d" "${SEAHUB_SETTINGS}"
        done
        $SUDO tee -a "${SEAHUB_SETTINGS}" >/dev/null <<'EOF'

SERVICE_URL = 'http://files.forge.sd'
FILE_SERVER_ROOT = 'http://files.forge.sd/seafhttp'
CSRF_TRUSTED_ORIGINS = ['http://files.forge.sd']
EOF
    else
        echo "[AVERTISSEMENT] ${SEAHUB_SETTINGS} introuvable ; vérifiez que Seafile a déjà été initialisé."
    fi

    # Virtual host NGINX pour files.forge.sd avec gestion OPTIONS (204) et proxy 127.0.0.1:8080
    $SUDO tee /etc/nginx/sites-available/files.forge.sd >/dev/null <<'EOF'
server {
    listen 80;
    server_name files.forge.sd;

    client_max_body_size 0;

    location / {
        if ($request_method = OPTIONS) {
            add_header 'Access-Control-Allow-Origin' '$http_origin' always;
            add_header 'Access-Control-Allow-Methods' 'GET, POST, PUT, DELETE, OPTIONS' always;
            add_header 'Access-Control-Allow-Headers' 'Authorization, Content-Type, X-Requested-With, X-CSRFToken' always;
            add_header 'Access-Control-Allow-Credentials' 'true' always;
            add_header 'Content-Length' 0;
            return 204;
        }

        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 1200s;
    }
}
EOF

    $SUDO ln -sf /etc/nginx/sites-available/files.forge.sd /etc/nginx/sites-enabled/files.forge.sd
    $SUDO nginx -t
    $SUDO systemctl reload nginx

    # Recréation du conteneur seafile avec le port 127.0.0.1:8080:80
    if [[ -f "${SEAFILE_DIR}/seafile-server.yml" && -f "${SEAFILE_DIR}/seadoc.yml" ]]; then
        $SUDO docker compose -f seafile-server.yml -f seadoc.yml -f docker-compose.override.yml up -d --force-recreate seafile
    else
        $SUDO docker compose -f docker-compose.override.yml up -d --force-recreate seafile
    fi

    sleep 5
    HTTP_CODE_FILES=$(curl -s -o /dev/null -w "%{http_code}" -H "Host: files.forge.sd" http://127.0.0.1/)
    echo "Code HTTP files.forge.sd : ${HTTP_CODE_FILES}"
    [[ "${HTTP_CODE_FILES}" == "200" || "${HTTP_CODE_FILES}" == "302" ]]
    log_ok "Étape 3 validée (files.forge.sd -> HTTP ${HTTP_CODE_FILES})."
else
    echo "[ERREUR] Répertoire ${SEAFILE_DIR} introuvable. Installez Seafile d'abord."
    exit 1
fi

log_info "Toutes les étapes (1, 2 et 3) ont été exécutées et vérifiées avec succès !"
