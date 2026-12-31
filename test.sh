#!/bin/bash
# Independent programs, built and run side by side: small rules, failed writes, the
# menu bar icon, and the whole app against simulated earbuds with its translations.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build

rules() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,BudsLaunchPolicy,LowBatteryAlertPolicy,MicPausePolicy,NoiseControlHold,FocusEQ,EqualizerPreset,BudsStatus,CaseScene,CustomEQGuard,BatteryEstimate,BudsHealth,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/AppUpdates.swift Sources/App/MenuBarPreferences.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/{CRC16,MessageId,SppMessage,MultipointProtocol}.swift Tests/main.swift -o .build/check &&
  .build/check
}

session() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,MicPausePolicy,NoiseControlHold,FocusEQ,EqualizerPreset,BudsStatus,CaseScene,CustomEQGuard,BatteryEstimate,BudsHealth,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/{MenuBarPreferences,MediaPlayback,MicPause}.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/*.swift Tests/Session/main.swift -o .build/session-check &&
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

# Every page against simulated earbuds. The compiler also lists the app's texts here,
# so that a translation can't be missing.
app() {
  local sources work=.build/app-check part pids=() failed=0
  rm -rf "$work"; mkdir -p "$work/strings"
  sources=$(sed -n '1,/-o "\$APP_NAME"/p' build.sh | grep -o 'Sources/[^ ]*\.swift' | grep -v MyBudsApp.swift | sort -u)
  # shellcheck disable=SC2086
  swiftc -module-cache-path "$PWD/.build/cache" -target arm64-apple-macosx14.0 \
    -emit-localized-strings -emit-localized-strings-path "$work/strings" \
    $sources Tests/Integration/{main,menus}.swift -o "$work/integration" || return 1
  python3 Tests/localization.py "$work/strings" || failed=1
  for part in welcome panel eq mic case mouse settings pages; do
    cp "$work/integration" "$work/mybuds-test-$part"
    "$work/mybuds-test-$part" "$part" > "$work/$part.log" 2>&1 & pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  cat "$work"/{welcome,panel,eq,mic,case,mouse,settings,pages}.log
  return $failed
}

parts=(rules session menubar app) pids=() failed=0
for part in "${parts[@]}"; do
  "$part" > ".build/$part.log" 2>&1 & pids+=($!)
done
for i in "${!parts[@]}"; do
  if ! wait "${pids[$i]}"; then failed=1; echo "FAIL · ${parts[$i]}"; fi
  cat ".build/${parts[$i]}.log"
done
exit $failed
