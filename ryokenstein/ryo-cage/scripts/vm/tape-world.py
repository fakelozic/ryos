"""tape's own made-up world (its tests/window/world.py), with a clip in place of two videos.
Without a word: makes it. With "window": becomes tape's window."""
import json, os, shutil, sys, time

sys.path.insert(0, "/tape/tests/window")
import world

if sys.argv[1:] == ["window"]:
    # Which drawing library: the environment says.
    extra = {k: v for k, v in os.environ.items() if k.startswith(("__", "LIBGL", "EGL_"))}
    os.execve(world.TAPE, [world.TAPE, "window"], world.env() | extra)
world.setup(ids=(world.SONG, world.FILM, world.TALK))
print(world.tape("list"))
for vid, name in ((world.SONG, "Paper Boats"), (world.FILM, "Big Buck Bunny")):
    dest = world.VIDEOS / "Test" / f"{name} [{vid}].mkv"
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy("/out/tape/clip.mkv", dest)
    st = world.state()
    for v in st["videos"]:
        if v["id"] == vid:
            v.update(file=str(dest), downloaded=int(time.time()), size=dest.stat().st_size, duration=30, position=0.0)
    world.STATE.write_text(json.dumps(st))
