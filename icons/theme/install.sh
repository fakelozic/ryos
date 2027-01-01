#!/bin/sh
# Draws Ember, the icon theme of RyOS, for this desktop and puts it into ~/.local/share/icons. No sudo.
# Usage: icons/theme/install.sh [--use]   (--use: also switch the desktop to it)
# Run it again after an update of Papirus or Breeze: some names are links to their symbols.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
icons=${XDG_DATA_HOME:-$HOME/.local/share}/icons
mkdir -p "$icons"
python3 "$here/build.py" "$icons/Ember"
python3 "$here/build.py" "$icons/Ember-Muted"

if [ "${1:-}" = --use ]; then
  if [ -x /usr/libexec/plasma-changeicons ]; then
    was=$(kreadconfig6 --file kdeglobals --group Icons --key Theme 2> /dev/null || true)
    /usr/libexec/plasma-changeicons Ember
    if [ -n "$was" ] && [ "$was" != Ember ]; then echo "It was $was. Back: /usr/libexec/plasma-changeicons $was"; fi
  elif command -v gsettings > /dev/null; then
    was=$(gsettings get org.gnome.desktop.interface icon-theme)
    gsettings set org.gnome.desktop.interface icon-theme Ember
    echo "It was $was."
  fi
fi
# Plasma keeps the icons it has drawn until it is told they changed, even when the file is new.
if command -v dbus-send > /dev/null; then
  dbus-send --session --type=signal /KIconLoader org.kde.KIconLoader.iconChanged int32:0 2> /dev/null || true
fi
