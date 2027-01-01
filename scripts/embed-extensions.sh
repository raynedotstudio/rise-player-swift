#!/bin/bash
# Puts the extensions into the app, for trying them without packages that Rise has signed:
#   xcodebuild … RISE_EMBED_EXTENSIONS=YES
# Otherwise there are none in it. They are built from rise-player-extensions, which is cloned beside this repository.
set -euo pipefail

to="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Extensions"
rm -rf "$to"
[ "${RISE_EMBED_EXTENSIONS:-NO}" = "YES" ] || exit 0

root="$(cd "$(dirname "$0")/.." && pwd)"
from="${RISE_EXTENSIONS_DIR:-$root/../rise-player-extensions}"
[ -x "$from/mac/build.sh" ] || { echo "error: clone rise-player-extensions beside this repository, or set RISE_EXTENSIONS_DIR"; exit 1; }
core="${RISE_CORE_DIR:-$root/../rise-player-core}"
# Device Support isn't ready yet, so it's left out.
names=()
for folder in "$from"/extensions/*/mac; do
  name="$(basename "$(dirname "$folder")")"
  [ "$name" = "device-support" ] || names+=("$name")
done
# Xcode's own settings are for the app.
env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} \
  RISE_CORE_DIR="$core" RISE_EXTENSIONS_OUT="$to" "$from/mac/build.sh" "${names[@]}"
for folder in "$to"/*; do
  name="$(basename "$folder")"
  cp "$from/extensions/$name/manifest.json" "$folder/"
  cp "$from/extensions/$name/Assets/icon.png" "$folder/" 2>/dev/null || true
done
