#!/usr/bin/env bash
set -euo pipefail

FALLBACK_VERSION="v0.13.0"
HTTP_LISTEN_ADDR="${HTTP_LISTEN_ADDR:-:10428}"
RETENTION_PERIOD="${RETENTION_PERIOD:-7d}"
MAX_DISK_USAGE="${MAX_DISK_USAGE:-20GiB}"
MEMORY_ALLOWED_PERCENT="${MEMORY_ALLOWED_PERCENT:-60}"
SERVICE_NAME="victoriatraces"
DATA_DIR="/var/lib/victoria-traces"
BIN_PATH="/usr/local/bin/victoria-traces-prod"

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
    tag=$(curl -fsSL "https://api.github.com/repos/VictoriaMetrics/VictoriaTraces/releases/latest" \
      | grep -m1 '"tag_name":' \
      | sed -E 's/.*"([^"]+)".*/\1/' || true)
  elif command -v wget >/dev/null 2>&1; then
    tag=$(wget -qO- "https://api.github.com/repos/VictoriaMetrics/VictoriaTraces/releases/latest" \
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

TARBALL="$TMP_DIR/victoria-traces.tar.gz"
DOWNLOAD_URL="https://github.com/VictoriaMetrics/VictoriaTraces/releases/download/${VERSION_TAG}/victoria-traces-linux-${ARCH}-${VERSION_TAG}.tar.gz"

echo "Downloading VictoriaTraces ${VERSION_TAG} (${ARCH})..."
download_file "$DOWNLOAD_URL" "$TARBALL"

tar -xzf "$TARBALL" -C "$TMP_DIR" victoria-traces-prod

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

sudo install -m 0755 "$TMP_DIR/victoria-traces-prod" "$BIN_PATH"
sudo mkdir -p "$DATA_DIR"
sudo chown -R "$SERVICE_NAME:$SERVICE_NAME" "$DATA_DIR"

sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" >/dev/null <<EOF
[Unit]
Description=VictoriaTraces service
Documentation=https://docs.victoriametrics.com/victoriatraces/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_NAME}
Group=${SERVICE_NAME}
ExecStart=${BIN_PATH} \\
  -storageDataPath=${DATA_DIR} \\
  -httpListenAddr=${HTTP_LISTEN_ADDR} \\
  -retentionPeriod=${RETENTION_PERIOD} \\
  -retention.maxDiskSpaceUsageBytes=${MAX_DISK_USAGE} \\
  -memory.allowedPercent=${MEMORY_ALLOWED_PERCENT}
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
echo "VictoriaTraces ${VERSION_TAG} installed at ${BIN_PATH}"
echo "Listen address: ${HTTP_LISTEN_ADDR} | Data dir: ${DATA_DIR}"
echo "Retention: ${RETENTION_PERIOD} (max disk: ${MAX_DISK_USAGE})"
echo "OTLP HTTP endpoint: http://localhost${HTTP_LISTEN_ADDR}/insert/opentelemetry/v1/traces"
echo "Jaeger UI API (Grafana datasource): http://localhost${HTTP_LISTEN_ADDR}/select/jaeger"
echo "Next steps:"
echo "  sudo systemctl enable --now ${SERVICE_NAME}"
echo "  sudo systemctl status ${SERVICE_NAME}"
echo "  sudo journalctl -u ${SERVICE_NAME} -f"
