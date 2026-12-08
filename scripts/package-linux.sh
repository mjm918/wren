#!/usr/bin/env bash
# Builds the Linux app and packs it three ways, for this machine's CPU
# (x64 or arm64):
#
#   dist/Wren-X.Y.Z-linux-<arch>.AppImage   one file, runs on most systems
#   dist/Wren-X.Y.Z-linux-<arch>.deb        for Ubuntu and Debian
#   dist/Wren-X.Y.Z-linux-<arch>.tar.gz     the plain app folder
#
# Usage:
#   scripts/package-linux.sh [version] [build number]
#
#   version       defaults to the version in app/pubspec.yaml
#   build number  defaults to $BUILD_NUMBER, then 1
#
# Settings (environment):
#   WREN_SKIP_BUILD=1   use the app that is already built
#   OUT_DIR             where the files go (default: dist/ at the repo root)
#
# Needs: flutter, python3, dpkg-deb and dpkg-shlibdeps (package dpkg-dev),
# curl and sha256sum. appimagetool is downloaded (a fixed version, checked
# against a known checksum).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/app"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
PKG="$ROOT/packaging/linux"

VERSION="${1:-$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$APP_DIR/pubspec.yaml")}"
BUILD="${2:-${BUILD_NUMBER:-1}}"
APP_ID="com.wren.wren"   # APPLICATION_ID in app/linux/CMakeLists.txt

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: version must look like 1.2.3 (got '$VERSION')" >&2
  exit 1
fi

case "$(uname -m)" in
  x86_64|amd64) ARCH=x64; DEB_ARCH=amd64; AI_ARCH=x86_64 ;;
  aarch64|arm64) ARCH=arm64; DEB_ARCH=arm64; AI_ARCH=aarch64 ;;
  *) echo "error: unknown CPU $(uname -m)" >&2; exit 1 ;;
esac

say() { printf '\n==> %s\n' "$*"; }

# ---------------------------------------------------------------- build
if [[ "${WREN_SKIP_BUILD:-0}" != "1" ]]; then
  say "Building Wren $VERSION ($BUILD) for linux-$ARCH"
  (cd "$APP_DIR" && flutter build linux --release --build-name="$VERSION" --build-number="$BUILD")
fi

BUNDLE="$APP_DIR/build/linux/$ARCH/release/bundle"
if [[ ! -x "$BUNDLE/wren" ]]; then
  echo "error: no app at $BUNDLE" >&2
  exit 1
fi

NAME="Wren-$VERSION-linux-$ARCH"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wren-linux.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT_DIR"

# Icons for every size the Mac icon set has, named after the app id.
python3 "$ROOT/scripts/make-icons.py" linux "$WORK/icons" >/dev/null

install_shared_files() { # $1 = a "usr" folder
  local usr="$1"
  install -Dm644 "$PKG/$APP_ID.desktop" "$usr/share/applications/$APP_ID.desktop"
  mkdir -p "$usr/share/icons"
  cp -R "$WORK/icons/hicolor" "$usr/share/icons/"
  install -Dm644 "$ROOT/LICENSE" "$usr/share/doc/wren/copyright"
}

# ---------------------------------------------------------------- tar.gz
say "Making $NAME.tar.gz"
mkdir -p "$WORK/tar"
cp -R "$BUNDLE" "$WORK/tar/$NAME"
install -Dm644 "$ROOT/LICENSE" "$WORK/tar/$NAME/LICENSE"
tar -C "$WORK/tar" -czf "$OUT_DIR/$NAME.tar.gz" "$NAME"

# ---------------------------------------------------------------- deb
say "Making $NAME.deb"
DEB="$WORK/deb"
mkdir -p "$DEB/opt/wren" "$DEB/usr/bin" "$DEB/DEBIAN"
cp -R "$BUNDLE/." "$DEB/opt/wren/"
ln -s /opt/wren/wren "$DEB/usr/bin/wren"
install_shared_files "$DEB/usr"

# Work out which system packages the app needs (GTK, GStreamer and so on)
# from the programs themselves. The app's own libraries are left out.
mkdir -p "$WORK/shlibs/debian"
printf 'Source: wren\n\nPackage: wren\nArchitecture: any\n' >"$WORK/shlibs/debian/control"
mapfile -t elves < <(find "$DEB/opt/wren" -type f \( -name '*.so*' -o -name wren \) -exec sh -c 'file -b "$1" | grep -q ELF' _ {} \; -print)
depends="$(cd "$WORK/shlibs" && dpkg-shlibdeps -O --ignore-missing-info -l"$DEB/opt/wren/lib" "${elves[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')"
if [[ -z "$depends" ]]; then
  echo "error: could not work out the package's dependencies" >&2
  exit 1
fi

# Recommended, not required: voice notes are recorded with parecord
# (pulseaudio-utils) and ffmpeg, and played with GStreamer's plugins.
installed_kb="$(du -sk "$DEB" | cut -f1)"
cat >"$DEB/DEBIAN/control" <<EOF
Package: wren
Version: $VERSION
Architecture: $DEB_ARCH
Maintainer: The Wren authors
Installed-Size: $installed_kb
Depends: $depends
Recommends: pulseaudio-utils | pipewire-pulse, ffmpeg, gstreamer1.0-plugins-good, gstreamer1.0-libav
Section: net
Priority: optional
Description: Team chat, meetings, docs, calendar, tasks and mail
 Wren is an open-source team app. Your team runs its own server, and
 chats are encrypted end to end.
EOF
find "$DEB" -type d -exec chmod 755 {} +
dpkg-deb --root-owner-group --build "$DEB" "$OUT_DIR/$NAME.deb" >/dev/null

# ---------------------------------------------------------------- AppImage
say "Making $NAME.AppImage"
TOOL_VERSION="1.9.1"
RUNTIME_VERSION="20251108"
case "$AI_ARCH" in
  x86_64)
    TOOL_SHA="ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0"
    RUNTIME_SHA="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d" ;;
  aarch64)
    TOOL_SHA="f0837e7448a0c1e4e650a93bb3e85802546e60654ef287576f46c71c126a9158"
    RUNTIME_SHA="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444" ;;
esac
TOOLS="$WORK/appimage-tools"   # downloads live in their own folder
mkdir -p "$TOOLS"
curl -fsSL -o "$TOOLS/appimagetool" \
  "https://github.com/AppImage/appimagetool/releases/download/$TOOL_VERSION/appimagetool-$AI_ARCH.AppImage"
curl -fsSL -o "$TOOLS/runtime" \
  "https://github.com/AppImage/type2-runtime/releases/download/$RUNTIME_VERSION/runtime-$AI_ARCH"
echo "$TOOL_SHA  $TOOLS/appimagetool" | sha256sum -c --quiet
echo "$RUNTIME_SHA  $TOOLS/runtime" | sha256sum -c --quiet
chmod +x "$TOOLS/appimagetool"

APPDIR="$WORK/Wren.AppDir"
mkdir -p "$APPDIR/usr/lib/wren"
cp -R "$BUNDLE/." "$APPDIR/usr/lib/wren/"
install_shared_files "$APPDIR/usr"
install -m755 "$PKG/AppRun" "$APPDIR/AppRun"
cp "$PKG/$APP_ID.desktop" "$APPDIR/$APP_ID.desktop"
cp "$WORK/icons/hicolor/256x256/apps/$APP_ID.png" "$APPDIR/$APP_ID.png"
ln -s "$APP_ID.png" "$APPDIR/.DirIcon"

# The tool is itself an AppImage; this lets it run without FUSE (CI, Docker).
APPIMAGE_EXTRACT_AND_RUN=1 ARCH="$AI_ARCH" "$TOOLS/appimagetool" --no-appstream \
  --runtime-file "$TOOLS/runtime" "$APPDIR" "$OUT_DIR/$NAME.AppImage" >/dev/null
chmod +x "$OUT_DIR/$NAME.AppImage"

say "Done"
ls -lh "$OUT_DIR/$NAME".*
