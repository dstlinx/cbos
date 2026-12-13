#!/bin/bash
# AI Module Status Script - JSON output

set -euo pipefail

MODULE="ai"; MARKER="/etc/cbos/modules/${MODULE}.installed"; STORAGE="/var/lib/cbos/ai-models"
HW_DETECT="/usr/local/bin/cbos-ai-hardware-detect"

detect_init() { [[ -f /proc/1/comm ]] && grep -q systemd /proc/1/comm && echo systemd || command -v rc-service &>/dev/null && echo openrc || echo sysvinit; }
svc_sys() { systemctl is-active --quiet "$1" 2>/dev/null && echo running || systemctl is-enabled --quiet "$1" 2>/dev/null && echo stopped || echo disabled; }
svc_rc() { rc-service "$1" status 2>/dev/null | grep -q started && echo running || rc-update show default | grep -q "^$1$" && echo stopped || echo disabled; }

ollama_models() { command -v ollama &>/dev/null && curl -sf http://localhost:11434/api/tags 2>/dev/null | jq '.models // []' || echo "[]"; }
model_details() { local m=$1 d="[]"; echo "${m}" | jq -c '.[]' | while read r; do n=$(echo "$r"|jq -r .name); sz=$(echo "$r"|jq -r .size); md=$(echo "$r"|jq -r .modified_at); dg=$(echo "$r"|jq -r .det); dj=$(ollama show "$n" --json 2>/dev/null || echo "{}"); fam=$(echo "$dj"|jq -r '.model_info.family//"unknown"'); ps=$(echo "$dj"|jq -r '.model_info.parameter_size//"unknown"'); ql=$(echo "$dj"|jq -r '.model_info.quantization_level//"unknown"'); echo "$r"|jq --arg f "$fam" --arg p "$ps" --arg q "$ql" '.+{family:$f,parameter_size:$p,quantization:$q}'; done | jq -s .; }

sys_res() { rt=$(grep MemTotal /proc/meminfo|awk '{print $2}'); ra=$(grep MemAvailable /proc/meminfo|awk '{print $2}'); ru=$((rt-ra)); cc=$(nproc); ld=$(cut -d' ' -f1 /proc/loadavg); du=0; da=0; [[ -d ${STORAGE} ]] && du=$(df "${STORAGE}"|tail -1|awk '{print $3}') && da=$(df "${STORAGE}"|tail -1|awk '{print $4}'); jq -n --argjson rt $((rt/1024)) --argjson ru $((ru/1024)) --argjson ra $((ra/1024)) --argjson cc ${cc} --arg ld "${ld}" --argjson du $((du/1024)) --argjson da $((da/1024)) '{memory_mb:{total:$rt,used:$ru,available:$ra},cpu:{cores:$cc,load_1m:($ld|tonumber)},disk_mb:{used:$du,available:$da}}'; }

gpu_info() { local gj="{}"; command -v nvidia-smi &>/dev/null && { gc=$(nvidia-smi --query-gpu=count --format=csv,noheader,nounits 2>/dev/null|head -1); gi=$(nvidia-smi --query-gpu=index,name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu --format=csv,noheader,nounits 2>/dev/null); gs="[]"; echo "$gi"|while IFS=',' read -r ix nm mt mu mf ut tp; do gs=$(echo "$gs"|jq --arg ix "$(echo ${ix}|xargs)" --arg nm "$(echo ${nm}|xargs)" --argjson mt "$(echo ${mt}|xargs)" --argjson mu "$(echo ${mu}|xargs)" --argjson mf "$(echo ${mf}|xargs)" --argjson ut "$(echo ${ut}|xargs)" --argjson tp "$(echo ${tp}|xargs)" '.+[{index:($ix|tonumber),name:$nm,memory_mb:{total:$mt,used:$mu,free:$mf},utilization_percent:$ut,temperature_c:$tp}]'); done; gj=$(jq -n --arg v nvidia --argjson c "$gc" --argjson g "$gs" '{vendor:$v,count:($c|tonumber),devices:$g}'); } || command -v rocm-smi &>/dev/null && gj=$(jq -n --arg v amd '{vendor:$v,count:1}') || command -v intel_gpu_top &>/dev/null && gj=$(jq -n --arg v intel '{vendor:$v,count:1}') || gj=$(jq -n '{vendor:"none",count:0}'); echo "$gj"; }

webui_status() { local ws="{}"; podman container exists open-webui 2>/dev/null && { cs=$(podman container inspect open-webui --format '{{.State.Status}}' 2>/dev/null); ch=$(podman container inspect open-webui --format '{{.State.Health.Status}}' 2>/dev/null || echo unknown); sa=$(podman container inspect open-webui --format '{{.State.StartedAt}}' 2>/dev/null); ws=$(jq -n --arg s "$cs" --arg h "$ch" --arg a "$sa" '{running:true,status:$s,health:$h,started_at:$a}'); } || ws=$(jq -n '{running:false,status:"not_deployed"}'); echo "$ws"; }

INST=false; IA=""; V=""
[[ -f ${MARKER} ]] && { INST=true; IA=$(grep installed_at: "${MARKER}"|cut -d' ' -f2-|tr -d '"'); V=$(grep version: "${MARKER}"|cut -d' ' -f2-|tr -d '"'); }
INIT=$(detect_init)
OS=$(svc_sys ollama 2>/dev/null || svc_rc ollama 2>/dev/null || echo unknown)
WS=$(svc_sys open-webui 2>/dev/null || svc_rc open-webui 2>/dev/null || echo unknown)
MJ=$(ollama_models)
MD=$(model_details "${MJ}")
HW=$(${HW_DETECT} 2>/dev/null || echo '{}')
RS=$(sys_res)
GI=$(gpu_info)
WU=$(webui_status)

jq -n --arg m "${MODULE}" --argjson i "${INST}" --arg ia "${IA}" --arg v "${V}" --arg is "${INIT}" --arg os "${OS}" --arg ws "${WS}" --argjson md "${MD}" --argjson hw "${HW}" --argjson rs "${RS}" --argjson gi "${GI}" --argjson wu "${WU}" '{module:$m,installed:$i,installed_at:$ia,version:$v,init_system:$is,services:{ollama:{status:$os},open_webui:{status:$ws}},models:$md,hardware:$hw,resources:$rs,gpu:$gi,open_webui:$wu,timestamp:now|todateiso8601}'