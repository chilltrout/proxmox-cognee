#!/usr/bin/env bash

# Copyright (c) 2021-2026 community-scripts ORG
# Author: SeaO2
# License: MIT | https://github.com/community-scripts/DevScripts/raw/main/LICENSE
# Source: https://github.com/topoteretes/cognee

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y \
  build-essential \
  cmake \
  clang \
  libpq-dev \
  git
msg_ok "Installed Dependencies"

PYTHON_VERSION="3.12" setup_uv
NODE_VERSION="22" setup_nodejs

fetch_and_deploy_gh_release "cognee" "topoteretes/cognee" "tarball"

msg_info "Installing Cognee Backend"
cd /opt/cognee
$STD uv sync --frozen --no-dev --no-editable --python 3.12 \
  --extra api --extra postgres --extra neo4j --extra llama-index --extra aws --extra dlt \
  --extra ollama --extra mistral --extra groq --extra anthropic --extra instructor
$STD /opt/cognee/.venv/bin/python -m cognee.tasks.graph.gliner_demo.install
mkdir -p /opt/cognee_data/{system,data,cache,home}
HOME=/opt/cognee_data/home $STD /opt/cognee/.venv/bin/python -c "from cognee_db_workers._kuzu_helpers import install_json_extension_local; install_json_extension_local(buffer_pool_size=268435456)" || true
msg_ok "Installed Cognee Backend"

msg_info "Installing Cognee MCP Server"
cd /opt/cognee/cognee-mcp
$STD uv sync --frozen --no-dev --no-editable --python 3.12
mkdir -p /opt/cognee_data/mcp-home
msg_ok "Installed Cognee MCP Server"

msg_info "Building Cognee UI"
cd /opt/cognee/cognee-frontend
$STD npm ci
$STD npm run build
cp -r public .next/standalone/
cp -r .next/static .next/standalone/.next/
rm -rf node_modules
msg_ok "Built Cognee UI"

msg_info "Configuring Cognee"
DEFAULT_USER_PASSWORD=$(random_password 20)
cat <<EOF >/opt/cognee_data/.env
ENV=prod
LOG_LEVEL=INFO
TELEMETRY_DISABLED=1
LITELLM_LOG=ERROR
TOKENIZERS_PARALLELISM=false

SYSTEM_ROOT_DIRECTORY=/opt/cognee_data/system
DATA_ROOT_DIRECTORY=/opt/cognee_data/data
CACHE_ROOT_DIRECTORY=/opt/cognee_data/cache

#LLM_API_KEY=
#LLM_PROVIDER=openai
#LLM_MODEL=
#LLM_ENDPOINT=
#EMBEDDING_PROVIDER=
#EMBEDDING_MODEL=
#EMBEDDING_DIMENSIONS=
#EMBEDDING_ENDPOINT=
#EMBEDDING_API_KEY=

DB_PROVIDER=sqlite
DB_NAME=cognee_db
GRAPH_DATABASE_PROVIDER=kuzu
VECTOR_DB_PROVIDER=lancedb

ENABLE_BACKEND_ACCESS_CONTROL=true
DEFAULT_USER_EMAIL=default_user@example.com
DEFAULT_USER_PASSWORD=${DEFAULT_USER_PASSWORD}
FASTAPI_USERS_JWT_SECRET=$(random_password 48)
JWT_LIFETIME_SECONDS=86400

UI_APP_URL=http://${LOCAL_IP}:3000
COGNEE_BACKEND_URL=
EOF
chmod 600 /opt/cognee_data/.env
msg_ok "Configured Cognee"

msg_info "Creating Services"
cat <<EOF >/etc/systemd/system/cognee.service
[Unit]
Description=Cognee API
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/opt/cognee
Environment=COGNEE_ENV_FILE=/opt/cognee_data/.env
Environment=HOME=/opt/cognee_data/home
Environment=PYTHONUNBUFFERED=1
ExecStart=/opt/cognee/.venv/bin/gunicorn -w 1 -k uvicorn.workers.UvicornWorker -t 30000 --bind=0.0.0.0:8000 --log-level error --access-logfile - --error-logfile - cognee.api.client:app
Restart=on-failure
RestartSec=5
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF
cat <<EOF >/etc/systemd/system/cognee-ui.service
[Unit]
Description=Cognee UI
After=network-online.target cognee.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/opt/cognee/cognee-frontend/.next/standalone
EnvironmentFile=/opt/cognee_data/.env
Environment=NODE_ENV=production
Environment=NEXT_TELEMETRY_DISABLED=1
Environment=PORT=3000
Environment=HOSTNAME=0.0.0.0
ExecStart=/usr/bin/node server.js
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now cognee cognee-ui
msg_ok "Created Services"

msg_info "Configuring Cognee MCP Server"
for _ in {1..150}; do
  curl -fsS http://127.0.0.1:8000/health >/dev/null 2>&1 && break
  sleep 2
done
ACCESS_TOKEN=$(curl -fsS -X POST http://127.0.0.1:8000/api/v1/auth/login \
  --data-urlencode "username=default_user@example.com" \
  --data-urlencode "password=${DEFAULT_USER_PASSWORD}" | jq -r '.access_token')
MCP_API_KEY=$(curl -fsS -X POST http://127.0.0.1:8000/api/v1/auth/api-keys \
  -H "Authorization: Bearer ${ACCESS_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"name":"cognee-mcp"}' | jq -r '.key')
if [[ -z "$MCP_API_KEY" || "$MCP_API_KEY" == "null" ]]; then
  msg_error "Could not create an API key for the Cognee MCP Server"
  exit 1
fi
cat <<EOF >/opt/cognee_data/mcp.env
COGNEE_BASE_URL=http://127.0.0.1:8000
COGNEE_API_KEY=${MCP_API_KEY}
COGNEE_API_AUTH_SCHEME=x-api-key
MCP_ALLOWED_HOSTS=${LOCAL_IP}:*,$(hostname):*
TELEMETRY_DISABLED=1
LOG_LEVEL=INFO
EOF
chmod 600 /opt/cognee_data/mcp.env
cat <<EOF >/etc/systemd/system/cognee-mcp.service
[Unit]
Description=Cognee MCP Server
After=network-online.target cognee.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/opt/cognee/cognee-mcp
EnvironmentFile=/opt/cognee_data/mcp.env
Environment=COGNEE_ENV_FILE=/opt/cognee_data/mcp.env
Environment=HOME=/opt/cognee_data/mcp-home
Environment=PYTHONUNBUFFERED=1
ExecStart=/opt/cognee/cognee-mcp/.venv/bin/cognee-mcp --transport http --host 0.0.0.0 --port 8001
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now cognee-mcp
msg_ok "Configured Cognee MCP Server"

motd_ssh
customize
cleanup_lxc
