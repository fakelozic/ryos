#!/bin/sh
# Builds the window program, the parts, the panel and Settings, and puts them where try.sh takes them from.
set -eu
cd "$(dirname "$0")/.."
glow=../ryo-style/glow
zig build -Doptimize=safe
(cd parts && zig build -Doptimize=safe)
(cd "$glow" && zig build -Doptimize=safe)
mkdir -p out/real/parts
# In a new file each: one that runs can't be written over.
for f in zig-out/bin/ryo-cage "$glow/zig-out/bin/ryo-panel" "$glow/zig-out/bin/ryo-settings" "$glow"/share/ryo-settings.*; do
  cp --remove-destination "$f" out/real/
done
# ryo-start and the parts it starts lie side by side. ryo-ask and ryo-part are for people.
rm -f out/real/parts/ryo-*
cp parts/zig-out/bin/ryo-* out/real/parts/
mv out/real/parts/ryo-ask out/real/parts/ryo-part out/real/
# The icon of Settings: a drawing of its own for each small size.
rm -rf out/real/icons
for f in "$glow"/share/icons/*.svg; do
  size=$(basename "$f" .svg)
  install -Dm644 "$f" "out/real/icons/hicolor/${size}x$size/apps/ryo-settings.svg"
done
install -Dm644 "$glow/share/ryo-settings.svg" out/real/icons/hicolor/scalable/apps/ryo-settings.svg
# The photos among the wallpapers. They aren't in the repository: whether they may be given away is still open.
rm -rf out/real/share
mkdir -p out/real/share/ryo
[ ! -d ../ryo-style/share ] || cp -r ../ryo-style/share/. out/real/share/
ls -l out/real/ryo-* out/real/parts
