#!/bin/bash
# AI Module Configuration Script

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

CONFIG_FILE="/etc/cbos/modules/ai.yaml"
MODEL_STORAGE="/var/lib/cbos/ai-models"

# Defaults
DEF_STORAGE="/var/lib/cbos/ai-models"
DEF_OLLAMA_HOST="0.0.0.0"; DEF_OLLAMA_PORT=11434
DEF_WEBUI_PORT=8080; DEF_WEBUI_HOST="0.0.0.0"
DEF_OLLAMA_MEM=0; DEF_OLLAMA_CPU=""
DEF_WEBUI_MEM=2048; DEF_WEBUI_CPU="2"
DEF_AUTH=true; DEF_AUTH_KEY=""
DEF_GPU_EN=false; DEF_GPU_VENDOR="auto"; DEF_GPU_DEVS="all"

load_config() {
    [[ ! -f "${CONFIG_FILE}" ]] && return 1
    if command -v yq &>/dev/null; then
        eval "$(yq eval -o=shell "${CONFIG_FILE}" 2>/dev/null | sed 's/^/CONFIG_/')"
    elif command -v python3 &>/dev/null; then
        eval "$(python3 -c "
import yaml, sys
with open('${CONFIG_FILE}') as f: config = yaml.safe_load(f)
def pd(d, p=''):
    for k,v in d.items():
        if isinstance(v, dict): pd(v, p+k.upper()+'_')
        else:
            if isinstance(v, str): print(f'CONFIG_{p}{k.upper()}=\"{v}\"')
            elif isinstance(v, bool): print(f'CONFIG_{p}{k.upper()}={str(v).lower()}')
            else: print(f'CONFIG_{p}{k.upper()}={v}')
pd(config)
" 2>/dev/null)"
    fi
}

apply_defaults() {
    MODEL_STORAGE="${CONFIG_MODEL_STORAGE_PATH:-${DEF_STORAGE}}"
    OLLAMA_HOST="${CONFIG_OLLAMA_HOST:-${DEF_OLLAMA_HOST}}"
    OLLAMA_PORT="${CONFIG_OLLAMA_PORT:-${DEF_OLLAMA_PORT}}"
    WEBUI_PORT="${CONFIG_OPEN_WEBUI_PORT:-${DEF_WEBUI_PORT}}"
    WEBUI_HOST="${CONFIG_OPEN_WEBUI_HOST:-${DEF_WEBUI_HOST}}"
    OLLAMA_MEM="${CONFIG_RESOURCE_LIMITS_OLLAMA_MEMORY_MB:-${DEF_OLLAMA_MEM}}"
    OLLAMA_CPU="${CONFIG_RESOURCE_LIMITS_OLLAMA_CPUS:-${DEF_OLLAMA_CPU}}"
    WEBUI_MEM="${CONFIG_RESOURCE_LIMITS_OPEN_WEBUI_MEMORY_MB:-${DEF_WEBUI_MEM}}"
    WEBUI_CPU="${CONFIG_RESOURCE_LIMITS_OPEN_WEBUI_CPUS:-${DEF_WEBUI_CPU}}"
    AUTH_EN="${CONFIG_AUTH_ENABLED:-${DEF_AUTH}}"
    AUTH_KEY="${CONFIG_AUTH_SECRET_KEY:-${DEF_AUTH_KEY}}"
    GPU_EN="${CONFIG_GPU_ENABLED:-${DEF_GPU_EN}}"
    GPU_VENDOR="${CONFIG_GPU_VENDOR:-${DEF_GPU_VENDOR}}"
    GPU_DEVS="${CONFIG_GPU_DEVICE_IDS:-${DEF_GPU_DEVS}}"
}

detect_init() { [[ -f /proc/1/comm ]] && grep -q systemd /proc/1/comm && INIT=systemd || command -v rc-service &>/dev/null && INIT=openrc || INIT=sysvinit; }

gen_systemd_override() {
    local svc=$1 mem=$2 cpu=$3 dir="/etc/systemd/system/${svc}.service.d"
    mkdir -p "${dir}"
    echo "[Service]" > "${dir}/resources.conf"
    [[ ${mem} -gt 0 ]] && echo "MemoryMax=${mem}M" >> "${dir}/resources.conf"
    [[ -n ${cpu} ]] && echo "CPUQuota=${cpu}%" >> "${dir}/resources.conf"
}

gen_openrc_limits() {
    local svc=$1 mem=$2 cpu=$3 cg="/sys/fs/cgroup/cbos/${svc}"
    mkdir -p "${cg}"
    [[ ${mem} -gt 0 ]] && echo "${mem}M" > "${cg}/memory.max"
    [[ -n ${cpu} ]] && echo "${cpu}%" > "${cg}/cpu.max"
}

configure_ollama() {
    log_info "Configuring Ollama..."
    mkdir -p "${MODEL_STORAGE}"; chmod 755 "${MODEL_STORAGE}"
    cat > /etc/default/ollama << EOF
OLLAMA_HOST=${OLLAMA_HOST}:${OLLAMA_PORT}
OLLAMA_MODELS=${MODEL_STORAGE}
OLLAMA_KEEP_ALIVE=5m
OLLAMA_ORIGINS=*
EOF
    detect_init
    [[ ${INIT} == "systemd" ]] && { gen_systemd_override ollama ${OLLAMA_MEM} ${OLLAMA_CPU}; systemctl daemon-reload; systemctl restart ollama 2>/dev/null || true; }
    [[ ${INIT} == "openrc" ]] && { gen_openrc_limits ollama ${OLLAMA_MEM} ${OLLAMA_CPU}; rc-service ollama restart 2>/dev/null || true; }
    log_success "Ollama configured"
}

configure_webui() {
    log_info "Configuring Open WebUI..."
    [[ -z ${AUTH_KEY} || ${AUTH_KEY} == "auto" ]] && AUTH_KEY=$(openssl rand -hex 32) && log_info "Generated secret key"
    podman stop open-webui 2>/dev/null || true; podman rm -f open-webui 2>/dev/null || true
    ENV=(-e "OLLAMA_BASE_URL=http://host.containers.internal:${OLLAMA_PORT}" -e "WEBUI_SECRET_KEY=${AUTH_KEY}")
    [[ ${AUTH_EN} != "true" ]] && ENV+=(-e "WEBUI_AUTH=False")
    if [[ ${GPU_EN} == "true" && ${GPU_VENDOR} != "none" ]]; then
        case ${GPU_VENDOR} in
            nvidia) ENV+=(--device nvidia.com/gpu=all);;
            amd) ENV+=(--device /dev/kfd --device /dev/dri);;
            intel) ENV+=(--device /dev/dri);;
        esac
    fi
    podman create --name open-webui --restart unless-stopped -p "${WEBUI_HOST}:${WEBUI_PORT}:8080" -v open-webui-data:/app/backend/data -v "${MODEL_STORAGE}:/app/backend/data/models:ro" "${ENV[@]}" ghcr.io/open-webui/open-webui:main
    detect_init
    [[ ${INIT} == "systemd" ]] && { gen_systemd_override open-webui ${WEBUI_MEM} ${WEBUI_CPU}; systemctl daemon-reload; systemctl restart open-webui 2>/dev/null || true; }
    [[ ${INIT} == "openrc" ]] && { gen_openrc_limits open-webui ${WEBUI_MEM} ${WEBUI_CPU}; rc-service open-webui restart 2>/dev/null || true; }
    [[ ${INIT} == "sysvinit" ]] && podman start open-webui
    log_success "Open WebUI configured"
}

case ${1:-configure} in
    configure) load_config || true; apply_defaults; log_info "Storage: ${MODEL_STORAGE}"; log_info "Ollama: ${OLLAMA_HOST}:${OLLAMA_PORT}"; log_info "WebUI: ${WEBUI_HOST}:${WEBUI_PORT}"; configure_ollama; configure_webui; log_success "Done! Ollama: http://${OLLAMA_HOST}:${OLLAMA_PORT} WebUI: http://${WEBUI_HOST}:${WEBUI_PORT}";;
    model-pull) shift; ollama pull "$@";;
    model-remove) shift; ollama rm "$@";;
    model-list) ollama list; du -sh "${MODEL_STORAGE}" 2>/dev/null || true;;
    model-serve) shift; M=$1; P=${2:-8081}; F=$(find "${MODEL_STORAGE}" -name "*${M}*" -type f \( -name "*.gguf" -o -name "*.bin" \) | head -1); [[ -z ${F} ]] && { log_error "Model not found"; exit 1; }; /usr/local/lib/llama.cpp/llama-server -m "${F}" --port "${P}" --host 0.0.0.0;;
    model-stop) pkill -f llama-server 2>/dev/null || true; log_success "Stopped";;
    recommend) /usr/local/bin/cbos-ai-recommend;;
    hardware-info) /usr/local/bin/cbos-ai-hardware-detect | jq .;;
    *) echo "Usage: $0 {configure|model-pull|model-remove|model-list|model-serve|model-stop|recommend|hardware-info}"; exit 1;;
esac