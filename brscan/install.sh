#!/bin/zsh
# Baut brscand, verpackt es als „MFC Scan Bridge.app“ in ~/Applications und
# richtet einen LaunchAgent ein (Start bei Anmeldung, Neustart nach Absturz).
# Aufruf:  ./install.sh <Scanner-Name oder IP>   z. B. ./install.sh BRN001122334455.local
# Erneut ausführen = aktualisieren (Scanner-Angabe dann optional).
set -euo pipefail
cd "${0:A:h}"

APP="$HOME/Applications/MFC Scan Bridge.app"
LABEL="local.brscand"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/brscand.log"

if [[ -n "${1:-}" ]]; then
  defaults write "$LABEL" host "$1"
elif [[ -z "$(defaults read "$LABEL" host 2>/dev/null)" ]]; then
  echo "Aufruf: $0 <Scanner-Name oder IP>   (z. B. BRNxxxxxxxxxxxx.local oder 192.168.1.20)"; exit 1
fi
echo "→ Scanner: $(defaults read "$LABEL" host)"

echo "→ Bauen"
mkdir -p .build.nosync; [ -e .build ] || ln -s .build.nosync .build
swift build -c release --product brscand
swift build -c release --product brscan

echo "→ App-Bündel $APP"
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cp .build/release/brscand "$APP/Contents/MacOS/brscand"
cp .build/release/brscan "$APP/Contents/MacOS/brscan"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL.app</string>
  <key>CFBundleName</key><string>MFC Scan Bridge</string>
  <key>CFBundleExecutable</key><string>brscand</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>MFC Scan Bridge connects to the Brother MFC-9970CDW on your local network and offers it as an eSCL (AirScan) scanner.</string>
  <key>NSBonjourServices</key>
  <array><string>_uscan._tcp</string></array>
</dict>
</plist>
EOF
codesign --force --sign - --identifier "$LABEL.app" "$APP"

echo "→ LaunchAgent $PLIST"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/brscand</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
launchctl bootstrap "gui/$UID" "$PLIST"
echo "✓ Installiert. Log: $LOG"
echo "  Einstellungen: defaults write $LABEL skipBlankBacks -bool true   (dann: launchctl kickstart -k gui/$UID/$LABEL)"
