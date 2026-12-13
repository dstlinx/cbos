#!/bin/bash
# AI Module Removal Script

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

MODULE_NAME="ai"
INSTALL_MARKER="/etc/cbos/modules/${MODULE_NAME}.installed"
CONFIG_FILE="/etc/cbos/modules/${MODULE_NAME}.yaml"
MODEL_STORAGE="/var/lib/cbos/ai-models"
MODULE_LIB_DIR="/usr/local/lib/cbos/modules/ai"

FORCE=false; REMOVE_MODELS=false; KEEP_CONFIG=false
while [[ $# -gt 0 ]]; do case $1 in
    --force|-f) FORCE=true; shift;;
    --remove-models) REMOVE_MODELS=true; shift;;
    --keep-config) KEEP_CONFIG=true; shift;;
    --confirm) FORCE=true; shift;;
    *) log_error "Unknown: $1"; exit 1;; esac; done

[[ ! -f "${INSTALL_MARKER}" && "${FORCE}" != "true" ]] && { log_warn "Not installed"; exit 0; }

[[ "${FORCE}" != "true" ]] && {
    echo -e "${YELLOW}Removes: Ollama, llama.cpp, Open WebUI, cbos-ai tools, services${NC}"
    [[ "${REMOVE_MODELS}" == "true" ]] && echo -e "  ${RED}ALL MODELS in ${MODEL_STORAGE}${NC}"
    read -p "Continue? [y/N] " -n 1 -r; echo
    [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "Cancelled"; exit 0; }
}

detect_init() { [[ -f /proc/1/comm ]] && grep -q systemd /proc/1/comm && echo systemd || command -v rc-service &>/dev/null && echo openrc || echo sysvinit; }
INIT=$(detect_init); log_info "Init: ${INIT}"

log_info "Stopping services..."
if [[ "${INIT}" == "systemd" ]]; then
    systemctl stop open-webui ollama 2>/dev/null || true
    systemctl disable open-webui ollama 2>/dev/null || true
    rm -f /etc/systemd/system/ollama.service /etc/systemd/system/open-webui.service
    systemctl daemon-reload
elif [[ "${INIT}" == "openrc" ]]; then
    rc-service open-webui ollama stop 2>/dev/null || true
    rc-update del open-webui ollama default 2>/dev/null || true
    rm -f /etc/init.d/ollama /etc/init.d/open-webui
fi

log_info "Removing Open WebUI..."
podman stop open-webui 2>/dev/null || true; podman rm -f open-webui 2>/dev/null || true; podman volume rm open-webui-data 2>/dev/null || true

log_info "Removing Ollama..."; command -v ollama &>/dev/null && rm -f "$(which ollama)" && log_success "Ollama removed"

log_info "Removing llama.cpp..."; rm -rf /usr/local/lib/llama.cpp /usr/local/bin/llama-cli /usr/local/bin/llama-embedding /usr/local/bin/llama-server

log_info "Removing CBOS AI tools..."; rm -f /usr/local/bin/cbos-ai /usr/local/bin/cbos-ai-hardware-detect /usr/local/bin/cbos-ai-recommend

[[ "${REMOVE_MODELS}" == "true" ]] && { log_warn "Removing models..."; rm -rf "${MODEL_STORAGE}"; } || log_info "Keeping models at ${MODEL_STORAGE}"

[[ "${KEEP_CONFIG}" != "true" ]] && { rm -f "${CONFIG_FILE}"; log_success "Config removed"; } || log_info "Keeping config"

rm -rf "${MODULE_LIB_DIR}"; rm -f "${INSTALL_MARKER}"
log_success "AI module removed!"