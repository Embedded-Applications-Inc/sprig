#!/usr/bin/env bash
# Builds a release of Sprig for Linux x64 and packages it as
# dist/sprig-<version>-linux-x64.tar.gz (with install.sh / uninstall.sh inside).
#
# With --deploy-to <folder>, the app (the bundle that install.sh would install) is also copied to
# that folder, replacing what was there (build.sh deploys to _deploy/sprig). A relative folder is
# taken from the repo root.
set -euo pipefail

DEPLOY_TO=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy-to) DEPLOY_TO="${2:?--deploy-to needs a folder}"; shift 2 ;;
    *) echo "Unknown option: $1 (expected --deploy-to <folder>)" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$0")/.."

# The version is the last v* release tag's (pubspec.yaml's when there is no tag yet), and the
# build number is the commits since that tag (0 on the tag itself), so builds between releases
# are told apart in the title bar. Matches package_windows.ps1.
DESCRIBE=$(git describe --tags --long --match 'v[0-9]*' --always)
if [[ "$DESCRIBE" =~ ^v([0-9]+\.[0-9]+\.[0-9]+) ]]; then
  VERSION="${BASH_REMATCH[1]}"
else
  VERSION=$(grep -E '^version:' pubspec.yaml | sed -E 's/version: *([^+]+).*/\1/')
fi
if [[ "$DESCRIBE" =~ -([0-9]+)-g[0-9a-f]+$ ]]; then BUILD="${BASH_REMATCH[1]}"; else BUILD=$(git rev-list --count HEAD); fi
echo "Version $VERSION, build number $BUILD ($DESCRIBE)"

NAME="sprig-${VERSION}-linux-x64"
OUT="dist/${NAME}"

flutter build linux --release --build-name "$VERSION" --build-number "$BUILD" --suppress-analytics

rm -rf "$OUT" "dist/${NAME}.tar.gz"
mkdir -p "$OUT"
cp -r build/linux/x64/release/bundle "$OUT/sprig"
cp assets/icon/sprig.png "$OUT/sprig.png"

cat > "$OUT/install.sh" <<'EOS'
#!/usr/bin/env bash
# Installs Sprig for the current user (no root needed):
#   ~/.local/opt/sprig            the app
#   ~/.local/bin/sprig            launcher on your PATH
#   ~/.local/share/applications   menu entry
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${HOME}/.local"
APP_DIR="${PREFIX}/opt/sprig"
ICON_DIR="${PREFIX}/share/icons/hicolor/512x512/apps"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR" "${PREFIX}/bin" "${PREFIX}/share/applications" "$ICON_DIR"
cp -r "$HERE/sprig/." "$APP_DIR/"
cp "$HERE/sprig.png" "$ICON_DIR/dev.sprig.sprig.png"
ln -sf "$APP_DIR/sprig" "${PREFIX}/bin/sprig"

cat > "${PREFIX}/share/applications/dev.sprig.sprig.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Sprig
GenericName=Git client
Comment=Browse git history and commit, branch, pull and push
Exec=${APP_DIR}/sprig %f
Icon=dev.sprig.sprig
Terminal=false
Categories=Development;RevisionControl;
StartupWMClass=dev.sprig.sprig
EOF

command -v update-desktop-database >/dev/null && update-desktop-database "${PREFIX}/share/applications" || true
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q "${PREFIX}/share/icons/hicolor" 2>/dev/null || true
echo "Sprig installed. Launch it from your app menu, or run: sprig [path/to/repo]"
EOS

cat > "$OUT/uninstall.sh" <<'EOS'
#!/usr/bin/env bash
set -eu
PREFIX="${HOME}/.local"
rm -rf "${PREFIX}/opt/sprig"
rm -f "${PREFIX}/bin/sprig" "${PREFIX}/share/applications/dev.sprig.sprig.desktop" \
      "${PREFIX}/share/icons/hicolor/512x512/apps/dev.sprig.sprig.png"
echo "Sprig removed. (Settings in ~/.local/share/dev.sprig.sprig were kept.)"
EOS

chmod +x "$OUT/install.sh" "$OUT/uninstall.sh"
tar -C dist -czf "dist/${NAME}.tar.gz" "$NAME"
echo "Built dist/${NAME}.tar.gz"

if [[ -n "$DEPLOY_TO" ]]; then
  DEPLOY=$(realpath -m "$DEPLOY_TO")
  if [[ "$DEPLOY" == "/" || "$DEPLOY" == "$PWD" || "$DEPLOY" == "$HOME" ]]; then
    echo "Refusing to replace $DEPLOY; deploy to a folder of its own" >&2
    exit 1
  fi
  # A running copy would keep using files that are about to be replaced.
  for exe in /proc/[0-9]*/exe; do
    target=$(readlink "$exe" 2>/dev/null) || continue
    if [[ "$target" == "$DEPLOY"/* ]]; then
      echo "Sprig is running from $DEPLOY; close it and run the build again" >&2
      exit 1
    fi
  done
  # Replace the folder outright, so files the new build no longer has are gone.
  rm -rf "$DEPLOY"
  mkdir -p "$(dirname "$DEPLOY")"
  cp -r "$OUT/sprig" "$DEPLOY"
  echo "Deployed to $DEPLOY"
fi
