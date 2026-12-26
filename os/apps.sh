#!/bin/bash
# Builds our apps for any PC since about 2009 into out/apps, where pack.sh takes them from. What is installed on this
# computer is no good for that: Zig builds for the processor it runs on, and on another the program ends at once.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
for a in buzz folio ghost-kitty glance lull noon scout tally watchtower; do
  # With the names of its functions: pack.sh looks at them, and takes them out.
  names=; [ $a = ghost-kitty ] && names=-Dstrip=false
  (cd "$here/../apps/$a" && zig build -Doptimize=safe -Dcpu=x86_64_v2 $names --prefix "$here/out/apps" "$@")
done
ls -l "$here/out/apps/bin"
