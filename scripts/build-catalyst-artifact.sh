#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ORT_VERSION="${ORT_VERSION:-1.24.2}"
ORT_TAG="${ORT_TAG:-v$ORT_VERSION}"
ORT_COMMIT="${ORT_COMMIT:-058787ceead760166e3c50a0a4cba8a833a6f53f}"
CATALYST_RELEASE="${CATALYST_RELEASE:-$ORT_VERSION-catalyst.1}"
CATALYST_MIN_OS="${CATALYST_MIN_OS:-14.0}"
IOS_MIN_OS="${IOS_MIN_OS:-15.0}"
JOBS="${JOBS:-$(sysctl -n hw.logicalcpu)}"

PYTHON="${ORT_PYTHON:-}"
if [[ -z "$PYTHON" ]]; then
  for candidate in python3.13 python3.12 python3.11 python3.10 python3; do
    if command -v "$candidate" >/dev/null 2>&1 && \
      "$candidate" -c 'import sys; raise SystemExit(sys.version_info < (3, 10))'; then
      PYTHON="$(command -v "$candidate")"
      break
    fi
  done
fi

if [[ -z "$PYTHON" ]] || ! "$PYTHON" -c 'import sys; raise SystemExit(sys.version_info < (3, 10))'; then
  echo "error: ONNX Runtime $ORT_VERSION requires Python 3.10 or newer" >&2
  echo "Install a newer Python or set ORT_PYTHON to its executable path." >&2
  exit 1
fi

BUILD_ROOT="${ORT_BUILD_ROOT:-$REPO_ROOT/.build/catalyst-artifact}"
SOURCE_DIR="${ORT_SOURCE_DIR:-$BUILD_ROOT/onnxruntime-$ORT_VERSION}"
ARTIFACT_DIR="$REPO_ROOT/artifacts"
ARCHIVE_NAME="pod-archive-onnxruntime-c-$CATALYST_RELEASE.zip"
OUTPUT_ARCHIVE="$ARTIFACT_DIR/$ARCHIVE_NAME"

OFFICIAL_ARCHIVE_URL="${ORT_OFFICIAL_ARCHIVE_URL:-https://download.onnxruntime.ai/pod-archive-onnxruntime-c-$ORT_VERSION.zip}"
OFFICIAL_ARCHIVE_SHA256="${ORT_OFFICIAL_ARCHIVE_SHA256:-f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54}"
OFFICIAL_ARCHIVE="${ORT_OFFICIAL_ARCHIVE:-$BUILD_ROOT/pod-archive-onnxruntime-c-$ORT_VERSION.zip}"

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

require_tool() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "error: required tool '$1' was not found" >&2
    exit 1
  }
}

for tool in cmake curl ditto git lipo ninja shasum xcodebuild; do
  require_tool "$tool"
done

mkdir -p "$BUILD_ROOT" "$ARTIFACT_DIR"

if [[ ! -d "$SOURCE_DIR/.git" ]]; then
  echo "Cloning microsoft/onnxruntime $ORT_TAG"
  git clone \
    --branch "$ORT_TAG" \
    --depth 1 \
    --recurse-submodules \
    --shallow-submodules \
    https://github.com/microsoft/onnxruntime.git \
    "$SOURCE_DIR"
fi

ACTUAL_VERSION="$(tr -d '[:space:]' < "$SOURCE_DIR/VERSION_NUMBER")"
if [[ "$ACTUAL_VERSION" != "$ORT_VERSION" ]]; then
  echo "error: $SOURCE_DIR is ONNX Runtime $ACTUAL_VERSION, expected $ORT_VERSION" >&2
  exit 1
fi

ACTUAL_COMMIT="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
if [[ "$ACTUAL_COMMIT" != "$ORT_COMMIT" ]]; then
  echo "error: $SOURCE_DIR is commit $ACTUAL_COMMIT, expected $ORT_COMMIT" >&2
  exit 1
fi

if ! git -C "$SOURCE_DIR" diff --quiet || ! git -C "$SOURCE_DIR" diff --cached --quiet; then
  echo "error: $SOURCE_DIR has tracked source changes" >&2
  exit 1
fi

if [[ -n "${ORT_ARM64_FRAMEWORK:-}" || -n "${ORT_X86_64_FRAMEWORK:-}" ]]; then
  if [[ -z "${ORT_ARM64_FRAMEWORK:-}" || -z "${ORT_X86_64_FRAMEWORK:-}" ]]; then
    echo "error: set both ORT_ARM64_FRAMEWORK and ORT_X86_64_FRAMEWORK" >&2
    exit 1
  fi
  ARM64_FRAMEWORK="$ORT_ARM64_FRAMEWORK"
  X86_64_FRAMEWORK="$ORT_X86_64_FRAMEWORK"
else
  build_architecture() {
    local architecture="$1"
    local architecture_build="$BUILD_ROOT/build-$architecture"

    echo "Configuring ONNX Runtime for Mac Catalyst $architecture"
    "$PYTHON" "$SOURCE_DIR/tools/ci_build/build.py" \
      --config Release \
      --build_dir "$architecture_build" \
      --update \
      --build_apple_framework \
      --macos Catalyst \
      --apple_sysroot macosx \
      --osx_arch "$architecture" \
      --apple_deploy_target "$CATALYST_MIN_OS" \
      --cmake_generator Ninja \
      --skip_tests \
      --skip_submodule_sync \
      --compile_no_warning_as_error

    echo "Building ONNX Runtime framework for Mac Catalyst $architecture"
    cmake \
      --build "$architecture_build/Release" \
      --config Release \
      --target onnxruntime \
      --parallel "$JOBS"
  }

  build_architecture arm64
  build_architecture x86_64
  ARM64_FRAMEWORK="$BUILD_ROOT/build-arm64/Release/onnxruntime.framework"
  X86_64_FRAMEWORK="$BUILD_ROOT/build-x86_64/Release/onnxruntime.framework"
fi

for framework in "$ARM64_FRAMEWORK" "$X86_64_FRAMEWORK"; do
  if [[ ! -d "$framework" ]]; then
    echo "error: framework not found: $framework" >&2
    exit 1
  fi
done

if [[ ! -f "$OFFICIAL_ARCHIVE" ]]; then
  echo "Downloading official ONNX Runtime Apple artifact"
  curl --fail --location --retry 3 --output "$OFFICIAL_ARCHIVE" "$OFFICIAL_ARCHIVE_URL"
fi

ACTUAL_OFFICIAL_SHA256="$(shasum -a 256 "$OFFICIAL_ARCHIVE" | awk '{print $1}')"
if [[ "$ACTUAL_OFFICIAL_SHA256" != "$OFFICIAL_ARCHIVE_SHA256" ]]; then
  echo "error: official archive checksum mismatch" >&2
  echo "expected: $OFFICIAL_ARCHIVE_SHA256" >&2
  echo "actual:   $ACTUAL_OFFICIAL_SHA256" >&2
  exit 1
fi

STAGING_ROOT="$(mktemp -d "$BUILD_ROOT/assemble.XXXXXX")"
cleanup() {
  rm -rf "$STAGING_ROOT"
}
trap cleanup EXIT

ditto -x -k "$OFFICIAL_ARCHIVE" "$STAGING_ROOT/official"
OFFICIAL_XCFRAMEWORK="$(find "$STAGING_ROOT/official" -type d -name onnxruntime.xcframework -print -quit)"
if [[ -z "$OFFICIAL_XCFRAMEWORK" ]]; then
  echo "error: official archive did not contain onnxruntime.xcframework" >&2
  exit 1
fi

framework_binary() {
  local framework="$1"
  if [[ -f "$framework/Versions/A/onnxruntime" ]]; then
    printf '%s\n' "$framework/Versions/A/onnxruntime"
  elif [[ -f "$framework/onnxruntime" ]]; then
    printf '%s\n' "$framework/onnxruntime"
  else
    echo "error: onnxruntime binary not found in $framework" >&2
    exit 1
  fi
}

CATALYST_FRAMEWORK="$STAGING_ROOT/catalyst/onnxruntime.framework"
mkdir -p "$(dirname "$CATALYST_FRAMEWORK")"
ditto "$ARM64_FRAMEWORK" "$CATALYST_FRAMEWORK"

ARM64_BINARY="$(framework_binary "$ARM64_FRAMEWORK")"
X86_64_BINARY="$(framework_binary "$X86_64_FRAMEWORK")"
CATALYST_BINARY="$(framework_binary "$CATALYST_FRAMEWORK")"
lipo -create "$ARM64_BINARY" "$X86_64_BINARY" -output "$STAGING_ROOT/onnxruntime-universal"
mv "$STAGING_ROOT/onnxruntime-universal" "$CATALYST_BINARY"

OUTPUT_XCFRAMEWORK="$STAGING_ROOT/output/onnxruntime.xcframework"
mkdir -p "$(dirname "$OUTPUT_XCFRAMEWORK")"
xcodebuild -create-xcframework \
  -framework "$OFFICIAL_XCFRAMEWORK/ios-arm64/onnxruntime.framework" \
  -framework "$OFFICIAL_XCFRAMEWORK/ios-arm64_x86_64-simulator/onnxruntime.framework" \
  -framework "$OFFICIAL_XCFRAMEWORK/macos-arm64_x86_64/onnxruntime.framework" \
  -framework "$CATALYST_FRAMEWORK" \
  -output "$OUTPUT_XCFRAMEWORK"

set_minimum_os() {
  local framework="$1"
  local version="$2"
  local plist
  for plist in \
    "$framework/Info.plist" \
    "$framework/Resources/Info.plist" \
    "$framework/Versions/A/Resources/Info.plist"; do
    if [[ -f "$plist" ]]; then
      /usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $version" "$plist"
      return
    fi
  done
  echo "error: Info.plist not found in $framework" >&2
  exit 1
}

set_minimum_os "$OUTPUT_XCFRAMEWORK/ios-arm64/onnxruntime.framework" "$IOS_MIN_OS"
set_minimum_os "$OUTPUT_XCFRAMEWORK/ios-arm64_x86_64-simulator/onnxruntime.framework" "$IOS_MIN_OS"
set_minimum_os "$OUTPUT_XCFRAMEWORK/ios-arm64_x86_64-maccatalyst/onnxruntime.framework" "$CATALYST_MIN_OS"
set_minimum_os "$OUTPUT_XCFRAMEWORK/macos-arm64_x86_64/onnxruntime.framework" "$CATALYST_MIN_OS"

"$PYTHON" - "$OUTPUT_XCFRAMEWORK/Info.plist" <<'PYTHON'
import plistlib
import sys
from pathlib import Path

path = Path(sys.argv[1])
with path.open("rb") as stream:
    metadata = plistlib.load(stream)
metadata["AvailableLibraries"].sort(key=lambda library: library["LibraryIdentifier"])
with path.open("wb") as stream:
    plistlib.dump(metadata, stream, sort_keys=True)
PYTHON

TEMP_ARCHIVE="$STAGING_ROOT/$ARCHIVE_NAME"
find "$OUTPUT_XCFRAMEWORK" -exec touch -h -t 202001010000 {} +
(
  cd "$STAGING_ROOT/output"
  ditto -c -k --keepParent --norsrc --noextattr \
    onnxruntime.xcframework \
    "$TEMP_ARCHIVE"
)
mv "$TEMP_ARCHIVE" "$OUTPUT_ARCHIVE"

"$PYTHON" "$SCRIPT_DIR/validate-catalyst-artifact.py" "$OUTPUT_ARCHIVE"

echo
echo "Created:  $OUTPUT_ARCHIVE"
echo "Checksum: $(shasum -a 256 "$OUTPUT_ARCHIVE" | awk '{print $1}')"
