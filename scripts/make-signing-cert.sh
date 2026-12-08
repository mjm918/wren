#!/usr/bin/env bash
# Makes the self-signed certificate that signs the Mac app of every release,
# and prints what to put in the GitHub repo secrets.
#
# Run it ONCE for the project, on your own Mac:
#
#   scripts/make-signing-cert.sh
#
# Options:
#   --name "Wren Release"   the certificate's name (CI signs with this name)
#   --out <folder>          where the files go (default: ./wren-signing-cert)
#   --years 20              how long it is valid
#
# Why: macOS remembers what an app may use (microphone, camera, screen) by
# who signed it. With the same certificate on every release, people keep
# those permissions when they update. This is not an Apple certificate (no
# paid account needed), so macOS still asks once before the first open.
#
# The private key must stay secret. Put the two values in the repo secrets,
# keep one copy of the .p12 file and its password somewhere safe and offline
# (a password manager), and delete the folder. If the key is ever lost, a new
# certificate works, but everyone has to allow the permissions once more.
#
# Uses only openssl (comes with macOS) and base64. Nothing is added to your
# keychain.
set -euo pipefail

NAME="Wren Release"
OUT="./wren-signing-cert"
YEARS=20
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) NAME="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --years) YEARS="$2"; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 1 ;;
  esac
done

OPENSSL="${OPENSSL:-openssl}"
if [[ -e "$OUT" ]]; then
  echo "error: $OUT already exists. Move it away first; never overwrite a key by accident." >&2
  exit 1
fi
mkdir -p "$OUT"
chmod 700 "$OUT"
umask 077

KEY="$OUT/key.pem"
CERT="$OUT/cert.pem"
P12="$OUT/signing.p12"
CONF="$OUT/openssl.cnf"

# A code signing certificate: digital signature only, for code signing only.
cat >"$CONF" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign
prompt = no

[dn]
CN = $NAME

[codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL" req -x509 -newkey rsa:3072 -sha256 -nodes \
  -days $((YEARS * 365)) -config "$CONF" \
  -keyout "$KEY" -out "$CERT" 2>/dev/null

PASSWORD="$("$OPENSSL" rand -base64 24 | tr -d '/+=' | cut -c1-28)"

# macOS (`security import`) reads the older PKCS#12 encryption best.
# OpenSSL 3 uses a newer one by default, so ask for the older one there.
p12_args=()
if "$OPENSSL" version | grep -q '^OpenSSL 3'; then
  p12_args=(-keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1)
fi
"$OPENSSL" pkcs12 -export ${p12_args[@]+"${p12_args[@]}"} \
  -inkey "$KEY" -in "$CERT" -name "$NAME" \
  -out "$P12" -passout "pass:$PASSWORD"

base64 <"$P12" | tr -d '\n' >"$OUT/SIGNING_CERTIFICATE_P12.txt"
printf '%s' "$PASSWORD" >"$OUT/SIGNING_CERTIFICATE_PASSWORD.txt"

# The key now lives inside the password-protected .p12 only.
rm -f "$KEY" "$CONF"

FINGERPRINT="$("$OPENSSL" x509 -in "$CERT" -noout -fingerprint -sha1 | cut -d= -f2)"
UNTIL="$("$OPENSSL" x509 -in "$CERT" -noout -enddate | cut -d= -f2)"

cat <<EOF

Made a code signing certificate "$NAME"
  SHA-1:       $FINGERPRINT
  valid until: $UNTIL
  files in:    $OUT

Put these two values in the repo secrets
(GitHub: Settings > Secrets and variables > Actions > New repository secret):

  SIGNING_CERTIFICATE_P12        the text in $OUT/SIGNING_CERTIFICATE_P12.txt
  SIGNING_CERTIFICATE_PASSWORD   the text in $OUT/SIGNING_CERTIFICATE_PASSWORD.txt

Or with the GitHub command line, from the repo folder:

  gh secret set SIGNING_CERTIFICATE_P12 < "$OUT/SIGNING_CERTIFICATE_P12.txt"
  gh secret set SIGNING_CERTIFICATE_PASSWORD < "$OUT/SIGNING_CERTIFICATE_PASSWORD.txt"

Then keep $OUT/signing.p12 and the password in a safe place offline,
and delete the folder:

  rm -rf "$OUT"
EOF
