#!/bin/sh
# Storage Module Remove Script
# Cleanly removes: Samba, NFS, SFTP, WebDAV (rclone)

set -eu

MODULE_NAME="storage"
MODULE_DIR="/etc/cbos/modules/${MODULE_NAME}"
STATE_DIR="/var/lib/cbos/modules"
INSTALLED_MARKER="${STATE_DIR}/${MODULE_NAME}/installed"
LOG_FILE="/var/log/cbos/${MODULE_NAME}-remove.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "${LOG_FILE}"
}

error() {
    log "ERROR: $*" >&2
    exit 1
}

mkdir -p "$(dirname "${LOG_FILE}")"

log "Starting ${MODULE_NAME} module removal..."

# Check if installed
if [ ! -f "${INSTALLED_MARKER}" ]; then
    log "${MODULE_NAME} module not installed, skipping..."
    exit 0
fi

# Stop and disable services
log "Stopping and disabling services..."

SERVICES="samba nfs rpcbind cbos-storage-auto-mount"
for svc in ${SERVICES}; do
    if rc-service "${svc}" status >/dev/null 2>&1; then
        log "Stopping ${svc}..."
        rc-service "${svc}" stop >> "${LOG_FILE}" 2>&1 || log "Warning: Failed to stop ${svc}"
    fi
    if rc-update show default | grep -q "^${svc}"; then
        log "Disabling ${svc}..."
        rc-update del "${svc}" default >> "${LOG_FILE}" 2>&1 || log "Warning: Failed to disable ${svc}"
    fi
done

# Unmount any auto-mounted drives
log "Unmounting external drives..."
if [ -x /usr/local/bin/cbos-storage-unmount ]; then
    /usr/local/bin/cbos-storage-unmount >> "${LOG_FILE}" 2>&1 || log "Warning: Failed to unmount drives"
fi

# Remove packages
log "Removing packages..."
apk del --no-cache \
    samba \
    openssh-server-sftp \
    nfs-utils \
    rclone \
    davfs2 \
    >> "${LOG_FILE}" 2>&1 || log "Warning: Some packages may not have been removed"

# Remove configuration files
log "Removing configuration files..."

rm -rf /etc/samba >> "${LOG_FILE}" 2>&1 || true
rm -f /etc/exports >> "${LOG_FILE}" 2>&1 || true
rm -rf /etc/rclone >> "${LOG_FILE}" 2>&1 || true

# Remove systemd service
log "Removing systemd service..."
rm -f /etc/systemd/system/cbos-storage-auto-mount.service >> "${LOG_FILE}" 2>&1 || true

# Remove mount/unmount scripts
log "Removing helper scripts..."
rm -f /usr/local/bin/cbos-storage-mount >> "${LOG_FILE}" 2>&1 || true
rm -f /usr/local/bin/cbos-storage-unmount >> "${LOG_FILE}" 2>&1 || true

# Remove firewall rules
log "Removing firewall rules..."
rm -f /etc/nftables.d/storage.nft >> "${LOG_FILE}" 2>&1 || true

# Remove log directories
log "Cleaning up log directories..."
rm -rf /var/log/samba >> "${LOG_FILE}" 2>&1 || true

# Remove Samba runtime directories
rm -rf /var/lib/samba >> "${LOG_FILE}" 2>&1 || true
rm -rf /var/cache/samba >> "${LOG_FILE}" 2>&1 || true

# Remove module config directory
log "Removing module config directory..."
rm -rf "${MODULE_DIR}" >> "${LOG_FILE}" 2>&1 || true

# Remove installed marker
log "Removing installed marker..."
rm -f "${INSTALLED_MARKER}" >> "${LOG_FILE}" 2>&1 || true

# Remove state directory if empty
rmdir "${STATE_DIR}/${MODULE_NAME}" 2>/dev/null || true

log "${MODULE_NAME} module removal completed successfully"