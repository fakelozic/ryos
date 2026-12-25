#!/bin/bash
# Puts the image on a stick and gives it a place for the log. ERASES the stick. Runs as root.
#   write.sh IMAGE /dev/STICK      A file in place of the stick is for tests.
set -euo pipefail
image=$1 stick=$2
if [ -b "$stick" ]; then
  [ "$(lsblk -dno TRAN "$stick")" = usb ] || { echo "$stick isn't on USB" >&2; exit 1; }
  ! lsblk -no MOUNTPOINTS "$stick" | grep -q . || { echo "$stick is in use" >&2; exit 1; }
  wipefs -qa "$stick"
fi
size=$(stat -c %s "$image")
dd if="$image" of="$stick" bs=4M conv=fsync,notrunc status=none
# Read back from the stick itself, not from memory.
[ ! -b "$stick" ] || blockdev --flushbufs "$stick"
cmp -n "$size" "$image" "$stick"
# The list of partitions ends with the image: first to the end of the stick, then one more.
sfdisk -q --relocate gpt-bak-std "$stick"
echo 'size=4G, type=linux, name=RYOS_LOGS' | sfdisk -q --append --no-reread "$stick"
start=$(sfdisk -J "$stick" | python3 -c 'import json, sys; print(json.load(sys.stdin)["partitiontable"]["partitions"][-1]["start"])')
new=$(mktemp -d)
mkdir -p "$new"/{journal,coredump,ryos}
mkfs.ext4 -qF -L RYOS_LOGS -d "$new" -E "offset=$((start * 512))" "$stick" 4G
rm -r "$new"
sync "$stick"
[ ! -b "$stick" ] || { blockdev --flushbufs "$stick"; partprobe "$stick" || blockdev --rereadpt "$stick"; }
sfdisk -l "$stick"
