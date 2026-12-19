#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/tests
xcrun swiftc Apps/TransportLab/Sources/MobileInteraction/MobileWindowSizing.swift Apps/TransportLab/Sources/WindowControl.swift Apps/TransportLab/Sources/WindowTitleIdentity.swift Apps/TransportLab/Sources/WindowSession.swift Apps/TransportLab/Sources/SignalTransport.swift Apps/TransportLab/Sources/VoiceAudio.swift Apps/TransportLab/Sources/DesktopAudio.swift Apps/TransportLab/Sources/LabHostKey.swift Tests/MiniPadPreviewCaptureProbe.swift Tests/SignalTransportTests.swift \
  -o .build/tests/SignalTransportTests
.build/tests/SignalTransportTests "$@"
