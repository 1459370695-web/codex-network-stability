#!/bin/bash
# Read-only network probes. Usage: probe.sh <label> [proxy-url]
# If proxy-url is supplied, curl additionally probes through that explicit HTTP proxy.
set -u

LABEL="${1:?usage: probe.sh <label> [proxy-url]}"
PROXY_URL="${2:-}"
BASE="$(cd "$(dirname "$0")" && pwd)"
STAMP="$(date '+%Y%m%d-%H%M%S')"
OUT="${PROBE_OUT:-$BASE/probes/${LABEL}-${STAMP}.txt}"
mkdir -p "$BASE/probes"
exec > "$OUT" 2>&1

HOSTS=(chatgpt.com ws.chatgpt.com api.openai.com auth.openai.com github.com)

echo "label=$LABEL"
echo "time=$(date '+%F %T %Z')"
echo "proxy_arg=${PROXY_URL:-direct-no-explicit-proxy}"
echo "curl=$(curl --version | head -1)"
echo "scutil_proxy_now:"
scutil --proxy
echo "default_route_now:"
route -n get default 2>&1
echo "dns_resolvers:"
scutil --dns | sed -n '1,60p'

probe_one() {
  local host="$1"
  echo
  echo "===== $host ====="
  echo "dns_system: $(dscacheutil -q host -a name "$host" 2>/dev/null | awk '/ip_address:/{printf "%s ",$2}')"
  echo "dns_dig: $(dig +time=2 +tries=1 +short "$host" A 2>&1 | paste -sd, -)"
  echo "dns_dig_1.1.1.1: $(dig +time=2 +tries=1 +short @1.1.1.1 "$host" A 2>&1 | paste -sd, -)"

  local rc
  local t0 t1
  t0=$(python3 -c 'import time;print(time.time())')
  nc -vz -G 4 -w 4 "$host" 443 >/tmp/codex-probe-nc.$$ 2>&1
  rc=$?
  t1=$(python3 -c 'import time;print(time.time())')
  echo "tcp443_direct: rc=$rc elapsed=$(python3 -c "print(round($t1-$t0,3))") detail=$(tr '\n' ' ' </tmp/codex-probe-nc.$$ | cut -c1-240)"
  rm -f /tmp/codex-probe-nc.$$

  local wfmt='http_code=%{http_code} remote_ip=%{remote_ip} connect=%{time_connect} tls=%{time_appconnect} total=%{time_total} ssl_verify=%{ssl_verify_result} http_ver=%{http_version} proxied=%{http_connect}'

  curl -sS -o /dev/null --connect-timeout 5 --max-time 15 -w "https_direct: $wfmt\n" "https://$host/" 2>/tmp/codex-probe-curl.$$
  rc=$?
  echo "https_direct_rc=$rc $(tr '\n' ' ' </tmp/codex-probe-curl.$$ | cut -c1-260)"
  rm -f /tmp/codex-probe-curl.$$

  if [ -n "$PROXY_URL" ]; then
    curl -sS -o /dev/null --connect-timeout 5 --max-time 15 -x "$PROXY_URL" -w "https_via_explicit_proxy: $wfmt\n" "https://$host/" 2>/tmp/codex-probe-curl.$$
    rc=$?
    echo "https_via_explicit_proxy_rc=$rc $(tr '\n' ' ' </tmp/codex-probe-curl.$$ | cut -c1-260)"
    rm -f /tmp/codex-probe-curl.$$
  fi

  local headers="/tmp/codex-probe-ws-headers.$$"
  local wsurl="https://$host/"
  if [ "$host" = "chatgpt.com" ]; then
    # Codex's Responses WebSocket endpoint, observed in the Codex log.
    wsurl="https://$host/backend-api/codex/responses"
  fi
  curl -sS -o /dev/null --connect-timeout 5 --max-time 8 --http1.1 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
    -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
    -D "$headers" -w "ws_handshake_direct: $wfmt\n" "$wsurl" 2>/tmp/codex-probe-curl.$$
  rc=$?
  echo "ws_handshake_direct_rc=$rc $(tr '\n' ' ' </tmp/codex-probe-curl.$$ | cut -c1-260)"
  echo "ws_handshake_direct_status: $(grep -m1 '^HTTP/' "$headers" | tr -d '\r')"
  echo "ws_handshake_direct_accept: $(grep -i -m1 '^sec-websocket-accept:' "$headers" | tr -d '\r')"
  rm -f /tmp/codex-probe-curl.$$

  if [ -n "$PROXY_URL" ]; then
    curl -sS -o /dev/null --connect-timeout 5 --max-time 8 --http1.1 -x "$PROXY_URL" \
      -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
      -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
      -D "$headers" -w "ws_handshake_via_explicit_proxy: $wfmt\n" "$wsurl" 2>/tmp/codex-probe-curl.$$
    rc=$?
    echo "ws_handshake_via_explicit_proxy_rc=$rc $(tr '\n' ' ' </tmp/codex-probe-curl.$$ | cut -c1-260)"
    echo "ws_handshake_proxy_status: $(grep -m1 '^HTTP/' "$headers" | tr -d '\r')"
    echo "ws_handshake_proxy_accept: $(grep -i -m1 '^sec-websocket-accept:' "$headers" | tr -d '\r')"
    rm -f /tmp/codex-probe-curl.$$
  fi
  rm -f "$headers"

  # End-to-end TLS through the explicit proxy (CONNECT tunnel), independent of curl's TLS stack.
  if [ -n "$PROXY_URL" ]; then
    local hostport="${PROXY_URL#http://}"
    echo "tls_openssl_via_proxy:"
    echo | perl -e 'alarm 10; exec @ARGV' openssl s_client -proxy "$hostport" -connect "$host:443" -servername "$host" -brief 2>&1 | head -12
  else
    echo "tls_openssl_direct:"
    echo | perl -e 'alarm 10; exec @ARGV' openssl s_client -connect "$host:443" -servername "$host" -brief 2>&1 | head -12
  fi
}

for host in "${HOSTS[@]}"; do probe_one "$host"; done

echo
echo "===== Codex socket snapshot ====="
lsof -nP -iTCP 2>/dev/null | grep -iE 'codex|chatgpt' | head -80
echo
echo "probe_done=$(date '+%F %T %Z')"
echo "probe_file=$OUT"
