#!/usr/bin/env bash
# Starts the whole team server on this computer for testing. See compose.local.yml.
set -euo pipefail
cd "$(dirname "$0")"
L=.local
COMPOSE=(docker compose -f compose.local.yml)

case "${1:-up}" in
  down) "${COMPOSE[@]}" down; exit 0 ;;
  wipe) "${COMPOSE[@]}" down -v; rm -rf "$L"; echo "Deleted all local test data."; exit 0 ;;
  up) ;;
  *) echo "usage: $0 [up|down|wipe]"; exit 1 ;;
esac

# Random letters and digits. (Not "tr </dev/urandom | head": that pipe fails under pipefail.)
rand() { openssl rand -base64 $(( $1 * 2 )) | tr -dc 'A-Za-z0-9' | cut -c1-"$1"; }

if [ ! -f "$L/secrets.env" ]; then
  mkdir -p "$L/bootstrap"
  ADMIN_PASSWORD="$(rand 20)"
  # The sign-in server wants exactly 64 letters and digits here.
  OIDC_SECRET="$(rand 64)"
  LK_KEY="wren$(rand 10)"
  LK_SECRET="$(rand 48)"
  REG_TOKEN="$(rand 24)"
  cat > "$L/secrets.env" <<ENV
# Test secrets for the local server. Made by local-up.sh. Do not reuse anywhere.
ADMIN_EMAIL=admin@localhost
ADMIN_PASSWORD=$ADMIN_PASSWORD
OIDC_SECRET=$OIDC_SECRET
LIVEKIT_KEY=$LK_KEY
LIVEKIT_SECRET=$LK_SECRET
REGISTRATION_TOKEN=$REG_TOKEN
ENV
  chmod 600 "$L/secrets.env"

  {
    cat <<TOML
[bootstrap]
admin_email = 'admin@localhost'
password_plain = '$ADMIN_PASSWORD'
bootstrap_dir = 'bootstrap'
# Apply bootstrap/clients.json on every start, not only the first one.
reconcile = true

[server]
listen_address = '0.0.0.0'
port_http = 8080
scheme = 'http'
pub_url = 'localhost:8080'

[webauthn]
rp_id = 'localhost'
rp_origin = 'http://localhost:8080'
rp_name = 'Wren (local test)'

[email]
rauthy_admin_email = 'admin@localhost'
sub_prefix = 'Wren'
smtp_url = 'mail'
smtp_port = 1025
smtp_from = 'Wren <wren@localhost>'
smtp_tls_mode = 'danger-insecure'

[user_registration]
enable = true

TOML
    docker run --rm ghcr.io/sebadob/rauthy:0.38.2 generate-enc-key
    echo
    docker run --rm ghcr.io/sebadob/rauthy:0.38.2 generate-secrets
    cat <<TOML
node_id = 1
nodes = ["1 localhost:8100 localhost:8200"]
insecure_cookie = true
TOML
  } > "$L/rauthy.toml"

  cat > "$L/bootstrap/clients.json" <<JSON
[
  {
    "id": "wren",
    "name": "Wren",
    "secret": { "Plain": "$OIDC_SECRET" },
    "redirect_uris": ["http://localhost:8009/_tuwunel/sso/callback/wren"],
    "enabled": true,
    "flows_enabled": ["authorization_code", "refresh_token"],
    "access_token_alg": "RS256",
    "id_token_alg": "RS256",
    "auth_code_lifetime": 60,
    "access_token_lifetime": 3600,
    "scopes": ["openid", "profile", "email"],
    "default_scopes": ["openid", "profile", "email"],
    "challenges": ["S256"],
    "force_mfa": false
  }
]
JSON

  cat > "$L/livekit.yaml" <<YAML
port: 7880
bind_addresses: [""]
rtc:
  tcp_port: 7881
  udp_port: 7882
  use_external_ip: false
  node_ip: 127.0.0.1
keys:
  $LK_KEY: $LK_SECRET
webhook:
  api_key: $LK_KEY
  urls:
    - http://localhost:8009/_tuwunel/livekit/webhook
YAML

  cat > "$L/tuwunel.toml" <<TOML
[global]
server_name = "localhost:8009"
database_path = "/var/lib/tuwunel"
address = "0.0.0.0"
port = 8009
max_request_size = 52428800
allow_registration = true
registration_token = "$REG_TOKEN"
allow_federation = false
# No emoji is added to the names of new people.
new_user_displayname_suffix = ""
log = "warn"

[global.well_known]
client = "http://localhost:8009"

[[global.well_known.rtc_transports]]
type = "livekit"
url = "ws://localhost:7880"

[global.livekit]
url = "ws://localhost:7880"
api_key = "$LK_KEY"
api_secret = "$LK_SECRET"

[[global.identity_provider]]
brand = "rauthy"
name = "Team sign-in"
client_id = "wren"
client_secret = "$OIDC_SECRET"
issuer_url = "http://localhost:8080/auth/v1"
default = true
TOML
  chmod 644 "$L/rauthy.toml" "$L/tuwunel.toml" "$L/livekit.yaml" "$L/bootstrap/clients.json"
  echo "Made new test secrets in $L/ (admin sign-in is in $L/secrets.env)."
fi

"${COMPOSE[@]}" up -d
echo
echo "Chat server   http://localhost:8009"
echo "Sign-in       http://localhost:8080/auth/v1/   (admin: see $L/secrets.env)"
echo "Calls         ws://localhost:7880"
echo "Guest links   http://localhost:8020/meet/"
echo "Test mailbox  http://localhost:1080"
