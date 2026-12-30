#!/bin/zsh
# Entfernt LaunchAgent und App. Einstellungen (defaults local.brscand) und Log bleiben erhalten.
LABEL="local.brscand"
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null && echo "Dienst gestoppt"
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/MFC Scan Bridge.app"
echo "Entfernt. Einstellungen löschen: defaults delete $LABEL"
