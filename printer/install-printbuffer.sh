#!/bin/zsh
# Druckpuffer einrichten: Neue Aufträge warten DELAY Sekunden angehalten, bevor sie zum Drucker gehen.
# In der Zeit lassen sie sich im Drucker-Fenster (Dock-Symbol beim Drucken) löschen.
# Vermutliche Doppelaufträge bleiben angehalten, bis du in einer Rückfrage entscheidest.
#
# Aufruf:  ./install-printbuffer.sh [Sekunden]      (Standard 20; erneut ausführen = aktualisieren)
# Entfernen: ./install-printbuffer.sh --entfernen   (angehaltene Aufträge werden dabei freigegeben)
set -euo pipefail
cd "${0:A:h}"

QUEUE="MFC9970CDW_native"
LABEL="local.mfc9970-printbuffer"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DIR="$HOME/Library/Application Support/mfc9970-native"   # nicht ~/Documents: dort darf launchd nicht lesen

if [[ "${1:-}" == "--entfernen" ]]; then
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  lpadmin -p "$QUEUE" -o job-hold-until-default=no-hold
  for j in $(lpstat -o "$QUEUE" 2>/dev/null | awk '{print $1}' | sed 's/.*-//'); do lp -i "$j" -H resume 2>/dev/null || true; done
  print "✓ Druckpuffer entfernt – Aufträge gehen wieder sofort zum Drucker."
  exit 0
fi

DELAY="${1:-20}"
[[ "$DELAY" == <-> ]] || { print "Aufruf: $0 [Sekunden] | --entfernen"; exit 1; }
lpstat -e | grep -qx "$QUEUE" || { print "Warteschlange $QUEUE fehlt – erst ./install-printer.sh"; exit 1; }

mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
cp printbuffer.zsh printbuffer-jobs.test "$DIR/"
chmod +x "$DIR/printbuffer.zsh"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/zsh</string><string>$DIR/printbuffer.zsh</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>DRUCKPUFFER_QUEUE</key><string>$QUEUE</string>
    <key>DRUCKPUFFER_DELAY</key><string>$DELAY</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/mfc9970-printbuffer.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/mfc9970-printbuffer.log</string>
</dict>
</plist>
EOF
plutil -lint "$PLIST" >/dev/null
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID" "$PLIST"
# Erst wenn der Dienst läuft, neue Aufträge anhalten lassen
lpadmin -p "$QUEUE" -o job-hold-until-default=indefinite
print "✓ Druckpuffer aktiv: Aufträge warten $DELAY s, Doppelaufträge werden nachgefragt."
print "  Protokoll: ~/Library/Logs/mfc9970-printbuffer.log"
