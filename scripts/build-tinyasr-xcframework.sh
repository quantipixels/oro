#!/bin/sh
# Builds CTinyASR.xcframework from dkaraush/tinyasr at the pinned commit.
# Usage: scripts/build-tinyasr-xcframework.sh [output-dir]
#   output-dir defaults to Vendor (produces Vendor/CTinyASR.xcframework).
#
# Requires: git, cargo (with Rust toolchain), xcodebuild (macOS).
# Optional env vars:
#   TINYASR_SRC_DIR   Use/populate this checkout instead of a temp directory.
#   TINYASR_COMMIT    Override the pinned commit (default below).
set -eu

REPO_URL="https://github.com/dkaraush/tinyasr.git"
PINNED_COMMIT="${TINYASR_COMMIT:-c2e03f26442ab2e4b9e14c3919a85eede2f86d84}"
OUT_DIR="${1:-Vendor}"

for tool in git cargo xcodebuild; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: required tool '$tool' not found in PATH" >&2
    exit 1
  fi
done

tmp_dir=""
cleanup() {
  if [ -n "$tmp_dir" ] && [ -d "$tmp_dir" ]; then
    rm -rf "$tmp_dir"
  fi
}
trap cleanup EXIT INT TERM

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/build-tinyasr-xcframework.XXXXXX")

if [ -n "${TINYASR_SRC_DIR:-}" ]; then
  src_dir="$TINYASR_SRC_DIR"
  if [ ! -d "$src_dir/.git" ]; then
    git clone "$REPO_URL" "$src_dir"
  fi
  git -C "$src_dir" fetch --depth 1 origin "$PINNED_COMMIT" || git -C "$src_dir" fetch origin
  git -C "$src_dir" checkout --detach "$PINNED_COMMIT"
else
  src_dir="$tmp_dir/tinyasr"
  git init "$src_dir"
  git -C "$src_dir" remote add origin "$REPO_URL"
  git -C "$src_dir" fetch --depth 1 origin "$PINNED_COMMIT"
  git -C "$src_dir" checkout --detach FETCH_HEAD
fi

echo "Building tinyasr at $(git -C "$src_dir" rev-parse HEAD)..."
(
  cd "$src_dir"
  MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release --features c-api
)

lib_path="$src_dir/target/release/libtinyasr.a"
header_path="$src_dir/include/tinyasr.h"
if [ ! -f "$header_path" ]; then
  header_path=$(find "$src_dir" -maxdepth 3 -name tinyasr.h -print | head -n 1 || true)
fi

if [ ! -f "$lib_path" ]; then
  echo "error: expected static library not found at $lib_path" >&2
  exit 1
fi
if [ -z "$header_path" ] || [ ! -f "$header_path" ]; then
  echo "error: tinyasr.h not found under $src_dir" >&2
  exit 1
fi

headers_dir="$tmp_dir/Headers"
mkdir -p "$headers_dir"
cp "$header_path" "$headers_dir/tinyasr.h"
cat > "$headers_dir/module.modulemap" <<'MODULEMAP'
module CTinyASR {
    header "tinyasr.h"
    export *
}
MODULEMAP

mkdir -p "$OUT_DIR"
out_xcframework="$OUT_DIR/CTinyASR.xcframework"
rm -rf "$out_xcframework"

xcodebuild -create-xcframework \
  -library "$lib_path" \
  -headers "$headers_dir" \
  -output "$out_xcframework"

cat <<EOF

Built $out_xcframework

To test this local build in SwiftPM, temporarily replace the remote binaryTarget
in Package.swift with:

    .binaryTarget(name: "CTinyASR", path: "$out_xcframework"),

Note: Rust/LLVM static library builds are not byte-for-byte reproducible across
machines or toolchains, so local rebuild checksums may differ from the published
release checksum. Do not commit Vendor/CTinyASR.xcframework.
EOF
