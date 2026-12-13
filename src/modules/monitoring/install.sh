#!/bin/bash
# Monitoring Module Installer

set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/cbos/modules/monitoring.yaml"

log() { echo "[MONITORING] $*"; }

main() {
    log "Installing Monitoring module..."

    # Install packages
    apk add --no-cache \
        prometheus \
        node-exporter \
        podman \
        curl \
        jq

    # Create config directories
    mkdir -p /etc/prometheus /etc/grafana /etc/uptime-kuma
    mkdir -p /var/lib/prometheus /var/lib/grafana /var/lib/uptime-kuma
    mkdir -p /var/log/prometheus /var/log/node-exporter
    mkdir -p /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards

    # Generate default config
    generate_default_config

    # Setup Prometheus
    setup_prometheus

    # Setup Node Exporter
    setup_node_exporter

    # Deploy Grafana container
    setup_grafana

    # Deploy Uptime Kuma container
    setup_uptime_kuma

    # Deploy cAdvisor container
    setup_cadvisor

    # Firewall rules
    setup_firewall

    # Enable services
    systemctl enable prometheus 2>/dev/null || true
    systemctl enable node-exporter 2>/dev/null || true

    # Mark installed
    mkdir -p /var/lib/cbos/modules/monitoring
    touch /var/lib/cbos/modules/monitoring/installed

    log "Monitoring module installed successfully"
}

generate_default_config() {
    log "Generating default Monitoring configuration..."

    cat > "$CONFIG_FILE" <<EOF
# Monitoring Module Configuration
prometheus:
  enabled: true
  port: 9090
  retention: "30d"
  retention_size: "10GB"
  scrape_interval: "15s"
  evaluation_interval: "15s"
  external_labels:
    cluster: "cbos"
    environment: "production"
  alertmanagers: []
  remote_write: []
  remote_read: []

node_exporter:
  enabled: true
  port: 9100
  collectors:
    enabled:
      - cpu
      - meminfo
      - diskstats
      - filesystem
      - netdev
      - netstat
      - loadavg
      - time
      - uname
      - vmstat
      - textfile
    disabled:
      - bcache
      - bonding
      - conntrack
      - edac
      - entropy
      - fc
      - infiniband
      - ipvs
      - mdadm
      - nfs
      - nfsd
      - nvme
      - os
      - powersupplyclass
      - rapl
      - schedstat
      - softnet
      - tapping
      - thermal_zone
      - usb
      - wifi
      - xfs
      - zfs
  textfile_dir: /var/lib/node-exporter/textfile-collector

grafana:
  enabled: true
  container_image: "grafana/grafana:latest"
  port: 3000
  admin_user: "admin"
  admin_password: "changeme"
  secret_key: "changeme-secret-key"
  domain: "localhost"
  root_url: "http://localhost:3000"
  datasources:
    - name: "Prometheus"
      type: "prometheus"
      url: "http://localhost:9090"
      access: "proxy"
      is_default: true
      editable: false
  dashboards:
    - name: "Node Exporter Full"
      uid: "node-exporter"
      folder: "Infrastructure"
      url: "https://grafana.com/api/dashboards/1860/revisions/latest/download"
    - name: "Prometheus Stats"
      uid: "prometheus-stats"
      folder: "Infrastructure"
      url: "https://grafana.com/api/dashboards/3662/revisions/latest/download"
    - name: "Docker Container Monitoring"
      uid: "docker-monitoring"
      folder: "Infrastructure"
      url: "https://grafana.com/api/dashboards/893/revisions/latest/download"

uptime_kuma:
  enabled: true
  container_image: "louislam/uptime-kuma:latest"
  port: 3001
  data_dir: /var/lib/uptime-kuma
  admin_user: "admin"
  admin_password: "changeme"
  checks: []
  # Check example:
  # - name: "Prometheus"
  #   type: "http"
  #   url: "http://localhost:9090/-/healthy"
  #   interval: 60
  #   max_retries: 3

cadvisor:
  enabled: true
  container_image: "gcr.io/cadvisor/cadvisor:latest"
  port: 8080
  storage_duration: "2m"
  housekeeping_interval: "10s"
EOF
}

setup_prometheus() {
    log "Setting up Prometheus..."

    # Generate prometheus.yml
    cat > /etc/prometheus/prometheus.yml <<EOF
# Prometheus Configuration (auto-generated)
global:
  scrape_interval: 15s
  evaluation_interval: 15s
  external_labels:
    cluster: 'cbos'
    environment: 'production'

alerting:
  alertmanagers:
    - static_configs:
        - targets: []

rule_files: []

scrape_configs:
  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']

  - job_name: 'node-exporter'
    static_configs:
      - targets: ['localhost:9100']

  - job_name: 'cadvisor'
    static_configs:
      - targets: ['localhost:8080']

  - job_name: 'grafana'
    static_configs:
      - targets: ['localhost:3000']

  - job_name: 'uptime-kuma'
    static_configs:
      - targets: ['localhost:3001']

  # CBOS module services
  - job_name: 'cbos-modules'
    static_configs:
      - targets: []
        labels:
          module: 'vpn'
      - targets: []
        labels:
          module: 'proxy'
      - targets: []
        labels:
          module: 'storage'
EOF

    # Create systemd service
    cat > /etc/systemd/system/prometheus.service <<EOF
[Unit]
Description=Prometheus Monitoring
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=prometheus
Group=prometheus
ExecStart=/usr/bin/prometheus \
    --config.file=/etc/prometheus/prometheus.yml \
    --storage.tsdb.path=/var/lib/prometheus \
    --storage.tsdb.retention.time=30d \
    --storage.tsdb.retention.size=10GB \
    --web.listen-address=0.0.0.0:9090 \
    --web.enable-lifecycle \
    --web.enable-admin-api
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

    # Create prometheus user
    adduser -D -H -s /bin/false prometheus 2>/dev/null || true
    chown -R prometheus:prometheus /var/lib/prometheus /etc/prometheus /var/log/prometheus
}

setup_node_exporter() {
    log "Setting up Node Exporter..."

    # Create systemd service
    cat > /etc/systemd/system/node-exporter.service <<EOF
[Unit]
Description=Node Exporter
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=node-exporter
Group=node-exporter
ExecStart=/usr/bin/node-exporter \
    --web.listen-address=0.0.0.0:9100 \
    --collector.systemd \
    --collector.processes \
    --collector.textfile.directory=/var/lib/node-exporter/textfile-collector \
    --no-collector.bcache \
    --no-collector.bonding \
    --no-collector.conntrack \
    --no-collector.edac \
    --no-collector.entropy \
    --no-collector.fc \
    --no-collector.infiniband \
    --no-collector.ipvs \
    --no-collector.mdadm \
    --no-collector.nfs \
    --no-collector.nfsd \
    --no-collector.nvme \
    --no-collector.os \
    --no-collector.powersupplyclass \
    --no-collector.rapl \
    --no-collector.schedstat \
    --no-collector.softnet \
    --no-collector.tapping \
    --no-collector.thermal_zone \
    --no-collector.usb \
    --no-collector.wifi \
    --no-collector.xfs \
    --no-collector.zfs
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

    # Create node-exporter user
    adduser -D -H -s /bin/false node-exporter 2>/dev/null || true
    mkdir -p /var/lib/node-exporter/textfile-collector
    chown -R node-exporter:node-exporter /var/lib/node-exporter
}

setup_grafana() {
    log "Setting up Grafana..."

    # Create Grafana config
    cat > /etc/grafana/grafana.ini <<EOF
[server]
http_addr = 0.0.0.0
http_port = 3000
domain = localhost
enforce_domain = false
root_url = %(protocol)s://%(domain)s:%(http_port)s/
router_logging = false
static_root_path = public

[database]
type = sqlite3
path = /var/lib/grafana/grafana.db

[session]
provider = file

[analytics]
reporting_enabled = false
check_for_updates = true

[security]
admin_user = admin
admin_password = changeme
secret_key = changeme-secret-key
login_remember_days = 7
cookie_username = grafana_user
cookie_remember_name = grafana_remember

[auth]
disable_login_form = false
disable_signout_menu = false
signout_redirect_url =

[auth.anonymous]
enabled = false

[log]
mode = console
level = info

[metrics]
enabled = true
interval_seconds = 10

[tracing.jaeger]
enable = false
EOF

    # Create provisioning datasources
    cat > /etc/grafana/provisioning/datasources/datasources.yaml <<EOF
apiVersion: 1

datasources:
  - name: Prometheus
    type: prometheus
    url: http://localhost:9090
    access: proxy
    isDefault: true
    editable: false
    jsonData:
      timeInterval: 15s
      queryTimeout: 60s
      httpMethod: POST
EOF

    # Create provisioning dashboards
    cat > /etc/grafana/provisioning/dashboards/dashboards.yaml <<EOF
apiVersion: 1

providers:
  - name: 'CBOS Dashboards'
    orgId: 1
    folder: 'Infrastructure'
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    allowUiUpdates: true
    options:
      path: /var/lib/grafana/dashboards
EOF

    # Create systemd service for podman container
    cat > /etc/systemd/system/grafana.service <<EOF
[Unit]
Description=Grafana Dashboard
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f grafana
ExecStart=/usr/bin/podman run --rm --name grafana \
    --network host \
    -v /etc/grafana:/etc/grafana \
    -v /var/lib/grafana:/var/lib/grafana \
    -v /etc/grafana/provisioning:/etc/grafana/provisioning \
    -e GF_SECURITY_ADMIN_USER=admin \
    -e GF_SECURITY_ADMIN_PASSWORD=changeme \
    -e GF_INSTALL_PLUGINS=grafana-piechart-panel \
    grafana/grafana:latest
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

    # Create dashboard directory
    mkdir -p /var/lib/grafana/dashboards
}

setup_uptime_kuma() {
    log "Setting up Uptime Kuma..."

    # Create systemd service for podman container
    cat > /etc/systemd/system/uptime-kuma.service <<EOF
[Unit]
Description=Uptime Kuma Monitoring
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f uptime-kuma
ExecStart=/usr/bin/podman run --rm --name uptime-kuma \
    --network host \
    -v /var/lib/uptime-kuma:/app/data \
    -e TZ=UTC \
    louislam/uptime-kuma:latest
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
}

setup_cadvisor() {
    log "Setting up cAdvisor..."

    # Create systemd service for podman container
    cat > /etc/systemd/system/cadvisor.service <<EOF
[Unit]
Description=cAdvisor Container Monitoring
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f cadvisor
ExecStart=/usr/bin/podman run --rm --name cadvisor \
    --network host \
    --privileged \
    --pid=host \
    -v /:/rootfs:ro \
    -v /var/run:/var/run:ro \
    -v /sys:/sys:ro \
    -v /var/lib/docker/:/var/lib/docker:ro \
    -v /dev/disk/:/dev/disk:ro \
    gcr.io/cadvisor/cadvisor:latest \
    --storage_duration=2m0s \
    --housekeeping_interval=10s \
    --port=8080
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
}

setup_firewall() {
    log "Setting up firewall rules..."

    cat > /etc/cbos/modules/monitoring/firewall.nft <<EOF
# Monitoring firewall rules
table inet cbos_monitoring {
    chain input {
        type filter hook input priority 10; policy accept;
        tcp dport 9090 ct state new accept comment "Prometheus"
        tcp dport 9100 ct state new accept comment "Node Exporter"
        tcp dport 3000 ct state new accept comment "Grafana"
        tcp dport 3001 ct state new accept comment "Uptime Kuma"
        tcp dport 8080 ct state new accept comment "cAdvisor"
    }
    chain forward {
        type filter hook forward priority 10; policy accept;
        iifname "docker*" accept comment "Container forward"
        iifname "podman*" accept comment "Podman forward"
    }
}
EOF
}

main "$@"