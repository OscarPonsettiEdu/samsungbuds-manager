#!/bin/bash
# Three independent programs, built and run side by side.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build

rules() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,BudsLaunchPolicy,LowBatteryAlertPolicy,FocusEQ,EqualizerPreset,BudsStatus,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/AppUpdates.swift Sources/App/MenuBarPreferences.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/{CRC16,MessageId,SppMessage,MultipointProtocol}.swift Tests/main.swift -o .build/check &&
  .build/check
}

session() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,FocusEQ,EqualizerPreset,BudsStatus,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/MenuBarPreferences.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/*.swift Tests/Session/main.swift -o .build/session-check &&
  .build/session-check
}

# The same sources as the app, without its entry point.
menubar() {
  local sources
  sources=$(sed -n '1,/-o "\$APP_NAME"/p' build.sh | grep -o 'Sources/[^ ]*\.swift' | grep -v MyBudsApp.swift | sort -u)
  # shellcheck disable=SC2086
  swiftc -module-cache-path "$PWD/.build/cache" -target arm64-apple-macosx14.0 $sources Tests/MenuBar/main.swift -o .build/menubar-check &&
  .build/menubar-check
}

parts=(rules session menubar) pids=() failed=0
for part in "${parts[@]}"; do
  "$part" > ".build/$part.log" 2>&1 & pids+=($!)
done
for i in "${!parts[@]}"; do
  if ! wait "${pids[$i]}"; then failed=1; echo "FAIL · ${parts[$i]}"; fi
  cat ".build/${parts[$i]}.log"
done
exit $failed
