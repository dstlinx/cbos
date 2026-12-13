#!/bin/sh
# Storage Module Status Script
# Outputs JSON status of storage services

set -eu

MODULE_NAME="storage"
LOG_FILE="/var/log/cbos/${MODULE_NAME}-status.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "${LOG_FILE}"
}

mkdir -p "$(dirname "${LOG_FILE}")"

# JSON output helper
json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\//\\\//g; s/\b/\\b/g; s/\f/\\f/g; s/\n/\\n/g; s/\r/\\r/g; s/\t/\\t/g'
}

json_bool() {
    [ "$1" = "true" ] && echo "true" || echo "false"
}

# Check service status
service_active() {
    rc-service "$1" status >/dev/null 2>&1 && echo "true" || echo "false"
}

# Get Samba shares
get_samba_shares() {
    SHARES_JSON=""

    if command -v smbstatus >/dev/null 2>&1; then
        # Get defined shares from smb.conf
        if [ -f /etc/samba/smb.conf ]; then
            SHARE_NAMES=$(grep -E '^\[.+\]' /etc/samba/smb.conf | sed 's/\[//g; s/\]//g' | grep -v '^global$' || true)

            for share in ${SHARE_NAMES}; do
                PATH=$(awk -v share="[${share}]" '$0 ~ share {found=1} found && /^[[:space:]]*path[[:space:]]*=/ {print $3; exit}' /etc/samba/smb.conf)
                BROWSEABLE=$(awk -v share="[${share}]" '$0 ~ share {found=1} found && /^[[:space:]]*browseable[[:space:]]*=/ {print $3; exit}' /etc/samba/smb.conf)
                READONLY=$(awk -v share="[${share}]" '$0 ~ share {found=1} found && /^[[:space:]]*read only[[:space:]]*=/ {print $3; exit}' /etc/samba/smb.conf)

                [ -z "${PATH}" ] && PATH="unknown"
                [ -z "${BROWSEABLE}" ] && BROWSEABLE="true"
                [ -z "${READONLY}" ] && READONLY="false"

                SHARE_JSON=$(printf '{"name":"%s","path":"%s","browseable":%s,"readonly":%s}' \
                    "$(json_escape "${share}")" \
                    "$(json_escape "${PATH}")" \
                    "$(json_bool "${BROWSEABLE}")" \
                    "$(json_bool "${READONLY}")")

                if [ -z "${SHARES_JSON}" ]; then
                    SHARES_JSON="${SHARE_JSON}"
                else
                    SHARES_JSON="${SHARES_JSON},${SHARE_JSON}"
                fi
            done
        fi
    fi

    echo "[${SHARES_JSON}]"
}

# Get NFS exports
get_nfs_exports() {
    EXPORTS_JSON=""

    if command -v showmount >/dev/null 2>&1; then
        # Get exports from showmount
        EXPORTS=$(showmount -e 2>/dev/null | tail -n +2 | awk '{print $1" "$2}' || true)

        for line in ${EXPORTS}; do
            # showmount output parsing is tricky, use /etc/exports instead
            break
        done
    fi

    # Fallback to /etc/exports
    if [ -f /etc/exports ]; then
        while IFS= read -r line; do
            # Skip comments and empty lines
            echo "${line}" | grep -q '^#' && continue
            [ -z "${line}" ] && continue

            # Parse: path clients(options)
            EXPORT_PATH=$(echo "${line}" | awk '{print $1}')
            CLIENTS_OPTS=$(echo "${line}" | cut -d' ' -f2-)

            [ -z "${EXPORT_PATH}" ] && continue

            EXPORT_JSON=$(printf '{"path":"%s","clients_options":"%s"}' \
                "$(json_escape "${EXPORT_PATH}")" \
                "$(json_escape "${CLIENTS_OPTS}")")

            if [ -z "${EXPORTS_JSON}" ]; then
                EXPORTS_JSON="${EXPORT_JSON}"
            else
                EXPORTS_JSON="${EXPORTS_JSON},${EXPORT_JSON}"
            fi
        done < /etc/exports
    fi

    echo "[${EXPORTS_JSON}]"
}

# Get mounted external drives
get_mounted_drives() {
    DRIVES_JSON=""

    CONFIG_FILE="/etc/cbos/modules/storage.yaml"

    if [ -f "${CONFIG_FILE}" ] && command -v yq >/dev/null 2>&1; then
        DRIVE_COUNT=$(yq eval '.drives | length' "${CONFIG_FILE}" 2>/dev/null || echo 0)

        for i in $(seq 0 $((DRIVE_COUNT - 1))); do
            DEVICE=$(yq eval ".drives[${i}].device" "${CONFIG_FILE}")
            MOUNT_POINT=$(yq eval ".drives[${i}].mount_point" "${CONFIG_FILE}")
            FSTYPE=$(yq eval ".drives[${i}].fstype // \"auto\"" "${CONFIG_FILE}")
            OPTIONS=$(yq eval ".drives[${i}].options // \"defaults,noatime\"" "${CONFIG_FILE}")
            AUTO_MOUNT=$(yq eval ".drives[${i}].auto_mount // true" "${CONFIG_FILE}")

            [ "${DEVICE}" = "null" ] && continue
            [ "${MOUNT_POINT}" = "null" ] && continue

            # Check if mounted
            MOUNTED="false"
            if mountpoint -q "${MOUNT_POINT}" 2>/dev/null; then
                MOUNTED="true"
            fi

            # Get actual mount info if mounted
            ACTUAL_FSTYPE=""
            ACTUAL_OPTIONS=""
            if [ "${MOUNTED}" = "true" ]; then
                MOUNT_INFO=$(findmnt -n -o FSTYPE,OPTIONS -T "${MOUNT_POINT}" 2>/dev/null || true)
                ACTUAL_FSTYPE=$(echo "${MOUNT_INFO}" | awk '{print $1}')
                ACTUAL_OPTIONS=$(echo "${MOUNT_INFO}" | cut -d' ' -f2-)
            fi

            DRIVE_JSON=$(printf '{"device":"%s","mount_point":"%s","configured_fstype":"%s","configured_options":"%s","auto_mount":%s,"mounted":%s,"actual_fstype":"%s","actual_options":"%s"}' \
                "$(json_escape "${DEVICE}")" \
                "$(json_escape "${MOUNT_POINT}")" \
                "$(json_escape "${FSTYPE}")" \
                "$(json_escape "${OPTIONS}")" \
                "$(json_bool "${AUTO_MOUNT}")" \
                "$(json_bool "${MOUNTED}")" \
                "$(json_escape "${ACTUAL_FSTYPE}")" \
                "$(json_escape "${ACTUAL_OPTIONS}")")

            if [ -z "${DRIVES_JSON}" ]; then
                DRIVES_JSON="${DRIVE_JSON}"
            else
                DRIVES_JSON="${DRIVES_JSON},${DRIVE_JSON}"
            fi
        done
    fi

    echo "[${DRIVES_JSON}]"
}

# Get WebDAV remotes
get_webdav_remotes() {
    REMOTES_JSON=""

    CONFIG_FILE="/etc/cbos/modules/storage.yaml"

    if [ -f "${CONFIG_FILE}" ] && command -v yq >/dev/null 2>&1; then
        REMOTE_COUNT=$(yq eval '.webdav_remotes | length' "${CONFIG_FILE}" 2>/dev/null || echo 0)

        for i in $(seq 0 $((REMOTE_COUNT - 1))); do
            NAME=$(yq eval ".webdav_remotes[${i}].name" "${CONFIG_FILE}")
            URL=$(yq eval ".webdav_remotes[${i}].url" "${CONFIG_FILE}")
            USER=$(yq eval ".webdav_remotes[${i}].user" "${CONFIG_FILE}")
            MOUNT_POINT=$(yq eval ".webdav_remotes[${i}].mount_point // \"\"" "${CONFIG_FILE}")

            [ "${NAME}" = "null" ] && continue
            [ "${URL}" = "null" ] && continue

            # Check if mounted
            MOUNTED="false"
            if [ -n "${MOUNT_POINT}" ] && [ "${MOUNT_POINT}" != "null" ]; then
                if mountpoint -q "${MOUNT_POINT}" 2>/dev/null; then
                    MOUNTED="true"
                fi
            fi

            REMOTE_JSON=$(printf '{"name":"%s","url":"%s","user":"%s","mount_point":"%s","mounted":%s}' \
                "$(json_escape "${NAME}")" \
                "$(json_escape "${URL}")" \
                "$(json_escape "${USER}")" \
                "$(json_escape "${MOUNT_POINT}")" \
                "$(json_bool "${MOUNTED}")")

            if [ -z "${REMOTES_JSON}" ]; then
                REMOTES_JSON="${REMOTE_JSON}"
            else
                REMOTES_JSON="${REMOTES_JSON},${REMOTE_JSON}"
            fi
        done
    fi

    echo "[${REMOTES_JSON}]"
}

# Get active Samba connections
get_samba_connections() {
    CONNECTIONS_JSON=""

    if command -v smbstatus >/dev/null 2>&1; then
        # smbstatus -b for brief connection list
        CONNECTIONS=$(smbstatus -b 2>/dev/null | tail -n +4 | head -n -1 || true)

        COUNT=0
        echo "${CONNECTIONS}" | while IFS= read -r line; do
            [ -z "${line}" ] && continue

            PID=$(echo "${line}" | awk '{print $1}')
            USER=$(echo "${line}" | awk '{print $2}')
            GROUP=$(echo "${line}" | awk '{print $3}')
            MACHINE=$(echo "${line}" | awk '{print $4}')
            SERVICE=$(echo "${line}" | awk '{print $5}')

            [ -z "${PID}" ] && continue

            CONN_JSON=$(printf '{"pid":%s,"user":"%s","group":"%s","machine":"%s","service":"%s"}' \
                "${PID}" \
                "$(json_escape "${USER}")" \
                "$(json_escape "${GROUP}")" \
                "$(json_escape "${MACHINE}")" \
                "$(json_escape "${SERVICE}")")

            if [ ${COUNT} -eq 0 ]; then
                CONNECTIONS_JSON="${CONN_JSON}"
            else
                CONNECTIONS_JSON="${CONNECTIONS_JSON},${CONN_JSON}"
            fi
            COUNT=$((COUNT + 1))
        done
    fi

    echo "[${CONNECTIONS_JSON}]"
}

# Main status collection
log "Collecting storage module status..."

SAMBA_ACTIVE=$(service_active samba)
NFS_ACTIVE=$(service_active nfs)
RPCBIND_ACTIVE=$(service_active rpcbind)
AUTO_MOUNT_ACTIVE=$(service_active cbos-storage-auto-mount)

SAMBA_SHARES=$(get_samba_shares)
NFS_EXPORTS=$(get_nfs_exports)
MOUNTED_DRIVES=$(get_mounted_drives)
WEBDAV_REMOTES=$(get_webdav_remotes)
SAMBA_CONNECTIONS=$(get_samba_connections)

# Output JSON
cat << JSON_EOF
{
  "module": "${MODULE_NAME}",
  "timestamp": "$(date -Iseconds)",
  "services": {
    "samba": $(json_bool "${SAMBA_ACTIVE}"),
    "nfs": $(json_bool "${NFS_ACTIVE}"),
    "rpcbind": $(json_bool "${RPCBIND_ACTIVE}"),
    "auto_mount": $(json_bool "${AUTO_MOUNT_ACTIVE}")
  },
  "samba": {
    "shares": ${SAMBA_SHARES},
    "connections": ${SAMBA_CONNECTIONS}
  },
  "nfs": {
    "exports": ${NFS_EXPORTS}
  },
  "drives": {
    "mounted": ${MOUNTED_DRIVES}
  },
  "webdav": {
    "remotes": ${WEBDAV_REMOTES}
  }
}
JSON_EOF

log "Status collection complete"