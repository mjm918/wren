#!/usr/bin/env bash
# Makes the config and secrets for your team's Wren server. Run it once.
#
#   ./setup.sh team.example.com admin@example.com
#
# Before you run it: point the DNS name (an A record) at this computer and
# open ports 80, 443, 7881 (TCP) and 443, 50100-50200 (UDP).
set -euo pipefail
cd "$(dirname "$0")"

DOMAIN="${1:-}"
ADMIN_EMAIL="${2:-}"
if [ -f config/secrets.env ]; then
  echo "config/ already exists. It was not changed. Delete config/ only if you want to start over (this breaks a running server)."
  # Safe to do again. It also turns the nightly backup on for a server that
  # was set up before there was one, and asks once where the backups go.
  if [ -t 0 ]; then ./backup.sh choose --first || true; fi
  ./backup.sh schedule
  exit 0
fi
if [ -z "$DOMAIN" ] || [ -z "$ADMIN_EMAIL" ]; then
  echo "usage: $0 <team address, like team.example.com> <your email>"
  exit 1
fi

rand() { openssl rand -base64 $(( $1 * 2 )) | tr -dc 'A-Za-z0-9' | cut -c1-"$1"; }

mkdir -p config/bootstrap
ADMIN_PASSWORD="$(rand 24)"
# The sign-in server wants exactly 64 letters and digits here.
OIDC_SECRET="$(rand 64)"
LK_KEY="wren$(rand 10)"
LK_SECRET="$(rand 48)"
# The proxy's own network to the sign-in server (see "edge" in compose.yml).
EDGE_SUBNET="10.213.77.0/28"

cat > .env <<ENV
TEAM_DOMAIN=$DOMAIN
# If this clashes with a network you already have, change it here and in
# trusted_proxies in config/rauthy.toml.
WREN_EDGE_SUBNET=$EDGE_SUBNET
ENV

cat > config/secrets.env <<ENV
# Keep this file private. It is only here so you can look things up.
TEAM_DOMAIN=$DOMAIN
ADMIN_EMAIL=$ADMIN_EMAIL
ADMIN_PASSWORD=$ADMIN_PASSWORD
ENV
chmod 600 config/secrets.env

{
  cat <<TOML
[bootstrap]
admin_email = '$ADMIN_EMAIL'
password_plain = '$ADMIN_PASSWORD'
bootstrap_dir = 'bootstrap'
# Apply bootstrap/clients.json on every start, not only the first one.
reconcile = true

[server]
listen_address = '0.0.0.0'
port_http = 8080
scheme = 'http'
pub_url = '$DOMAIN'
proxy_mode = true
# Only the proxy's network: anyone else could fake the visitor's address.
trusted_proxies = ['$EDGE_SUBNET']

[webauthn]
rp_id = '$DOMAIN'
rp_origin = 'https://$DOMAIN:443'
rp_name = 'Wren'

[email]
rauthy_admin_email = '$ADMIN_EMAIL'
# The first word in the subject of every email.
sub_prefix = 'Wren'
# To send invites and password resets, fill in your mail server here
# and restart: docker compose restart signin
#smtp_url = 'smtp.example.com'
#smtp_username = ''
#smtp_password = ''
#smtp_from = 'Wren <wren@$DOMAIN>'

TOML
  docker run --rm ghcr.io/sebadob/rauthy:0.38.2 generate-enc-key
  echo
  docker run --rm ghcr.io/sebadob/rauthy:0.38.2 generate-secrets
  cat <<TOML
node_id = 1
nodes = ["1 localhost:8100 localhost:8200"]
TOML
} > config/rauthy.toml

cat > config/bootstrap/clients.json <<JSON
[
  {
    "id": "wren",
    "name": "Wren",
    "secret": { "Plain": "$OIDC_SECRET" },
    "redirect_uris": ["https://$DOMAIN/_tuwunel/sso/callback/wren"],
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

cat > config/livekit.yaml <<YAML
port: 7880
rtc:
  tcp_port: 7881
  port_range_start: 50100
  port_range_end: 50200
  use_external_ip: true
keys:
  $LK_KEY: $LK_SECRET
webhook:
  api_key: $LK_KEY
  urls:
    - http://homeserver:8008/_tuwunel/livekit/webhook
YAML

cat > config/tuwunel.toml <<TOML
[global]
server_name = "$DOMAIN"
database_path = "/var/lib/tuwunel"
address = "0.0.0.0"
port = 8008
max_request_size = 104857600
# People get an account by signing in through the sign-in server.
allow_registration = false
# A private team server. Set to true to talk to other Matrix servers.
allow_federation = false
# No emoji is added to the names of new people.
new_user_displayname_suffix = ""
log = "warn"

[global.well_known]
client = "https://$DOMAIN"
server = "$DOMAIN:443"

[[global.well_known.rtc_transports]]
type = "livekit"
url = "wss://$DOMAIN/livekit"

[global.livekit]
url = "wss://$DOMAIN/livekit"
api_key = "$LK_KEY"
api_secret = "$LK_SECRET"

[[global.identity_provider]]
brand = "rauthy"
name = "Team sign-in"
client_id = "wren"
client_secret = "$OIDC_SECRET"
issuer_url = "https://$DOMAIN/auth/v1"
default = true
TOML
chmod 600 config/rauthy.toml config/tuwunel.toml config/livekit.yaml config/bootstrap/clients.json
chmod 644 config/rauthy.toml config/bootstrap/clients.json

# Asks where the backups should go. This server, unless you pick another
# place. With nobody at the keyboard it does not ask.
if [ -t 0 ]; then
  ./backup.sh choose --first || echo "The backups go to this server for now. Pick another place later: ./backup.sh choose"
else
  echo "The backups go to this server (/var/backups/wren). Pick another place any time: ./backup.sh choose"
fi
# Makes the backup password, shows it once, and turns on the nightly backup.
./backup.sh schedule || echo "The nightly backup could not be turned on. Try later: ./backup.sh schedule"

echo "Done. Now start it:   docker compose up -d"
echo "Then open https://$DOMAIN/auth/v1/ and sign in as $ADMIN_EMAIL."
echo "The first password is in config/secrets.env. Add a passkey, then add your team."
echo "About backups, and how to send them off this computer: README.md, \"Back up and restore\"."
