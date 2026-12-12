#!/usr/bin/env bash
# Package Asset Tap for Linux: .deb + AppImage + CLI archive
set -euo pipefail

# cargo-packager downloads AppRun (tauri-apps/binary-releases, tag apprun-old)
# into its tool cache as mode 0764, and its build script copies it into the
# AppDir with cp. Under umask 022 that copy ends up 0744, and appimagetool's
# continuous build (since 2026-12-01) rejects an AppRun that group and others
# cannot execute. cargo-packager skips the download when the file already
# exists, so put the same AppRun in the cache first, at mode 0755.
prepare_apprun() {
  local arch cache_dir target url expected actual
  case "$(uname -m)" in
    x86_64 | amd64)
      arch=x86_64
      expected=f30140a43a0a59e46db21bdefdf749b9e9f2c6946e92afabbacf98b8ae73fb4f
      ;;
    aarch64 | arm64)
      arch=aarch64
      expected=072f17c0895a85c490282fe5395c5007e5fc75da727e553b3b8fb680feb11578
      ;;
    *)
      echo "No pinned AppRun for architecture $(uname -m)" >&2
      return 1
      ;;
  esac
  # Matches dirs::cache_dir() on Linux: $XDG_CACHE_HOME, else $HOME/.cache
  cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/.cargo-packager/AppImage"
  target="$cache_dir/AppRun-$arch"
  url="https://github.com/tauri-apps/binary-releases/releases/download/apprun-old/AppRun-$arch"

  mkdir -p "$cache_dir"
  actual=""
  if [ -f "$target" ]; then
    actual=$(sha256sum "$target" | cut -d' ' -f1)
  fi
  if [ "$actual" != "$expected" ]; then
    echo "=== Fetching AppRun ($arch) for the AppImage ==="
    curl -fsSL --retry 3 -o "$target.download" "$url"
    actual=$(sha256sum "$target.download" | cut -d' ' -f1)
    if [ "$actual" != "$expected" ]; then
      echo "AppRun-$arch checksum mismatch: got $actual, expected $expected" >&2
      rm -f "$target.download"
      return 1
    fi
    mv "$target.download" "$target"
  fi
  chmod 0755 "$target"
}

echo "=== Preparing AppRun for the AppImage ==="
prepare_apprun

echo "=== Packaging Linux .deb and AppImage ==="
(cd gui && cargo packager --release --formats deb,appimage)

# Inject CLI + fix desktop integration in .deb
# The .deb is in target/release/ after packaging
DEB_FILE=$(find target/release -name '*.deb' -print -quit 2>/dev/null || true)
if [ -n "$DEB_FILE" ]; then
  echo "=== Patching .deb package ==="
  WORK_DIR=$(mktemp -d)
  dpkg-deb -R "$DEB_FILE" "$WORK_DIR"

  # Inject CLI binary (+ short alias)
  cp target/release/asset-tap "$WORK_DIR/usr/bin/"
  ln -sf asset-tap "$WORK_DIR/usr/bin/atap"

  # Install app icon to standard hicolor theme (cargo-packager misses this)
  ICON_DIR="$WORK_DIR/usr/share/icons/hicolor/512x512/apps"
  mkdir -p "$ICON_DIR"
  cp assets/icon.png "$ICON_DIR/asset-tap-gui.png"
  echo "  -> Installed icon to hicolor/512x512/apps/"

  # Fix .desktop file: add StartupWMClass so the window manager
  # associates the running window with the launcher icon
  DESKTOP_FILE=$(find "$WORK_DIR" -name '*.desktop' -print -quit 2>/dev/null || true)
  if [ -n "$DESKTOP_FILE" ]; then
    if ! grep -q '^StartupWMClass=' "$DESKTOP_FILE"; then
      echo 'StartupWMClass=com.nightandwknd.asset-tap' >> "$DESKTOP_FILE"
    fi
    echo "  -> Patched $(basename "$DESKTOP_FILE") with StartupWMClass"
  fi

  dpkg-deb -b "$WORK_DIR" "$DEB_FILE"
  rm -rf "$WORK_DIR"
  echo "  -> $DEB_FILE (with CLI + desktop fix)"
fi

echo "=== Creating CLI archive ==="
mkdir -p cli-dist
cp target/release/asset-tap cli-dist/
# `atap` ships as a relative symlink alias; tar preserves it as such
ln -sf asset-tap cli-dist/atap
(cd cli-dist && tar -czvf ../asset-tap-cli-linux.tar.gz *)
rm -rf cli-dist
echo "  -> asset-tap-cli-linux.tar.gz"
