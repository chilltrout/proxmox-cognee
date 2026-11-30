#!/usr/bin/env bash
_CS_DEFAULT_URL="https://raw.githubusercontent.com/chilltrout/proxmox-cognee/main"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")

# Copyright (c) 2021-2026 community-scripts ORG
# Author: SeaO2
# License: MIT | https://github.com/community-scripts/DevScripts/raw/main/LICENSE
# Source: https://github.com/topoteretes/cognee

APP="Cognee"
var_tags="${var_tags:-ai;knowledge-graph;rag}"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-6144}"
var_disk="${var_disk:-30}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
#var_arm64="${var_arm64:-no}" # unset = ask the user; Python/Node with arm64 wheels for torch, lancedb and ladybug, but not yet run on arm64

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/cognee ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "cognee" "topoteretes/cognee"; then
    msg_info "Stopping Cognee"
    systemctl stop cognee-mcp cognee-ui cognee
    msg_ok "Stopped Cognee"

    PYTHON_VERSION="3.12" setup_uv
    NODE_VERSION="22" setup_nodejs

    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "cognee" "topoteretes/cognee" "tarball"

    msg_info "Installing Cognee Backend"
    cd /opt/cognee
    $STD uv sync --frozen --no-dev --no-editable --python 3.12 \
      --extra api --extra postgres --extra neo4j --extra llama-index --extra aws --extra dlt \
      --extra ollama --extra mistral --extra groq --extra anthropic --extra instructor
    $STD /opt/cognee/.venv/bin/python -m cognee.tasks.graph.gliner_demo.install
    msg_ok "Installed Cognee Backend"

    msg_info "Installing Cognee MCP Server"
    cd /opt/cognee/cognee-mcp
    $STD uv sync --frozen --no-dev --no-editable --python 3.12
    msg_ok "Installed Cognee MCP Server"

    msg_info "Building Cognee UI"
    cd /opt/cognee/cognee-frontend
    $STD npm ci
    $STD npm run build
    cp -r public .next/standalone/
    cp -r .next/static .next/standalone/.next/
    rm -rf node_modules
    msg_ok "Built Cognee UI"

    msg_info "Starting Cognee"
    systemctl start cognee cognee-ui cognee-mcp
    msg_ok "Started Cognee"
    msg_ok "Updated successfully!"
  fi
  exit
}

start
build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
echo -e "${INFO}${YW}MCP endpoint for Claude and other clients: ${BGN}http://${IP}:8001/mcp${CL}"
