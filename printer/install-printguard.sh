#!/bin/zsh
# Druckwächter (print guard) einrichten: Aufträge bleiben bis zum Ende in der Warteschlange und lassen
# sich auch während des Druckens abbrechen (Erklärung: Kopf von printguard.py).
#
# Aufruf:    ./install-printguard.sh [Drucker-Name oder IP] [Sekunden Wartezeit]   (Standard 20 s)
#            Ohne Adresse wird die der vorhandenen Warteschlange bzw. Einrichtung übernommen.
# Entfernen: ./install-printguard.sh --entfernen   (Warteschlange druckt wieder direkt)
set -euo pipefail
cd "${0:A:h}"

QUEUE="MFC9970CDW_native"
WAECHTER="socket://127.0.0.1:9109/?waiteof=true&snmp=false"
LABEL="local.mfc9970-printguard"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DIR="$HOME/Library/Application Support/mfc9970-native"   # nicht ~/Documents: dort darf launchd nicht lesen
LOG="$HOME/Library/Logs/mfc9970-printguard.log"

saved_host() {  # Adresse aus der bestehenden Einrichtung
  [[ -e "$PLIST" ]] && /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:PRINTGUARD_HOST" "$PLIST" 2>/dev/null || true
}
queue_host() {  # Adresse aus der Warteschlange, solange sie direkt druckt
  lpstat -v "$QUEUE" 2>/dev/null | sed -n 's|.*socket://\([^:/]*\).*|\1|p' | grep -v '^127\.0\.0\.1$' || true
}

if [[ "${1:-}" == "--entfernen" ]]; then
  HOST="$(saved_host)"
  [[ -n "$HOST" ]] && lpadmin -p "$QUEUE" -v "socket://$HOST:9100"
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  print "✓ Druckwächter entfernt – Warteschlange druckt wieder direkt${HOST:+ (socket://$HOST:9100)}."
  exit 0
fi

HOST="" DELAY=20
for a in "$@"; do
  if [[ "$a" == <-> ]]; then DELAY="$a"; else HOST="$a"; fi
done
[[ -n "$HOST" ]] || HOST="$(queue_host)"
[[ -n "$HOST" ]] || HOST="$(saved_host)"
[[ -n "$HOST" ]] || { print "Aufruf: $0 <Drucker-Name oder IP> [Sekunden] | --entfernen"; exit 1; }
DIREKT="socket://$HOST:9100"

lpstat -e | grep -x "$QUEUE" >/dev/null || { print "Warteschlange $QUEUE fehlt – erst ./install-printer.sh"; exit 1; }
[[ -z "$(lpstat -o "$QUEUE")" ]] || { print "Es sind noch Aufträge in der Warteschlange – bitte erst fertig drucken oder löschen."; exit 1; }
/usr/bin/python3 -c '' 2>/dev/null || { print "python3 fehlt – erst: xcode-select --install"; exit 1; }

mkdir -p "$DIR" "$HOME/Library/LaunchAgents"
cp printguard.py "$DIR/"
cat > "$PLIST" <<EOP
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/python3</string><string>$DIR/printguard.py</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PRINTGUARD_QUEUE</key><string>$QUEUE</string>
    <key>PRINTGUARD_HOST</key><string>$HOST</string>
    <key>PRINTGUARD_DELAY</key><string>$DELAY</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOP
plutil -lint "$PLIST" >/dev/null
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
sleep 1
: > "$LOG"
launchctl bootstrap "gui/$UID" "$PLIST"

# Warteschlange erst umstellen, wenn der Dienst selbst den Drucker erreicht
# (macOS kann Hintergrunddiensten den Zugriff aufs lokale Netzwerk verweigern).
for i in {1..30}; do grep -q "Druckwächter bereit" "$LOG" && break; sleep 1; done
if ! grep -q "Drucker erreichbar: ja, SNMP: ja" "$LOG"; then
  cat "$LOG"
  lpadmin -p "$QUEUE" -v "$DIREKT"
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  print "✗ Der Dienst erreicht den Drucker nicht. Ist er eingeschaltet? Sonst: Systemeinstellungen →"
  print "  Datenschutz & Sicherheit → Lokales Netzwerk. Die Warteschlange druckt weiter direkt."
  exit 1
fi
lpadmin -p "$QUEUE" -v "$WAECHTER"
print "✓ Druckwächter aktiv ($HOST): Aufträge warten $DELAY s und sind bis zum Ende abbrechbar."
print "  Protokoll: ~/Library/Logs/mfc9970-printguard.log"
