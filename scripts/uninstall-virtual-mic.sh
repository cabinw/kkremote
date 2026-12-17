#!/bin/bash
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Run with: sudo bash scripts/uninstall-virtual-mic.sh" >&2
  exit 1
fi

rm -rf /Library/Audio/Plug-Ins/HAL/KKRemoteMicrophone.driver
launchctl kickstart -kp system/com.apple.audio.coreaudiod || killall -9 coreaudiod || true

echo "Uninstalled KKRemote Microphone driver"
