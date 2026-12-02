#!/usr/bin/env bash
set -euo pipefail

VECTOR_ENV="${VECTOR_ENV:-prod}"
VECTOR_HOST="${VECTOR_HOST:-$(hostname -s)}"
VICTORIALOGS_URL="${VICTORIALOGS_URL:-http://127.0.0.1:9428}"
VICTORIAMETRICS_URL="${VICTORIAMETRICS_URL:-http://127.0.0.1:8428}"
NODE_EXPORTER_URL="${NODE_EXPORTER_URL:-http://127.0.0.1:9100/metrics}"
LOG_THROTTLE_PER_SEC="${LOG_THROTTLE_PER_SEC:-200}"
FORCE_CONFIG="${FORCE_CONFIG:-0}"

VICTORIALOGS_URL="${VICTORIALOGS_URL%/}"
VICTORIAMETRICS_URL="${VICTORIAMETRICS_URL%/}"

CONFIG_DIR="/etc/vector"
CONFIG_FILE="${CONFIG_DIR}/vector.yaml"
DATA_DIR="/var/lib/vector"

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
  sudo tee "$CONFIG_FILE" >/dev/null <<EOF
data_dir: ${DATA_DIR}

sources:
  docker_logs:
    type: docker_logs

  node_exporter_metrics:
    type: prometheus_scrape
    endpoints:
      - "${NODE_EXPORTER_URL}"
    scrape_interval_secs: 15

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
else
  echo "Preserving existing ${CONFIG_FILE} (set FORCE_CONFIG=1 to overwrite)."
fi

echo "Validating ${CONFIG_FILE}..."
sudo vector validate --no-environment "$CONFIG_FILE"
sudo systemctl daemon-reload

if systemctl is-active --quiet vector; then
  sudo systemctl restart vector
fi

echo ""
echo "Vector installed and validated (${CONFIG_FILE})"
echo "VictoriaLogs: ${VICTORIALOGS_URL} | VictoriaMetrics: ${VICTORIAMETRICS_URL}"
echo "Next steps:"
echo "  sudo systemctl enable --now vector"
echo "  sudo systemctl status vector"
echo "  sudo journalctl -u vector -f"
