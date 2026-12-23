#!/usr/bin/env bash
# Builds the Mac app and packs it for a release:
#
#   dist/Wren-X.Y.Z.dmg       the installer: the app on the left, a shortcut
#                             to Applications on the right
#   dist/Wren-X.Y.Z-mac.zip   the same app in a zip
#
# Usage:
#   scripts/package-macos.sh [version] [build number]
#
#   version       defaults to the version in app/pubspec.yaml
#   build number  defaults to $BUILD_NUMBER, then 1
#
# Settings (environment):
#   MAC_SIGN_IDENTITY   name of the signing certificate. Releases use Apple's
#                       "Developer ID Application: …". Empty: sign ad-hoc
#                       (fine on your own Mac, but macOS forgets the app's
#                       permissions on each update).
#   MAC_SIGN_KEYCHAIN   keychain file that holds that certificate. Optional;
#                       CI uses a temporary keychain. It must be unlocked
#                       (security unlock-keychain), or macOS asks for its
#                       password in a window.
#   NOTARY_KEY_FILE, NOTARY_KEY_ID, NOTARY_ISSUER
#                       an App Store Connect API key (.p8 file, its id, its
#                       issuer id). With these Apple checks the app and the
#                       dmg ("notarizing"), so they open with no warning.
#   WREN_SKIP_BUILD=1   use the app that is already built.
#   WREN_DMG_LAYOUT=0   skip placing the icons in the dmg window (that step
#                       asks Finder, which may show a permission prompt on
#                       your own Mac).
#   OUT_DIR             where the files go (default: dist/ at the repo root).
#   FLUTTER_XCODE_ARCHS=arm64
#                       build for Apple silicon only. Needed with Xcode 27 and
#                       Flutter 3.41: its lipo refuses the check Flutter runs
#                       on a two-chip (Intel and Apple silicon) build.
#
# Only tools that come with macOS and Xcode are used. An Apple developer
# account is needed only for a build that opens with no warning.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/app"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"

VERSION="${1:-$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$APP_DIR/pubspec.yaml")}"
BUILD="${2:-${BUILD_NUMBER:-1}}"
IDENTITY="${MAC_SIGN_IDENTITY:-}"
KEYCHAIN="${MAC_SIGN_KEYCHAIN:-}"
NOTARY_KEY_FILE="${NOTARY_KEY_FILE:-}"
APP_NAME="Wren"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: version must look like 1.2.3 (got '$VERSION')" >&2
  exit 1
fi

say() { printf '\n==> %s\n' "$*"; }

if [[ -n "$NOTARY_KEY_FILE" && "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "error: Apple only checks apps signed with a \"Developer ID Application\" certificate" >&2
  exit 1
fi

# Sends a file to Apple, waits for the answer, and stops if it is not a yes.
notarize() {
  local answer id status
  local key=(--key "$NOTARY_KEY_FILE" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}")
  say "Asking Apple to check $(basename "$1")"
  answer="$(xcrun notarytool submit "$1" "${key[@]}" --wait --timeout 40m --output-format json)" || true
  echo "$answer"
  status="$(plutil -extract status raw -o - - <<<"$answer" 2>/dev/null || true)"
  if [[ "$status" != "Accepted" ]]; then
    id="$(plutil -extract id raw -o - - <<<"$answer" 2>/dev/null || true)"
    [[ -n "$id" ]] && { xcrun notarytool log "$id" "${key[@]}" || true; }
    echo "error: Apple did not accept $(basename "$1")" >&2
    return 1
  fi
}

# Puts Apple's answer on the file itself, so it opens with no warning even
# offline. Apple's server drops the line now and then, so a few tries.
staple() {
  local try
  for try in 1 2 3 4 5; do
    xcrun stapler staple "$1" && return 0
    sleep $(( try * 20 ))
  done
  return 1
}

# ---------------------------------------------------------------- build
if [[ "${WREN_SKIP_BUILD:-0}" != "1" ]]; then
  say "Building $APP_NAME $VERSION ($BUILD)"
  (cd "$APP_DIR" && flutter build macos --release --build-name="$VERSION" --build-number="$BUILD")
fi

BUILT="$APP_DIR/build/macos/Build/Products/Release/$APP_NAME.app"
if [[ ! -d "$BUILT" ]]; then
  echo "error: no app at $BUILT" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wren-pack.XXXXXX")"
MOUNT=""
cleanup() {
  if [[ -n "$MOUNT" && -d "$MOUNT" ]]; then hdiutil detach "$MOUNT" -quiet -force || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# Signed and packed from a copy in a temp folder. In a folder that macOS
# syncs (Documents, Desktop, iCloud Drive) the system keeps putting Finder
# tags back on the files, and codesign refuses files with those tags.
APP="$WORK/app/$APP_NAME.app"
mkdir -p "$WORK/app"
ditto --norsrc --noextattr --noacl "$BUILT" "$APP"

# ---------------------------------------------------------------- sign
# macOS remembers what an app may do (microphone, camera, screen) by who
# signed it. Signed with the same certificate every time, Wren keeps those
# permissions when it is updated.
#
# With Apple's certificate: the "hardened runtime" and a signed time, both
# needed for Apple's check. Other certificates cannot use that runtime (the
# app could not load its own libraries).
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
  time_args=(--timestamp)
  sign_args=(--force --timestamp --options runtime)
else
  time_args=(--timestamp=none)
  sign_args=(--force --timestamp=none)
fi
if [[ -n "$IDENTITY" ]]; then
  sign_args+=(--sign "$IDENTITY")
  [[ -n "$KEYCHAIN" ]] && sign_args+=(--keychain "$KEYCHAIN")
  say "Signing with \"$IDENTITY\""
else
  sign_args+=(--sign -)
  say "Signing ad-hoc (set MAC_SIGN_IDENTITY to sign with a certificate)"
fi

# codesign refuses files with Finder notes or resource forks on them.
xattr -cr "$APP" 2>/dev/null || true

# Inside first, the app itself last. Each framework, library and helper
# gets the same signature.
while IFS= read -r -d '' item; do
  codesign "${sign_args[@]}" "$item"
done < <(find "$APP/Contents" -depth \( -name '*.dylib' -o -name '*.so' -o -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) -print0)
# Plain programs bundled inside (if any).
if [[ -d "$APP/Contents/Helpers" ]]; then
  find "$APP/Contents/Helpers" -type f -perm -u+x -print0 | while IFS= read -r -d '' item; do
    codesign "${sign_args[@]}" "$item"
  done
fi
codesign "${sign_args[@]}" --entitlements "$APP_DIR/macos/Runner/Release.entitlements" "$APP"

codesign --verify --deep --strict "$APP"
requirement="$(codesign -d -r- "$APP" 2>&1 || true)"
echo "$requirement" | sed -n 's/^designated => /designated requirement: /p'
if [[ -n "$IDENTITY" ]] && ! grep -q "certificate leaf" <<<"$requirement"; then
  echo "error: the app is not signed with the certificate \"$IDENTITY\"" >&2
  exit 1
fi

# ---------------------------------------------------------------- notarize
# Before the zip is made: the zip is what installed copies update to, and
# Apple's answer goes on the app inside it.
if [[ -n "$NOTARY_KEY_FILE" ]]; then
  ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
  notarize "$WORK/notarize.zip"
  rm "$WORK/notarize.zip"
  staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

# ---------------------------------------------------------------- zip
mkdir -p "$OUT_DIR"
ZIP="$OUT_DIR/$APP_NAME-$VERSION-mac.zip"
DMG="$OUT_DIR/$APP_NAME-$VERSION.dmg"
rm -f "$ZIP" "$DMG"

say "Making $(basename "$ZIP")"
# ditto keeps the signature, links and file modes the way macOS expects.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# ---------------------------------------------------------------- dmg
say "Making $(basename "$DMG")"
STAGE="$WORK/stage"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

# hdiutil now and then says "Resource busy" (exit 16) while the system is
# still scanning a new file, most often on build servers. Waiting and trying
# again is the known fix.
retry() {
  local try=1
  until "$@"; do
    if (( try >= 5 )); then return 1; fi
    echo "    $1 did not work (try $try of 5), again in $(( try * 5 ))s" >&2
    sleep $(( try * 5 ))
    try=$(( try + 1 ))
  done
}
make_rw_dmg() {
  rm -f "$WORK/rw.dmg"
  hdiutil create -srcfolder "$STAGE" -volname "$APP_NAME" -fs HFS+ \
    -format UDRW -size "${size_mb}m" "$WORK/rw.dmg" >/dev/null
}
compress_dmg() {
  rm -f "$DMG"
  hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
}

# A writable disk image first, so the window can be arranged.
size_mb=$(( $(du -sm "$STAGE" | cut -f1) + 40 ))
retry make_rw_dmg
MOUNT="$WORK/mnt"
mkdir -p "$MOUNT"
retry hdiutil attach -quiet -readwrite -noverify -noautoopen -mountpoint "$MOUNT" "$WORK/rw.dmg"

if [[ "${WREN_DMG_LAYOUT:-1}" != "0" ]]; then
  # The app on the left, Applications on the right, big icons, no toolbar.
  # Finder writes this into the image's .DS_Store. If Finder does not answer
  # (no screen, no permission), the dmg still works, just without the layout.
  layout_script=$(cat <<EOF
tell application "Finder"
  set f to POSIX file "$MOUNT" as alias
  open f
  set w to container window of f
  set current view of w to icon view
  set toolbar visible of w to false
  set statusbar visible of w to false
  set the bounds of w to {200, 120, 860, 520}
  set o to the icon view options of w
  set arrangement of o to not arranged
  set icon size of o to 128
  set text size of o to 13
  set position of item "$APP_NAME.app" of w to {180, 180}
  set position of item "Applications" of w to {480, 180}
  update f without registering applications
  delay 1
  close w
end tell
EOF
)
  if ! osascript -e "$layout_script" >/dev/null 2>&1; then
    echo "note: Finder did not arrange the window; the dmg has the default layout."
  fi
fi
rm -rf "$MOUNT/.fseventsd" "$MOUNT/.Trashes"
sync
retry hdiutil detach "$MOUNT" || hdiutil detach "$MOUNT" -force
MOUNT=""

retry compress_dmg
if [[ -n "$IDENTITY" ]]; then
  dmg_args=(--force "${time_args[@]}" --sign "$IDENTITY")
  [[ -n "$KEYCHAIN" ]] && dmg_args+=(--keychain "$KEYCHAIN")
  codesign "${dmg_args[@]}" "$DMG"
fi
hdiutil verify -quiet "$DMG"
if [[ -n "$NOTARY_KEY_FILE" ]]; then
  notarize "$DMG"
  # The app inside already has Apple's answer on it, so this one is a bonus.
  staple "$DMG" || echo "note: Apple's answer could not be put on the dmg."
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

say "Done"
ls -lh "$DMG" "$ZIP"
