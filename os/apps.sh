#!/bin/bash
# Builds our apps for other PCs into out/apps, where pack.sh takes them from. What is installed on this computer is no
# good for that: Zig builds for the processor it runs on, and on another the program ends at once.
#   CPU=x86_64_v2 apps.sh      for any PC since about 2009, and a virtual machine that hides what its processor can do.
# Without a word for PCs since 2013 to 2015 (x86-64-v3): they draw up to a third faster with it. The same word for ready.sh
# and pack.sh.
set -eu
cpu=${CPU:-x86_64_v3}
here=$(cd "$(dirname "$0")" && pwd)
# In ryo are our small ones together.
for a in buzz folio ghost-kitty glance lull noon ryo scout snip tally watchtower; do
  # With the names of its functions: they stay in (pack.sh), so that the system's log says where one of ours broke.
  (cd "$here/../apps/$a" && zig build -Doptimize=safe -Dcpu=$cpu -Dstrip=false --prefix "$here/out/apps" "$@")
done
ls -l "$here/out/apps/bin"
