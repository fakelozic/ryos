#!/bin/sh
# Builds broken copies of ryo-cage and runs each in the test machine: it must recover, or end by
# itself. It must never keep a dead screen.
set -eu
cd "$(dirname "$0")/../.."
rm -rf out/faults
mkdir -p out/faults/bin
# variant NAME FILE FROM TO: one line changed.
variant() {
  d=out/faults/$1
  mkdir -p "$d"
  cp -r src scripts protocols build.zig build.zig.zon "$d"
  ln -s ../../../zig-pkg ../../../parts "$d/"
  /usr/bin/python3 - "$d/src/$2" "$3" "$4" <<'P'
import sys
path, old, new = sys.argv[1:]
s = open(path).read()
assert s.count(old) == 1, (path, old, s.count(old))
open(path, "w").write(s.replace(old, new))
P
}
send='        const flag = drm.atomic_flag;'
flip='if (e.crtc_id == m.crtc or e.crtc_id == 0) shown ='
# The card says no to a picture with a cursor layer.
variant no-layer monitor.zig "$send" "$send if (m.ready and m.layer != null) return error.Refused;"
# It says no once, in the middle.
variant refuses-once monitor.zig "$send" "$send const S = struct { var n: usize = 0; }; S.n += 1; if (S.n == 30) return error.Refused;"
# It is busy for a while.
variant busy monitor.zig "$send" "$send const S = struct { var n: usize = 0; }; S.n += 1; if (S.n > 30 and S.n < 60) return error.Busy;"
# It keeps quiet about one picture.
variant quiet-once monitor.zig "$flip" "const S = struct { var n: usize = 0; }; S.n += 1; if (S.n != 30 and (e.crtc_id == m.crtc or e.crtc_id == 0)) shown ="
# It never speaks again.
variant quiet monitor.zig "$flip" "const S = struct { var n: usize = 0; }; S.n += 1; if (S.n < 30) shown ="
# We hang.
variant hang real.zig '    pub fn present(real: *Real, server: *Server) !bool {' '    pub fn present(real: *Real, server: *Server) !bool {
        const S = struct { var n: usize = 0; }; S.n += 1; while (S.n > 30) std.atomic.spinLoopHint();'
# The card crashes under an app, once; or for good.
start='        if (card.crash) {'
variant crash card.zig "$start" "        if (card.frame == 30 and card.generation == 1) card.crash = true;
$start"
variant crash-for-good card.zig "$start" "        if (card.frame >= 30) card.crash = true;
$start"
# It can't show what it draws: then the processor draws.
variant cant-show monitor.zig 'try c.send(m.fd, drm.atomic_flag.test_only | drm.atomic_flag.allow_modeset);
        m.from' 'if (c.object_count > 0) return error.Refused;
        m.from'
sed -i 's/if (card.pretend and !forced)/if (card.pretend and forced)/' out/faults/cant-show/src/real.zig
# Not broken: an arrow with hard edges, for comparing the two ways to show it.
variant hard-cursor cursor.zig 'const alpha = (white + dark) * 255 / 16;' 'const alpha: u32 = if (white + dark >= 8) 255 else 0;'
sed -i 's|const light = white \* 255 / 16;|const light = @min(alpha, white * 255 / 16);|' out/faults/hard-cursor/src/cursor.zig
# Nor has it round corners: their soft pixels too are rounded differently.
sed -i 's/radius: f32 = 10,/radius: f32 = 0,/' out/faults/hard-cursor/src/style.zig
grep -q 'radius: f32 = 0,' out/faults/hard-cursor/src/style.zig
pids=
for d in no-layer refuses-once busy quiet-once quiet hang crash crash-for-good cant-show hard-cursor; do
  (cd "out/faults/$d" && zig build -j2 && cp zig-out/bin/ryo-cage "../bin/ryo-$d") &
  pids="$pids $!"
done
for p in $pids; do wait "$p"; done
VM_LIMIT=${VM_LIMIT:-120} scripts/vm/vm.py faults
