#!/bin/bash
# Lets a metacheck workspace on the same SRC private network use the language
# model of this GPU workspace (Ollama on 127.0.0.1:11434, which has no login
# of its own), whenever this workspace is switched on. The metacheck
# workspace asks it before its other models (metacheck_llm_gpu_* in
# metacheck.yml, app/llm_first.R) and goes on without it while it is paused.
#
# Run on the GPU workspace, as root, once; running it again changes nothing
# and prints the settings again:
#   sudo bash gpu-share-model.sh [port]
#
# It installs nginx, which then
# - listens only on this workspace's private network address (10.x.x.x), on
#   the port given (default 11435), not on the internet;
# - asks for a key (Authorization: Bearer ...), made here and kept in
#   /etc/metacheck-gpu-share.key, readable by root only;
# - passes on only the two OpenAI-compatible requests metacheck makes, so the
#   model cannot be downloaded, replaced or deleted through it.
# Ollama itself is not changed and keeps listening on 127.0.0.1 only, so an
# SSH tunnel to it works as before.
set -euo pipefail
PORT="${1:-11435}"
KEY_FILE=/etc/metacheck-gpu-share.key
CONF=/etc/nginx/conf.d/metacheck-gpu-share.conf

[ "$(id -u)" = 0 ] || { echo "Run as root: sudo bash $0" >&2; exit 1; }
case "$PORT" in ''|*[!0-9]*) echo "The port must be a number." >&2; exit 1;; esac
ADDRESS=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | grep -E '^10\.' | head -1 || true)
[ -n "$ADDRESS" ] || { echo "No private network address (10.x.x.x) found: attach the SRC private network to this workspace first." >&2; exit 1; }
curl -fsS -m 5 http://127.0.0.1:11434/api/version >/dev/null || { echo "Ollama does not answer on 127.0.0.1:11434." >&2; exit 1; }

if ! command -v nginx >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq nginx-light >/dev/null
fi
# nginx's own example site listens on port 80 of every address
rm -f /etc/nginx/sites-enabled/default

if [ ! -s "$KEY_FILE" ]; then
  (umask 077; openssl rand -hex 32 > "$KEY_FILE")
fi
chmod 600 "$KEY_FILE"
KEY=$(cat "$KEY_FILE")

(umask 077; cat > "$CONF" <<CONF
# Written by gpu-share-model.sh (scienceverse/surf-research-cloud). Holds the
# key: readable by root only.
server {
    listen $ADDRESS:$PORT;
    server_name _;
    client_max_body_size 20m;

    location = /v1/chat/completions {
        if (\$http_authorization != "Bearer $KEY") { return 401; }
        proxy_pass http://127.0.0.1:11434;
        proxy_http_version 1.1;
        proxy_read_timeout 600s;
        proxy_buffering off;
    }

    location = /v1/models {
        if (\$http_authorization != "Bearer $KEY") { return 401; }
        proxy_pass http://127.0.0.1:11434;
    }

    location / {
        return 404;
    }
}
CONF
)
chmod 600 "$CONF"

# After a pause the private address may not be there yet when nginx starts:
# wait for the network, and try again when starting fails.
mkdir -p /etc/systemd/system/nginx.service.d
cat > /etc/systemd/system/nginx.service.d/metacheck-gpu-share.conf <<UNIT
[Unit]
After=network-online.target
Wants=network-online.target
[Service]
Restart=on-failure
RestartSec=10
UNIT
systemctl daemon-reload
nginx -t -q
systemctl enable -q nginx
systemctl restart nginx

code() { curl -s -o /dev/null -m 10 -w '%{http_code}' "$@" || true; }
WITH=$(code -H "Authorization: Bearer $KEY" "http://$ADDRESS:$PORT/v1/models")
WITHOUT=$(code "http://$ADDRESS:$PORT/v1/models")
OTHER=$(code -H "Authorization: Bearer $KEY" "http://$ADDRESS:$PORT/api/tags")
[ "$WITH" = 200 ] && [ "$WITHOUT" = 401 ] && [ "$OTHER" = 404 ] || {
  echo "The check failed: with the key $WITH (expected 200), without it $WITHOUT (401), another request $OTHER (404)." >&2; exit 1; }

echo "The model is shared at http://$ADDRESS:$PORT/v1 (with the key 200, without it 401, other requests 404)."
echo "Models: $(curl -s -m 10 -H "Authorization: Bearer $KEY" "http://$ADDRESS:$PORT/v1/models" | grep -o '"id":"[^"]*"' | cut -d'"' -f4 | tr '\n' ' ')"
echo "Settings for the metacheck workspace (the key: sudo cat $KEY_FILE):"
echo "  metacheck_llm_gpu_url=http://$ADDRESS:$PORT/v1"
echo "  metacheck_llm_gpu_models=<one or more of the models above, separated by commas>"
echo "  metacheck_llm_gpu_api_key=<the key>"
