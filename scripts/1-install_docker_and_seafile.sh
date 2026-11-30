#!/usr/bin/env bash
set -euo pipefail

# Installation complète de Docker Engine + Seafile CE (Docker) sur Debian (12 Bookworm / 13 Trixie)
# Usage :
#   chmod +x install_docker_and_seafile.sh
#   ./install_docker_and_seafile.sh

TARGET_USER="${SUDO_USER:-$USER}"
SEAFILE_DIR="/opt/seafile"

echo "============================================================"
echo " 1. Désinstallation d'éventuels anciens paquets conflictuels"
echo "============================================================"
OLD_PKGS=$(dpkg --get-selections docker.io docker-compose docker-doc docker-buildx podman-docker containerd runc 2>/dev/null | cut -f1 || true)
if [ -n "$OLD_PKGS" ]; then
  sudo apt-get remove -y $OLD_PKGS
else
  echo "Aucun ancien paquet conflictuel détecté."
fi

echo "============================================================"
echo " 2. Configuration du dépôt APT officiel Docker"
echo "============================================================"
sudo apt-get update
sudo apt-get install -y ca-certificates curl wget openssl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

sudo tee /etc/apt/sources.list.d/docker.sources > /dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: $(. /etc/os-release && echo "$VERSION_CODENAME")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF

sudo apt-get update

echo "============================================================"
echo " 3. Installation et vérification de Docker Engine"
echo "============================================================"
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker
sudo systemctl status docker --no-pager
sudo docker run --rm hello-world

if id "$TARGET_USER" &>/dev/null; then
  sudo usermod -aG docker "$TARGET_USER"
fi

echo "============================================================"
echo " 4. Téléchargement des fichiers officiels Seafile 13.0"
echo "============================================================"
sudo mkdir -p "$SEAFILE_DIR"
sudo chown "$TARGET_USER":"$TARGET_USER" "$SEAFILE_DIR"
cd "$SEAFILE_DIR"

wget -O .env https://manual.seafile.com/13.0/repo/docker/ce/env
wget -O seafile-server.yml https://manual.seafile.com/13.0/repo/docker/ce/seafile-server.yml
wget -O seadoc.yml https://manual.seafile.com/13.0/repo/docker/seadoc.yml
wget -O caddy.yml https://manual.seafile.com/13.0/repo/docker/caddy.yml

echo "============================================================"
echo " 5. Pré-configuration et édition du fichier .env"
echo "============================================================"
# Génération automatique d'une clé JWT_PRIVATE_KEY valide (64 caractères hex)
GENERATED_JWT=$(openssl rand -hex 32)
sed -i "s|^JWT_PRIVATE_KEY=.*|JWT_PRIVATE_KEY=${GENERATED_JWT}|" .env

echo "Une clé JWT_PRIVATE_KEY a été générée automatiquement."
echo "Vérifiez et modifiez maintenant les paramètres obligatoires dans .env :"
echo "  - SEAFILE_SERVER_HOSTNAME (ex: 127.0.0.1:8080 ou files.forge.sd)"
echo "  - SEAFILE_MYSQL_DB_PASSWORD et INIT_SEAFILE_MYSQL_ROOT_PASSWORD"
echo "  - INIT_SEAFILE_ADMIN_EMAIL et INIT_SEAFILE_ADMIN_PASSWORD"
read -rp "Appuyez sur Entrée pour ouvrir .env dans nano..."
nano .env

echo "============================================================"
echo " 6. Démarrage de la pile Seafile avec Docker Compose"
echo "============================================================"
sudo docker compose up -d
sudo docker compose ps

echo "============================================================"
echo " Installation terminée !"
echo " Suivez les logs avec : cd /opt/seafile && sudo docker compose logs -f"
echo "============================================================"
