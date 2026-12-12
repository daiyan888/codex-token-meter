#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
label=local.codex.tokenmeter
app="$HOME/Applications/Codex Token Meter.app"
agent="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
bundle="$temp/Codex Token Meter.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources} "$HOME/Applications" "$HOME/Library/LaunchAgents"
swiftc -O Meter.swift Accounts.swift Pricing.swift Allowance.swift Tiers.swift PricingTests.swift Tests.swift -o "$temp/tests"
"$temp/tests"
swiftc -O Meter.swift Accounts.swift Pricing.swift Allowance.swift Tiers.swift PricePanel.swift App.swift -o "$bundle/Contents/MacOS/TokenMeter"
cp prices.json "$bundle/Contents/Resources/"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$label</string>
<key>CFBundleName</key><string>Codex Token Meter</string>
<key>CFBundleExecutable</key><string>TokenMeter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$bundle"
cat > "$temp/agent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$app/Contents/MacOS/TokenMeter</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
PLIST
plutil -lint "$temp/agent.plist"
if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
    for attempt in {1..30}; do
        if ! launchctl print "$domain/$label" >/dev/null 2>&1; then break; fi
        sleep 0.2
    done
fi
if [[ -e "$app" ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "$label" ]]
    mv "$app" "$temp/previous.app"
fi
ditto "$bundle" "$app"
cp "$temp/agent.plist" "$agent"
for attempt in {1..5}; do
    if launchctl bootstrap "$domain" "$agent"; then break; fi
    sleep 1
done
launchctl print "$domain/$label" | grep -E 'state =|pid ='
