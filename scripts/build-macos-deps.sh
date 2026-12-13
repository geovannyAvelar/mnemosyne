#!/usr/bin/env bash
# Natively builds freetype, fontconfig, libzip, libjpeg-turbo, openjpeg,
# libmobi and Poppler-Qt6 for macOS into one prefix, so CI's macos-x86_64 job
# doesn't depend on Homebrew. Homebrew stopped building bottles for Intel
# macOS (Tier 3), so `brew install qt poppler-qt6 ...` there compiles the
# whole dependency tree -- Qt included -- from source, takes hours, and
# breaks on formulae nobody tests on Intel any more. CI wraps this script in
# actions/cache (see the macos-x86_64 job in build.yml).
#
# Qt itself comes from install-qt-action (prebuilt); Poppler's Qt6 frontend is
# built against it. Mirrors scripts/build-android-deps.sh / build-ios-deps.sh,
# minus cross-compilation.
set -euo pipefail

PREFIX="${1:?usage: $0 <install-prefix> <qt-prefix>}"
QT_PREFIX="${2:?usage: $0 <install-prefix> <qt-prefix>}"

FREETYPE_VERSION=2.13.3
FONTCONFIG_VERSION=2.15.0
LIBZIP_VERSION=1.10.1
JPEGTURBO_VERSION=3.2.0
OPENJPEG_VERSION=2.5.4
LIBMOBI_VERSION=0.12
POPPLER_VERSION=24.02.0

export MACOSX_DEPLOYMENT_TARGET=12.0
JOBS="$(sysctl -n hw.ncpu)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$PREFIX"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"

# Absolute install names (not @rpath): scripts/package-macos.sh's
# dylibbundler/macdeployqt step then finds and rewrites them just like it did
# with Homebrew's absolute /usr/local/opt/... paths.
CMAKE_COMMON=(
    -G Ninja -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$PREFIX"
    -DCMAKE_PREFIX_PATH="$PREFIX"
    -DCMAKE_INSTALL_NAME_DIR="$PREFIX/lib"
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET"
)

echo "==> Downloading sources"
dl() { curl -fsSL --retry 3 "$1" -o "$WORK_DIR/$2"; }
dl "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz" freetype.tar.xz \
    || dl "https://sourceforge.net/projects/freetype/files/freetype2/$FREETYPE_VERSION/freetype-$FREETYPE_VERSION.tar.xz/download" freetype.tar.xz
dl "https://www.freedesktop.org/software/fontconfig/release/fontconfig-$FONTCONFIG_VERSION.tar.xz" fontconfig.tar.xz
dl "https://libzip.org/download/libzip-$LIBZIP_VERSION.tar.xz" libzip.tar.xz
dl "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$JPEGTURBO_VERSION/libjpeg-turbo-$JPEGTURBO_VERSION.tar.gz" jpeg.tar.gz
dl "https://github.com/uclouvain/openjpeg/archive/refs/tags/v$OPENJPEG_VERSION.tar.gz" openjpeg.tar.gz
dl "https://github.com/bfabiszewski/libmobi/archive/refs/tags/v$LIBMOBI_VERSION.tar.gz" libmobi.tar.gz
dl "https://poppler.freedesktop.org/poppler-$POPPLER_VERSION.tar.xz" poppler.tar.xz

for f in freetype.tar.xz fontconfig.tar.xz libzip.tar.xz jpeg.tar.gz openjpeg.tar.gz libmobi.tar.gz poppler.tar.xz; do
    tar -xf "$WORK_DIR/$f" -C "$WORK_DIR"
done

build_cmake() { # <name> <src-dir> [cmake args...]
    local name="$1" src="$2"; shift 2
    echo "==> Building $name"
    cmake -S "$src" -B "$WORK_DIR/build-$name" "${CMAKE_COMMON[@]}" "$@"
    cmake --build "$WORK_DIR/build-$name"
    cmake --install "$WORK_DIR/build-$name"
}

build_cmake freetype "$WORK_DIR/freetype-$FREETYPE_VERSION" \
    -DBUILD_SHARED_LIBS=ON \
    -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_BROTLI=ON

echo "==> Building fontconfig $FONTCONFIG_VERSION"
# Poppler's default FONT_CONFIGURATION on macOS is fontconfig (system font
# substitution for PDFs that don't embed their fonts).
(
    cd "$WORK_DIR/fontconfig-$FONTCONFIG_VERSION"
    ./configure --prefix="$PREFIX" --disable-docs --disable-nls --disable-static --enable-shared
    make -j"$JOBS"
    make install
)

build_cmake libzip "$WORK_DIR/libzip-$LIBZIP_VERSION" \
    -DBUILD_SHARED_LIBS=ON \
    -DENABLE_GNUTLS=OFF -DENABLE_MBEDTLS=OFF -DENABLE_OPENSSL=OFF -DENABLE_COMMONCRYPTO=OFF \
    -DENABLE_BZIP2=OFF -DENABLE_LZMA=OFF -DENABLE_ZSTD=OFF \
    -DBUILD_TOOLS=OFF -DBUILD_REGRESS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF

build_cmake jpeg "$WORK_DIR/libjpeg-turbo-$JPEGTURBO_VERSION" \
    -DENABLE_SHARED=ON -DENABLE_STATIC=OFF \
    -DWITH_SIMD=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF

build_cmake openjpeg "$WORK_DIR/openjpeg-$OPENJPEG_VERSION" \
    -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF \
    -DBUILD_CODEC=OFF -DBUILD_DOC=OFF -DBUILD_TESTING=OFF

echo "==> Building libmobi $LIBMOBI_VERSION"
# Autotools is libmobi's maintained build path (its CMake support doesn't
# install anything); the release tarball from GitHub has no pre-generated
# ./configure, so autogen first.
(
    cd "$WORK_DIR/libmobi-$LIBMOBI_VERSION"
    ./autogen.sh
    ./configure --prefix="$PREFIX" --disable-static --enable-shared
    make -j"$JOBS"
    make install
)

# CMAKE_INSTALL_RPATH points at the prebuilt Qt so macdeployqt/dylibbundler
# can resolve libpoppler-qt6's @rpath/Qt*.framework references later.
build_cmake poppler "$WORK_DIR/poppler-$POPPLER_VERSION" \
    -DCMAKE_PREFIX_PATH="$PREFIX;$QT_PREFIX" \
    -DCMAKE_INSTALL_RPATH="$QT_PREFIX/lib" \
    -DBUILD_SHARED_LIBS=ON \
    -DENABLE_QT5=OFF -DENABLE_QT6=ON \
    -DBUILD_QT6_TESTS=OFF -DBUILD_GTK_TESTS=OFF -DBUILD_CPP_TESTS=OFF -DBUILD_MANUAL_TESTS=OFF \
    -DENABLE_CPP=OFF -DENABLE_GLIB=OFF -DENABLE_GOBJECT_INTROSPECTION=OFF \
    -DENABLE_UTILS=OFF -DENABLE_BOOST=OFF \
    -DENABLE_LIBOPENJPEG=openjpeg2 -DENABLE_DCTDECODER=libjpeg -DENABLE_LCMS=OFF \
    -DENABLE_LIBCURL=OFF -DENABLE_LIBTIFF=OFF -DENABLE_NSS3=OFF -DENABLE_GPGME=OFF \
    -DRUN_GPERF_IF_PRESENT=OFF

echo "==> Done: $PREFIX"
