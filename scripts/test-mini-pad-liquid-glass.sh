#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
task_output="$task_root/.build/ios-interaction"
mkdir -p "$task_output"
xcrun swiftc \
  "$task_root/Apps/TransportLab/Sources/MobileInteraction/MiniPadGeometry.swift" \
  "$task_root/Apps/TransportLab/Sources/MobileInteraction/MiniPadResumeQueue.swift" \
  "$task_root/Tests/MiniPadLiquidGlassTests.swift" \
  -o "$task_output/mini-pad-liquid-glass-tests"
"$task_output/mini-pad-liquid-glass-tests"
