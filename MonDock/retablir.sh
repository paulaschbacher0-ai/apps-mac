#!/bin/sh
# Remet le Dock d'Apple comme avant. Sans effet s'il n'a pas été masqué par Mon Dock.
# Avec un numéro de processus en argument, attend d'abord que celui-ci se termine.
ME=local.mondock.mac
if [ -n "$1" ]; then
  trap '' HUP INT
  while kill -0 "$1" 2>/dev/null; do sleep 1; done
  # Mon Dock a déjà été relancé : la nouvelle instance a son propre gardien, on ne touche à rien.
  sleep 1
  pgrep -x MonDock >/dev/null && exit 0
fi
[ "$(defaults read $ME masque 2>/dev/null)" = "1" ] || exit 0
AH=$(defaults read $ME avant-autohide 2>/dev/null)
AD=$(defaults read $ME avant-delay 2>/dev/null)
if [ -n "$AH" ]; then defaults write com.apple.dock autohide -bool "$AH"; else defaults delete com.apple.dock autohide 2>/dev/null; fi
if [ -n "$AD" ]; then defaults write com.apple.dock autohide-delay -float "$AD"; else defaults delete com.apple.dock autohide-delay 2>/dev/null; fi
defaults delete $ME masque
killall Dock
