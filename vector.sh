#!/usr/bin/env bash
set -euo pipefail

VECTOR_ENV="${VECTOR_ENV:-prod}"
VECTOR_HOST="${VECTOR_HOST:-$(hostname -s)}"
VICTORIALOGS_URL="${VICTORIALOGS_URL:-http://127.0.0.1:9428}"
VICTORIAMETRICS_URL="${VICTORIAMETRICS_URL:-http://127.0.0.1:8428}"
ENABLE_NODE_EXPORTER="${ENABLE_NODE_EXPORTER:-0}"
WITH_NODE_EXPORTER="${WITH_NODE_EXPORTER:-0}"
NODE_EXPORTER_LISTEN_ADDR="${NODE_EXPORTER_LISTEN_ADDR:-127.0.0.1:9100}"
NODE_EXPORTER_URL="${NODE_EXPORTER_URL:-}"
NODE_EXPORTER_SCRIPT_URL="${NODE_EXPORTER_SCRIPT_URL:-https://raw.githubusercontent.com/ducconit/scripts/main/node_exporter.sh}"
LOG_THROTTLE_PER_SEC="${LOG_THROTTLE_PER_SEC:-200}"
FORCE_CONFIG="${FORCE_CONFIG:-0}"

CONFIG_DIR="/etc/vector"
CONFIG_FILE="${CONFIG_DIR}/vector.yaml"
DATA_DIR="/var/lib/vector"
TMP_DIR=""

cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Install Vector (official APT repo) and configure Docker logs -> VictoriaLogs.
By default, Vector does NOT connect to node_exporter.

Options:
  --scrape-node-exporter   Connect Vector to an existing node_exporter and push to VictoriaMetrics
  --with-node-exporter     Install/upgrade node_exporter (127.0.0.1:9100), enable it, and connect Vector
  --force-config           Overwrite existing ${CONFIG_FILE} (creates .bak first)
  -h, --help               Show this help message and exit

Environment variables:
  VECTOR_ENV                 Environment label (default: prod)
  VECTOR_HOST                Host label (default: hostname -s)
  VICTORIALOGS_URL           VictoriaLogs base URL (default: http://127.0.0.1:9428)
  VICTORIAMETRICS_URL        VictoriaMetrics base URL (default: http://127.0.0.1:8428)
  ENABLE_NODE_EXPORTER       Set to 1 to scrape node_exporter (same as --scrape-node-exporter)
  WITH_NODE_EXPORTER         Set to 1 to install & scrape node_exporter (same as --with-node-exporter)
  NODE_EXPORTER_LISTEN_ADDR  Listen address for node_exporter install (default: 127.0.0.1:9100)
  NODE_EXPORTER_URL          Override metrics URL (default derived from NODE_EXPORTER_LISTEN_ADDR)
  LOG_THROTTLE_PER_SEC       Max logs/sec per project/service (default: 200)
  FORCE_CONFIG               Set to 1 to overwrite existing ${CONFIG_FILE}
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scrape-node-exporter)
      ENABLE_NODE_EXPORTER=1
      shift
      ;;
    --with-node-exporter)
      WITH_NODE_EXPORTER=1
      shift
      ;;
    --force-config)
      FORCE_CONFIG=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Run '$(basename "$0") --help' for usage." >&2
      exit 1
      ;;
  esac
done

if [ "$WITH_NODE_EXPORTER" = "1" ]; then
  ENABLE_NODE_EXPORTER=1
fi

VICTORIALOGS_URL="${VICTORIALOGS_URL%/}"
VICTORIAMETRICS_URL="${VICTORIAMETRICS_URL%/}"

if [ -z "$NODE_EXPORTER_URL" ]; then
  if [[ "$NODE_EXPORTER_LISTEN_ADDR" == :* ]]; then
    NODE_EXPORTER_URL="http://127.0.0.1${NODE_EXPORTER_LISTEN_ADDR}/metrics"
  else
    NODE_EXPORTER_URL="http://${NODE_EXPORTER_LISTEN_ADDR}/metrics"
  fi
fi

render_vector_config() {
  cat <<EOF
data_dir: ${DATA_DIR}

sources:
  docker_logs:
    type: docker_logs
EOF

  if [ "$ENABLE_NODE_EXPORTER" = "1" ]; then
    cat <<EOF

  node_exporter_metrics:
    type: prometheus_scrape
    endpoints:
      - "${NODE_EXPORTER_URL}"
    scrape_interval_secs: 15
EOF
  fi

  cat <<EOF

transforms:
  enrich_docker_logs:
    type: remap
    inputs:
      - docker_logs
    source: |
      raw_msg = string(.message) ?? ""
      parsed, err = parse_json(raw_msg)
      if err == null && is_object(parsed) {
        . = merge(., parsed)
      }
      if !exists(.message) || is_null(.message) {
        .message = raw_msg
      }
      .env = "${VECTOR_ENV}"
      .host = "${VECTOR_HOST}"
      .project = string(.label."com.docker.compose.project") ?? string(.container_name) ?? "unknown"
      .service = string(.label."com.docker.compose.service") ?? string(.container_name) ?? "unknown"
      .timestamp = .timestamp ?? now()

  dedupe_logs:
    type: dedupe
    inputs:
      - enrich_docker_logs
    cache:
      num_events: 10000
    fields:
      match:
        - project
        - service
        - message

  throttle_logs:
    type: throttle
    inputs:
      - dedupe_logs
    threshold: ${LOG_THROTTLE_PER_SEC}
    window_secs: 1
    key_field: "{{ project }}/{{ service }}"

sinks:
  victorialogs:
    type: http
    inputs:
      - throttle_logs
    uri: "${VICTORIALOGS_URL}/insert/jsonline?_stream_fields=env,host,project,service&_msg_field=message&_time_field=timestamp"
    method: post
    compression: gzip
    encoding:
      codec: json
    framing:
      method: newline_delimited
    buffer:
      type: disk
      max_size: 268435488
      when_full: drop_newest
    # auth:
    #   strategy: bearer
    #   token: "\${VICTORIALOGS_TOKEN}"
    #   # or strategy: basic / user: "..." / password: "..."
EOF

  if [ "$ENABLE_NODE_EXPORTER" = "1" ]; then
    cat <<EOF

  victoriametrics:
    type: prometheus_remote_write
    inputs:
      - node_exporter_metrics
    endpoint: "${VICTORIAMETRICS_URL}/api/v1/write"
    buffer:
      type: disk
      max_size: 268435488
      when_full: drop_newest
    # auth:
    #   strategy: bearer
    #   token: "\${VICTORIAMETRICS_TOKEN}"
    #   # or strategy: basic / user: "..." / password: "..."
EOF
  fi
}

install_node_exporter() {
  local script_dir local_ne_script ne_script
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  local_ne_script="${script_dir}/node_exporter.sh"

  if [ -f "$local_ne_script" ]; then
    echo "Installing/upgrading node_exporter using ${local_ne_script}..."
    LISTEN_ADDR="$NODE_EXPORTER_LISTEN_ADDR" bash "$local_ne_script"
  else
    TMP_DIR=$(mktemp -d)
    ne_script="${TMP_DIR}/node_exporter.sh"
    echo "Downloading node_exporter.sh from ${NODE_EXPORTER_SCRIPT_URL}..."
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL "$NODE_EXPORTER_SCRIPT_URL" -o "$ne_script"
    elif command -v wget >/dev/null 2>&1; then
      wget -q "$NODE_EXPORTER_SCRIPT_URL" -O "$ne_script"
    else
      echo "Neither curl nor wget is installed." >&2
      exit 1
    fi
    LISTEN_ADDR="$NODE_EXPORTER_LISTEN_ADDR" bash "$ne_script"
  fi

  sudo systemctl enable --now node_exporter
}

case "$(uname -m)" in
  x86_64|amd64|aarch64|arm64) ;;
  *)
    echo "Unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

if ! command -v apt-get >/dev/null 2>&1; then
  echo "This script requires an Ubuntu/Debian host with apt-get." >&2
  exit 1
fi

echo "Installing Vector prerequisites..."
sudo apt-get update
sudo apt-get install -y curl ca-certificates gnupg

if [ "$WITH_NODE_EXPORTER" = "1" ]; then
  install_node_exporter
fi

echo "Configuring official Vector APT repository..."
curl -fsSL https://setup.vector.dev | sudo -E bash
sudo apt-get update
sudo apt-get install -y vector

sudo mkdir -p "$DATA_DIR" "$CONFIG_DIR"
sudo chown -R vector:vector "$DATA_DIR"

sudo usermod -aG adm,systemd-journal vector || true
if getent group docker >/dev/null 2>&1; then
  sudo usermod -aG docker vector
fi

SHOULD_WRITE_CONFIG=0
if [ ! -f "$CONFIG_FILE" ] || [ "$FORCE_CONFIG" = "1" ]; then
  SHOULD_WRITE_CONFIG=1
elif grep -q "demo_logs" "$CONFIG_FILE" 2>/dev/null; then
  SHOULD_WRITE_CONFIG=1
fi

if [ "$SHOULD_WRITE_CONFIG" -eq 1 ]; then
  if [ -f "$CONFIG_FILE" ] && [ ! -f "${CONFIG_FILE}.bak" ]; then
    sudo cp "$CONFIG_FILE" "${CONFIG_FILE}.bak"
  fi
  echo "Writing ${CONFIG_FILE}..."
  render_vector_config | sudo tee "$CONFIG_FILE" >/dev/null
else
  echo "Preserving existing ${CONFIG_FILE} (pass --force-config or set FORCE_CONFIG=1 to overwrite)."
fi

echo "Validating ${CONFIG_FILE}..."
sudo vector validate --no-environment "$CONFIG_FILE"
sudo systemctl daemon-reload

if systemctl is-active --quiet vector; then
  sudo systemctl restart vector
fi

echo ""
echo "Vector installed and validated (${CONFIG_FILE})"
if [ "$ENABLE_NODE_EXPORTER" = "1" ]; then
  echo "VictoriaLogs: ${VICTORIALOGS_URL} | VictoriaMetrics: ${VICTORIAMETRICS_URL} (node_exporter: ${NODE_EXPORTER_URL})"
else
  echo "VictoriaLogs: ${VICTORIALOGS_URL} (node_exporter scraping disabled)"
fi
echo "Next steps:"
echo "  sudo systemctl enable --now vector"
echo "  sudo systemctl status vector"
echo "  sudo journalctl -u vector -f"
