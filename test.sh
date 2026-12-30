#!/bin/bash
# Independent parts, built and run side by side: small rules, failed writes, the
# menu bar icon, the whole app against simulated earbuds, and the translations.
set -euo pipefail
cd "$(dirname "$0")"
work=.build/tests
rm -rf "$work"; mkdir -p "$work/strings"

rules() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,BudsLaunchPolicy,LowBatteryAlertPolicy,MicPausePolicy,NoiseControlHold,FocusEQ,EqualizerPreset,BudsStatus,CaseScene,CustomEQGuard,BatteryEstimate,BudsHealth,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/AppUpdates.swift Sources/App/MenuBarPreferences.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/{CRC16,MessageId,SppMessage,MultipointProtocol}.swift Tests/main.swift -o "$work/rules"
  "$work/rules"
}

# The same sources as the app, without its entry point.
sources=$(sed -n '1,/-o "\$APP_NAME"/p' build.sh | grep -o 'Sources/[^ ]*\.swift' | grep -v MyBudsApp.swift | sort -u)

# One program each, with its own preferences: session and menubar.
check() {
  # shellcheck disable=SC2086
  swiftc -module-cache-path "$PWD/.build/cache" -target arm64-apple-macosx14.0 $sources "$1" -o "$work/$2" &&
  "$work/$2"
}
session() { check Tests/Session/main.swift session-check; }
menubar() { check Tests/MenuBar/main.swift menubar-check; }

app() {
  # shellcheck disable=SC2086
  swiftc -module-cache-path "$PWD/.build/cache" -target arm64-apple-macosx14.0 \
    -emit-localized-strings -emit-localized-strings-path "$work/strings" \
    $sources Tests/Integration/{main,menus}.swift -o "$work/mybuds-integration"
  python3 Tests/localization.py "$work/strings"
  local part pids=() failed=0
  for part in eq rest panel mouse settings pages; do
    cp "$work/mybuds-integration" "$work/mybuds-test-$part"
    "$work/mybuds-test-$part" "$part" > "$work/$part.log" 2>&1 & pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  cat "$work"/{eq,rest,panel,mouse,settings,pages}.log
  return $failed
}

parts=(rules session menubar app) pids=() failed=0
for part in "${parts[@]}"; do
  "$part" > "$work/part-$part.log" 2>&1 & pids+=($!)
done
for i in "${!parts[@]}"; do
  if ! wait "${pids[$i]}"; then failed=1; echo "FAIL · ${parts[$i]}"; fi
  cat "$work/part-${parts[$i]}.log"
done
exit $failed
