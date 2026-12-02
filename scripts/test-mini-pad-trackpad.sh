#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
task_output="$task_root/.build/ios-interaction"
mkdir -p "$task_output"
xcrun swiftc "$task_root/Apps/TransportLab/Sources/MobileInteraction/MiniPadTrackpad.swift" \
  "$task_root/Tests/MiniPadTrackpadTests.swift" -o "$task_output/mini-pad-trackpad-tests"
"$task_output/mini-pad-trackpad-tests"
