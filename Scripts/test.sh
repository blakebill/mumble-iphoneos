#!/bin/bash
# Unified test and repository check entrypoint backed by native Objective-C/Objective-C++ tools.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cmd="${1:-}"; shift || true
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mumble-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

run_tool() {
    local src="$1"; shift
    local bin="$tmp/$(basename "$src" .m)"
    xcrun --sdk macosx clang -fobjc-arc -O2 -Wall -Wextra -Werror -framework Foundation "$src" -o "$bin"
    (cd "$root" && "$bin" "$@")
}

case "$cmd" in
    integrity)     run_tool "$root/Tests/Tools/MURepoChecks.m" project ;;
    localizations) run_tool "$root/Tests/Tools/MURepoChecks.m" localizations "$@" ;;
    licenses)      run_tool "$root/Tests/Tools/MURepoChecks.m" licenses ;;
    check-runtime) run_tool "$root/Tests/Tools/MUSimulatorRunner.m" check-runtime ;;
    unit)
        xcrun --sdk macosx clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation -include Foundation/Foundation.h \
            -I "$root/Source/Classes" "$root/Source/Classes/MUTextMessageProcessor.m" "$root/Tests/TextMessages/MUTextMessageProcessorTests.m" -o "$tmp/text"
        "$tmp/text"
        xcrun --sdk macosx clang++ -std=c++20 -fobjc-arc -O2 -Wall -Wextra -Werror -framework AVFoundation -framework Foundation \
            -I "$root/Source/LibMumble" "$root/Tests/AudioBuffers/MLCaptureBufferQueueTests.mm" -o "$tmp/capture"
        "$tmp/capture"
        for t in AudioBuffers/MLAdaptiveJitterBufferTests AudioBuffers/MLVoiceActivityHoldTests LibMumble/MLHappyEyeballsTests; do
            name="$(basename "$t")"
            xcrun --sdk macosx clang++ -std=c++20 -fobjc-arc -O2 -Wall -Wextra -Werror -framework Foundation \
                -I "$root/Source/LibMumble" "$root/Tests/$t.mm" -o "$tmp/$name"
            "$tmp/$name"
        done ;;
    backend)
        : "${VCPKG_ROOT:?Set VCPKG_ROOT to a bootstrapped vcpkg checkout}"
        test_root="${LIBMUMBLE_TEST_ROOT:-$root/build/libmumble-tests}"
        "$VCPKG_ROOT/vcpkg" install --x-manifest-root="$root/Dependencies/libmumble" --x-install-root="$test_root/installed" --triplet=arm64-osx --host-triplet=arm64-osx
        cmake -S "$root/Tests/LibMumble" -B "$test_root/build" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" \
            -DVCPKG_INSTALLED_DIR="$test_root/installed" -DVCPKG_MANIFEST_INSTALL=OFF -DVCPKG_TARGET_TRIPLET=arm64-osx \
            -DCMAKE_BUILD_TYPE=Debug -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DLIBMUMBLE_DEPENDENCY_DIR="$test_root/fetch"
        cmake --build "$test_root/build" --parallel "${LIBMUMBLE_BUILD_JOBS:-8}"
        ctest --test-dir "$test_root/build" --output-on-failure ;;
    simulator)
        if [[ "${1:-}" == *.app ]]; then run_tool "$root/Tests/Tools/MUSimulatorRunner.m" all "$@"
        else run_tool "$root/Tests/Tools/MUSimulatorRunner.m" "$@"; fi ;;
    *) printf 'Usage: bash Scripts/test.sh <integrity|localizations|licenses|unit|backend|check-runtime|simulator>\n' >&2; exit 1 ;;
esac
