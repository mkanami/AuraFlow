#!/usr/bin/env bash
# Builds the standalone universal ffmpeg that AuraFlow bundles: static x264
# and dav1d, macOS system libraries and frameworks only, so it runs on any
# Apple Silicon or Intel Mac without Homebrew. AuraFlow does not use ffprobe.
#
#   scripts/build_ffmpeg.sh [output-dir]   (default: .build/bundled-ffmpeg)
#
# build_release.sh picks up .build/bundled-ffmpeg/ffmpeg on its own.
# Requires: brew install nasm meson ninja pkg-config
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/.build/bundled-ffmpeg}"
W="${AURAFLOW_FFMPEG_WORK_DIR:-$ROOT_DIR/.build/ffmpeg-work}"
SRC="$W/src"
MIN=13.0
JOBS="$(sysctl -n hw.ncpu)"

FFMPEG_VERSION=9.1
FFMPEG_SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
DAV1D_VERSION=1.5.5
DAV1D_SHA256=afc5378daba30eafd11d7b4f0ec863270d7b175f38393a2e1e0ff76f3a45c8b9
X264_COMMIT=b35605ace3ddf7c1a5d67a2eb553f034aef41d55

log() { printf '[ffmpeg] %s\n' "$1"; }

for tool in nasm meson ninja pkg-config lipo curl git; do
  command -v "$tool" >/dev/null || { log "$tool is required: brew install nasm meson ninja pkg-config"; exit 1; }
done

fetch_sources() {
  mkdir -p "$SRC"
  cd "$SRC"
  if [[ ! -d "ffmpeg-$FFMPEG_VERSION" ]]; then
    curl -fsSL -o ffmpeg.tar.xz "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
    echo "$FFMPEG_SHA256  ffmpeg.tar.xz" | shasum -a 256 -c -
    tar xf ffmpeg.tar.xz && rm ffmpeg.tar.xz
  fi
  if [[ ! -d "dav1d-$DAV1D_VERSION" ]]; then
    curl -fsSL -o dav1d.tar.bz2 "https://code.videolan.org/videolan/dav1d/-/archive/$DAV1D_VERSION/dav1d-$DAV1D_VERSION.tar.bz2"
    echo "$DAV1D_SHA256  dav1d.tar.bz2" | shasum -a 256 -c -
    tar xf dav1d.tar.bz2 && rm dav1d.tar.bz2
  fi
  if [[ ! -d x264 ]]; then
    git clone -q https://code.videolan.org/videolan/x264.git x264
    git -C x264 checkout -q "$X264_COMMIT"
    rm -rf x264/.git
  fi
}

build_arch() (
  ARCH="$1"
  PREFIX="$W/out-$ARCH"
  BUILD="$W/build-$ARCH"
  SDK="$(xcrun --sdk macosx --show-sdk-path)"
  rm -rf "$PREFIX" "$BUILD"
  mkdir -p "$PREFIX" "$BUILD"
  export MACOSX_DEPLOYMENT_TARGET=$MIN
  CFLAGS="-arch $ARCH -mmacosx-version-min=$MIN -isysroot $SDK -O3"
  LDFLAGS="-arch $ARCH -mmacosx-version-min=$MIN -isysroot $SDK"
  HOST="$([[ $ARCH == arm64 ]] && echo aarch64-apple-darwin || echo x86_64-apple-darwin)"
  # Only these static libraries are visible to the configure scripts, so
  # nothing from Homebrew or the build machine is linked in.
  export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
  export PKG_CONFIG_PATH=""

  log "x264 for $ARCH"
  cp -R "$SRC/x264" "$BUILD/x264"
  ( cd "$BUILD/x264"
    CC=clang ./configure --prefix="$PREFIX" --host="$HOST" --enable-static --disable-cli --enable-pic \
      --disable-opencl --disable-lavf --disable-swscale --disable-ffms --disable-gpac --disable-lsmash \
      --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS"
    make -j"$JOBS" && make install ) > "$BUILD/x264.log" 2>&1

  log "dav1d for $ARCH"
  local_cpu_family="$([[ $ARCH == arm64 ]] && echo aarch64 || echo x86_64)"
  {
    echo "[binaries]"
    echo "c = 'clang'"
    echo "cpp = 'clang++'"
    echo "ar = 'ar'"
    echo "strip = 'strip'"
    echo "nasm = 'nasm'"
    echo "[built-in options]"
    echo "c_args = [$(printf "'%s'," $CFLAGS)]"
    echo "c_link_args = [$(printf "'%s'," $LDFLAGS)]"
    echo "[host_machine]"
    echo "system = 'darwin'"
    echo "cpu_family = '$local_cpu_family'"
    echo "cpu = '$ARCH'"
    echo "endian = 'little'"
  } > "$BUILD/cross.txt"
  ( meson setup "$BUILD/dav1d" "$SRC/dav1d-$DAV1D_VERSION" --cross-file "$BUILD/cross.txt" --prefix="$PREFIX" \
      --libdir=lib --buildtype=release --default-library=static -Denable_tools=false -Denable_tests=false
    ninja -C "$BUILD/dav1d" install ) > "$BUILD/dav1d.log" 2>&1

  # Every decoder, demuxer and filter stays, so any video opens. Encoders and
  # muxers are limited to what AuraFlow writes.
  log "ffmpeg for $ARCH"
  mkdir -p "$BUILD/ffmpeg"
  ( cd "$BUILD/ffmpeg"
    "$SRC/ffmpeg-$FFMPEG_VERSION/configure" --prefix="$PREFIX" --enable-cross-compile --arch="$ARCH" --target-os=darwin \
      --cc=clang --cxx=clang++ --extra-cflags="$CFLAGS -I$PREFIX/include" --extra-ldflags="$LDFLAGS -L$PREFIX/lib" \
      --pkg-config-flags=--static --enable-static --disable-shared --disable-debug --disable-doc \
      --disable-ffplay --disable-ffprobe --disable-network --disable-autodetect --disable-devices \
      --disable-protocols --enable-protocol=file,pipe \
      --disable-encoders --enable-encoder=libx264,aac,png,gif,mjpeg,h264_videotoolbox,hevc_videotoolbox,pcm_s16le \
      --disable-muxers --enable-muxer=mp4,mov,ipod,null,image2,gif,wav \
      --enable-gpl --enable-version3 --enable-libx264 --enable-libdav1d \
      --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv
    make -j"$JOBS" && make install ) > "$BUILD/ffmpeg.log" 2>&1
  strip -x "$PREFIX/bin/ffmpeg"
  # Object files take hundreds of megabytes; keep the logs and the binary.
  find "$BUILD" -mindepth 1 -maxdepth 1 ! -name '*.log' -exec rm -rf {} +
  rm -rf "$PREFIX/lib" "$PREFIX/include" "$PREFIX/share"
)

fetch_sources
build_arch arm64
build_arch x86_64
mkdir -p "$OUT_DIR"
lipo -create "$W/out-arm64/bin/ffmpeg" "$W/out-x86_64/bin/ffmpeg" -output "$OUT_DIR/ffmpeg"
cp "$SRC/ffmpeg-$FFMPEG_VERSION/COPYING.GPLv3" "$OUT_DIR/FFMPEG-LICENSE.txt"
{
  echo "AuraFlow bundles ffmpeg $FFMPEG_VERSION (https://ffmpeg.org) built with x264"
  echo "(https://code.videolan.org/videolan/x264, commit $X264_COMMIT) and dav1d $DAV1D_VERSION"
  echo "(https://code.videolan.org/videolan/dav1d). This ffmpeg is licensed under the"
  echo "GNU General Public License version 3 (FFMPEG-LICENSE.txt). Its unmodified"
  echo "sources are available at the addresses above, and scripts/build_ffmpeg.sh in"
  echo "https://github.com/mkanami/AuraFlow shows how this binary is built."
} > "$OUT_DIR/FFMPEG-README.txt"
log "$OUT_DIR/ffmpeg: $(lipo -archs "$OUT_DIR/ffmpeg")"
