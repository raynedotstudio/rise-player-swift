#!/bin/bash
# Builds rise-player-core, which is cloned beside this repository, and puts librise_core.dylib where the
# app links it from. Nothing is written into the core's folder.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
core="${RISE_CORE_DIR:-$root/../rise-player-core}"
out="$root/build/lib"
# Homebrew keeps rustup's cargo in a folder of its own.
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/opt/homebrew/opt/rustup/bin:/usr/bin:/bin:/usr/sbin:/sbin"

[ -f "$core/Cargo.toml" ] || { echo "error: clone rise-player-core beside this repository, or set RISE_CORE_DIR"; exit 1; }
command -v cargo >/dev/null || { echo "error: Rust is needed to build the core: brew install rust"; exit 1; }

profile=quick
[ "${CONFIGURATION:-Debug}" = "Release" ] && profile=release
target="$root/build/core"
# Xcode's own settings would mislead the C compilers of the crates, so they see none of them.
(cd "$core" && env -i HOME="$HOME" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" CARGO_TARGET_DIR="$target" MACOSX_DEPLOYMENT_TARGET=15.0 \
  ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} cargo build --locked --profile "$profile" -p rise-ffi)

mkdir -p "$out"
built="$target/$profile/librise_core.dylib"
# Debug and Release take turns here, so what was copied last is written down.
stamp="$profile $(stat -f %m "$built")"
if [ ! -f "$out/librise_core.dylib" ] || [ "$(cat "$out/stamp" 2>/dev/null)" != "$stamp" ]; then
  cp "$built" "$out/librise_core.new"
  install_name_tool -id @rpath/librise_core.dylib "$out/librise_core.new" 2>/dev/null
  codesign --force --sign - "$out/librise_core.new" 2>/dev/null
  mv "$out/librise_core.new" "$out/librise_core.dylib"
  echo "$stamp" > "$out/stamp"
fi

# The app compares newer cores with the version it has, and checks who signed them.
if [ -n "${TARGET_BUILD_DIR:-}" ]; then
  resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
  mkdir -p "$resources"
  sed -n 's/^version = "\([0-9.]*\)"$/\1/p' "$core/Cargo.toml" | head -1 > "$resources/core-version.txt"
  cp "$core/rise-core/src/extensions/release-key.der" "$resources/release-key.der"
fi
