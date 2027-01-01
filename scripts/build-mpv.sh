#!/bin/bash
# Builds libmpv for the oldest macOS the app runs on, and puts it in the app.
#
# Homebrew's libmpv only runs on the version of macOS it was made for, so this one is made here, from
# the sources below. Everything it needs is inside the one file, build/mpv/libmpv.2.dylib. That takes a
# few minutes, the first time and whenever this script is changed; every other build only copies it.
set -euo pipefail

oldest=15.0

root="$(cd "$(dirname "$0")/.." && pwd)"
done_in="$root/build/mpv"
work="$root/build/mpv-work"
tools="$root/build/tools"
made="$work/made"

# name, version, address, SHA-256
sources() { cat <<'LIST'
freetype 2.15.0 https://downloads.sourceforge.net/project/freetype/freetype2/2.15.0/freetype-2.15.0.tar.xz 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5
fribidi 1.0.18 https://github.com/fribidi/fribidi/releases/download/v1.0.18/fribidi-1.0.18.tar.xz 1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f
harfbuzz 15.2.0 https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb
libass 0.17.5 https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz 2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc
uchardet 0.0.8 https://www.freedesktop.org/software/uchardet/releases/uchardet-0.0.8.tar.xz e97a60cfc00a1c147a674b097bb1422abd9fa78a2d9ce3f3fdcc2e78a34ac5f0
luajit 2.1.1795877850 https://github.com/LuaJIT/LuaJIT/archive/b82d612fe6d4d9901e63cb9fb9d7ddd201b03180.tar.gz f3d3ac2702e8fac5e7db30d8ac8092e5180113f769d6f5ae0ac88d1f79c2ae9e
openssl 4.1.1 https://github.com/openssl/openssl/releases/download/openssl-4.1.1/openssl-4.1.1.tar.gz cb6a1080edd2f71fd0cf785d57df479fe67998aa166151f407cb50e50db8fc62
dav1d 1.6.0 https://code.videolan.org/videolan/dav1d/-/archive/1.6.0/dav1d-1.6.0.tar.bz2 5df52713ac44bb3465aa423ff6000974a783ff09d6b0bff4099488ea30bdc061
lame 4.1 https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz 9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11
opus 1.6.1 https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
libvpx 1.17.0 https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz 1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a
libudfread 1.2.0 https://download.videolan.org/videolan/libudfread/libudfread-1.2.0.tar.xz bb477cbd4cfbfc7787d9d05b71ee5e70430f5cfebf1297497f7e83547958050f
libbluray 1.5.0 https://download.videolan.org/videolan/libbluray/1.5.0/libbluray-1.5.0.tar.xz f676408e91a5d321abf8b8d4dfdae36205c297dab5c54c3ec519639025f474a2
libdvdread 7.1.1 https://download.videolan.org/pub/videolan/libdvdread/7.1.1/libdvdread-7.1.1.tar.xz a0d47876548bec806774bbf8dbf20bb19ba139464383156b32eb8e59915b90a9
libdvdnav 7.0.0 https://download.videolan.org/pub/videolan/libdvdnav/7.0.0/libdvdnav-7.0.0.tar.xz a2a18f5ad36d133c74bf9106b6445806fa253b09141a46392550394b647b221e
libogg 1.3.6 https://ftp.osuosl.org/pub/xiph/releases/ogg/libogg-1.3.6.tar.xz 5c8253428e181840cd20d41f3ca16557a9cc04bad4a3d04cce84808677fa1061
libvorbis 1.3.7 https://ftp.osuosl.org/pub/xiph/releases/vorbis/libvorbis-1.3.7.tar.xz b33cc4934322bcbf6efcbacf49e3ca01aadbea4114ec9589d1b1e9d20f72954b
fast_float 9.0.2 https://github.com/fastfloat/fast_float/archive/refs/tags/v9.0.2.tar.gz 9626c2e310e0ae2f96efb971ccfa612c92fe9a3a4b13620098bf95feaf9b25a6
vulkan_headers 1.4.370.0 https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/vulkan-sdk-1.4.370.0.tar.gz e5c30210ffe513138552c12f5e3cc98224c9982df6ed93a4b7c76e7a8524ac1e
libplacebo 7.387.0 https://code.videolan.org/videolan/libplacebo/-/archive/v7.387.0/libplacebo-v7.387.0.tar.bz2 14ceeeb14d1c08fcdb1a782a06129da11f842c6fddbf3a43c1c4061406ad03d2
ffmpeg 9.1 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
mpv 0.42.0 https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd
LIST
}
# x264 has no releases. The commit is its own checksum.
x264_commit=b35605ace3ddf7c1a5d67a2eb553f034aef41d55

fetch() {
  local name=$1 version=$2 address=$3 sum=$4 file="$work/downloads/$1-$2.archive"
  if ! echo "$sum  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$file" "$address" || { echo "error: could not download $address"; return 1; }
    echo "$sum  $file" | shasum -a 256 -c - >/dev/null || { echo "error: $address is not the file it was"; return 1; }
  fi
  mkdir -p "$work/$name" && tar -xf "$file" -C "$work/$name" --strip-components 1
}

fetch_x264() {
  git init -q "$work/x264" && cd "$work/x264"
  git fetch -q --depth 1 https://code.videolan.org/videolan/x264.git "$x264_commit" && git checkout -q FETCH_HEAD
}

configured() { ./configure --prefix="$made" --disable-shared --enable-static "$@" && make -j"$jobs" && make install; }
with_meson() {
  meson setup made-here --prefix="$made" --libdir=lib --buildtype=release --default-library=static \
    --wrap-mode=nofallback -Dauto_features=disabled "$@"
  ninja -C made-here -j"$jobs" install
}

make_freetype() {
  # Its HVF fonts are drawn by a library that only newer versions of macOS have.
  sed -i '' '/^FONT_MODULES += hvf/d' modules.cfg
  configured --without-brotli --without-png --without-harfbuzz --without-bzip2
}
make_fribidi() { with_meson -Ddocs=false -Dbin=false -Dtests=false; }
make_harfbuzz() { with_meson -Dfreetype=enabled -Dcoretext=enabled -Dtests=disabled -Ddocs=disabled; }
make_libass() { configured --disable-fontconfig --disable-libunibreak; }
with_cmake() {
  cmake -S . -B made-here -DCMAKE_INSTALL_PREFIX="$made" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_PREFIX_PATH="$made" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5 "$@"
  cmake --build made-here -j"$jobs" --target install
}
make_uchardet() { with_cmake -DBUILD_BINARY=OFF; }
make_libogg() { with_cmake -DBUILD_TESTING=OFF -DINSTALL_DOCS=OFF; }
make_libvorbis() { with_cmake; }
# Without libdvdcss, so protected DVDs do not play.
make_libdvdread() { with_meson; }
make_libdvdnav() { with_meson; }
make_luajit() { make -j"$jobs" PREFIX="$made" BUILDMODE=static && make install PREFIX="$made"; }
# Its certificates are the ones macOS keeps in /etc/ssl/cert.pem.
make_openssl() { ./Configure darwin64-arm64-cc --prefix="$made" --libdir=lib --openssldir=/etc/ssl no-shared no-tests no-apps no-docs no-module && make -j"$jobs" && make install_sw; }
make_dav1d() { with_meson -Denable_tools=false -Denable_tests=false; }
make_lame() { configured --disable-frontend --disable-decoder; }
make_opus() { configured --disable-doc --disable-extra-programs; }
make_libvpx() { ./configure --prefix="$made" --target=arm64-darwin24-gcc --enable-vp9-highbitdepth --enable-pic --disable-examples --disable-tools --disable-docs --disable-unit-tests && make -j"$jobs" && make install; }
make_x264() { ./configure --prefix="$made" --enable-static --enable-pic --disable-cli && make -j"$jobs" && make install; }
make_libudfread() { with_meson; }
make_libbluray() { with_meson -Dfreetype=enabled -Dbdj_jar=disabled -Denable_tools=false; }
# It wants Vulkan's headers even when it is made without Vulkan.
make_libplacebo() { with_meson -Ddemos=false -Dtests=false -Dc_args="-I$work/vulkan_headers/include" -Dcpp_args="-I$work/fast_float/include -I$work/vulkan_headers/include"; }
make_ffmpeg() {
  ./configure --prefix="$made" --cc=clang --enable-static --disable-shared --enable-pic --enable-gpl --enable-version3 \
    --disable-programs --disable-doc --disable-autodetect --enable-pthreads --enable-zlib --enable-iconv --enable-bzlib \
    --enable-videotoolbox --enable-audiotoolbox --enable-openssl --enable-libdav1d --enable-libmp3lame --enable-libopus \
    --enable-libvorbis --enable-libvpx --enable-libx264 --pkg-config="$PKG_CONFIG" --pkg-config-flags=--static \
    --extra-cflags="$CFLAGS -I$made/include" --extra-ldflags="$LDFLAGS -L$made/lib"
  make -j"$jobs" && make install
}
# The core draws the picture without OpenGL or Vulkan, and the app has its own windows and media keys.
make_mpv() {
  # The list of sound devices needs this file, which only comes with mpv's own windows. Without it the list crashes.
  sed -i '' "s|^if features\['coreaudio'\]\$|&\\
    sources += files('osdep/utils-mac.c')|" meson.build
  grep -q "^    sources += files('osdep/utils-mac.c')" meson.build
  # Without this, what plays on an AirPlay speaker ends before it was heard.
  patch -p1 < "$root/scripts/mpv-airplay.patch"
  # Only what the core calls can be seen from outside. So the linker can leave out all that nothing uses, which is a lot.
  LDFLAGS="$LDFLAGS -Wl,-dead_strip -Wl,-exported_symbol,_mpv_*" meson setup made-here --prefix="$made" --libdir=lib --buildtype=release --wrap-mode=nofallback \
    -Dauto_features=disabled -Dgpl=true -Dlibmpv=true -Dcplayer=false -Dgl=disabled -Dbuild-date=false \
    -Dlua=luajit -Dlibbluray=enabled -Ddvdnav=enabled -Duchardet=enabled -Diconv=enabled -Dzlib=enabled -Dcoreaudio=enabled -Davfoundation=enabled
  ninja -C made-here -j"$jobs" install
}

# Makes some of them side by side.
together() {
  jobs=$(( ($(sysctl -n hw.ncpu) + $# - 1) / $# + 1 ))
  local name running=() failed=
  for name in "$@"; do
    (set -e; cd "$work/$name"; "make_$name") >"$work/logs/$name.txt" 2>&1 &
    running+=("$name:$!")
  done
  for name in "${running[@]}"; do
    wait "${name#*:}" || { failed=1; echo "error: ${name%:*} was not built, see $work/logs/${name%:*}.txt"; tail -15 "$work/logs/${name%:*}.txt"; }
  done
  [ -z "$failed" ] || exit 1
  echo "Built $*"
}

# Nothing may be asked of macOS that the oldest one does not have.
inspect() {
  local file=$1 newest other late
  newest=$(otool -l "$file" | awk '/minos/{print $2}')
  [ "$newest" = "$oldest" ] || { echo "error: $file is for macOS $newest, not $oldest"; exit 1; }
  other=$(otool -L "$file" | tail -n +3 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/)' || true)
  [ -z "$other" ] || { echo "error: $file needs $other"; exit 1; }
  other=$(nm -m "$file" | grep 'dynamically looked up' | grep -v '_OBJC_CLASS_' || true)
  [ -z "$other" ] || { echo "error: $file lacks $other"; exit 1; }
  # What came later than the oldest macOS is linked weakly, and must be used only after asking for it.
  late=$(nm -m "$file" | grep 'weak external' | grep undefined || true)
  [ -z "$late" ] || echo "$late" | sed 's/^ */note: newer than the oldest macOS: /'
}

build() {
  [ "$(uname -m)" = arm64 ] || { echo "error: libmpv is only built on Apple silicon so far"; exit 1; }
  echo "Building libmpv for macOS $oldest. This takes a few minutes, once."
  rm -rf "$made" "$work/logs"
  mkdir -p "$made" "$work/logs" "$work/downloads"
  if [ ! -x "$tools/bin/cmake" ]; then
    /usr/bin/python3 -m venv "$tools"
    "$tools/bin/pip" -q --disable-pip-version-check install meson==1.11.2 ninja==1.13.2 jinja2==3.1.6 cmake==4.5.2 pkgconf==2.4.3.post2
  fi
  # Homebrew is not in the path, so that nothing of it is found and used.
  export PATH="$tools/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  # Everything made here is linked in, along with what it needs itself.
  PKG_CONFIG="$work/pkgconf"
  printf '#!/bin/sh\nexec "%s" --static "$@"\n' "$(echo "$tools"/lib/python3*/site-packages/pkgconf/.bin/pkgconf)" > "$PKG_CONFIG"
  chmod +x "$PKG_CONFIG"
  export PKG_CONFIG PKG_CONFIG_LIBDIR="$made/lib/pkgconfig" MACOSX_DEPLOYMENT_TARGET=$oldest
  SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
  export SDKROOT CC=clang CXX=clang++
  export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=$oldest -Werror=unguarded-availability-new"
  export CXXFLAGS="$CFLAGS" OBJCFLAGS="$CFLAGS" LDFLAGS="-arch arm64 -mmacosx-version-min=$oldest"

  local name rest fetching=()
  while read -r name rest; do
    rm -rf "${work:?}/$name"
    # shellcheck disable=SC2086
    fetch $name $rest & fetching+=($!)
  done < <(sources)
  rm -rf "$work/x264"
  (fetch_x264) & fetching+=($!)
  for name in "${fetching[@]}"; do wait "$name" || exit 1; done

  together openssl libvpx x264 luajit freetype fribidi opus lame dav1d uchardet libudfread libplacebo libogg libdvdread
  together harfbuzz libbluray libvorbis libdvdnav
  together libass ffmpeg
  together mpv

  rm -rf "$done_in"
  mkdir -p "$done_in/Licences"
  cp -L "$made/lib/libmpv.2.dylib" "$done_in/"
  strip -x "$done_in/libmpv.2.dylib"
  install_name_tool -id @rpath/libmpv.2.dylib "$done_in/libmpv.2.dylib"
  codesign --force --sign - "$done_in/libmpv.2.dylib"
  inspect "$done_in/libmpv.2.dylib"

  # The licences these are given out under go along with them, and so does where they came from.
  local file
  while read -r name rest; do
    mkdir -p "$done_in/Licences/$name"
    find "$work/$name" -maxdepth 2 -type f \( -iname 'LICEN[SC]E*' -o -iname 'COPYING*' -o -iname 'COPYRIGHT*' -o -iname 'FTL.TXT' -o -iname 'GPLv2.TXT' \) \
      ! -name '*.py' ! -name '*.c' ! -name '*.h' -exec cp {} "$done_in/Licences/$name/" \;
  done < <(sources; echo x264)
  { sources | awk '{print $1, $2, $3}'; echo "x264 $x264_commit https://code.videolan.org/videolan/x264"; } > "$done_in/Licences/Sources.txt"
  echo "$stamp" > "$done_in/stamp"
  # Only the downloads are worth keeping.
  while read -r name rest; do rm -rf "${work:?}/$name"; done < <(sources; echo x264)
  rm -rf "$made"
}

# Two builds at once take turns.
mkdir -p "$root/build"
if [ -z "${RISE_MPV_LOCKED:-}" ]; then
  RISE_MPV_LOCKED=1 exec /usr/bin/lockf -k "$root/build/mpv.lock" "$0"
fi

stamp="$(cat "$0" "$root/scripts/mpv-airplay.patch" | shasum -a 256 | cut -d' ' -f1)"
# Xcode's own settings would mislead all these builds, so they see none of them.
if [ "$(cat "$done_in/stamp" 2>/dev/null)" != "$stamp" ]; then
  if [ -z "${RISE_MPV_CLEAN:-}" ]; then
    env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} \
      RISE_MPV_LOCKED=1 RISE_MPV_CLEAN=1 "$0"
  else
    build
  fi
fi

[ -n "${TARGET_BUILD_DIR:-}" ] || exit 0
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
licences="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Licences"
mkdir -p "$frameworks"
# Nothing an earlier build put in may stay behind, and the core is not this script's.
find "$frameworks" -name '*.dylib' ! -name librise_core.dylib -delete
rm -rf "$licences"
cp "$done_in/libmpv.2.dylib" "$frameworks/"
cp -R "$done_in/Licences" "$licences"
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
if [ "$identity" != - ]; then
  codesign --force --options runtime --timestamp$([ "${CONFIGURATION:-}" = Release ] || echo =none) --sign "$identity" "$frameworks/libmpv.2.dylib"
fi
