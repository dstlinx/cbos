#!/bin/sh
# Storage Module Configure Script
# Generates configs from /etc/cbos/modules/storage.yaml

set -eu

MODULE_NAME="storage"
CONFIG_FILE="/etc/cbos/modules/${MODULE_NAME}.yaml"
MODULE_DIR="/etc/cbos/modules/${MODULE_NAME}"
LOG_FILE="/var/log/cbos/${MODULE_NAME}-configure.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "${LOG_FILE}"
}

error() {
    log "ERROR: $*" >&2
    exit 1
}

usage() {
    cat << 'USAGE_EOF'
Usage: configure.sh [subcommand] [options]

Subcommands:
  (no subcommand)    Regenerate all configs from storage.yaml
  share-add <name> <path> [browseable] [readonly] [valid_users]  Add Samba share
  share-remove <name>                        Remove Samba share
  nfs-add <path> <clients> [options]         Add NFS export
  nfs-remove <path>                          Remove NFS export
  webdav-add <name> <url> <user> <pass>      Add WebDAV remote
  webdav-remove <name>                       Remove WebDAV remote
  drives-add <device> <mount> [fstype] [opts] [auto]  Add auto-mount drive
  drives-remove <device>                     Remove auto-mount drive
  reload                                       Reload all services after config change

Config file: /etc/cbos/modules/storage.yaml
USAGE_EOF
    exit 1
}

mkdir -p "$(dirname "${LOG_FILE}")"
mkdir -p "${MODULE_DIR}"

# Check for yq (YAML parser)
if ! command -v yq >/dev/null 2>&1; then
    log "Installing yq for YAML parsing..."
    apk add --no-cache yq >> "${LOG_FILE}" 2>&1 || error "Failed to install yq"
fi

# Ensure config file exists
if [ ! -f "${CONFIG_FILE}" ]; then
    log "Creating default config file..."
    cat > "${CONFIG_FILE}" << 'CONFIG_EOF'
# CBOS Storage Module Configuration

# Samba shares
shares:
  # - name: "data"
  #   path: "/mnt/storage/data"
  #   browseable: true
  #   readonly: false
  #   valid_users: "@storage"
  #   create_mask: "0660"
  #   directory_mask: "0770"

# NFS exports
nfs_exports:
  # - path: "/mnt/storage/nfs"
  #   clients: "192.168.1.0/24"
  #   options: "rw,sync,no_subtree_check,no_root_squash"

# WebDAV remotes (rclone)
webdav_remotes:
  # - name: "nextcloud"
  #   url: "https://cloud.example.com/remote.php/dav/files/user/"
  #   user: "username"
  #   pass: "password"  # Use rclone obscure for production
  #   mount_point: "/mnt/webdav/nextcloud"

# External drives for auto-mount
drives:
  # - device: "/dev/sda1"
  #   mount_point: "/mnt/storage/data"
  #   fstype: "ext4"
  #   options: "defaults,noatime"
  #   auto_mount: true
CONFIG_EOF
fi

# Main configuration regeneration
regenerate_all() {
    log "Regenerating all configurations from ${CONFIG_FILE}..."

    # Regenerate Samba config
    regenerate_smb_conf

    # Regenerate NFS exports
    regenerate_exports

    # Regenerate rclone config
    regenerate_rclone

    # Reload services
    reload_services

    log "Configuration regeneration complete"
}

regenerate_smb_conf() {
    log "Regenerating smb.conf..."

    cat > /etc/samba/smb.conf << 'SMB_EOF'
[global]
    workgroup = WORKGROUP
    server string = CBOS Storage Server
    security = user
    map to guest = never
    encrypt passwords = yes
    smb encrypt = required
    min protocol = SMB2
    max protocol = SMB3
    server min protocol = SMB2
    server max protocol = SMB3
    lanman auth = no
    ntlm auth = no
    client lanman auth = no
    client ntlmv2 auth = yes
    client use spnego = yes
    client signing = required
    server signing = required

    # Logging
    log file = /var/log/samba/log.%m
    max log size = 1000
    logging = file

    # Performance
    socket options = TCP_NODELAY IPTOS_LOWDELAY SO_RCVBUF=131072 SO_SNDBUF=131072
    read raw = yes
    write raw = yes
    oplocks = yes
    level2 oplocks = yes

    # Security
    restrict anonymous = 2
    hosts allow = 127.0.0.1 10.0.0.0/8 192.168.0.0/16 172.16.0.0/12
    hosts deny = ALL

SMB_EOF

    # Add shares from config
    SHARE_COUNT=$(yq eval '.shares | length' "${CONFIG_FILE}" 2>/dev/null || echo 0)

    for i in $(seq 0 $((SHARE_COUNT - 1))); do
        NAME=$(yq eval ".shares[${i}].name" "${CONFIG_FILE}")
        PATH=$(yq eval ".shares[${i}].path" "${CONFIG_FILE}")
        BROWSEABLE=$(yq eval ".shares[${i}].browseable // true" "${CONFIG_FILE}")
        READONLY=$(yq eval ".shares[${i}].readonly // false" "${CONFIG_FILE}")
        VALID_USERS=$(yq eval ".shares[${i}].valid_users // \"\"" "${CONFIG_FILE}")
        CREATE_MASK=$(yq eval ".shares[${i}].create_mask // \"0660\"" "${CONFIG_FILE}")
        DIRECTORY_MASK=$(yq eval ".shares[${i}].directory_mask // \"0770\"" "${CONFIG_FILE}")

        [ "${NAME}" = "null" ] && continue
        [ "${PATH}" = "null" ] && continue

        cat >> /etc/samba/smb.conf << SHARE_EOF

[${NAME}]
    path = ${PATH}
    browseable = ${BROWSEABLE}
    read only = ${READONLY}
    create mask = ${CREATE_MASK}
    directory mask = ${DIRECTORY_MASK}
    force create mode = ${CREATE_MASK}
    force directory mode = ${DIRECTORY_MASK}
SHARE_EOF

        if [ -n "${VALID_USERS}" ] && [ "${VALID_USERS}" != "null" ]; then
            echo "    valid users = ${VALID_USERS}" >> /etc/samba/smb.conf
        fi

        # Ensure directory exists
        mkdir -p "${PATH}"
    done

    log "smb.conf regenerated with ${SHARE_COUNT} shares"
}

regenerate_exports() {
    log "Regenerating /etc/exports..."

    cat > /etc/exports << 'EXPORTS_EOF'
# NFS exports managed by CBOS storage module
# DO NOT EDIT DIRECTLY - use configure.sh nfs-add/nfs-remove

EXPORTS_EOF

    EXPORT_COUNT=$(yq eval '.nfs_exports | length' "${CONFIG_FILE}" 2>/dev/null || echo 0)

    for i in $(seq 0 $((EXPORT_COUNT - 1))); do
        PATH=$(yq eval ".nfs_exports[${i}].path" "${CONFIG_FILE}")
        CLIENTS=$(yq eval ".nfs_exports[${i}].clients" "${CONFIG_FILE}")
        OPTIONS=$(yq eval ".nfs_exports[${i}].options // \"rw,sync,no_subtree_check\"" "${CONFIG_FILE}")

        [ "${PATH}" = "null" ] && continue
        [ "${CLIENTS}" = "null" ] && continue

        echo "${PATH} ${CLIENTS}(${OPTIONS})" >> /etc/exports

        # Ensure directory exists
        mkdir -p "${PATH}"
    done

    log "/etc/exports regenerated with ${EXPORT_COUNT} exports"

    # Reload NFS exports if service is running
    if rc-service nfs status >/dev/null 2>&1; then
        exportfs -ra >> "${LOG_FILE}" 2>&1 || log "Warning: Failed to reload NFS exports"
    fi
}

regenerate_rclone() {
    log "Regenerating rclone config..."

    cat > /etc/rclone/rclone.conf << 'RCLONE_EOF'
# rclone configuration managed by CBOS storage module
# DO NOT EDIT DIRECTLY - use configure.sh webdav-add/webdav-remove

RCLONE_EOF

    REMOTE_COUNT=$(yq eval '.webdav_remotes | length' "${CONFIG_FILE}" 2>/dev/null || echo 0)

    for i in $(seq 0 $((REMOTE_COUNT - 1))); do
        NAME=$(yq eval ".webdav_remotes[${i}].name" "${CONFIG_FILE}")
        URL=$(yq eval ".webdav_remotes[${i}].url" "${CONFIG_FILE}")
        USER=$(yq eval ".webdav_remotes[${i}].user" "${CONFIG_FILE}")
        PASS=$(yq eval ".webdav_remotes[${i}].pass" "${CONFIG_FILE}")

        [ "${NAME}" = "null" ] && continue
        [ "${URL}" = "null" ] && continue
        [ "${USER}" = "null" ] && continue
        [ "${PASS}" = "null" ] && continue

        cat >> /etc/rclone/rclone.conf << REMOTE_EOF

[${NAME}]
type = webdav
url = ${URL}
vendor = other
user = ${USER}
pass = ${PASS}
REMOTE_EOF

        # Create mount point if specified
        MOUNT_POINT=$(yq eval ".webdav_remotes[${i}].mount_point // \"\"" "${CONFIG_FILE}")
        if [ -n "${MOUNT_POINT}" ] && [ "${MOUNT_POINT}" != "null" ]; then
            mkdir -p "${MOUNT_POINT}"
        fi
    done

    log "rclone config regenerated with ${REMOTE_COUNT} remotes"
}

reload_services() {
    log "Reloading services..."

    # Reload Samba
    if rc-service samba status >/dev/null 2>&1; then
        rc-service samba reload >> "${LOG_FILE}" 2>&1 || rc-service samba restart >> "${LOG_FILE}" 2>&1 || true
    fi

    # Reload NFS exports
    if rc-service nfs status >/dev/null 2>&1; then
        exportfs -ra >> "${LOG_FILE}" 2>&1 || true
    fi

    log "Services reloaded"
}

# Subcommand handlers
share_add() {
    NAME="$1"; PATH="$2"; BROWSEABLE="${3:-true}"; READONLY="${4:-false}"; VALID_USERS="${5:-}"

    [ -z "${NAME}" ] || [ -z "${PATH}" ] && error "Usage: share-add <name> <path> [browseable] [readonly] [valid_users]"

    log "Adding Samba share: ${NAME} -> ${PATH}"

    # Create temporary YQL update
    yq eval ".shares += [{\"name\": \"${NAME}\", \"path\": \"${PATH}\", \"browseable\": ${BROWSEABLE}, \"readonly\": ${READONLY}, \"valid_users\": \"${VALID_USERS}\", \"create_mask\": \"0660\", \"directory_mask\": \"0770\"}]" -i "${CONFIG_FILE}"

    regenerate_smb_conf
    reload_services
}

share_remove() {
    NAME="$1"
    [ -z "${NAME}" ] && error "Usage: share-remove <name>"

    log "Removing Samba share: ${NAME}"

    yq eval "del(.shares[] | select(.name == \"${NAME}\"))" -i "${CONFIG_FILE}"

    regenerate_smb_conf
    reload_services
}

nfs_add() {
    PATH="$1"; CLIENTS="$2"; OPTIONS="${3:-rw,sync,no_subtree_check}"

    [ -z "${PATH}" ] || [ -z "${CLIENTS}" ] && error "Usage: nfs-add <path> <clients> [options]"

    log "Adding NFS export: ${PATH} -> ${CLIENTS}"

    yq eval ".nfs_exports += [{\"path\": \"${PATH}\", \"clients\": \"${CLIENTS}\", \"options\": \"${OPTIONS}\"}]" -i "${CONFIG_FILE}"

    regenerate_exports
}

nfs_remove() {
    PATH="$1"
    [ -z "${PATH}" ] && error "Usage: nfs-remove <path>"

    log "Removing NFS export: ${PATH}"

    yq eval "del(.nfs_exports[] | select(.path == \"${PATH}\"))" -i "${CONFIG_FILE}"

    regenerate_exports
}

webdav_add() {
    NAME="$1"; URL="$2"; USER="$3"; PASS="$4"

    [ -z "${NAME}" ] || [ -z "${URL}" ] || [ -z "${USER}" ] || [ -z "${PASS}" ] && error "Usage: webdav-add <name> <url> <user> <pass>"

    log "Adding WebDAV remote: ${NAME}"

    yq eval ".webdav_remotes += [{\"name\": \"${NAME}\", \"url\": \"${URL}\", \"user\": \"${USER}\", \"pass\": \"${PASS}\"}]" -i "${CONFIG_FILE}"

    regenerate_rclone
}

webdav_remove() {
    NAME="$1"
    [ -z "${NAME}" ] && error "Usage: webdav-remove <name>"

    log "Removing WebDAV remote: ${NAME}"

    yq eval "del(.webdav_remotes[] | select(.name == \"${NAME}\"))" -i "${CONFIG_FILE}"

    regenerate_rclone
}

drives_add() {
    DEVICE="$1"; MOUNT="$2"; FSTYPE="${3:-auto}"; OPTS="${4:-defaults,noatime}"; AUTO="${5:-true}"

    [ -z "${DEVICE}" ] || [ -z "${MOUNT}" ] && error "Usage: drives-add <device> <mount> [fstype] [options] [auto_mount]"

    log "Adding auto-mount drive: ${DEVICE} -> ${MOUNT}"

    yq eval ".drives += [{\"device\": \"${DEVICE}\", \"mount_point\": \"${MOUNT}\", \"fstype\": \"${FSTYPE}\", \"options\": \"${OPTS}\", \"auto_mount\": ${AUTO}}]" -i "${CONFIG_FILE}"

    # Remount if service is running
    if rc-service cbos-storage-auto-mount status >/dev/null 2>&1; then
        /usr/local/bin/cbos-storage-mount >> "${LOG_FILE}" 2>&1 || true
    fi
}

drives_remove() {
    DEVICE="$1"
    [ -z "${DEVICE}" ] && error "Usage: drives-remove <device>"

    log "Removing auto-mount drive: ${DEVICE}"

    yq eval "del(.drives[] | select(.device == \"${DEVICE}\"))" -i "${CONFIG_FILE}"

    # Unmount if currently mounted
    MOUNT_POINT=$(yq eval ".drives[] | select(.device == \"${DEVICE}\") | .mount_point" "${CONFIG_FILE}" 2>/dev/null || true)
    if [ -n "${MOUNT_POINT}" ] && [ "${MOUNT_POINT}" != "null" ]; then
        umount "${MOUNT_POINT}" 2>/dev/null || true
    fi
}

# Main command dispatch
SUBCMD="${1:-}"
shift || true

case "${SUBCMD}" in
    share-add)
        share_add "$@"
        ;;
    share-remove)
        share_remove "$@"
        ;;
    nfs-add)
        nfs_add "$@"
        ;;
    nfs-remove)
        nfs_remove "$@"
        ;;
    webdav-add)
        webdav_add "$@"
        ;;
    webdav-remove)
        webdav_remove "$@"
        ;;
    drives-add)
        drives_add "$@"
        ;;
    drives-remove)
        drives_remove "$@"
        ;;
    reload)
        reload_services
        ;;
    "")
        regenerate_all
        ;;
    *)
        usage
        ;;
esac