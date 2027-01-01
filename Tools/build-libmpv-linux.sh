#!/usr/bin/env bash
# build-libmpv-linux.sh <output folder>: libmpv and ffmpeg under the LGPL, from pinned sources, for a finished Linux app.
# NOT YET RUN. It decodes in software only; hardware decoding comes with the GPU rendering.
# The distribution's libmpv-dev is fine while developing, but is built with GPL parts and must not be shipped in a closed app.
#
# The app loads <output>/lib/libmpv.so.2 when it runs (building it needs nothing). To try it: LD_LIBRARY_PATH=<output>/lib swift run
# An app ships:           <output>/lib/*.so* beside the program, the program linked to look there (rpath $ORIGIN; the libraries find
#                         each other), the texts in <output>/licenses, and the two source archives below (or a written offer of them)
#                         together with this script. Keep them separate shared libraries, so that they can be replaced.
#                         The system's, and to be named as dependencies of the package: libass, libplacebo, dav1d, libxml2,
#                         GnuTLS (with nettle and gmp), zlib and the ALSA, PipeWire and PulseAudio client libraries.
#
# Needs (apt): build-essential pkg-config meson ninja-build nasm patchelf curl xz-utils libass-dev libplacebo-dev libdav1d-dev
#              libgnutls28-dev libxml2-dev zlib1g-dev libpipewire-0.3-dev libpulse-dev libasound2-dev
set -euo pipefail

FFMPEG=8.0.1
FFMPEG_SHA256=05ee0b03119b45c0bdb4df654b96802e909e0a752f72e4fe3794f487229e5a41
MPV=0.41.0
MPV_SHA256=ee21092a5ee427353392360929dc64645c54479aefdb5babc5cfbb5fad626209

[ $# -eq 1 ] || { echo "usage: $0 <output folder>" >&2; exit 2; }
mkdir -p "$1"
OUT=$(cd "$1" && pwd)
JOBS=${JOBS:-$(nproc)}
WORK="$OUT/work"
mkdir -p "$WORK/src"

fetch() {   # address, file, sha256
    [ -f "$WORK/src/$2" ] || curl -sSfL -o "$WORK/src/$2" "$1"
    echo "$3  $WORK/src/$2" | sha256sum -c --quiet
}
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG.tar.xz" "ffmpeg-$FFMPEG.tar.xz" $FFMPEG_SHA256
fetch "https://github.com/mpv-player/mpv/archive/refs/tags/v$MPV.tar.gz" "mpv-$MPV.tar.gz" $MPV_SHA256
rm -rf "$WORK/ffmpeg-$FFMPEG" "$WORK/mpv-$MPV"
tar -xf "$WORK/src/ffmpeg-$FFMPEG.tar.xz" -C "$WORK"
tar -xf "$WORK/src/mpv-$MPV.tar.gz" -C "$WORK"

cd "$WORK/ffmpeg-$FFMPEG"
# No --enable-gpl, --enable-version3 or --enable-nonfree: LGPL 2.1 or later. Only the libraries named here are linked.
# (mpv likewise: it would otherwise take up Rubber Band, which is GPL, whatever -Dgpl says.)
./configure --prefix="$OUT" --libdir="$OUT/lib" --enable-shared --disable-static --disable-programs --disable-doc --disable-autodetect \
    --disable-encoders --disable-muxers --enable-pthreads --enable-gnutls --enable-libdav1d --enable-libxml2 --enable-zlib
grep -q '#define FFMPEG_LICENSE "LGPL version 2.1 or later"' config.h || { echo "ffmpeg is not an LGPL 2.1 build" >&2; exit 1; }
make -j "$JOBS"
make install

cd "$WORK/mpv-$MPV"
PKG_CONFIG_PATH="$OUT/lib/pkgconfig" meson setup build --prefix="$OUT" --libdir=lib --buildtype=release \
    -Dgpl=false -Dlibmpv=true -Dcplayer=false -Dauto_features=disabled -Dplain-gl=enabled \
    -Dzlib=enabled -Diconv=enabled -Dalsa=enabled -Dpipewire=enabled -Dpulse=enabled
grep -q '#define HAVE_GPL 0' build/config.h || { echo "mpv is not an LGPL build" >&2; exit 1; }
meson compile -C build -j "$JOBS"
meson install -C build

for f in "$OUT"/lib/*.so.*; do [ -L "$f" ] || patchelf --set-rpath '$ORIGIN' "$f"; done
# Nothing of ffmpeg's from the system, and none of the usual GPL libraries.
LINKED=$(ldd "$OUT"/lib/libmpv.so)
if echo "$LINKED" | grep -E 'lib(av|sw)[a-z]+\.so' | grep -qv "$OUT/lib/"; then echo "the system's ffmpeg was linked" >&2; exit 1; fi
if echo "$LINKED" | grep -E 'librubberband|libx264|libx265|libpostproc|libsmbclient'; then echo "a GPL library was linked" >&2; exit 1; fi

mkdir -p "$OUT/licenses"
cp "$WORK/ffmpeg-$FFMPEG/COPYING.LGPLv2.1" "$OUT/licenses/ffmpeg-LGPLv2.1.txt"
cp "$WORK/mpv-$MPV/LICENSE.LGPL" "$OUT/licenses/mpv-LGPLv2.1.txt"
cp "$WORK/mpv-$MPV/Copyright" "$OUT/licenses/mpv-Copyright.txt"
echo "built: $(ls "$OUT"/lib/libmpv.so.*.* )"
