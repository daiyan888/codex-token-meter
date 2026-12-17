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
swiftc -O Meter.swift Calibration.swift Accounts.swift Quota.swift Tibo.swift Pricing.swift Allowance.swift Tiers.swift PricingTests.swift Tests.swift -o "$temp/tests"
"$temp/tests"
swiftc -O Meter.swift Calibration.swift Accounts.swift Quota.swift Tibo.swift Pricing.swift Allowance.swift Tiers.swift PricePanel.swift Dashboard.swift App.swift -o "$bundle/Contents/MacOS/TokenMeter"
cp prices.json "$bundle/Contents/Resources/"
icons="$temp/AppIcon.iconset"
mkdir "$icons"
# Trim the 1254 px artwork to match the macOS icon grid and avoid a second system backplate.
sips --cropToHeightWidth 1150 1150 AppIcon.png --out "$temp/icon.png" >/dev/null
for size in 16 32 128 256 512; do
    sips --resampleHeightWidth "$size" "$size" "$temp/icon.png" --out "$icons/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips --resampleHeightWidth "$retina" "$retina" "$temp/icon.png" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$icons" --output "$bundle/Contents/Resources/AppIcon.icns"
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$label</string>
<key>CFBundleName</key><string>Codex Token Meter</string>
<key>CFBundleExecutable</key><string>TokenMeter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleVersion</key><string>4</string>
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
