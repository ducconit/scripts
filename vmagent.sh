#!/usr/bin/env bash
set -euo pipefail

FALLBACK_VERSION="v1.157.0"
HTTP_LISTEN_ADDR="${HTTP_LISTEN_ADDR:-127.0.0.1:8429}"
REMOTE_WRITE_URL="${REMOTE_WRITE_URL:-http://127.0.0.1:8428/api/v1/write}"
MAX_DISK_USAGE="${MAX_DISK_USAGE:-1GiB}"
MEMORY_ALLOWED_PERCENT="${MEMORY_ALLOWED_PERCENT:-60}"
VMAGENT_HOST="${VMAGENT_HOST:-$(hostname -s)}"
VMAGENT_ENV="${VMAGENT_ENV:-prod}"
REMOTE_WRITE_BEARER_TOKEN_FILE="${REMOTE_WRITE_BEARER_TOKEN_FILE:-}"
FORCE_CONFIG="${FORCE_CONFIG:-0}"

SERVICE_NAME="vmagent"
DATA_DIR="/var/lib/vmagent"
CONFIG_DIR="/etc/vmagent"
CONFIG_FILE="${CONFIG_DIR}/prometheus.yml"
BIN_PATH="/usr/local/bin/vmagent-prod"

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *)
      echo "Unsupported architecture: $(uname -m)" >&2
      exit 1
      ;;
  esac
}

get_latest_version() {
  local tag=""
  if command -v curl >/dev/null 2>&1; then
    tag=$(curl -fsSL "https://api.github.com/repos/VictoriaMetrics/VictoriaMetrics/releases/latest" \
      | grep -m1 '"tag_name":' \
      | sed -E 's/.*"([^"]+)".*/\1/' || true)
  elif command -v wget >/dev/null 2>&1; then
    tag=$(wget -qO- "https://api.github.com/repos/VictoriaMetrics/VictoriaMetrics/releases/latest" \
      | grep -m1 '"tag_name":' \
      | sed -E 's/.*"([^"]+)".*/\1/' || true)
  fi
  echo "${tag:-$FALLBACK_VERSION}"
}

download_file() {
  local url="$1"
  local dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$dest"
  elif command -v wget >/dev/null 2>&1; then
    wget -q "$url" -O "$dest"
  else
    echo "Neither curl nor wget is installed." >&2
    exit 1
  fi
}

ARCH=$(detect_arch)
VERSION_TAG="${VERSION:-$(get_latest_version)}"
[[ "$VERSION_TAG" != v* ]] && VERSION_TAG="v${VERSION_TAG}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

TARBALL="$TMP_DIR/vmutils.tar.gz"
DOWNLOAD_URL="https://github.com/VictoriaMetrics/VictoriaMetrics/releases/download/${VERSION_TAG}/vmutils-linux-${ARCH}-${VERSION_TAG}.tar.gz"

echo "Downloading vmagent (${VERSION_TAG}, ${ARCH})..."
download_file "$DOWNLOAD_URL" "$TARBALL"

tar -xzf "$TARBALL" -C "$TMP_DIR" vmagent-prod

if ! getent group "$SERVICE_NAME" >/dev/null 2>&1; then
  sudo groupadd -r "$SERVICE_NAME"
fi
if ! id -u "$SERVICE_NAME" >/dev/null 2>&1; then
  sudo useradd -r -s /usr/sbin/nologin -g "$SERVICE_NAME" "$SERVICE_NAME"
fi

WAS_ACTIVE=0
if systemctl is-active --quiet "$SERVICE_NAME"; then
  WAS_ACTIVE=1
  echo "Stopping running ${SERVICE_NAME} service for upgrade..."
  sudo systemctl stop "$SERVICE_NAME"
fi

sudo install -m 0755 "$TMP_DIR/vmagent-prod" "$BIN_PATH"
sudo mkdir -p "$DATA_DIR" "$CONFIG_DIR"
sudo chown -R "$SERVICE_NAME:$SERVICE_NAME" "$DATA_DIR"

if [ ! -f "$CONFIG_FILE" ] || [ "$FORCE_CONFIG" = "1" ]; then
  if [ -f "$CONFIG_FILE" ]; then
    sudo cp "$CONFIG_FILE" "${CONFIG_FILE}.bak"
  fi
  echo "Writing ${CONFIG_FILE}..."
  sudo tee "$CONFIG_FILE" >/dev/null <<EOF
global:
  scrape_interval: 15s
  external_labels:
    host: "${VMAGENT_HOST}"
    env: "${VMAGENT_ENV}"

scrape_configs:
  - job_name: "vmagent"
    static_configs:
      - targets: ["127.0.0.1:8429"]

  - job_name: "node_exporter"
    static_configs:
      - targets: ["127.0.0.1:9100"]
EOF
else
  echo "Preserving existing ${CONFIG_FILE} (set FORCE_CONFIG=1 to overwrite)."
fi

sudo chown -R root:"$SERVICE_NAME" "$CONFIG_DIR"
sudo chmod 0750 "$CONFIG_DIR"
sudo chmod 0640 "$CONFIG_FILE"

EXTRA_ARGS=""
if [ -n "$REMOTE_WRITE_BEARER_TOKEN_FILE" ]; then
  EXTRA_ARGS=" \\
  -remoteWrite.bearerTokenFile=${REMOTE_WRITE_BEARER_TOKEN_FILE}"
fi

sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" >/dev/null <<EOF
[Unit]
Description=VictoriaMetrics vmagent service
Documentation=https://docs.victoriametrics.com/vmagent/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_NAME}
Group=${SERVICE_NAME}
ExecStart=${BIN_PATH} \\
  -promscrape.config=${CONFIG_FILE} \\
  -remoteWrite.url=${REMOTE_WRITE_URL} \\
  -remoteWrite.tmpDataPath=${DATA_DIR} \\
  -remoteWrite.maxDiskUsagePerURL=${MAX_DISK_USAGE} \\
  -httpListenAddr=${HTTP_LISTEN_ADDR} \\
  -memory.allowedPercent=${MEMORY_ALLOWED_PERCENT}${EXTRA_ARGS}
# Optional auth: add -remoteWrite.bearerTokenFile=/etc/vmagent/bearer_token
SyslogIdentifier=${SERVICE_NAME}
Restart=always

PrivateTmp=yes
ProtectHome=yes
NoNewPrivileges=yes
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
if [ "$WAS_ACTIVE" -eq 1 ]; then
  sudo systemctl restart "$SERVICE_NAME"
fi

echo ""
echo "vmagent ${VERSION_TAG} installed at ${BIN_PATH}"
echo "Config: ${CONFIG_FILE} | Remote write: ${REMOTE_WRITE_URL}"
echo "Listen address: ${HTTP_LISTEN_ADDR} | Buffer dir: ${DATA_DIR}"
echo "Next steps:"
echo "  sudo systemctl enable --now ${SERVICE_NAME}"
echo "  sudo systemctl status ${SERVICE_NAME}"
echo "  sudo journalctl -u ${SERVICE_NAME} -f"
