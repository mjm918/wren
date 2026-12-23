#!/usr/bin/env bash
# Writes the update file of a release: which version it is and where its
# files are, with their sizes and SHA-256, signed with the "Wren Release"
# key. Wren reads it to update itself (app/lib/updates/).
#
#   scripts/make-update-manifest.sh <tag> <version> <build number> [out file]
#
# Needs: gh (signed in), openssl, python3, and in the environment the two
# release secrets: P12 (the .p12 in base64) and P12_PASSWORD.
# The release may still be a draft. Its files must all be uploaded.
#
# HASHES_DIR (set in CI): files of `sha256sum` lines made by the build jobs
# from the files they built. Then those hashes are signed, and the script
# stops if a file on the release is not the one that was built. Without it
# (a run by hand) the hashes come from the release itself.
set -euo pipefail

TAG="${1:?tag}"
VERSION="${2:?version}"
BUILD="${3:?build number}"
OUT="${4:-dist/wren-update.json}"
REPO="${GITHUB_REPOSITORY:-mjm918/wren}"
: "${P12:?P12 (base64 .p12) is not set}"
: "${P12_PASSWORD:?P12_PASSWORD is not set}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

# The release, draft or not, through its API address (drafts have no tag yet).
api="$(gh release view "$TAG" --repo "$REPO" --json apiUrl --jq .apiUrl)"
gh api "$api" >"$WORK/release.json"

python3 - "$WORK/release.json" "$REPO" "$TAG" "$VERSION" "$BUILD" "$WORK" >"$WORK/payload.json" <<'PY'
import hashlib, json, os, subprocess, sys
release, repo, tag, version, build, work = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]), sys.argv[6]

built = {}
hashes_dir = os.environ.get("HASHES_DIR")
if hashes_dir:
    for fn in os.listdir(hashes_dir):
        for line in open(os.path.join(hashes_dir, fn)):
            if line.strip():
                h, n = line.split(None, 1)
                built[n.strip().lstrip("*")] = h.lower()

def sha256_of(name):
    # GitHub gave no hash (it may not for drafts): download the file and hash it.
    subprocess.run(["gh", "release", "download", tag, "--repo", repo, "--pattern", name, "--dir", work, "--clobber"],
                   check=True, stdout=sys.stderr)
    h = hashlib.sha256()
    with open(os.path.join(work, name), "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    os.remove(os.path.join(work, name))
    return h.hexdigest()

assets = {a["name"]: a for a in json.load(open(release))["assets"]}
wanted = {
    # Named "macos" up to 0.2.0. Those copies were signed with another
    # certificate and cannot take this app, so they must not find it here:
    # they show the download page instead.
    "macos-apple": f"Wren-{version}-mac.zip",
    "windows-x64": f"Wren-{version}-windows-x64-setup.exe",
    "linux-x64": f"Wren-{version}-linux-x64.AppImage",
    "linux-arm64": f"Wren-{version}-linux-arm64.AppImage",
}
files = {}
for key, name in wanted.items():
    a = assets.get(name)
    if a is None:
        sys.exit(f"{name} is missing from the release")
    digest = a.get("digest") or ""
    on_release = digest.split(":", 1)[1] if digest.startswith("sha256:") else None
    if hashes_dir:
        if name not in built:
            sys.exit(f"{name}: no hash from the job that built it")
        sha = built[name]
        if (on_release or sha256_of(name)) != sha:
            sys.exit(f"{name} on the release is not the file that was built. Not signing.")
    else:
        sha = on_release or sha256_of(name)
    files[key] = {
        # The address once the release is out (a draft's address changes).
        "url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
        "size": a["size"],
        "sha256": sha,
    }
payload = {
    "version": version,
    "build": build,
    "page": f"https://github.com/{repo}/releases/tag/{tag}",
    "files": files,
}
sys.stdout.write(json.dumps(payload, sort_keys=True, separators=(",", ":")))
PY

# Sign with the key inside the .p12. OpenSSL 3 may need -legacy for it.
printf '%s' "$P12" | base64 --decode >"$WORK/signing.p12"
pkcs12() { openssl pkcs12 -in "$WORK/signing.p12" -passin env:P12_PASSWORD "$@" 2>/dev/null \
  || openssl pkcs12 -legacy -in "$WORK/signing.p12" -passin env:P12_PASSWORD "$@"; }
pkcs12 -nocerts -nodes -out "$WORK/key.pem"
pkcs12 -clcerts -nokeys -out "$WORK/cert.pem"
openssl dgst -sha256 -sign "$WORK/key.pem" -out "$WORK/payload.sig" "$WORK/payload.json"

# Check it the way the app will, with the certificate's public key.
openssl x509 -in "$WORK/cert.pem" -pubkey -noout >"$WORK/pub.pem"
openssl dgst -sha256 -verify "$WORK/pub.pem" -signature "$WORK/payload.sig" "$WORK/payload.json" >/dev/null

python3 - "$WORK/payload.json" "$WORK/payload.sig" >"$OUT" <<'PY'
import base64, json, sys
payload = open(sys.argv[1]).read()
signature = base64.b64encode(open(sys.argv[2], "rb").read()).decode()
print(json.dumps({"payload": payload, "signature": signature}, indent=2))
PY

echo "Wrote $OUT for $TAG (build $BUILD), signed by $(openssl x509 -in "$WORK/cert.pem" -noout -subject)"
