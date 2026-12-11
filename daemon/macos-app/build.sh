#!/bin/bash
# Build the 8mb.local menu bar app (daemon/macos-app/build/8mb.local.app).
#
# Bundles a standalone (non-framework) CPython from python-build-standalone, so no
# Homebrew Python is involved and no "Python" icon ever appears in the Dock.
# Requires Xcode Command Line Tools (swiftc, codesign): xcode-select --install
#
# Signing: uses the keychain identity "8mb.local Code Signing" if present (see
# make-signing-cert.sh), so macOS privacy approvals survive rebuilds. Otherwise
# ad-hoc signs, which works but macOS may ask for folder access again after each rebuild.
# Override with CODESIGN_IDENTITY="<name>" (or "-" for ad-hoc).

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAEMON_DIR="$(cd "$HERE/.." && pwd)"
BUILD_DIR="$HERE/build"
APP="$BUILD_DIR/8mb.local.app"
EXE_NAME="8mbLocalDaemon"
BUNDLE_ID="local.8mb.daemon"
IDENTITY="${CODESIGN_IDENTITY:-8mb.local Code Signing}"

# Pinned python-build-standalone release (checksums from the release assets).
PY_RELEASE="20261211"
PY_VERSION="3.12.16"
case "$(uname -m)" in
    arm64)  PY_ARCH="aarch64"; PY_SHA256="3bd0bed8be496ce15ab7cd4e6d0426a43d72c238c3e101a618f078b8204ce937" ;;
    x86_64) PY_ARCH="x86_64";  PY_SHA256="d09ad35535460dab4e0138ff7773c6d28694efa012898b5ae82d278e9d6f157d" ;;
    *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
PY_TARBALL="cpython-${PY_VERSION}+${PY_RELEASE}-${PY_ARCH}-apple-darwin-install_only_stripped.tar.gz"
PY_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PY_RELEASE}/${PY_TARBALL//+/%2B}"
CACHE_DIR="$HOME/Library/Caches/8mb.local"

die() { echo "Error: $*" >&2; exit 1; }
sha_ok() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$PY_SHA256" ]; }

[ "$(uname -s)" = "Darwin" ] || die "build on macOS."
xcrun --find swiftc >/dev/null 2>&1 || die "swiftc not found. Install the Command Line Tools: xcode-select --install"

# ---------------------------------------------------------------- python
mkdir -p "$CACHE_DIR"
if ! sha_ok "$CACHE_DIR/$PY_TARBALL"; then
    echo "Downloading standalone Python $PY_VERSION ($PY_ARCH)..."
    curl -fL --retry 3 --progress-bar -o "$CACHE_DIR/$PY_TARBALL.part" "$PY_URL"
    mv -f "$CACHE_DIR/$PY_TARBALL.part" "$CACHE_DIR/$PY_TARBALL"
    sha_ok "$CACHE_DIR/$PY_TARBALL" || { rm -f "$CACHE_DIR/$PY_TARBALL"; die "checksum mismatch for $PY_TARBALL"; }
fi

echo "Assembling $APP..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/daemon"
RES="$APP/Contents/Resources"
tar -xzf "$CACHE_DIR/$PY_TARBALL" -C "$RES"          # -> Resources/python
PY="$RES/python/bin/python3"
"$PY" -c 'import sys; assert sys.version_info[:2] == (3, 12)'

cp "$DAEMON_DIR/8mb-daemon.py" "$RES/daemon/daemon_app.py"
echo "Installing Python packages..."
PYTHONNOUSERSITE=1 "$PY" -m pip install -q --disable-pip-version-check --no-warn-script-location \
    -r "$DAEMON_DIR/requirements.txt"
rm -rf "$RES/python/lib/python3.12/"{test,idlelib,turtledemo}
# Precompile so the running app never writes into its (signed) bundle.
"$PY" -m compileall -q -j 0 "$RES/python/lib" "$RES/daemon" >/dev/null || true

# ------------------------------------------------------------ Info.plist
VERSION="$(tr -d '[:space:]' < "$DAEMON_DIR/../VERSION" 2>/dev/null || echo 0)"
cat > "$APP/Contents/Info.plist" << PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>        <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>              <string>8mb.local</string>
    <key>CFBundleDisplayName</key>       <string>8mb.local</string>
    <key>CFBundleExecutable</key>        <string>$EXE_NAME</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key>           <string>$VERSION</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key>    <string>13.0</string>
    <key>LSUIElement</key>               <true/>
    <key>NSHumanReadableCopyright</key>  <string>8mb.local VideoToolbox encoding daemon</string>
    <key>NSDocumentsFolderUsageDescription</key>  <string>8mb.local reads videos to compress and writes the results in your project's uploads/outputs folders.</string>
    <key>NSDesktopFolderUsageDescription</key>    <string>8mb.local reads videos to compress and writes the results in your project's uploads/outputs folders.</string>
    <key>NSDownloadsFolderUsageDescription</key>  <string>8mb.local reads videos to compress and writes the results in your project's uploads/outputs folders.</string>
    <key>NSRemovableVolumesUsageDescription</key> <string>8mb.local reads videos to compress and writes the results in your project's uploads/outputs folders.</string>
    <key>NSNetworkVolumesUsageDescription</key>   <string>8mb.local reads videos to compress and writes the results in your project's uploads/outputs folders.</string>
</dict>
</plist>
PLIST_EOF
plutil -lint -s "$APP/Contents/Info.plist"

# ----------------------------------------------------------------- swift
echo "Compiling menu bar app..."
xcrun swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos13.0" \
    -o "$APP/Contents/MacOS/$EXE_NAME" \
    -parse-as-library "$HERE/Sources/App.swift" \
    -framework AppKit -framework ServiceManagement

# ------------------------------------------------------------------ sign
if [ "$IDENTITY" != "-" ] && ! grep -qF "\"$IDENTITY\"" <<<"$(security find-identity -p codesigning 2>/dev/null || true)"; then
    [ -n "${CODESIGN_IDENTITY:-}" ] && die "signing identity '$IDENTITY' not found in the keychain."
    echo "Note: no '$IDENTITY' certificate found; ad-hoc signing. macOS may re-ask for folder"
    echo "      access after rebuilds. Run daemon/macos-app/make-signing-cert.sh once to avoid that."
    IDENTITY="-"
fi
echo "Signing with: $([ "$IDENTITY" = "-" ] && echo ad-hoc || echo "$IDENTITY")"
# Nested Mach-O files first (python binary, extension modules, dylibs), then the bundle.
find "$RES/python" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/bin/python3.12' \) -print0 \
    | xargs -0 codesign --force --sign "$IDENTITY" --timestamp=none
codesign --force --sign "$IDENTITY" --timestamp=none --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP"

echo "Built: $APP"
