#!/bin/sh
# Puts the apps' icons into ~/.local/share/icons for this user and tells Plasma. No sudo.
# Usage: icons/install.sh [app...]   (default: every app in apps/ that has one)
set -eu
cd "$(dirname "$0")/../apps"
icons=${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor
# Not every folder there is an app with an icon: `shared` is code, and a new app may only have its place.
[ $# -gt 0 ] || for app in *; do
  if [ -f "$app/packaging/$app.svg" ]; then set -- "$@" "$app"; fi
done

put() {
  mkdir -p "$(dirname "$2")"
  install -m 644 "$1" "$2.new"
  mv -f "$2.new" "$2"
}
for app in "$@"; do
  put "$app/packaging/$app.svg" "$icons/scalable/apps/$app.svg"
  # There was another drawing for each size once.
  rm -f "${icons:?}"/[0-9]*x[0-9]*/apps/"${app:?}.svg"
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
