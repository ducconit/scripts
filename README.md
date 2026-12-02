## EZ Script

Bộ script cài đặt và nâng cấp nhanh các dịch vụ trên Ubuntu/Debian (`amd64` / `arm64`, hỗ trợ chạy lại để upgrade tự động).

1. [node_exporter.sh](./node_exporter.sh) — Cài đặt / nâng cấp Prometheus Node Exporter (`v1.13.1`+)
```bash
bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/node_exporter.sh)
sudo systemctl enable --now node_exporter
# Port mặc định: 9100
# Biến môi trường tùy chọn: LISTEN_ADDR=127.0.0.1:9100 VERSION=1.13.1
```

2. [melisearch.sh](./melisearch.sh) — Cài đặt Meilisearch trên server Ubuntu/amd64
```bash
bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/melisearch.sh)
sudo systemctl enable --now melisearch
# Port mặc định: 7700
```

3. [victoriametrics.sh](./victoriametrics.sh) — Cài đặt / nâng cấp VictoriaMetrics Single-Node
```bash
bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/victoriametrics.sh)
sudo systemctl enable --now victoriametrics
# Port mặc định: 8428
# Biến môi trường tùy chọn: HTTP_LISTEN_ADDR=:8428 RETENTION_PERIOD=30d MEMORY_ALLOWED_PERCENT=60 VERSION=v1.157.0
```

4. [victorialogs.sh](./victorialogs.sh) — Cài đặt / nâng cấp VictoriaLogs Single-Node
```bash
bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/victorialogs.sh)
sudo systemctl enable --now victorialogs
# Port mặc định: 9428
# Biến môi trường tùy chọn: HTTP_LISTEN_ADDR=:9428 RETENTION_PERIOD=14d MAX_DISK_USAGE=50GiB MAX_LINE_SIZE=256KB MEMORY_ALLOWED_PERCENT=60
```

5. [victoriatraces.sh](./victoriatraces.sh) — Cài đặt / nâng cấp VictoriaTraces Single-Node
```bash
bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/victoriatraces.sh)
sudo systemctl enable --now victoriatraces
# Port mặc định: 10428 (OTLP HTTP: /insert/opentelemetry/v1/traces | Jaeger API: /select/jaeger)
# Biến môi trường tùy chọn: HTTP_LISTEN_ADDR=:10428 RETENTION_PERIOD=7d MAX_DISK_USAGE=20GiB MEMORY_ALLOWED_PERCENT=60
```

6. [vmagent.sh](./vmagent.sh) — Cài đặt / nâng cấp VictoriaMetrics vmagent (scrape & remote write)
```bash
REMOTE_WRITE_URL="http://127.0.0.1:8428/api/v1/write" \
  bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/vmagent.sh)
sudo systemctl enable --now vmagent
# Port mặc định: 127.0.0.1:8429 | Config: /etc/vmagent/prometheus.yml
# Biến môi trường tùy chọn: REMOTE_WRITE_URL MAX_DISK_USAGE=1GiB VMAGENT_HOST VMAGENT_ENV=prod REMOTE_WRITE_BEARER_TOKEN_FILE FORCE_CONFIG=1
```

7. [vector.sh](./vector.sh) — Cài đặt Vector (APT chính thức) thu thập Docker logs -> VictoriaLogs (tùy chọn kết nối / cài kèm `node_exporter` -> VictoriaMetrics)
```bash
# Mặc định: chỉ cài Vector + gom Docker logs -> VictoriaLogs (không kết nối node_exporter)
VECTOR_ENV="prod" \
VICTORIALOGS_URL="http://127.0.0.1:9428" \
  bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/vector.sh)
sudo systemctl enable --now vector

# Option 1: kết nối với node_exporter đã cài sẵn trên máy -> VictoriaMetrics
VECTOR_ENV="prod" \
VICTORIALOGS_URL="http://127.0.0.1:9428" \
VICTORIAMETRICS_URL="http://127.0.0.1:8428" \
  bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/vector.sh) --scrape-node-exporter

# Option 2: 1 command cài cả node_exporter (127.0.0.1:9100) + Vector và tự kết nối sẵn
VECTOR_ENV="prod" \
VICTORIALOGS_URL="http://127.0.0.1:9428" \
VICTORIAMETRICS_URL="http://127.0.0.1:8428" \
  bash <(wget -qO- https://raw.githubusercontent.com/ducconit/scripts/main/vector.sh) --with-node-exporter

# Config: /etc/vector/vector.yaml
# Biến môi trường tùy chọn: VECTOR_ENV=prod VECTOR_HOST ENABLE_NODE_EXPORTER=1 WITH_NODE_EXPORTER=1 NODE_EXPORTER_LISTEN_ADDR=127.0.0.1:9100 NODE_EXPORTER_URL LOG_THROTTLE_PER_SEC=200 FORCE_CONFIG=1
```
