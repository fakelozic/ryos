#!/usr/bin/env bash
# shellcheck disable=SC2034
# RyOS on a stick, for Arch's mkarchiso.
iso_name=ryos
iso_label=RYOS_$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y%m)
iso_publisher='RyOS <https://github.com/fakelozic/ryos>'
iso_application='RyOS, to try it'
iso_version=$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y.%m.%d)
install_dir=ryos
bootmodes=(uefi.systemd-boot)
pacman_conf=pacman.conf
airootfs_image_type=squashfs
# Unpacks several times faster than xz, and the stick is the slow part.
airootfs_image_tool_options=(-comp zstd -Xcompression-level 15 -b 1M)
file_permissions=(["/root"]="0:0:750")
