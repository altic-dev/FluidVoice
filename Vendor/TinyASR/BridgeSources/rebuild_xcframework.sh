#!/bin/bash
# Rebuild Artifacts/TinyASR.xcframework from the pinned upstream tinyasr source.
#
# Requires: cargo (Rust stable; the crate uses edition 2024), xcodebuild,
# and rustup targets aarch64-apple-darwin + x86_64-apple-darwin.
# Network: clones dkaraush/tinyasr at PINNED_REVISION (the GitHub repository is
# ~2 GB of model files, so this fetches only the pinned commit, without them).
#
# The resulting XCFramework is a universal (arm64 + x86_64) macOS static library
# with the upstream C headers. Archives are stripped of local symbols: an
# unstripped Rust release archive is ~8x larger, and stripping does not affect
# the exported C ABI.
set -euo pipefail

PINNED_REVISION="27a9038d667b49350b529dfcadb45c210f98be75"
UPSTREAM_URL="https://github.com/dkaraush/tinyasr.git"

VENDOR_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARTIFACTS_DIR="${VENDOR_DIR}/Artifacts"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

command -v cargo >/dev/null || { echo "error: cargo not found (install Rust via https://rustup.rs)"; exit 1; }
command -v xcodebuild >/dev/null || { echo "error: xcodebuild not found"; exit 1; }
rustup target add aarch64-apple-darwin x86_64-apple-darwin >/dev/null

echo "==> Fetching tinyasr @ ${PINNED_REVISION} (source + headers only, no model files)"
git init -q "${WORK_DIR}/tinyasr"
git -C "${WORK_DIR}/tinyasr" remote add origin "${UPSTREAM_URL}"
git -C "${WORK_DIR}/tinyasr" fetch -q --filter=blob:none --depth 1 origin "${PINNED_REVISION}"
git -C "${WORK_DIR}/tinyasr" sparse-checkout init --cone
git -C "${WORK_DIR}/tinyasr" sparse-checkout set src include
git -C "${WORK_DIR}/tinyasr" checkout -q FETCH_HEAD

echo "==> Building libtinyasr (arm64 + x86_64, c-api)"
for arch in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo build --quiet --release --features c-api --target "${arch}" \
        --manifest-path "${WORK_DIR}/tinyasr/Cargo.toml" \
        --target-dir "${WORK_DIR}/target"
done

mkdir -p "${WORK_DIR}/universal" "${WORK_DIR}/headers"
cp "${WORK_DIR}/tinyasr/include/tinyasr.h" "${WORK_DIR}/tinyasr/include/tinylid.h" "${WORK_DIR}/headers/"
# No module.modulemap in the XCFramework headers: SwiftPM generates one for the
# TinyASRBridge Clang target, and a checked-in map makes Xcode process the
# XCFramework once per linking target (duplicate Products/include/module.modulemap).

for pair in "aarch64-apple-darwin:arm64" "x86_64-apple-darwin:x86_64"; do
    triple="${pair%%:*}"
    mach_arch="${pair##*:}"
    cp "${WORK_DIR}/target/${triple}/release/libtinyasr.a" "${WORK_DIR}/${triple}.a"
    strip -x "${WORK_DIR}/${triple}.a"
    # Partial-link with only the tinyasr_*/tinylid_* C symbols exported. A raw Rust
    # static archive also exports std symbols such as _rust_eh_personality, which
    # collide with the ZeppelinEmbed Rust library already linked into the app
    # ("duplicate symbol '_rust_eh_personality'"). Localizing everything except
    # the C ABI keeps the archive self-contained and conflict-free.
    nm -gU "${WORK_DIR}/${triple}.a" 2>/dev/null | awk '{print $NF}' \
        | grep -E '^_(tinyasr|tinylid)_' | sort -u > "${WORK_DIR}/exported-${mach_arch}.txt"
    grep -q "_tinyasr_load_file" "${WORK_DIR}/exported-${mach_arch}.txt" \
        || { echo "error: tinyasr_load_file missing from ${triple} exports"; exit 1; }
    ld -r -arch "${mach_arch}" -platform_version macos 15.0 15.0 \
        -exported_symbols_list "${WORK_DIR}/exported-${mach_arch}.txt" \
        -o "${WORK_DIR}/${triple}-merged.o" -force_load "${WORK_DIR}/${triple}.a"
    rm "${WORK_DIR}/${triple}.a"
    ar rcs "${WORK_DIR}/${triple}.a" "${WORK_DIR}/${triple}-merged.o"
    strip -x "${WORK_DIR}/${triple}.a"
    rm "${WORK_DIR}/${triple}-merged.o"
done
lipo -create "${WORK_DIR}/aarch64-apple-darwin.a" "${WORK_DIR}/x86_64-apple-darwin.a" \
    -output "${WORK_DIR}/universal/libtinyasr.a"

nm "${WORK_DIR}/universal/libtinyasr.a" > "${WORK_DIR}/symbols.txt" 2>/dev/null || true
grep -q "tinyasr_load_file" "${WORK_DIR}/symbols.txt" \
    || { echo "error: tinyasr_load_file missing from built library"; exit 1; }

echo "==> Creating XCFramework"
rm -rf "${ARTIFACTS_DIR}/TinyASR.xcframework"
xcodebuild -create-xcframework \
    -library "${WORK_DIR}/universal/libtinyasr.a" \
    -headers "${WORK_DIR}/headers" \
    -output "${ARTIFACTS_DIR}/TinyASR.xcframework"

echo "==> Done: ${ARTIFACTS_DIR}/TinyASR.xcframework"
du -sh "${ARTIFACTS_DIR}/TinyASR.xcframework"
