#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mumble-vad-hold.XXXXXX")"
xcrun --sdk macosx clang++ -std=c++20 -O2 -Wall -Wextra -Werror \
    -I "$root/Source/LibMumble" \
    "$root/Tests/AudioBuffers/MLVoiceActivityHoldTests.cpp" -o "$test_dir/MLVoiceActivityHoldTests"
"$test_dir/MLVoiceActivityHoldTests"
