#!/bin/bash
# Builds sherpa-onnx with speaker diarization for methods S1 and S2.
#
#   evals/speaker-split/build_sherpa.sh <data folder>
#
# The app's library (scripts/setup_sherpa.sh) is built with speaker diarization
# off, so its diarization functions return nothing. This builds the same tag
# with the same flags and diarization on, into <data folder>/sherpa-lib/.
# run.sh loads it into the test host with DYLD_LIBRARY_PATH for S1 and S2.
# The source and build folders are deleted at the end. It starts only with
# 2 GB of free disk above the floor (SPEAKER_EVAL_MIN_FREE_GB, at least 1 GB).
set -euo pipefail

if [ "$#" -ne 1 ]; then
  sed -n '2,11p' "$0" >&2
  exit 2
fi

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="$(sed -n 's/^SHERPA_ONNX_VERSION="\(.*\)"$/\1/p' "$ROOT_DIR/scripts/setup_sherpa.sh")"
mkdir -p "$1"
DATA="$(cd "$1" && pwd)"
SOURCE="$DATA/sherpa-src"
BUILD="$SOURCE/build"
LIB="$DATA/sherpa-lib"

if [ -z "$VERSION" ]; then
  echo "no SHERPA_ONNX_VERSION in scripts/setup_sherpa.sh" >&2
  exit 1
fi
NEED_KB=$(python3 -I -c 'import sys; print(int((max(1.0, float(sys.argv[1])) + 2) * 1024 * 1024))' "${SPEAKER_EVAL_MIN_FREE_GB:-1}")
if [ "$(df -k "$DATA" | awk 'NR == 2 { print $4 }')" -lt "$NEED_KB" ]; then
  echo "the sherpa-onnx build needs 2 GB of free disk above the floor" >&2
  exit 3
fi

rm -rf "$SOURCE"
trap 'rm -rf "$SOURCE"' EXIT
git clone --quiet --depth 1 --branch "$VERSION" https://github.com/k2-fsa/sherpa-onnx "$SOURCE"
cmake -S "$SOURCE" -B "$BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$BUILD/install" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DBUILD_SHARED_LIBS=ON \
  -DSHERPA_ONNX_ENABLE_BINARY=OFF \
  -DSHERPA_ONNX_BUILD_C_API_EXAMPLES=OFF \
  -DSHERPA_ONNX_ENABLE_C_API=ON \
  -DSHERPA_ONNX_ENABLE_TTS=OFF \
  -DSHERPA_ONNX_ENABLE_SPEAKER_DIARIZATION=ON \
  -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF \
  -DSHERPA_ONNX_ENABLE_PYTHON=OFF \
  -DSHERPA_ONNX_ENABLE_TESTS=OFF \
  -DSHERPA_ONNX_ENABLE_CHECK=OFF \
  -DSHERPA_ONNX_ENABLE_JNI=OFF \
  -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF >"$DATA/sherpa-build.log" 2>&1
cmake --build "$BUILD" --config Release -j"$(sysctl -n hw.ncpu)" >>"$DATA/sherpa-build.log" 2>&1
cmake --install "$BUILD" --config Release >>"$DATA/sherpa-build.log" 2>&1

rm -rf "$LIB"
mkdir -p "$LIB"
cp "$BUILD/install/lib/libsherpa-onnx-c-api.dylib" "$BUILD/install/lib/libonnxruntime.dylib" "$LIB/"
# The same install names as scripts/fix_dylibs.sh gives the app's copies, so the
# test host finds both libraries in this folder by name.
ORT_DEPENDENCY="$(otool -L "$LIB/libsherpa-onnx-c-api.dylib" | awk '$1 ~ /^@rpath\/libonnxruntime/ { print $1; exit }')"
if [ -z "$ORT_DEPENDENCY" ]; then
  echo "libsherpa-onnx-c-api.dylib does not load ONNX Runtime through @rpath" >&2
  exit 1
fi
install_name_tool -id @rpath/libonnxruntime.dylib "$LIB/libonnxruntime.dylib"
install_name_tool -id @rpath/libsherpa-onnx-c-api.dylib "$LIB/libsherpa-onnx-c-api.dylib"
if [ "$ORT_DEPENDENCY" != @rpath/libonnxruntime.dylib ]; then
  install_name_tool -change "$ORT_DEPENDENCY" @rpath/libonnxruntime.dylib "$LIB/libsherpa-onnx-c-api.dylib"
fi
codesign --force --sign - "$LIB/libonnxruntime.dylib" "$LIB/libsherpa-onnx-c-api.dylib"
echo "sherpa-onnx $VERSION with speaker diarization: $LIB"
