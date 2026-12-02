#!/usr/bin/env bash
set -euo pipefail

FALLBACK_VERSION="1.13.1"
LISTEN_ADDR="${LISTEN_ADDR:-:9100}"
SERVICE_NAME="node_exporter"
INSTALL_DIR="/opt/node_exporter"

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
    tag=$(curl -fsSL "https://api.github.com/repos/prometheus/node_exporter/releases/latest" \
      | grep -m1 '"tag_name":' \
      | sed -E 's/.*"([^"]+)".*/\1/' || true)
  elif command -v wget >/dev/null 2>&1; then
    tag=$(wget -qO- "https://api.github.com/repos/prometheus/node_exporter/releases/latest" \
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
RAW_VERSION="${VERSION:-$(get_latest_version)}"
VERSION_NUM="${RAW_VERSION#v}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

TARBALL="$TMP_DIR/node_exporter.tar.gz"
DOWNLOAD_URL="https://github.com/prometheus/node_exporter/releases/download/v${VERSION_NUM}/node_exporter-${VERSION_NUM}.linux-${ARCH}.tar.gz"

echo "Downloading node_exporter v${VERSION_NUM} (${ARCH})..."
download_file "$DOWNLOAD_URL" "$TARBALL"

mkdir -p "$TMP_DIR/extract"
tar --strip-components=1 -xzf "$TARBALL" -C "$TMP_DIR/extract"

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

sudo mkdir -p "$INSTALL_DIR"
sudo install -m 0755 -o "$SERVICE_NAME" -g "$SERVICE_NAME" \
  "$TMP_DIR/extract/node_exporter" "$INSTALL_DIR/node_exporter"
sudo chown -R "$SERVICE_NAME:$SERVICE_NAME" "$INSTALL_DIR"

sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" >/dev/null <<EOF
[Unit]
Description=Node Exporter
Documentation=https://prometheus.io/docs/guides/node-exporter/
Wants=network-online.target
After=network-online.target

[Service]
User=${SERVICE_NAME}
Group=${SERVICE_NAME}
Type=simple
Restart=on-failure
ExecStart=${INSTALL_DIR}/node_exporter --web.listen-address=${LISTEN_ADDR}

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
if [ "$WAS_ACTIVE" -eq 1 ]; then
  sudo systemctl restart "$SERVICE_NAME"
fi

echo ""
echo "node_exporter v${VERSION_NUM} installed at ${INSTALL_DIR}/node_exporter"
echo "Installed version: $("${INSTALL_DIR}/node_exporter" --version 2>&1 | head -n1)"
echo "Listen address: ${LISTEN_ADDR}"
echo "Next steps:"
echo "  sudo systemctl enable --now ${SERVICE_NAME}"
echo "  sudo systemctl status ${SERVICE_NAME}"
echo "  sudo journalctl -u ${SERVICE_NAME} -f"
