#!/bin/sh
# Puts the sounds into ~/.local/share/sounds for this user. No sudo.
set -eu
cd "$(dirname "$0")"
to=${XDG_DATA_HOME:-$HOME/.local/share}/sounds/ryos
mkdir -p "$to/stereo"
for f in index.theme stereo/*.wav; do
  install -m 644 "$f" "$to/$f.new"
  mv -f "$to/$f.new" "$to/$f"
done
echo "Installed the sounds"
