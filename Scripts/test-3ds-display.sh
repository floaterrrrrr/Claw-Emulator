#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 Tests/check_3ds_display.py
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
for test in spatial_upscale_config mobile_device_profile; do
    "${CXX:-c++}" -std=c++20 -O2 -Wall -Wextra -Werror -INative \
        "Tests/${test}_tests.cpp" Native/SpatialUpscaleConfig.cpp -o "$build/$test"
    "$build/$test"
done
# Run the shader source itself on the CPU against its frozen float version.
"${CXX:-c++}" -std=c++20 -O2 -w -pthread -isystem Tests/MetalHost Tests/display_shader_tests.cpp -o "$build/shader"
"$build/shader"
if [[ "$(uname -s)" != Darwin ]]; then exit 0; fi
xcrun --sdk macosx swiftc App/ThreeDSDisplay.swift Tests/three_ds_display_tests.swift -o "$build/settings"
"$build/settings"
ios="$(xcrun --sdk iphoneos --show-sdk-path)"
# Compile the actual iOS implementation against the minimum supported deployment.
SDKROOT="$ios" xcrun --sdk iphoneos clang++ -isysroot "$ios" -target arm64-apple-ios17.0 \
    -std=c++20 -fobjc-arc -fblocks -Werror=unguarded-availability-new -fsyntax-only \
    -INative Native/MetalPresentation.mm
if ! SDKROOT="$ios" xcrun --sdk iphoneos metal --version >/dev/null 2>&1; then
    xcodebuild -downloadComponent MetalToolchain
fi
SDKROOT="$ios" xcrun --sdk iphoneos metal -isysroot "$ios" -c App/ThreeDSDisplay.metal -o "$build/display.air"
xcrun --sdk macosx metal -c App/ThreeDSDisplay.metal -o "$build/host.air"
xcrun --sdk macosx metallib "$build/host.air" -o "$build/host.metallib"
"${CXX:-clang++}" -std=c++20 -fobjc-arc -INative -framework Metal -framework Foundation \
    Tests/metal_display_tests.mm -o "$build/kernels"
"$build/kernels" "$build/host.metallib"
