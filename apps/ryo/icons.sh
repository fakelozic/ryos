#!/bin/bash
# icons.sh: draws each app's ryo-NAME-64.png, for its title bar, out of its ryo-NAME.svg. 8 bits a colour: more isn't read.
cd "$(dirname "$0")" || exit 1
for svg in */ryo-*.svg; do magick -background none -density 384 "$svg" -resize 64x64 -depth 8 -define png:exclude-chunks=date,time "PNG32:${svg%.svg}-64.png"; done
