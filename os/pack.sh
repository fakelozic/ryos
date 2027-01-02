#!/bin/bash
# pack.sh FOLDER: all that makepkg needs for our packages: the programs of out/real (scripts/ready.sh), the apps of
# out/apps (apps.sh), and the entries and icons that lie beside them here. Nothing comes from the computer it runs on.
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
# CPU is the word that ready.sh and apps.sh had.
cpu=${CPU:-x86_64_v3}
# Later than x86-64-v3 or never a part of it: AVX-512 with its registers, and what is for ciphers and the like.
new='zmm|[xy]mm(1[6-9]|2[0-9]|3[01])|%k[0-7]\b|\s(v?gf2p8[a-z]+|v?sha(1|256|512)[a-z0-9]+|v?aes[a-z0-9]+|v?pclmul[a-z]+|v?pdp[a-z]+|adcx|adox|rdseed|clflushopt|clwb|serialize)\s'
case $cpu in
  x86_64_v3) ;;
  x86_64_v2) new="$new|ymm|\s(v[a-z0-9]+|shlx|shrx|sarx|rorx|andn|bzhi|pdep|pext|mulx|movbe|lzcnt)\s" ;;
  *) echo "CPU is x86_64_v3 or x86_64_v2, not $cpu" >&2; exit 1 ;;
esac
for f in "$root"/out/real/ryo-* "$root"/out/real/parts/ryo-* "$apps"/*; do
  file -bL "$f" | grep -q ^ELF || continue
  # Ghostty's library reads pictures with wuffs, which asks the processor before it uses these: they may be there. Their
  # names are only in a program that isn't stripped (apps.sh).
  if objdump -d --no-show-raw-insn "$f" | awk '/^[0-9a-f]+ </ { asks = /<wuffs_[a-z0-9_]*_(x86_sse42|x86_avx2|bmi2)>/ } !asks' | grep -qE "$new"; then
    echo "$f can do more than $cpu: build it with CPU=$cpu and ready.sh or apps.sh" >&2
    exit 1
  fi
done
# The window program and the program for screenshots talk with each other in the words of this file: both have it.
cmp "$root/protocols/ryo-still-v1.xml" "$here/../apps/snip/protocols/ryo-still-v1.xml" || exit 1
out=$(realpath -m "$1")
rm -rf "$out"
mkdir -p "$out"/{desktop,apps}/usr/bin "$out"/{desktop,apps}/usr/share/{applications,icons} "$out"/icons/usr/share/icons
cp "$here"/{PKGBUILD,ryo-desktop.install,packages,setup.sh} "$out"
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
# What the processor has to be, for who puts it on a disk (install.sh) and for the login screen (files/usr/lib/ryo/login).
echo "${cpu//_/-}" | tee "$out/processor" >"$out/desktop/usr/lib/ryo/processor"
for f in ryo-cage ryo-panel ryo-settings ryo-lock ryo-board ryo-password ryo-passwd ryo-site ryo-greet ryo-cast ryo-turn ryo-ask ryo-part ryo-faults; do install -m755 "$root/out/real/$f" "$out/desktop/usr/bin"; done
# Udev asks it, not people.
install -m755 "$root/out/real/ryo-card" "$out/desktop/usr/lib/ryo"
install -Dm755 -t "$out/desktop/usr/lib/ryo/parts" "$root"/out/real/parts/ryo-*
# What WirePlumber does for it: who hears the microphone, and who used it.
install -Dm644 -t "$out/desktop/usr/share/wireplumber/wireplumber.conf.d" "$root"/parts/uses/wireplumber/*.conf
install -Dm644 -t "$out/desktop/usr/share/wireplumber/scripts/ryo" "$root"/parts/uses/wireplumber/{microphone,uses}.lua
install -Dm644 -t "$out/desktop/usr/share/wireplumber/scripts/lib" "$root/parts/uses/wireplumber/ryo-app.lua"
cp "$root/out/real/ryo-settings.desktop" "$out/desktop/usr/share/applications"
# What Search finds inside Settings.
install -Dm644 -t "$out/desktop/usr/share/scout/things" "$root/out/real/ryo-settings.things"
# The desktop's own signs, and Flick, its pointer.
cp -r "$root"/out/real/icons/{hicolor,Flick*} "$out/desktop/usr/share/icons"
# The photos among the wallpapers only for whoever asks: we don't know who made them, so they are not given away.
if [ -n "${PHOTOS:-}" ]; then cp -r "$root/out/real/share/ryo" "$out/desktop/usr/share/ryo"; fi
# What it is heard with.
mkdir -p "$out/desktop/usr/share/sounds/ryos"
cp -r "$here/../sounds/"{index.theme,stereo} "$out/desktop/usr/share/sounds/ryos"
for a in buzz folio ghost-kitty glance lull noon scout snip tally watchtower; do
  from=$here/../apps/$a/packaging
  install -m755 "$apps/$a" "$out/apps/usr/bin"
  # Some have a place to fill in, for an account that keeps its programs in its own folder. Here the name is enough.
  sed -E "s|\"?@BIN@\"?|$a|" "$from/$a.desktop" >"$out/apps/usr/share/applications/$a.desktop"
  install -Dm644 -t "$out/apps/usr/share/icons/hicolor/scalable/apps" "$from/$a.svg"
done
# Our small ones, each a folder in one package.
for from in "$here"/../apps/ryo/*/ryo-*.desktop; do
  a=$(basename "$from" .desktop)
  install -m755 "$apps/$a" "$out/apps/usr/bin"
  install -m644 "$from" "$out/apps/usr/share/applications"
  install -Dm644 -t "$out/apps/usr/share/icons/hicolor/scalable/apps" "${from%.desktop}.svg"
done
# It rings and tells what is due, and has no window.
install -m755 "$apps/ryo-agenda" "$out/apps/usr/bin"
# What a part says and what an app reads is described once in each repo, and has to be the same.
cmp "$here/../apps/shared/line_words.zig" "$root/parts/line/words.zig"
cmp "$here/../apps/ryo/crashes/words.zig" "$root/parts/faults/words.zig"
# Which programs are ours, for ryo-faults: of others it only tells that they broke. What begins with ryo- is ours anyway.
(cd "$apps" && ls) >"$out/desktop/usr/lib/ryo/ours"
# The panel sends what these complain of into the log, and what others say nowhere.
sed -i '0,/^Exec=/s//X-Ryokenstein-Log=true\nExec=/' "$out"/apps/usr/share/applications/*.desktop "$out/desktop/usr/share/applications/ryo-settings.desktop"
# AFTER ZUI 0.5.0: Focus Sounds writes there too when all is well, and nothing tells one from the other. Its crashes are in
# the log all the same.
sed -i '/^X-Ryokenstein-Log=/d' "$out/apps/usr/share/applications/lull.desktop"
desktop-file-validate "$out"/apps/usr/share/applications/*.desktop
# An entry for another desktop's name is in no menu and no search of ours (Settings was not, until 2027).
name=$(sed -n 's/.*XDG_CURRENT_DESKTOP=\([^ ]*\).*/\1/p' "$here/files/usr/lib/ryo/login")
for f in "$out"/{apps,desktop}/usr/share/applications/*.desktop; do
  only=$(sed -n 's/^OnlyShowIn=//p' "$f")
  [[ -z $only || ";$only" = *";$name;"* ]] || { echo "$f is shown in $only, and our desktop is called $name" >&2; exit 1; }
done
# Files opens and saves for every app, and shows a file in its folder for them.
install -Dm644 -t "$out/apps/usr/share/xdg-desktop-portal/portals" "$here/../apps/buzz/packaging/buzz.portal"
install -Dm644 -t "$out/apps/usr/share/dbus-1/services" "$here"/../apps/buzz/packaging/org.freedesktop.*.service
# Search asks a program of its own, beside it.
install -m755 "$apps/scout-engine" "$out/apps/usr/bin"
strip --strip-debug "$out"/apps/usr/bin/*
python3 "$here/../icons/theme/build.py" "$out/icons/usr/share/icons/Ember" /usr/share/icons
python3 "$here/../icons/theme/build.py" "$out/icons/usr/share/icons/Ember-Muted" /usr/share/icons
# An app in a sandbox sees our icons in another place: each link must get there from where it lies.
full=$(find "$out/icons" "$out"/*/usr/share/icons -type l \( -lname '/*' -o -lname '*/.cache/*' \) -print -quit)
[[ -z $full ]] || { echo "$full is a link by full address" >&2; exit 1; }
chmod -R u=rwX,go=rX "$out"
! grep -rlE "$HOME|@BIN@" "$out" --include='*.desktop' --include='*.svg'
