#!/bin/sh
# Storage Module Install Script
# Installs: Samba, NFS, SFTP, WebDAV (rclone)

set -eu

MODULE_NAME="storage"
MODULE_DIR="/etc/cbos/modules/${MODULE_NAME}"
STATE_DIR="/var/lib/cbos/modules"
INSTALLED_MARKER="${STATE_DIR}/${MODULE_NAME}/installed"
LOG_FILE="/var/log/cbos/${MODULE_NAME}-install.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "${LOG_FILE}"
}

error() {
    log "ERROR: $*" >&2
    exit 1
}

mkdir -p "$(dirname "${LOG_FILE}")"
mkdir -p "${STATE_DIR}/${MODULE_NAME}"
mkdir -p "${MODULE_DIR}"

log "Starting ${MODULE_NAME} module installation..."

# Check if already installed
if [ -f "${INSTALLED_MARKER}" ]; then
    log "${MODULE_NAME} module already installed, skipping..."
    exit 0
fi

# Update package index
log "Updating package index..."
apk update >> "${LOG_FILE}" 2>&1 || error "Failed to update package index"

# Install required packages
log "Installing packages: samba openssh-server-sftp nfs-utils rclone davfs2..."
apk add --no-cache \
    samba \
    openssh-server-sftp \
    nfs-utils \
    rclone \
    davfs2 \
    >> "${LOG_FILE}" 2>&1 || error "Failed to install packages"

# Configure Samba with secure defaults
log "Configuring Samba..."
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

# Share definitions will be added by configure.sh
SMB_EOF

# Create Samba directories
mkdir -p /var/lib/samba/private
mkdir -p /var/log/samba
mkdir -p /var/cache/samba

# Configure NFS exports
log "Configuring NFS exports..."
cat > /etc/exports << 'NFS_EOF'
# NFS exports managed by CBOS storage module
# Format: <path> <client>(<options>)
# Example: /mnt/data 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)

# Placeholder - actual exports added by configure.sh
NFS_EOF

# Configure rclone for WebDAV
log "Configuring rclone for WebDAV..."
mkdir -p /etc/rclone
cat > /etc/rclone/rclone.conf << 'RCLONE_EOF'
# rclone configuration managed by CBOS storage module
# Remotes added by configure.sh webdav-add
RCLONE_EOF

# Create systemd service for auto-mounting external drives
log "Creating cbos-storage-auto-mount service..."
cat > /etc/systemd/system/cbos-storage-auto-mount.service << 'SERVICE_EOF'
[Unit]
Description=CBOS Storage Auto-Mount External Drives
After=network.target local-fs.target
Before=samba.service nfs-server.service
Wants=network.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/cbos-storage-mount
ExecStop=/usr/local/bin/cbos-storage-unmount
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SERVICE_EOF

# Create mount/unmount scripts
mkdir -p /usr/local/bin

cat > /usr/local/bin/cbos-storage-mount << 'MOUNT_EOF'
#!/bin/sh
# Auto-mount external drives based on /etc/cbos/modules/storage.yaml

set -eu

CONFIG_FILE="/etc/cbos/modules/storage.yaml"
MOUNT_BASE="/mnt/storage"

[ -f "${CONFIG_FILE}" ] || exit 0

mkdir -p "${MOUNT_BASE}"

# Parse drives from YAML (requires yq or similar)
# This is a simple implementation - extend as needed
if command -v yq >/dev/null 2>&1; then
    DRIVES=$(yq eval '.drives[] | select(.auto_mount == true) | .device + "|" + .mount_point + "|" + .fstype + "|" + .options' "${CONFIG_FILE}" 2>/dev/null || true)
    echo "${DRIVES}" | while IFS='|' read -r device mount_point fstype options; do
        [ -z "${device}" ] && continue
        [ -b "${device}" ] || continue

        mkdir -p "${mount_point}"

        if ! mountpoint -q "${mount_point}"; then
            MOUNT_OPTS="${options:-defaults,noatime}"
            if [ "${fstype}" != "auto" ] && [ -n "${fstype}" ]; then
                mount -t "${fstype}" -o "${MOUNT_OPTS}" "${device}" "${mount_point}" || true
            else
                mount -o "${MOUNT_OPTS}" "${device}" "${mount_point}" || true
            fi
            logger -t cbos-storage "Mounted ${device} at ${mount_point}"
        fi
    done
fi
MOUNT_EOF

cat > /usr/local/bin/cbos-storage-unmount << 'UNMOUNT_EOF'
#!/bin/sh
# Unmount external drives on shutdown

set -eu

CONFIG_FILE="/etc/cbos/modules/storage.yaml"

[ -f "${CONFIG_FILE}" ] || exit 0

if command -v yq >/dev/null 2>&1; then
    DRIVES=$(yq eval '.drives[] | select(.auto_mount == true) | .mount_point' "${CONFIG_FILE}" 2>/dev/null | sort -r || true)
    echo "${DRIVES}" | while IFS= read -r mount_point; do
        [ -z "${mount_point}" ] && continue
        if mountpoint -q "${mount_point}"; then
            umount "${mount_point}" && logger -t cbos-storage "Unmounted ${mount_point}" || true
        fi
    done
fi
UNMOUNT_EOF

chmod +x /usr/local/bin/cbos-storage-mount /usr/local/bin/cbos-storage-unmount

# Configure firewall rules (nftables)
log "Configuring firewall rules..."
cat > /etc/nftables.d/storage.nft << 'FW_EOF'
# CBOS Storage Module Firewall Rules
# Include this in your main nftables.conf

table inet filter {
    chain input {
        # Samba (SMB/CIFS)
        tcp dport { 139, 445 } ct state new counter accept comment "Samba SMB"
        udp dport { 137, 138 } ct state new counter accept comment "Samba NetBIOS"

        # NFS
        tcp dport { 111, 2049, 4001, 4002 } ct state new counter accept comment "NFS"
        udp dport { 111, 2049, 4001, 4002 } ct state new counter accept comment "NFS UDP"

        # SFTP (handled by SSH on port 22)

        # WebDAV (rclone serve webdav)
        tcp dport 8080 ct state new counter accept comment "WebDAV"
    }
}
FW_EOF

# Create nftables include directory if not exists
mkdir -p /etc/nftables.d

# Enable and start services
log "Enabling services..."
rc-update add samba default >> "${LOG_FILE}" 2>&1 || true
rc-update add nfs default >> "${LOG_FILE}" 2>&1 || true
rc-update add rpcbind default >> "${LOG_FILE}" 2>&1 || true

# Start services
log "Starting services..."
rc-service samba start >> "${LOG_FILE}" 2>&1 || error "Failed to start Samba"
rc-service rpcbind start >> "${LOG_FILE}" 2>&1 || error "Failed to start rpcbind"
rc-service nfs start >> "${LOG_FILE}" 2>&1 || error "Failed to start NFS"

# Enable auto-mount service
log "Enabling auto-mount service..."
rc-update add cbos-storage-auto-mount default >> "${LOG_FILE}" 2>&1 || true
rc-service cbos-storage-auto-mount start >> "${LOG_FILE}" 2>&1 || true

# Mark as installed
echo "$(date '+%Y-%m-%d %H:%M:%S')" > "${INSTALLED_MARKER}"
log "${MODULE_NAME} module installation completed successfully"