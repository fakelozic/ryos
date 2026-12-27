#!/bin/bash
# pack.sh FOLDER: all that makepkg needs for our packages: the programs of out/real (scripts/ready.sh), the apps of
# out/apps (apps.sh), and the icons installed on this computer.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
# The desktop has a repository of its own: beside this one, or where RYOKENSTEIN says.
root=${RYOKENSTEIN:-$here/../../ryokenstein}/ryo-cage
[ -x "$root/out/real/ryo-cage" ] || {
  echo "The desktop isn't built: get https://github.com/fakelozic/ryokenstein into $(realpath -m "$root/..") and run ryo-cage/scripts/ready.sh there" >&2
  exit 1
}
apps=$here/out/apps/bin
[ -x "$apps/scout-engine" ] || { echo "The apps aren't built: run $here/apps.sh" >&2; exit 1; }
# Nothing leaves here that only runs on a processor like this one's (2026-12-26: a Ryzen stayed black at the login screen).
new='[yz]mm|\s(v[a-z0-9]+|gf2p8[a-z]+|shlx|shrx|sarx|rorx|andn|bzhi|pdep|pext|mulx|movbe|lzcnt|sha256[a-z0-9]+|aesenc)\s'
for f in "$root"/out/real/ryo-* "$root"/out/real/parts/ryo-* "$apps"/*; do
  file -bL "$f" | grep -q ^ELF || continue
  # Ghostty's library reads pictures with wuffs, which asks the processor before it uses these: they may be there. Their
  # names are only in a program that isn't stripped (apps.sh).
  if objdump -d --no-show-raw-insn "$f" | awk '/^[0-9a-f]+ </ { asks = /<wuffs_[a-z0-9_]*_(x86_avx2|bmi2)>/ } !asks' | grep -qE "$new"; then
    echo "$f is only for processors like this one's: build it with ready.sh or apps.sh" >&2
    exit 1
  fi
done
out=$(realpath -m "$1")
rm -rf "$out"
mkdir -p "$out"/{desktop,apps}/usr/bin "$out"/{desktop,apps}/usr/share/{applications,icons} "$out"/icons/usr/share/icons
cp "$here"/{PKGBUILD,packages,setup.sh} "$out"
# A number that goes up with every change of ours, here or in the desktop: pacman must see that there is something new.
count() {
  [ "$(git -C "$1" rev-parse --is-shallow-repository)" = false ] || { echo "$1 has only a part of its history: git fetch --unshallow" >&2; return 1; }
  git -C "$1" rev-list --count HEAD
}
system=$(count "$here") desktop=$(count "$root")
version=$(<"$here/VERSION").$((system + desktop))
echo "$version" >"$out/version"
cp -r "$here/back" "$out/system"
mkdir -p "$out/system/usr/lib/ryo"
cat >"$out/system/usr/lib/ryo/os-release" <<P
NAME=RyOS
PRETTY_NAME="RyOS $version"
ID=ryos
ID_LIKE=arch
VERSION_ID=$version
BUILD_ID=$(git -C "$here" rev-parse --short HEAD)-$(git -C "$root" rev-parse --short HEAD)
HOME_URL=https://github.com/fakelozic/ryos
ANSI_COLOR="38;2;255;128;69"
P
cp -r "$here/files/." "$out/desktop"
for f in ryo-cage ryo-panel ryo-settings ryo-lock ryo-board ryo-password ryo-passwd ryo-greet ryo-cast ryo-ask ryo-part; do install -m755 "$root/out/real/$f" "$out/desktop/usr/bin"; done
install -Dm755 -t "$out/desktop/usr/lib/ryo/parts" "$root"/out/real/parts/ryo-*
cp "$root/out/real/ryo-settings.desktop" "$out/desktop/usr/share/applications"
# The desktop's own signs, and Flick, its pointer.
cp -r "$root"/out/real/icons/{hicolor,Flick*} "$out/desktop/usr/share/icons"
# The photos among the wallpapers only for whoever asks: we don't know who made them, so they are not given away.
if [ -n "${PHOTOS:-}" ]; then cp -r "$root/out/real/share/ryo" "$out/desktop/usr/share/ryo"; fi
# What it is heard with.
mkdir -p "$out/desktop/usr/share/sounds/ryos"
cp -r "$here/../sounds/"{index.theme,stereo} "$out/desktop/usr/share/sounds/ryos"
share=$HOME/.local/share
for a in buzz folio glance lull noon scout tally watchtower; do
  install -m755 "$apps/$a" "$out/apps/usr/bin"
  # There they say where this account has them.
  sed "s|\"\?$HOME/.local/bin/\([a-z]*\)\"\?|\1|" "$share/applications/$a.desktop" >"$out/apps/usr/share/applications/$a.desktop"
  (cd "$share/icons" && cp --parents hicolor/scalable/apps/"$a".svg "$out/apps/usr/share/icons")
done
# Files opens and saves for every app, and shows a file in its folder for them.
install -Dm644 -t "$out/apps/usr/share/xdg-desktop-portal/portals" "$here/../apps/buzz/packaging/buzz.portal"
install -Dm644 -t "$out/apps/usr/share/dbus-1/services" "$here"/../apps/buzz/packaging/org.freedesktop.*.service
# The terminal: its entry and its icon as they lie beside it.
install -sm755 "$apps/ghost-kitty" "$out/apps/usr/bin"
install -Dm644 -t "$out/apps/usr/share/applications" "$here/../apps/ghost-kitty/packaging/ghost-kitty.desktop"
install -Dm644 -t "$out/apps/usr/share/icons/hicolor/scalable/apps" "$here/../apps/ghost-kitty/packaging/ghost-kitty.svg"
# Search asks a program of its own, beside it.
install -m755 "$apps/scout-engine" "$out/apps/usr/bin"
cp -r "$share/icons/Ember" "$out/icons/usr/share/icons"
chmod -R u=rwX,go=rX "$out"
! grep -rl "$HOME" "$out" --include='*.desktop' --include='*.svg'
