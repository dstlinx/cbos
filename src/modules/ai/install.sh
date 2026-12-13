#!/bin/bash
# AI Module Install Script
# Installs Ollama, llama.cpp, Open WebUI, and dependencies

set -euo pipefail

# Source common functions
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../common.sh" 2>/dev/null || true

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# Configuration
MODULE_NAME="ai"
INSTALL_MARKER="/etc/cbos/modules/${MODULE_NAME}.installed"
CONFIG_FILE="/etc/cbos/modules/${MODULE_NAME}.yaml"
MODEL_STORAGE="/var/lib/cbos/ai-models"
OLLAMA_VERSION="${OLLAMA_VERSION:-latest}"
LLAMA_CPP_VERSION="${LLAMA_CPP_VERSION:-b4471}"  # Specific commit for reproducibility

# Detect init system
detect_init_system() {
    if [[ -f /proc/1/comm ]] && grep -q "systemd" /proc/1/comm; then
        echo "systemd"
    elif command -v rc-service &>/dev/null; then
        echo "openrc"
    else
        echo "sysvinit"
    fi
}

INIT_SYSTEM=$(detect_init_system)
log_info "Detected init system: ${INIT_SYSTEM}"

# Check if already installed
if [[ -f "${INSTALL_MARKER}" ]]; then
    log_warn "AI module already installed. Use remove.sh first or run configure.sh to reconfigure."
    exit 0
fi

# Create directories
log_info "Creating directories..."
mkdir -p "${MODEL_STORAGE}"
mkdir -p /etc/cbos/modules
mkdir -p /usr/local/bin
mkdir -p /usr/local/lib/llama.cpp

# Install system dependencies
log_info "Installing system dependencies..."
apk update
apk add --no-cache \
    curl \
    jq \
    python3 \
    py3-pip \
    git \
    build-base \
    cmake \
    linux-headers \
    podman \
    podman-compose \
    bash \
    coreutils \
    findutils \
    grep \
    sed \
    awk

# Install Python packages for embeddings and AI utilities
log_info "Installing Python AI packages..."
pip3 install --no-cache-dir --break-system-packages \
    llama-cpp-python \
    huggingface-hub \
    sentence-transformers \
    numpy \
    requests \
    pyyaml \
    tqdm

# Install Ollama
log_info "Installing Ollama..."
if command -v ollama &>/dev/null; then
    log_info "Ollama already installed: $(ollama --version)"
else
    # Download and install Ollama binary
    curl -fsSL https://ollama.com/install.sh | sh

    # Verify installation
    if command -v ollama &>/dev/null; then
        log_success "Ollama installed: $(ollama --version)"
    else
        log_error "Failed to install Ollama"
        exit 1
    fi
fi

# Install llama.cpp
log_info "Installing llama.cpp..."
LLAMA_CPP_DIR="/usr/local/lib/llama.cpp"
if [[ -f "${LLAMA_CPP_DIR}/llama-cli" ]] || [[ -f "${LLAMA_CPP_DIR}/main" ]]; then
    log_info "llama.cpp already compiled"
else
    log_info "Cloning and building llama.cpp..."
    cd /tmp
    git clone --depth 1 --branch master https://github.com/ggerganov/llama.cpp.git
    cd llama.cpp

    # Detect hardware for build optimization
    CPU_FLAGS=$(lscpu | grep -i flags | head -1 | cut -d: -f2 || echo "")
    CMAKE_ARGS="-DLLAMA_CURL=ON"

    if echo "${CPU_FLAGS}" | grep -qi "avx2"; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_AVX2=ON"
        log_info "AVX2 detected, enabling AVX2 optimizations"
    fi
    if echo "${CPU_FLAGS}" | grep -qi "avx512"; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_AVX512=ON"
        log_info "AVX512 detected, enabling AVX512 optimizations"
    fi
    if echo "${CPU_FLAGS}" | grep -qi "amx"; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_AMX=ON"
        log_info "AMX detected, enabling AMX optimizations"
    fi
    if echo "${CPU_FLAGS}" | grep -qi "neon"; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_NEON=ON"
        log_info "NEON detected, enabling NEON optimizations"
    fi

    # Check for GPU
    if command -v nvidia-smi &>/dev/null; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_CUDA=ON"
        log_info "NVIDIA GPU detected, enabling CUDA support"
    elif command -v rocminfo &>/dev/null; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_HIPBLAS=ON"
        log_info "AMD GPU detected, enabling HIPBLAS support"
    elif command -v intel_gpu_top &>/dev/null; then
        CMAKE_ARGS="${CMAKE_ARGS} -DLLAMA_SYCL=ON"
        log_info "Intel GPU detected, enabling SYCL support"
    fi

    mkdir -p build
    cd build
    cmake ${CMAKE_ARGS} ..
    cmake --build . --config Release -j$(nproc)

    # Install binaries
    cp -f llama-cli "${LLAMA_CPP_DIR}/" 2>/dev/null || cp -f main "${LLAMA_CPP_DIR}/" 2>/dev/null || true
    cp -f llama-embedding "${LLAMA_CPP_DIR}/" 2>/dev/null || true
    cp -f llama-server "${LLAMA_CPP_DIR}/" 2>/dev/null || true
    cp -f libllama*.so "${LLAMA_CPP_DIR}/" 2>/dev/null || true
    cp -f libllama*.dylib "${LLAMA_CPP_DIR}/" 2>/dev/null || true

    # Create symlinks
    ln -sf "${LLAMA_CPP_DIR}/llama-cli" /usr/local/bin/llama-cli 2>/dev/null || ln -sf "${LLAMA_CPP_DIR}/main" /usr/local/bin/llama-cli 2>/dev/null || true
    ln -sf "${LLAMA_CPP_DIR}/llama-embedding" /usr/local/bin/llama-embedding 2>/dev/null || true
    ln -sf "${LLAMA_CPP_DIR}/llama-server" /usr/local/bin/llama-server 2>/dev/null || true

    log_success "llama.cpp built and installed"
fi

# Deploy Open WebUI via Podman
log_info "Deploying Open WebUI..."
if podman container exists open-webui 2>/dev/null; then
    log_info "Open WebUI container already exists"
else
    # Pull the image
    podman pull ghcr.io/open-webui/open-webui:main

    # Create container with persistent storage
    podman create \
        --name open-webui \
        --restart unless-stopped \
        -p 8080:8080 \
        -v open-webui-data:/app/backend/data \
        -v "${MODEL_STORAGE}:/app/backend/data/models:ro" \
        -e OLLAMA_BASE_URL=http://host.containers.internal:11434 \
        -e WEBUI_SECRET_KEY="$(openssl rand -hex 32)" \
        ghcr.io/open-webui/open-webui:main

    log_success "Open WebUI container created"
fi

# Create hardware detection script
log_info "Creating hardware detection script..."
cat > /usr/local/bin/cbos-ai-hardware-detect << 'HW_EOF'
#!/bin/bash
# Hardware Detection for AI Module
# Outputs JSON with hardware capabilities

set -euo pipefail

detect_cpu_features() {
    local flags=""
    if [[ -f /proc/cpuinfo ]]; then
        flags=$(grep -m1 "^flags" /proc/cpuinfo | cut -d: -f2- | tr ' ' '\n' | sort -u | tr '\n' ' ')
    fi
    echo "${flags}"
}

detect_ram_mb() {
    local ram_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
    echo $((ram_kb / 1024))
}

detect_gpu() {
    local gpu_info="{}"

    if command -v nvidia-smi &>/dev/null; then
        local gpu_count=$(nvidia-smi --query-gpu=count --format=csv,noheader,nounits 2>/dev/null | head -1)
        local gpu_name=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)
        local gpu_mem=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1)
        gpu_info=$(jq -n \
            --arg vendor "nvidia" \
            --arg count "${gpu_count}" \
            --arg name "${gpu_name}" \
            --arg mem "${gpu_mem}" \
            '{vendor: $vendor, count: ($count|tonumber), name: $name, memory_mb: ($mem|tonumber)}')
    elif command -v rocm-smi &>/dev/null; then
        local gpu_count=$(rocm-smi --showid --csv 2>/dev/null | tail -n +2 | wc -l)
        gpu_info=$(jq -n \
            --arg vendor "amd" \
            --arg count "${gpu_count}" \
            '{vendor: $vendor, count: ($count|tonumber)}')
    elif command -v intel_gpu_top &>/dev/null; then
        gpu_info=$(jq -n \
            --arg vendor "intel" \
            '{vendor: $vendor, count: 1}')
    fi

    echo "${gpu_info}"
}

detect_os() {
    local os="unknown"
    local arch=$(uname -m)
    if [[ -f /etc/os-release ]]; then
        os=$(grep ^ID= /etc/os-release | cut -d= -f2 | tr -d '"')
    fi
    echo "{\"os\": \"${os}\", \"arch\": \"${arch}\"}"
}

main() {
    local cpu_flags=$(detect_cpu_features)
    local ram_mb=$(detect_ram_mb)
    local gpu=$(detect_gpu)
    local os_info=$(detect_os)

    local features="[]"
    for feature in avx2 avx512 amx neon sse4.2; do
        if echo "${cpu_flags}" | grep -qi "${feature}"; then
            features=$(echo "${features}" | jq --arg f "${feature}" '. + [$f]')
        fi
    done

    jq -n \
        --argjson ram "${ram_mb}" \
        --argjson features "${features}" \
        --argjson gpu "${gpu}" \
        --argjson os "${os_info}" \
        --arg cpu_flags "${cpu_flags}" \
        '{
            ram_mb: $ram,
            cpu_features: $features,
            cpu_flags_raw: $cpu_flags,
            gpu: $gpu,
            os: $os
        }'
}

main "$@"
HW_EOF

chmod +x /usr/local/bin/cbos-ai-hardware-detect

# Create model recommendation script
log_info "Creating model recommendation engine..."
cat > /usr/local/bin/cbos-ai-recommend << 'REC_EOF'
#!/bin/bash
# Model Recommendation Engine
# Recommends models based on hardware capabilities

set -euo pipefail

RECOMMENDATIONS_FILE="/usr/local/share/cbos/ai-model-recommendations.yaml"
HARDWARE_DETECT="/usr/local/bin/cbos-ai-hardware-detect"

# Default recommendations (embedded as fallback)
get_default_recommendations() {
    cat << 'EOF'
recommendations:
  - ram_mb: 2048
    models: []
    note: "Insufficient RAM for local inference"
    quantization: "none"
  - ram_mb: 4096
    models:
      - "tinyllama:1.1b-q4"
      - "phi-2:2.7b-q4"
    quantization: "q4"
    note: "Lightweight models only"
  - ram_mb: 8192
    models:
      - "llama3:8b-q4"
      - "phi3:mini-q4"
      - "gemma:2b-q4"
      - "mistral:7b-q4"
    quantization: "q4"
    note: "Good for 7-8B parameter models at q4"
  - ram_mb: 16384
    models:
      - "llama3:70b-q4"
      - "mixtral:8x7b-q4"
      - "llama3:8b-q8"
      - "codellama:13b-q4"
      - "nemotron-3-8b-q4"
    quantization: "q4"
    note: "Can run 70B q4 or 8B q8 models"
  - ram_mb: 32768
    models:
      - "llama3:70b-q8"
      - "mixtral:8x7b-q6"
      - "deepseek-coder:33b-q4"
      - "command-r:35b-q4"
    quantization: "q4-q6"
    note: "High-end models at higher quantization"
  - ram_mb: 65536
    models:
      - "llama3:70b-q8"
      - "mixtral:8x7b-q8"
      - "deepseek-coder:33b-q6"
      - "command-r-plus:104b-q4"
    quantization: "q4-q8"
    note: "Best quality quantization for large models"
EOF
}

# Load recommendations from file or use defaults
if [[ -f "${RECOMMENDATIONS_FILE}" ]]; then
    RECS=$(cat "${RECOMMENDATIONS_FILE}")
else
    RECS=$(get_default_recommendations)
fi

# Get hardware info
HW_JSON=$("${HARDWARE_DETECT}")
RAM_MB=$(echo "${HW_JSON}" | jq -r '.ram_mb')
CPU_FEATURES=$(echo "${HW_JSON}" | jq -r '.cpu_features | join(",")')
GPU_VENDOR=$(echo "${HW_JSON}" | jq -r '.gpu.vendor // "none"')
GPU_COUNT=$(echo "${HW_JSON}" | jq -r '.gpu.count // 0')

# Find matching recommendation tier
TIER=$(echo "${RECS}" | jq --argjson ram "${RAM_MB}" '
    .recommendations
    | map(select(.ram_mb <= $ram))
    | max_by(.ram_mb)
')

if [[ -z "${TIER}" || "${TIER}" == "null" ]]; then
    TIER=$(echo "${RECS}" | jq '.recommendations[0]')
fi

# Output recommendation
echo "${TIER}" | jq --arg ram "${RAM_MB}" --arg cpu "${CPU_FEATURES}" --arg gpu_vendor "${GPU_VENDOR}" --arg gpu_count "${GPU_COUNT}" '
    . + {
        detected_ram_mb: ($ram | tonumber),
        cpu_features: $cpu,
        gpu_vendor: $gpu_vendor,
        gpu_count: ($gpu_count | tonumber),
        timestamp: now | todateiso8601
    }
'
REC_EOF

chmod +x /usr/local/bin/cbos-ai-recommend

# Create main cbos-ai command wrapper
log_info "Creating cbos-ai command wrapper..."
cat > /usr/local/bin/cbos-ai << 'CBOS_AI_EOF'
#!/bin/bash
# CBOS AI Module Command Interface

set -euo pipefail

MODULE_DIR="/usr/local/lib/cbos/modules/ai"
CONFIG_FILE="/etc/cbos/modules/ai.yaml"
MODEL_STORAGE="/var/lib/cbos/ai-models"

usage() {
    cat << 'USAGE_EOF'
Usage: cbos-ai <command> [args...]

Commands:
  model-pull <model>     Pull a model from Ollama registry
  model-remove <model>   Remove a local model
  model-list             List installed models with sizes
  model-serve <model>    Serve a model via llama.cpp server
  model-stop             Stop all model servers
  recommend              Show model recommendations for this hardware
  hardware-info          Show detected hardware capabilities
  status                 Show service status
  configure              Regenerate configurations
  help                   Show this help

Examples:
  cbos-ai model-pull llama3:8b-q4
  cbos-ai model-list
  cbos-ai recommend
  cbos-ai hardware-info
USAGE_EOF
}

cmd_model_pull() {
    local model="${1:-}"
    if [[ -z "${model}" ]]; then
        echo "Error: Model name required" >&2
        usage
        exit 1
    fi
    log_info "Pulling model: ${model}"
    ollama pull "${model}"
}

cmd_model_remove() {
    local model="${1:-}"
    if [[ -z "${model}" ]]; then
        echo "Error: Model name required" >&2
        usage
        exit 1
    fi
    log_info "Removing model: ${model}"
    ollama rm "${model}"
}

cmd_model_list() {
    log_info "Installed models:"
    ollama list
    echo ""
    log_info "Model storage usage:"
    du -sh "${MODEL_STORAGE}" 2>/dev/null || echo "No model storage found"
}

cmd_model_serve() {
    local model="${1:-}"
    local port="${2:-8081}"
    if [[ -z "${model}" ]]; then
        echo "Error: Model name required" >&2
        usage
        exit 1
    fi
    log_info "Starting llama.cpp server for ${model} on port ${port}"
    # Find model file
    local model_file=$(find "${MODEL_STORAGE}" -name "*${model}*" -type f \( -name "*.gguf" -o -name "*.bin" \) | head -1)
    if [[ -z "${model_file}" ]]; then
        log_error "Model file not found for ${model}. Use 'ollama pull' first or specify GGUF path."
        exit 1
    fi
    /usr/local/lib/llama.cpp/llama-server -m "${model_file}" --port "${port}" --host 0.0.0.0
}

cmd_model_stop() {
    log_info "Stopping all model servers..."
    pkill -f "llama-server" 2>/dev/null || true
    log_success "Model servers stopped"
}

cmd_recommend() {
    /usr/local/bin/cbos-ai-recommend
}

cmd_hardware_info() {
    /usr/local/bin/cbos-ai-hardware-detect | jq .
}

cmd_status() {
    echo "=== Ollama ==="
    if systemctl is-active --quiet ollama 2>/dev/null || rc-service ollama status 2>/dev/null; then
        echo "Status: Running"
        ollama list 2>/dev/null | head -20
    else
        echo "Status: Stopped"
    fi
    echo ""
    echo "=== Open WebUI ==="
    if podman container exists open-webui 2>/dev/null; then
        podman container inspect open-webui --format 'Status: {{.State.Status}}'
    else
        echo "Status: Not deployed"
    fi
    echo ""
    echo "=== Hardware ==="
    /usr/local/bin/cbos-ai-hardware-detect | jq .
}

cmd_configure() {
    "${MODULE_DIR}/configure.sh"
}

log_info() { echo -e "\033[0;34m[INFO]\033[0m $*"; }
log_success() { echo -e "\033[0;32m[SUCCESS]\033[0m $*"; }
log_error() { echo -e "\033[0;31m[ERROR]\033[0m $*"; }

main() {
    local cmd="${1:-help}"
    shift || true

    case "${cmd}" in
        model-pull) cmd_model_pull "$@" ;;
        model-remove) cmd_model_remove "$@" ;;
        model-list) cmd_model_list "$@" ;;
        model-serve) cmd_model_serve "$@" ;;
        model-stop) cmd_model_stop "$@" ;;
        recommend) cmd_recommend "$@" ;;
        hardware-info) cmd_hardware_info "$@" ;;
        status) cmd_status "$@" ;;
        configure) cmd_configure "$@" ;;
        help|--help|-h) usage ;;
        *) echo "Unknown command: ${cmd}"; usage; exit 1 ;;
    esac
}

main "$@"
CBOS_AI_EOF

chmod +x /usr/local/bin/cbos-ai

# Create systemd service for Ollama
log_info "Creating systemd service for Ollama..."
cat > /etc/systemd/system/ollama.service << 'OLLAMA_SERVICE_EOF'
[Unit]
Description=Ollama API Server
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
User=root
Environment=OLLAMA_HOST=0.0.0.0:11434
Environment=OLLAMA_MODELS=/var/lib/cbos/ai-models
Environment=OLLAMA_KEEP_ALIVE=5m
ExecStart=/usr/local/bin/ollama serve
Restart=always
RestartSec=3
LimitNOFILE=65536
LimitMEMLOCK=infinity

# Resource limits (configured via configure.sh)
# MemoryMax=8G
# CPUQuota=200%

[Install]
WantedBy=multi-user.target
OLLAMA_SERVICE_EOF

# Create systemd service for Open WebUI (runs via podman)
cat > /etc/systemd/system/open-webui.service << 'OWUI_SERVICE_EOF'
[Unit]
Description=Open WebUI
After=network-online.target ollama.service
Wants=network-online.target ollama.service

[Service]
Type=exec
User=root
ExecStartPre=-/usr/bin/podman rm -f open-webui
ExecStart=/usr/bin/podman run --rm --name open-webui \
    -p 8080:8080 \
    -v open-webui-data:/app/backend/data \
    -v /var/lib/cbos/ai-models:/app/backend/data/models:ro \
    -e OLLAMA_BASE_URL=http://host.containers.internal:11434 \
    ghcr.io/open-webui/open-webui:main
ExecStop=/usr/bin/podman stop open-webui
Restart=always
RestartSec=5

# Resource limits (configured via configure.sh)
# MemoryMax=2G
# CPUQuota=200%

[Install]
WantedBy=multi-user.target
OWUI_SERVICE_EOF

# Create OpenRC service files if using OpenRC
if [[ "${INIT_SYSTEM}" == "openrc" ]]; then
    log_info "Creating OpenRC service files..."

    cat > /etc/init.d/ollama << 'OLLAMA_OPENRC_EOF'
#!/sbin/openrc-run
name="Ollama API Server"
description="Ollama LLM API Server"
command="/usr/local/bin/ollama"
command_args="serve"
command_background=true
pidfile="/run/ollama.pid"
output_log="/var/log/ollama.log"
error_log="/var/log/ollama.error.log"

depend() {
    need net
    after firewall
}

start_pre() {
    export OLLAMA_HOST="0.0.0.0:11434"
    export OLLAMA_MODELS="/var/lib/cbos/ai-models"
    export OLLAMA_KEEP_ALIVE="5m"
    checkpath -d -m 0755 -o root:root /run/ollama
}
OLLAMA_OPENRC_EOF
    chmod +x /etc/init.d/ollama

    cat > /etc/init.d/open-webui << 'OWUI_OPENRC_EOF'
#!/sbin/openrc-run
name="Open WebUI"
description="Open WebUI for LLMs"
command="/usr/bin/podman"
command_args="run --rm --name open-webui -p 8080:8080 -v open-webui-data:/app/backend/data -v /var/lib/cbos/ai-models:/app/backend/data/models:ro -e OLLAMA_BASE_URL=http://host.containers.internal:11434 ghcr.io/open-webui/open-webui:main"
command_background=true
pidfile="/run/open-webui.pid"
output_log="/var/log/open-webui.log"
error_log="/var/log/open-webui.error.log"

depend() {
    need net ollama
    after firewall
}
OWUI_OPENRC_EOF
    chmod +x /etc/init.d/open-webui
fi

# Enable and start services
log_info "Enabling and starting services..."
if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
    systemctl daemon-reload
    systemctl enable ollama
    systemctl enable open-webui
    systemctl start ollama
    # Give ollama time to start
    sleep 3
    systemctl start open-webui
elif [[ "${INIT_SYSTEM}" == "openrc" ]]; then
    rc-update add ollama default
    rc-update add open-webui default
    rc-service ollama start
    sleep 3
    rc-service open-webui start
fi

# Wait for Ollama to be ready
log_info "Waiting for Ollama to be ready..."
for i in {1..30}; do
    if curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then
        log_success "Ollama is ready"
        break
    fi
    sleep 1
done

# Create installed marker
log_info "Creating installation marker..."
cat > "${INSTALL_MARKER}" << MARKER_EOF
installed_at: "$(date -Iseconds)"
version: "1.0.0"
install_script: "install.sh"
MARKER_EOF

# Copy module files to persistent location
mkdir -p /usr/local/lib/cbos/modules/ai
cp "${SCRIPT_DIR}/module.yaml" /usr/local/lib/cbos/modules/ai/
cp "${SCRIPT_DIR}/configure.sh" /usr/local/lib/cbos/modules/ai/ 2>/dev/null || true
cp "${SCRIPT_DIR}/remove.sh" /usr/local/lib/cbos/modules/ai/ 2>/dev/null || true
cp "${SCRIPT_DIR}/status.sh" /usr/local/lib/cbos/modules/ai/ 2>/dev/null || true

log_success "AI module installation complete!"
log_info "Access Open WebUI at: http://localhost:8080"
log_info "Ollama API at: http://localhost:11434"
log_info "Use 'cbos-ai recommend' to see model recommendations for your hardware"
log_info "Use 'cbos-ai model-pull <model>' to download models"