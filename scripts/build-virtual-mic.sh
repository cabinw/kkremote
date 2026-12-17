#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

mode="${1:-mac}"
driver_bundle=".build/KKRemoteMicrophone.driver"
driver_macos_dir="$driver_bundle/Contents/MacOS"
driver_binary="$driver_macos_dir/KKRemoteMicrophone"
driver_plist="$driver_bundle/Contents/Info.plist"
pkg_path=".build/KKRemoteMicrophone.pkg"

rm -rf "$driver_bundle"
mkdir -p "$driver_macos_dir"

opt_flags=(-O2)
if [[ "$mode" == "debug" ]]; then
  opt_flags=(-g -O0)
fi

clang -arch arm64 -std=c11 "${opt_flags[@]}" -Wall -Wextra -Werror \
  -bundle \
  -framework CoreFoundation \
  -framework CoreAudio \
  Drivers/KKRemoteMicrophone/KKRemoteMicrophone.c \
  -o "$driver_binary"

cp -f Drivers/KKRemoteMicrophone/Info.plist "$driver_plist"

if [[ "$mode" == "mac-release" ]]; then
  identity="${MAC_SIGN_IDENTITY:-Apple Development}"
  codesign --force --sign "$identity" --timestamp=none --options runtime "$driver_bundle"
else
  codesign --force --sign - --timestamp=none "$driver_bundle"
fi

codesign --verify --deep --strict "$driver_bundle"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/kkremote-vmic-pkg.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

stage_dir="$tmp_dir/root"
scripts_dir="$tmp_dir/scripts"
component_plist="$tmp_dir/components.plist"

mkdir -p "$stage_dir" "$scripts_dir"
COPYFILE_DISABLE=1 cp -R "$driver_bundle" "$stage_dir/KKRemoteMicrophone.driver"

cat > "$scripts_dir/postinstall" <<'EOF'
#!/bin/bash
set -e
chown -R root:wheel /Library/Audio/Plug-Ins/HAL/KKRemoteMicrophone.driver
chmod -R go-w /Library/Audio/Plug-Ins/HAL/KKRemoteMicrophone.driver
launchctl kickstart -kp system/com.apple.audio.coreaudiod || killall -9 coreaudiod || true
EOF
chmod +x "$scripts_dir/postinstall"

pkgbuild --analyze --root "$stage_dir" "$component_plist" >/dev/null
if /usr/libexec/PlistBuddy -c "Print :0:BundleIsRelocatable" "$component_plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$component_plist"
fi

rm -f "$pkg_path"
pkgbuild \
  --root "$stage_dir" \
  --component-plist "$component_plist" \
  --scripts "$scripts_dir" \
  --identifier com.cabinw.kkremote.microphone.pkg \
  --version 1.0 \
  --install-location /Library/Audio/Plug-Ins/HAL \
  "$pkg_path" >/dev/null

echo "Built $driver_bundle and $pkg_path ($mode)"
