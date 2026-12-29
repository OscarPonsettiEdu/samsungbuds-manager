#!/bin/bash
# Three independent parts, run together: small rules, the whole app against
# simulated earbuds, and the translations.
set -euo pipefail
cd "$(dirname "$0")"
work=.build/tests
rm -rf "$work"; mkdir -p "$work/strings"

rules() {
  swiftc -module-cache-path "$PWD/.build/cache" Sources/Models/{LevelScale,Buds4Settings,BudsLaunchPolicy,LowBatteryAlertPolicy,MicPausePolicy,NoiseControlHold,FocusEQ,EqualizerPreset,BudsStatus,CaseScene,CustomEQGuard,BatteryEstimate,BudsHealth,BudsModel,NoiseControlMode,TouchControls}.swift Sources/App/AppUpdates.swift Sources/App/MenuBarPreferences.swift Sources/Diagnostics/DiagnosticsLog.swift Sources/Bluetooth/{CRC16,MessageId,SppMessage,MultipointProtocol}.swift Tests/main.swift -o "$work/rules"
  "$work/rules"
}

# The same sources as the app, without its entry point.
app() {
  local sources
  sources=$(sed -n '1,/-o "\$APP_NAME"/p' build.sh | grep -o 'Sources/[^ ]*\.swift' | grep -v MyBudsApp.swift | sort -u)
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

rules > "$work/rules.log" 2>&1 & first=$!
app > "$work/app.log" 2>&1 & second=$!
failed=0
wait $first || failed=1
wait $second || failed=1
cat "$work/rules.log" "$work/app.log"
exit $failed
