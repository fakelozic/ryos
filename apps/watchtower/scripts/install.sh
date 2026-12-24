#!/bin/sh
# Installs the built watchtower for this user only: the program, its app-menu entry and its icon. No sudo.
# Nothing is turned on: a recorder ("Keep recording when closed" in the app) only moves to the new version if it runs.
# Usage: scripts/install.sh [--uninstall]
# Build and check first (scripts/check.sh). A running Watchtower keeps its old version until it is quit.
set -eu
cd "$(dirname "$0")/.."

data=${XDG_DATA_HOME:-$HOME/.local/share}
bin=$HOME/.local/bin/watchtower
entry=$data/applications/watchtower.desktop
icons=$data/icons/hicolor
icon=$icons/scalable/apps/watchtower.svg
recorder=watchtower-recorder.service  # the app writes it: src/keeping.zig
services=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
small_sizes="16 22 24"  # these get a simpler drawing: the panel, menus and title bars

small_icon() { echo "$icons/$1x$1/apps/watchtower.svg"; }

refresh() {
  # An existing GTK cache hides new icons until it is rebuilt.
  if [ -f "$icons/icon-theme.cache" ] && command -v gtk-update-icon-cache > /dev/null; then
    gtk-update-icon-cache --force --ignore-theme-index --quiet "$icons"
  fi
  if command -v kbuildsycoca6 > /dev/null; then
    kbuildsycoca6 > /dev/null 2>&1 || echo "Plasma's menu didn't refresh. It will at the next login." >&2
  fi
  # Plasma keeps the icons it has drawn until it is told they changed, even when the file is new.
  if command -v dbus-send > /dev/null; then
    dbus-send --session --type=signal /KIconLoader org.kde.KIconLoader.iconChanged int32:0 2> /dev/null || true
  fi
}

case ${1-} in
--uninstall)
  if [ -e "$services/$recorder" ] || systemctl --user --quiet is-active "$recorder" 2> /dev/null; then
    systemctl --user --quiet stop "$recorder" || echo "The recorder couldn't be stopped. It is gone after the next login." >&2
    systemctl --user --quiet disable "$recorder" || true
    rm -f "$services/$recorder"
    for target in graphical-session.target default.target; do  # the links stay when the file was already gone
      rm -f "$services/$target.wants/$recorder"
      rmdir "$services/$target.wants" 2> /dev/null || true
    done
    rmdir "$services" "${services%/*}" 2> /dev/null || true  # if they are empty now
    systemctl --user daemon-reload || true
  fi
  rm -f "$bin" "$entry" "$icon"
  for size in $small_sizes 32; do rm -f "$(small_icon "$size")"; done
  refresh
  echo "Removed watchtower. Its kept icons in ~/.cache/watchtower are left."
  exit 0 ;;
"") ;;
*) echo "Usage: $0 [--uninstall]" >&2; exit 2 ;;
esac

built=zig-out/bin/watchtower
[ -x "$built" ] || { echo "Not built yet: run scripts/check.sh" >&2; exit 1; }
if [ -n "$(find src build.zig build.zig.zon packaging/watchtower.svg -type f -newer "$built" -print -quit)" ]; then
  echo "The build is older than the source: run scripts/check.sh" >&2
  exit 1
fi
"$built" --version > /dev/null

# The entry needs the full path, because ~/.local/bin isn't on Plasma's PATH.
case $bin in
*[!A-Za-z0-9/._\ -]*) echo "Can't write a menu entry for this path: $bin" >&2; exit 1 ;;
esac

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
sed "s|@BIN@|$bin|g" packaging/watchtower.desktop > "$stage/watchtower.desktop"
if command -v desktop-file-validate > /dev/null; then
  desktop-file-validate "$stage/watchtower.desktop"
fi

# Each file appears whole or not at all, and a running watchtower keeps the file it started from.
put() {
  mkdir -p "$(dirname "$3")"
  install -m "$1" "$2" "$3.new"
  mv -f "$3.new" "$3"
}
put 755 "$built" "$bin"
put 644 packaging/watchtower.svg "$icon"
rm -f "$(small_icon 32)"  # the first version had one
for size in $small_sizes; do put 644 packaging/watchtower-small.svg "$(small_icon "$size")"; done
put 644 "$stage/watchtower.desktop" "$entry"
refresh
if command -v systemctl > /dev/null && systemctl --user --quiet is-active "$recorder"; then
  systemctl --user reset-failed "$recorder" || true  # it counts all starts, and too many in a few minutes end it
  systemctl --user try-restart "$recorder" || echo "The recorder keeps its old version until the next login." >&2
fi

echo "Installed watchtower:"
printf '  %s\n' "$bin" "$entry" "$icon"
