#!/bin/bash
# Makes the image of RyOS for a stick. Runs as root on Arch with `archiso` installed.
#   ZONE=Asia/Tokyo build.sh PACKED FOLDER     PACKED is what os/pack.sh made; the image comes into FOLDER.
set -euo pipefail
: "$ZONE"
here=$(cd "$(dirname "$0")" && pwd) packed=$(realpath "$1") out=$(realpath -m "$2")
work=$out/work profile=$out/profile repo=$out/repo
rm -rf "$work" "$profile" "$repo"
mkdir -p "$repo"
cp -r "$here" "$profile"
# Our packages, as a source of packages.
cp -r "$packed" "$out/ryo"
chown -R nobody "$out/ryo"
(cd "$out/ryo" && runuser -u nobody -- env HOME="$out/ryo" makepkg --nodeps PKGEXT=.pkg.tar)
mv "$out"/ryo/*.pkg.tar "$repo"
rm -rf "$out/ryo"
repo-add -q "$repo/ryo.db.tar" "$repo"/*.pkg.tar
sed -i "s|@REPO@|$repo|" "$profile/pacman.conf"
grep -hv '^#' "$packed/packages" "$here/packages" >"$profile/packages.x86_64"
cp "$packed/setup.sh" "$profile/airootfs/root"
printf '%s\n' PERSON=ryo PASSWORD=ryo "ZONE=$ZONE" HOST=ryos >"$profile/airootfs/root/live.env"
mkarchiso -v -r -w "$work" -o "$out" "$profile"
sync "$out"/*.iso
sha256sum "$out"/*.iso
