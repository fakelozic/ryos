#!/bin/sh
# Puts the apps' icons into ~/.local/share/icons for this user, all sizes, and tells Plasma. No sudo.
# Usage: icons/install.sh [app...]   (default: every app in apps/)
set -eu
cd "$(dirname "$0")/../apps"
icons=${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor
[ $# -gt 0 ] || set -- *

put() {
  mkdir -p "$(dirname "$2")"
  install -m 644 "$1" "$2.new"
  mv -f "$2.new" "$2"
}
for app in "$@"; do
  for f in "$app"/packaging/icons/*.svg; do
    size=$(basename "$f" .svg)
    case $size in scalable) dir=scalable ;; *) dir=${size}x$size ;; esac
    put "$f" "$icons/$dir/apps/$app.svg"
  done
  for size in 96 128 256; do put "$app/packaging/$app.svg" "$icons/${size}x$size/apps/$app.svg"; done
done

# An existing GTK cache hides new icons until it is rebuilt.
if [ -f "$icons/icon-theme.cache" ] && command -v gtk-update-icon-cache > /dev/null; then
  gtk-update-icon-cache --force --ignore-theme-index --quiet "$icons"
fi
# Plasma keeps the icons it has drawn until it is told they changed, even when the file is new.
if command -v dbus-send > /dev/null; then
  dbus-send --session --type=signal /KIconLoader org.kde.KIconLoader.iconChanged int32:0 2> /dev/null || true
fi
echo "Installed the icons of: $*"
