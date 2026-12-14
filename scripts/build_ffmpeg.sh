#!/usr/bin/env bash
# Builds the standalone universal ffmpeg that AuraFlow bundles: static dav1d,
# macOS system libraries and frameworks only, so it runs on any Apple Silicon
# or Intel Mac without Homebrew. It reads the common video and audio formats,
# has only the filters AuraFlow uses, and encodes H.264 with the Mac's own
# VideoToolbox encoder, so it is LGPL 2.1 rather than GPL. AuraFlow does not
# use ffprobe.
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

DEMUXERS=mov,matroska,avi,flv,mpegts,mpegps,mpegvideo,ogg,asf,mxf,ivf,gif,apng,image2,image_png_pipe,image_jpeg_pipe,image_webp_pipe,h264,hevc,m4v,mjpeg,mp3,aac,ac3,eac3,flac,wav,aiff,w64
DECODERS=h264,hevc,vp8,vp9,libdav1d,prores,mpeg4,mpeg2video,mpeg1video,mjpeg,gif,png,apng,webp,theora,vc1,wmv1,wmv2,wmv3,msmpeg4v1,msmpeg4v2,msmpeg4v3,h263,flv,rawvideo,dnxhd,qtrle,\
aac,aac_latm,mp3,mp3float,mp2,mp2float,opus,vorbis,flac,alac,ac3,eac3,dca,truehd,mlp,wmav1,wmav2,wmapro,amrnb,amrwb,adpcm_ima_qt,adpcm_ms,\
pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_u8,pcm_alaw,pcm_mulaw
FILTERS=format,aformat,null,anull,scale,aresample,trim,atrim,setpts,asetpts,\
tpad,minterpolate,transpose,hflip,vflip,rotate,fps,setsar,crop,pad,copy,acopy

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

  # Inputs: the video and audio formats people download wallpapers in. A
  # source's audio is copied as AAC, so every common audio codec must decode.
  # Outputs and filters: only what AuraFlow writes and runs, plus the filters
  # ffmpeg inserts itself (rotation, sample format, trimming).
  log "ffmpeg for $ARCH"
  mkdir -p "$BUILD/ffmpeg"
  ( cd "$BUILD/ffmpeg"
    "$SRC/ffmpeg-$FFMPEG_VERSION/configure" --prefix="$PREFIX" --enable-cross-compile --arch="$ARCH" --target-os=darwin \
      --cc=clang --cxx=clang++ --extra-cflags="$CFLAGS -I$PREFIX/include" --extra-ldflags="$LDFLAGS -L$PREFIX/lib" \
      --pkg-config-flags=--static --enable-static --disable-shared --disable-debug --disable-doc \
      --disable-ffplay --disable-ffprobe --disable-network --disable-autodetect --disable-everything \
      --enable-protocol=file,pipe --enable-parsers --enable-bsfs \
      --enable-demuxer="$DEMUXERS" --enable-decoder="$DECODERS" --enable-filter="$FILTERS" \
      --enable-encoder=h264_videotoolbox,hevc_videotoolbox,aac --enable-muxer=mp4,mov,ipod,null \
      --enable-libdav1d --enable-videotoolbox --enable-audiotoolbox \
      --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv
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
cp "$SRC/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" "$OUT_DIR/FFMPEG-LICENSE.txt"
{
  echo "AuraFlow bundles ffmpeg $FFMPEG_VERSION (https://ffmpeg.org) built with dav1d $DAV1D_VERSION"
  echo "(https://code.videolan.org/videolan/dav1d, BSD 2-Clause). This ffmpeg is licensed"
  echo "under the GNU Lesser General Public License version 2.1 or later"
  echo "(FFMPEG-LICENSE.txt). Its unmodified sources are available at the addresses"
  echo "above, and scripts/build_ffmpeg.sh in https://github.com/mkanami/AuraFlow"
  echo "shows how this binary is built; you may replace it with your own build."
} > "$OUT_DIR/FFMPEG-README.txt"
log "$OUT_DIR/ffmpeg: $(lipo -archs "$OUT_DIR/ffmpeg")"
