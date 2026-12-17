#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Run with: sudo bash scripts/install-virtual-mic.sh" >&2
  exit 1
fi

driver_src=".build/KKRemoteMicrophone.driver"
driver_dst="/Library/Audio/Plug-Ins/HAL/KKRemoteMicrophone.driver"

if [[ ! -d "$driver_src" ]]; then
  bash scripts/build-virtual-mic.sh mac
fi

mkdir -p /Library/Audio/Plug-Ins/HAL
rm -rf "$driver_dst"
cp -R "$driver_src" "$driver_dst"
chown -R root:wheel "$driver_dst"
chmod -R go-w "$driver_dst"

launchctl kickstart -kp system/com.apple.audio.coreaudiod || killall -9 coreaudiod || true

found=0
for _ in $(seq 1 25); do
  if swift -e '
import CoreAudio
import Foundation

var addr = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDevices,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
var size: UInt32 = 0
guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else {
    exit(1)
}
let count = Int(size) / MemoryLayout<AudioObjectID>.size
var devices = [AudioObjectID](repeating: 0, count: count)
guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else {
    exit(1)
}
for dev in devices {
    var nameAddr = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var nameRef: CFString = "" as CFString
    var nameSize = UInt32(MemoryLayout<CFString>.size)
    if AudioObjectGetPropertyData(dev, &nameAddr, 0, nil, &nameSize, &nameRef) == noErr {
        if (nameRef as String) == "KKRemote Microphone" {
            exit(0)
        }
    }
}
exit(1)
' >/dev/null 2>&1; then
    found=1
    break
  fi
  sleep 0.2
done

if [[ "$found" -ne 1 ]]; then
  echo "KKRemote Microphone did not appear in CoreAudio within 5 seconds" >&2
  exit 1
fi

echo "Installed and verified KKRemote Microphone in CoreAudio"
