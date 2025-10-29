#!/usr/bin/env bash
set -euo pipefail

### --- VARIABLES A ADAPTER SI BESOIN ---
MODEL_PRIMARY="${MODEL_PRIMARY:-llama3:8b}"
MODEL_EXTRA="${MODEL_EXTRA:-}"              # ex: mistral:7b (optionnel)
OLLAMA_PORT="${OLLAMA_PORT:-11434}"
WEBUI_PORT="${WEBUI_PORT:-3000}"
WG_SUBNET="${WG_SUBNET:-10.20.0.0/24}"      # ton réseau WireGuard
STACK_DIR="${STACK_DIR:-/srv/ai}"
COMPOSE_FILE="${STACK_DIR}/docker-compose.yml"
### --------------------------------------

need_root() { [ "$EUID" -eq 0 ] || { echo "Exécute en root: sudo $0"; exit 1; }; }
need_root

echo "==> MAJ système et paquets de base"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg ufw jq

echo "==> Installation Docker Engine + plugin compose"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
apt-get install -y docker-compose-plugin || true
systemctl enable --now docker

echo "==> Création de l’arborescence ${STACK_DIR}"
mkdir -p "${STACK_DIR}/"{ollama,openwebui}
chown -R root:root "${STACK_DIR}"

echo "==> Génération du docker-compose.yml"
cat > "${COMPOSE_FILE}" <<'YAML'
version: "3.9"
services:
  ollama:
    image: ollama/ollama:latest
    container_name: ollama
    restart: unless-stopped
    ports:
      - "${OLLAMA_PORT:-11434}:11434"
    volumes:
      - ./ollama:/root/.ollama

  openwebui:
    image: ghcr.io/open-webui/open-webui:latest
    container_name: openwebui
    restart: unless-stopped
    depends_on:
      - ollama
    environment:
      - OLLAMA_BASE_URL=http://ollama:11434
      # Active un compte admin à la première connexion (modifie si tu veux des creds fixes)
      - WEBUI_NAME=Tornade
    ports:
      - "${WEBUI_PORT:-3000}:8080"
    volumes:
      - ./openwebui:/app/backend/data
YAML

echo "==> Démarrage du stack (Ollama + Open WebUI)"
cd "${STACK_DIR}"
docker compose up -d
echo "Attente qu’Ollama écoute sur ${OLLAMA_PORT} ..."
for i in {1..60}; do
  if curl -s "http://127.0.0.1:${OLLAMA_PORT}/api/tags" >/dev/null; then break; fi
  sleep 2
done

echo "==> Téléchargement du modèle principal: ${MODEL_PRIMARY}"
curl -s "http://127.0.0.1:${OLLAMA_PORT}/api/pull" \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"${MODEL_PRIMARY}\"}" | jq -r '..|.status? // empty' || true

if [ -n "${MODEL_EXTRA}" ]; then
  echo "==> Téléchargement du modèle additionnel: ${MODEL_EXTRA}"
  curl -s "http://127.0.0.1:${OLLAMA_PORT}/api/pull" \
    -H 'Content-Type: application/json' \
    -d "{\"name\":\"${MODEL_EXTRA}\"}" | jq -r '..|.status? // empty' || true
fi

echo "==> Durcissement pare-feu (UFW)"
# Par défaut: tout sortant OK, tout entrant refusé
ufw --force reset
ufw default deny incoming
ufw default allow outgoing

# Autoriser SSH local (à adapter si port custom)
ufw allow 22/tcp

# Autoriser seulement le sous-réseau VPN à joindre l’API IA et l’UI
# (ces règles supposent que le trafic VPN arrive avec une IP source 10.20.0.0/24)
ufw allow from ${WG_SUBNET} to any port ${OLLAMA_PORT} proto tcp
ufw allow from ${WG_SUBNET} to any port ${WEBUI_PORT} proto tcp

# (Optionnel) Si tu exposes WireGuard sur cette VM, autorise 51820/udp
# ufw allow 51820/udp

ufw --force enable

echo "==> Vérifications rapides"
echo "- Open WebUI: http://$(hostname -I | awk '{print $1}'):${WEBUI_PORT}"
echo "- API Ollama tags: curl http://127.0.0.1:${OLLAMA_PORT}/api/tags"
echo "- Modèle prêt: ${MODEL_PRIMARY}"
echo "Terminé ✔"
